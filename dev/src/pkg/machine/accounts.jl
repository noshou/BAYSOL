# SPDX-License-Identifier: LGPL-3.0-or-later

# The memory of a stage: how each OS's counters are started and stopped.

# --- the memory of a stage: the processes the stage spawns, from the OS's own counters

"""
    parse_windows_processes(csv) -> NamedTuple

The processes of the CSV text `Get-CimInstance Win32_Process | Select-Object ProcessId,
ParentProcessId, WorkingSetSize | ConvertTo-Csv -NoTypeInformation` prints: `parents`
(`pid => parent pid`) and `rss` (`pid => working set in MiB`). A line that is not three
quoted numbers (the header, a blank) is left out; an empty working set counts as 0.
"""
function parse_windows_processes(csv::AbstractString)
    parents = Dict{Int,Int}()
    rss = Dict{Int,Int}()
    for line in split(csv, r"\r?\n")
        f = split(strip(line), ',')
        length(f) == 3 || continue
        v = [tryparse(Int, strip(x, [' ', '"'])) for x in f]
        (v[1] === nothing || v[2] === nothing) && continue
        parents[v[1]] = v[2]
        rss[v[1]] = (v[3] === nothing ? 0 : v[3]) ÷ 1024^2
    end
    return (; parents, rss)
end

"The PowerShell command text of [`windows_process_csv`](@ref)."
const WINDOWS_PROCESS_QUERY =
    "Get-CimInstance Win32_Process | Select-Object ProcessId,ParentProcessId," *
    "WorkingSetSize | ConvertTo-Csv -NoTypeInformation"

"""
    windows_process_csv(; powershell = Platform.find_tool("powershell", "pwsh"))
        -> Union{String,Nothing}

The text [`parse_windows_processes`](@ref) reads, from PowerShell; `nothing` when there is
none or it fails (Windows has no `/proc`, and `wmic` is gone from Windows 11).
"""
function windows_process_csv(;
    powershell = Platform.find_tool("powershell", "pwsh"),
)::Union{String,Nothing}
    powershell === nothing && return nothing
    try
        return read(
            `$powershell -NoProfile -NonInteractive -Command $WINDOWS_PROCESS_QUERY`,
            String,
        )
    catch
        return nothing
    end
end

"The byte size of a `PROCESSENTRY32W` entry on x86_64 Windows."
const PROCESSENTRY32W_SIZE = 568

"""
    windows_toolhelp_parents() -> Union{Dict{Int,Int},Nothing}

The `pid => parent pid` of every process, read from a Toolhelp32 snapshot of the system.
It gives the same `ParentProcessId` as [`windows_process_csv`](@ref) and starts no
PowerShell. `nothing` when the snapshot or the walk fails. The offsets of the entry are
those of x86_64 Windows, so only that processor uses it.
"""
function windows_toolhelp_parents()::Union{Dict{Int,Int},Nothing}
    snap = ccall(
        (:CreateToolhelp32Snapshot, "kernel32"),
        Ptr{Cvoid},
        (UInt32, UInt32),
        0x2,
        0,
    )
    Int(snap) == -1 && return nothing
    try
        entry = zeros(UInt8, PROCESSENTRY32W_SIZE)
        GC.@preserve entry begin
            pe = pointer(entry)
            unsafe_store!(Ptr{UInt32}(pe), UInt32(PROCESSENTRY32W_SIZE))
            parents = Dict{Int,Int}()
            ok = ccall(
                (:Process32FirstW, "kernel32"),
                Cint,
                (Ptr{Cvoid}, Ptr{UInt8}),
                snap,
                pe,
            )
            while ok != 0
                pid = Int(unsafe_load(Ptr{UInt32}(pe + 8)))
                parents[pid] = Int(unsafe_load(Ptr{UInt32}(pe + 32)))
                ok = ccall(
                    (:Process32NextW, "kernel32"),
                    Cint,
                    (Ptr{Cvoid}, Ptr{UInt8}),
                    snap,
                    pe,
                )
            end
            # the walk ends with ERROR_NO_MORE_FILES (18); any other error fails it
            Base.Libc.GetLastError() == 18 || return nothing
        end
        return parents
    finally
        ccall((:CloseHandle, "kernel32"), Cint, (Ptr{Cvoid},), snap)
    end
end

"""
The memory accounting of one stage (a step). Each system has its own subtype and reads
its own OS-kept counters at the end of the stage ([`finish_stage`](@ref)); no figure is
sampled while the stage runs. A process is counted only when the stage spawns it
([`spawn_active`](@ref)), so the bysl driver and the rest of the machine are never in it.
"""
abstract type StageAccount end

"The accounts of the steps running now, innermost last (`step` pushes and pops one)."
const STAGE_ACCOUNTS = StageAccount[]

"""
Linux: a cgroup of its own (the slice `slice`, read at `dir`) that holds only the processes
the stage spawns, each one started by `systemd-run --scope` into it. `holder` is the unit
that keeps the slice alive between spawns.
"""
mutable struct CgroupAccount <: StageAccount
    slice::String
    holder::String
    dir::String
    spawned::Int
end

"""
Windows: a Job Object of its own, a completion port that reports every process that joins
the job, and a handle to each of those processes (kept until the stage ends, so the peak
working set of a process that already exited can still be read).
"""
mutable struct JobAccount <: StageAccount
    job::Ptr{Cvoid}
    port::Ptr{Cvoid}
    handles::Dict{UInt32,Ptr{Cvoid}}
    assigned::Bool
    spawned::Int
    watcher::Union{Task,Nothing}
    stopping::Bool
end

"""
The fallback of Linux without a cgroup: the largest child's peak RSS, read from
`getrusage(RUSAGE_CHILDREN)` before and after the stage (the kernel keeps a maximum over
all children, so a figure counts for this stage only when the maximum rose during it).
"""
mutable struct RusageAccount <: StageAccount
    before::Int
    spawned::Int
end

"""
macOS: the machine-wide count of pages swapped out before the stage (`-1` when unread).
The stage's swap-out volume is the rise of that count; it is not a peak and it counts the
other programs of the machine too.
"""
mutable struct MacAccount <: StageAccount
    before::Int
    spawned::Int
end

"A stage with no counter on this system: its figures are all `n/a`."
mutable struct NoAccount <: StageAccount
    reason::String
    spawned::Int
end

"The cgroup v2 mount point of Linux."
const CGROUP_ROOT = "/sys/fs/cgroup"

"""
    parse_cgroup_bytes(text) -> Union{Int,Nothing}

A cgroup v2 counter file (`memory.peak`, `memory.swap.peak`) in MiB; `nothing` for a text
that is not one number (a missing or `max` value is not a peak).
"""
function parse_cgroup_bytes(text::AbstractString)::Union{Int,Nothing}
    n = tryparse(Int, strip(text))
    return n === nothing ? nothing : n ÷ 1024^2
end

"""
    cgroup_peaks(dir; read_file = f -> read(f, String)) -> (ram, swap)

The `memory.peak` and `memory.swap.peak` of the cgroup folder `dir`, in MiB, `nothing`
for a file that is missing or unreadable. `memory.peak` is the physical memory charged
to the cgroup at its highest: anonymous memory and the page cache of the files it
touched. `memory.swap.peak` is the swap in use at its highest, and nothing else.
"""
function cgroup_peaks(dir::AbstractString; read_file = f -> read(f, String))
    mib(name) =
        try
            parse_cgroup_bytes(read_file(string(dir, "/", name)))
        catch
            nothing
        end
    return (mib("memory.peak"), mib("memory.swap.peak"))
end

"The `systemd-run` or `systemctl` call of the user manager; `false` when it fails."
function systemd_ok(args::Cmd)::Bool
    try
        return success(pipeline(ignorestatus(args); stdout = devnull, stderr = devnull))
    catch
        return false
    end
end

const SYSTEMD_EXPANDS = Ref{Union{Bool,Nothing}}(nothing)

"""
    systemd_expands(; probe = ...) -> Bool

Whether the installed `systemd-run` expands `\$NAME` in the arguments of a command: it runs
`echo \$BYSL_PROBE_UNSET` in a scope, and an expanding build prints an empty line where
the others print the text unchanged. Asked once per process; `false` when the probe fails.
"""
function systemd_expands(;
    probe = () -> read(
        `systemd-run --user --scope --quiet -- /bin/echo \$BYSL_PROBE_UNSET`,
        String,
    ),
)::Bool
    SYSTEMD_EXPANDS[] === nothing || return SYSTEMD_EXPANDS[]
    answer = try
        isempty(strip(probe()))
    catch
        false
    end
    SYSTEMD_EXPANDS[] = answer
    return answer
end

"The text of a `systemctl --user show` property (`nothing` when it fails)."
function systemd_show(unit::AbstractString, prop::AbstractString)
    try
        return strip(read(`systemctl --user show -p $prop --value $unit`, String))
    catch
        return nothing
    end
end

"""
    program_env(env, environ = ENV) -> Vector{String}

The `NAME=value` entries of `env` (the environment of a command that sets its own, by
`addenv`) that differ from `environ`: what the program must see in addition to the
environment it inherits.
"""
function program_env(env::AbstractVector, environ = ENV)::Vector{String}
    out = String[]
    for e in String.(env)
        key, value = split(e, "="; limit = 2)
        isempty(key) && continue   # Windows: the per-drive `=C:=C:\dir` entries
        get(environ, key, nothing) == value || push!(out, e)
    end
    return out
end

"""
    stage_cmd(acc, cmd) -> Cmd

`cmd` as the stage runs it: on Linux `systemd-run --user --scope --slice=<slice> -- cmd`,
so that the kernel puts the command (and everything it forks) into the stage's cgroup
before it runs; the environment, the folder, the stdio and the exit status are the
command's own. Other systems run `cmd` unchanged.

Some `systemd-run` builds expand `\$NAME` and `\${NAME}` in the arguments they are given
(an unset name becomes empty), others pass them on untouched (systemd 255 in `--scope`
mode does). [`systemd_expands`](@ref) asks the installed one with a probe, and only when
it expands is every `\$` of the command doubled (`\$\$` reaches the program as one `\$`).
Doubling for a build that does not expand put a literal `\$\$ORIGIN` in the RUNPATH of
the exe, and not doubling for one that does gave `patchelf` an empty RUNPATH.
"""
function stage_cmd(
    acc::CgroupAccount,
    cmd::Cmd;
    expands::Bool = systemd_expands(),
)::Cmd
    acc.spawned += 1
    argv = ["systemd-run", "--user", "--scope", "--quiet", "--slice=" * acc.slice, "--"]
    # The environment the command sets for itself goes to the program through `env`, after
    # the `--`: `systemd-run --user` finds the user manager through its own
    # `XDG_RUNTIME_DIR`, so a command that overrides that variable (the launcher smoke
    # test) must not hand the override to `systemd-run` itself.
    extra = cmd.env === nothing ? String[] : program_env(cmd.env)
    exec = isempty(extra) ? cmd.exec : vcat("env", extra, cmd.exec)
    args = expands ? [replace(a, "\$" => "\$\$") for a in exec] : copy(exec)
    return Cmd(Cmd(vcat(argv, args)); ignorestatus = cmd.ignorestatus, dir = cmd.dir)
end

stage_cmd(acc::StageAccount, cmd::Cmd)::Cmd = (acc.spawned += 1; cmd)

"""
    start_cgroup_account(seq; root = CGROUP_ROOT, run = systemd_ok, show = systemd_show)
        -> Union{CgroupAccount,Nothing}

A cgroup for the stage `seq` of this driver: a holder unit (`RemainAfterExit`, running
`true`) in the slice `bysl_<pid>_<seq>.slice` keeps the cgroup alive between spawns. The
cgroup path is asked of systemd (`ControlGroup`), never built. `nothing` when systemd, the
user manager or the cgroup files are not there (the stage then uses the fallback).
"""
function start_cgroup_account(
    seq::Integer;
    root::AbstractString = CGROUP_ROOT,
    run = systemd_ok,
    show = systemd_show,
)
    slice = "bysl_$(getpid())_$(seq).slice"
    holder = "bysl_$(getpid())_$(seq)_holder"
    args = ["--user", "--quiet", "--unit=$holder", "--slice=$slice",
        "-p", "RemainAfterExit=yes", "-p", "Type=oneshot", "true"]
    started = run(Cmd(vcat(["systemd-run"], args)))
    started || return nothing
    cg = show(slice, "ControlGroup")
    dir = cg === nothing || isempty(cg) ? "" : root * cg
    if isempty(dir) || !isfile(string(dir, "/memory.swap.peak"))
        run(`systemctl --user stop $holder.service $slice`)
        return nothing
    end
    return CgroupAccount(slice, holder * ".service", dir, 0)
end

"Stops the holder and the slice of a cgroup account (the processes still in it end too)."
function stop_cgroup_account(acc::CgroupAccount; run = systemd_ok)::Nothing
    run(`systemctl --user stop $(acc.holder) $(acc.slice)`)
    return nothing
end

"The `ru_maxrss` of Linux (kilobytes) in MiB."
maxrss_mib(raw::Integer)::Int = raw ÷ 1024

"""
    children_maxrss() -> Int

The `ru_maxrss` of `getrusage(RUSAGE_CHILDREN)` in kilobytes (the largest child of this
process so far), `-1` when the call fails. The `struct rusage` is 144 bytes on Linux,
`ru_maxrss` is its fifth 8-byte field.
"""
function children_maxrss()::Int
    buf = zeros(Int64, 18)
    rc = ccall(:getrusage, Cint, (Cint, Ptr{Int64}), -1, buf)
    return rc == 0 ? Int(buf[5]) : -1
end

"""
    job_peak_commit(buf) -> Int

The `PeakJobMemoryUsed` (commit, bytes) of the 144-byte
`JOBOBJECT_EXTENDED_LIMIT_INFORMATION` that `QueryInformationJobObject` fills (class 9,
64-bit layout): the field is the 18th 8-byte word.
"""
job_peak_commit(buf::AbstractVector{UInt64})::Int = Int(buf[18])

"""
    working_set_peak(buf) -> Int

The `PeakWorkingSetSize` (bytes) of the 80-byte `PROCESS_MEMORY_COUNTERS_EX` that
`GetProcessMemoryInfo` fills (64-bit layout): the field is the 2nd 8-byte word.
"""
working_set_peak(buf::AbstractVector{UInt64})::Int = Int(buf[2])

"The completion message of a Job Object for a process that started (NEW_PROCESS)."
const JOB_MSG_NEW_PROCESS = 6

"""
    job_figures(job, handles; query = job_query, ws = child_working_set)
        -> (commit, [working set peak, ...])

The job's `PeakJobMemoryUsed` (commit, bytes; `nothing` when unreadable) and the
`PeakWorkingSetSize` (bytes) of each process handle the stage holds, exited ones included.
"""
function job_figures(job::Ptr{Cvoid}, handles; query = job_query, ws = child_working_set)
    commit = query(job)
    return (commit, [ws(h) for h in handles])
end

function job_query(job::Ptr{Cvoid})::Union{Int,Nothing}
    buf = zeros(UInt64, 18)
    ok = ccall(
        (:QueryInformationJobObject, "kernel32"),
        Cint,
        (Ptr{Cvoid}, Cint, Ptr{UInt64}, UInt32, Ptr{UInt32}),
        job, 9, buf, 144, C_NULL,
    )
    return ok == 0 ? nothing : job_peak_commit(buf)
end

"The `PeakWorkingSetSize` (bytes) of a process handle; `nothing` when it is unreadable."
function child_working_set(h::Ptr{Cvoid})::Union{Int,Nothing}
    buf = zeros(UInt64, 10)
    ok = ccall(
        (:GetProcessMemoryInfo, "psapi"),
        Cint,
        (Ptr{Cvoid}, Ptr{UInt64}, UInt32),
        h, buf, 80,
    )
    return ok == 0 ? nothing : working_set_peak(buf)
end

"A handle to the process `pid` with all access (`C_NULL` when it is gone)."
function open_process(pid::Integer)::Ptr{Cvoid}
    return ccall(
        (:OpenProcess, "kernel32"),
        Ptr{Cvoid},
        (UInt32, Cint, UInt32),
        0x001FFFFF, 0, UInt32(pid),
    )
end

"Closes a kernel handle (a process, a Job Object, a completion port)."
function close_handle(h::Ptr{Cvoid})::Nothing
    h == C_NULL || ccall((:CloseHandle, "kernel32"), Cint, (Ptr{Cvoid},), h)
    return nothing
end

close_job(job::Ptr{Cvoid})::Nothing = close_handle(job)

"""
    start_job_account() -> Union{JobAccount,Nothing}

A Job Object for one stage with a completion port that receives its process messages
(`JOB_OBJECT_MSG_NEW_PROCESS` for every process that joins it, grandchildren
included). A watcher task ([`job_watch`](@ref), polling the port every 10 ms) opens
a handle to each new process while it is alive, so its peak working set can be read
after it exits. `nothing` when the job or the port cannot be made.
"""
function start_job_account()::Union{JobAccount,Nothing}
    job = ccall(
        (:CreateJobObjectW, "kernel32"),
        Ptr{Cvoid},
        (Ptr{Cvoid}, Ptr{Cvoid}),
        C_NULL, C_NULL,
    )
    job == C_NULL && return nothing
    port = ccall(
        (:CreateIoCompletionPort, "kernel32"),
        Ptr{Cvoid},
        (Ptr{Cvoid}, Ptr{Cvoid}, UInt, UInt32),
        Ptr{Cvoid}(typemax(UInt)), C_NULL, 0, 1,
    )
    # JOBOBJECT_ASSOCIATE_COMPLETION_PORT: the completion key (the job) and the port
    assoc = Ref((job, port))
    ok = ccall(
        (:SetInformationJobObject, "kernel32"),
        Cint,
        (Ptr{Cvoid}, Cint, Ptr{Cvoid}, UInt32),
        job, 7, assoc, 16,
    )
    if port == C_NULL || ok == 0
        close_handle(port)
        close_job(job)
        return nothing
    end
    acc = JobAccount(job, port, Dict{UInt32,Ptr{Cvoid}}(), true, 0, nothing, false)
    acc.watcher = @async job_watch(acc)
    return acc
end

"""
    job_watch(acc)

The watcher of a [`JobAccount`](@ref): a task that every 10 ms takes the messages queued in
the job's completion port, without waiting ([`drain_job`](@ref)), until the stage stops it
([`stop_job_watch`](@ref)). It never blocks in a system call: a blocking wait on a libuv
thread (`@threadcall`) stalled the next process start of the build, and kept the program
from exiting while it ran.
"""
function job_watch(acc::JobAccount)::Nothing
    while !acc.stopping
        drain_job(acc)
        sleep(0.01)
    end
    return nothing
end

"""
    note_job_message(acc, msg, ovl)

Handles one job message: for `JOB_OBJECT_MSG_NEW_PROCESS` the process id is in `ovl` (the
kernel's convention), and a handle to that process is kept until the stage ends. Any other
message (an exit, the post that stops the watcher) is nothing to keep.
"""
function note_job_message(acc::JobAccount, msg::UInt32, ovl::Ptr{Cvoid})::Nothing
    (msg == JOB_MSG_NEW_PROCESS && ovl != C_NULL) || return nothing
    pid = UInt32(UInt(ovl))
    haskey(acc.handles, pid) && return nothing
    h = open_process(pid)
    h == C_NULL || (acc.handles[pid] = h)
    # pkg/machine/monitor.jl: the sampler reads it from the next tick
    monitor_register_pid(pid)
    return nothing
end

"Stops the watcher of a [`JobAccount`](@ref) and waits until it has ended."
function stop_job_watch(acc::JobAccount)::Nothing
    acc.stopping = true
    acc.watcher === nothing || wait(acc.watcher)
    return nothing
end

"""
    drain_job(acc)

Handles the messages still queued in the completion port (a process that started just
before the stage ended), without waiting.
"""
function drain_job(acc::JobAccount)::Nothing
    bytes = Ref{UInt32}(0)
    key = Ref{UInt}(0)
    ovl = Ref{Ptr{Cvoid}}(C_NULL)
    while ccall(
        (:GetQueuedCompletionStatus, "kernel32"),
        Cint,
        (Ptr{Cvoid}, Ptr{UInt32}, Ptr{UInt}, Ptr{Ptr{Cvoid}}, UInt32),
        acc.port, bytes, key, ovl, 0,
    ) != 0
        note_job_message(acc, bytes[], ovl[])
    end
    return nothing
end

"""
    stage_started(acc, proc)

Puts a process the stage started into the stage's job: its handle is kept, and the process
is assigned to the job right after it starts (its children inherit the job).
"""
function stage_started(acc::JobAccount, p::Base.Process)::Nothing
    pid = UInt32(getpid(p))
    h = open_process(pid)
    if h == C_NULL
        acc.assigned = false
        return nothing
    end
    acc.handles[pid] = h
    ok = ccall(
        (:AssignProcessToJobObject, "kernel32"),
        Cint,
        (Ptr{Cvoid}, Ptr{Cvoid}),
        acc.job, h,
    )
    ok == 0 && (acc.assigned = false)
    return nothing
end

stage_started(::StageAccount, ::Base.Process)::Nothing = nothing

"""
    begin_stage(seq; os = Platform.os(), start_cgroup = start_cgroup_account,
        start_job = start_job_account, maxrss = children_maxrss,
        swapouts = swapouts_pages) -> StageAccount

The account of a new stage: a cgroup on Linux (the `RUSAGE_CHILDREN` fallback when there
is none), a Job Object on Windows, the machine's swap-out count on macOS. The keywords
are the system's calls, replaced by fakes in the tests.
"""
function begin_stage(
    seq::Integer;
    os::Symbol = Platform.os(),
    start_cgroup = start_cgroup_account,
    start_job = start_job_account,
    maxrss = children_maxrss,
    swapouts = swapouts_pages,
)::StageAccount
    if os === :linux
        acc = start_cgroup(seq)
        acc === nothing || return acc
        return RusageAccount(maxrss(), 0)
    elseif os === :windows
        acc = start_job()
        return acc === nothing ? NoAccount("no Job Object", 0) : acc
    elseif os === :macos
        before = swapouts()
        return MacAccount(before === nothing ? -1 : before, 0)
    end
    return NoAccount("no process counter on this system", 0)
end

"""
    spawn_stage(acc, cmd; io = nothing) -> Base.Process

Starts `cmd` (its stdout and stderr to `io` when given) as a process of the stage `acc`.
"""
function spawn_stage(acc::StageAccount, cmd::Cmd; io = nothing)::Base.Process
    c = stage_cmd(acc, cmd)
    p =
        io === nothing ? Base.run(c; wait = false) :
        Base.run(pipeline(c; stdout = io, stderr = io); wait = false)
    stage_started(acc, p)
    monitor_register_process(p)   # pkg/machine/monitor.jl
    return p
end

"""
    spawn_active(cmd; io = nothing) -> Base.Process

Starts `cmd` in the innermost running stage ([`STAGE_ACCOUNTS`](@ref)), or as an ordinary
process when no stage runs (a probe of bysl itself). Every spawn of a step goes through
here, so the stage's figures hold exactly the processes it started.
"""
function spawn_active(cmd::Cmd; io = nothing)::Base.Process
    isempty(STAGE_ACCOUNTS) &&
        return io === nothing ? Base.run(cmd; wait = false) :
               Base.run(pipeline(cmd; stdout = io, stderr = io); wait = false)
    return spawn_stage(last(STAGE_ACCOUNTS), cmd; io)
end

"""
    finish_stage(acc; cgroup_peaks = cgroup_peaks, stop = stop_cgroup_account,
        job_figures = job_figures, close = ccall_close, maxrss = children_maxrss)
        -> NamedTuple

The figures of the stage, read once when it ends (after its processes have exited, so
the OS high-water marks are complete). Every figure carries its quality: `measured` (the
OS counter of exactly that quantity), `partial` (a weaker OS figure, named in the source)
or `n/a` (no trustworthy figure for this stage, with the reason). A stage that spawned
nothing is `n/a`, never 0.
"""
function finish_stage end

function finish_stage(acc::CgroupAccount; cgroup_peaks = cgroup_peaks,
    stop = stop_cgroup_account, compressed = compressed_figure)
    try
        acc.spawned == 0 && return na_linux("no process spawned")
        ram, swap = cgroup_peaks(acc.dir)
        c = compressed(acc.dir)
        return (
            ram = ram,
            ram_quality = ram === nothing ? "n/a" : "measured",
            ram_source = ram === nothing ? "no cgroup memory.peak" :
                         "cgroup memory.peak, page cache included",
            swap = swap,
            swap_quality = swap === nothing ? "n/a" : "measured",
            swap_source = swap === nothing ? "no cgroup memory.swap.peak" :
                          "cgroup memory.swap.peak",
            compressed = c.value,
            compressed_quality = c.value === nothing ? "n/a" : "partial",
            compressed_source = c.source,
        )
    finally
        stop(acc)
    end
end
