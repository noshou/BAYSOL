# SPDX-License-Identifier: LGPL-3.0-or-later

# The machine side of `bysl pkg`, kept apart from the stages. It holds the memory guard for
# systems whose swap is not a fixed size (macOS, Windows), the Windows process probes, the
# scan for build paths in the bundle, the choice of archiver, the step timeouts and hang
# detector, and the opt-in parallel jobs. Each decision is a pure function of its inputs,
# so canned input tests it on any system. The few functions that ask the machine (`/proc`,
# `ps`, `powershell`, `diskstat`) are small and named for it. Only Linux (and macOS arm64
# on a real Mac for the owner) has run this code. The macOS and Windows probes are written
# from the documented output of the tools and are untested on a real
# machine. Included into `PkgTool`.

# --- the disk-backed memory guard (macOS and Windows)

"""
Free space (MiB) of the volume that holds the swap files under which a build is stopped on
macOS and Windows, where the swap grows on demand on the system volume and is not a size
fixed up front (Linux: [`MIN_FREE_SWAP_MIB`](@ref)).
"""
const MIN_FREE_DISK_MIB = 4096

"""
RAM plus usable swap (MiB) the build needs: the juliac stage is the peak, and what is
resident and what is swapped depends on the machine. On macOS and Windows the usable
swap is the free space of the system volume above [`MIN_FREE_DISK_MIB`](@ref).
"""
const NEED_MEMORY_MIB = 20_480

"Whether the swap of `os` is made on demand on the disk (so the disk is what to watch)."
disk_backed_swap(os::Symbol = Platform.os()) = os === :macos || os === :windows

"""
    swap_volume(os = Platform.os(); env = ENV, isdir = Base.isdir) -> String

A path on the volume the swap files of `os` are made on: `/private/var/vm` on macOS
(`/` when it is not there), the system drive on Windows (`SystemDrive`, else `C:`), `/`
elsewhere.
"""
function swap_volume(os::Symbol = Platform.os(); env = ENV, isdir = Base.isdir)::String
    os === :macos && return isdir("/private/var/vm") ? "/private/var/vm" : "/"
    os === :windows && return string(get(env, "SystemDrive", "C:"), "\\")
    return "/"
end

"""
    free_disk_mib(path; stat = diskstat) -> Union{Int,Nothing}

The free space in MiB of the volume that holds `path` (the nearest folder that exists, when
`path` itself does not); `nothing` when the system does not say. `stat` is `diskstat`.
"""
function free_disk_mib(path::AbstractString; stat = diskstat)::Union{Int,Nothing}
    p = String(path)
    while !ispath(p) && dirname(p) != p
        p = dirname(p)
    end
    try
        return Int(stat(p).available) ÷ 1024^2
    catch
        return nothing
    end
end

"""
    memory_preflight(os; ram_mib, free_disk_mib, floor = MIN_FREE_DISK_MIB,
        need = NEED_MEMORY_MIB) -> Union{Tuple{Bool,String,String},Nothing}

The preflight row `(ok, what, detail)` for a system whose swap grows on the disk: RAM plus
the free disk space above `floor` must reach `need` MiB. `nothing` for Linux (its own
row, RAM + `SwapTotal`, stays in `preflight`). An unknown free disk passes with a detail
saying it was not checked: unknown is not a failure.
"""
function memory_preflight(
    os::Symbol;
    ram_mib::Integer,
    free_disk_mib::Union{Integer,Nothing},
    floor::Integer = MIN_FREE_DISK_MIB,
    need::Integer = NEED_MEMORY_MIB,
)::Union{Tuple{Bool,String,String},Nothing}
    disk_backed_swap(os) || return nothing
    what =
        "RAM + free disk >= $(need ÷ 1024) GiB (swap files grow on the system volume; " *
        "$floor MiB stay free)"
    free_disk_mib === nothing &&
        return (true, what, "$ram_mib MiB RAM, free disk unknown (not checked)")
    usable = max(free_disk_mib - floor, 0)
    return (
        ram_mib + usable >= need,
        what,
        "$ram_mib MiB RAM + $usable MiB of $free_disk_mib MiB free disk",
    )
end

"""
    guard_reason(os; swap_info = nothing, free_disk_mib = nothing,
        swap_floor = MIN_FREE_SWAP_MIB, disk_floor = MIN_FREE_DISK_MIB)
        -> Union{String,Nothing}

Why a running build is to be stopped, or `nothing`. Linux: the free swap of the
[`parse_meminfo`](@ref) result `swap_info` is under `swap_floor` MiB ([`swap_low`](@ref)).
macOS and Windows: the free disk space is under `disk_floor` MiB. A value that is not
given is not checked.
"""
function guard_reason(
    os::Symbol;
    swap_info = nothing,
    free_disk_mib::Union{Integer,Nothing} = nothing,
    swap_floor::Integer = MIN_FREE_SWAP_MIB,
    disk_floor::Integer = MIN_FREE_DISK_MIB,
)::Union{String,Nothing}
    if os === :linux
        swap_info !== nothing && swap_low(swap_info; floor = swap_floor) &&
            return "free swap under $swap_floor MiB"
    elseif disk_backed_swap(os)
        free_disk_mib !== nothing && free_disk_mib < disk_floor &&
            return "free disk under $disk_floor MiB (the swap files fill the system volume)"
    end
    return nothing
end

"The lowest free disk space (MiB) the guard has seen in this run, `nothing` before one."
const MIN_FREE_DISK_SEEN = Ref{Union{Int,Nothing}}(nothing)

"Records `mib` in [`MIN_FREE_DISK_SEEN`](@ref) when it is a new low."
function note_free_disk(mib::Union{Integer,Nothing})::Nothing
    mib === nothing && return nothing
    cur = MIN_FREE_DISK_SEEN[]
    (cur === nothing || mib < cur) && (MIN_FREE_DISK_SEEN[] = Int(mib))
    return nothing
end

"""
    current_guard_reason(os = Platform.os()) -> Union{String,Nothing}

[`guard_reason`](@ref) for the machine as it is now: Linux reads `/proc/meminfo`, macOS and
Windows the free disk space of [`swap_volume`](@ref) (also noted for the report).
"""
function current_guard_reason(os::Symbol = Platform.os())::Union{String,Nothing}
    if os === :linux
        return guard_reason(os; swap_info = parse_meminfo(read("/proc/meminfo", String)))
    elseif disk_backed_swap(os)
        free = free_disk_mib(swap_volume(os))
        note_free_disk(free)
        return guard_reason(os; free_disk_mib = free)
    end
    return nothing
end

"""
    parse_swapusage(text) -> Union{NTuple{3,Int},Nothing}

`(total, used, free)` in MiB from the text `sysctl vm.swapusage` prints on macOS
(`vm.swapusage: total = 2048.00M  used = 1024.25M  free = 1023.75M  (encrypted)`);
`nothing` for a text that does not have them.
"""
function parse_swapusage(text::AbstractString)::Union{NTuple{3,Int},Nothing}
    m = match(
        r"total\s*=\s*([\d.]+)([MGK])\s+used\s*=\s*([\d.]+)([MGK])" *
        r"\s+free\s*=\s*([\d.]+)([MGK])",
        text,
    )
    m === nothing && return nothing
    mib(v, u) = round(Int, parse(Float64, v) * (u == "G" ? 1024 : u == "K" ? 1 / 1024 : 1))
    return (mib(m[1], m[2]), mib(m[3], m[4]), mib(m[5], m[6]))
end

"""
    parse_memory_pressure(text) -> Union{Int,Nothing}

The `System-wide memory free percentage` of the text `memory_pressure` prints on macOS;
`nothing` when it is not there.
"""
function parse_memory_pressure(text::AbstractString)::Union{Int,Nothing}
    m = match(r"System-wide memory free percentage:\s*(\d+)\s*%", text)
    return m === nothing ? nothing : parse(Int, m[1])
end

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
    monitor_register_pid(pid)   # pkg-monitor.jl: the sampler reads it from the next tick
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
    monitor_register_process(p)   # pkg-monitor.jl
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

"""
    parse_stat_bytes(text, key) -> Union{Int,Nothing}

The bytes of the key `key` of a `memory.stat` text (`zswap 4096`), `nothing` when absent.
"""
function parse_stat_bytes(text::AbstractString, key::AbstractString)::Union{Int,Nothing}
    m = match(Regex("^" * key * "\\s+(\\d+)\$", "m"), text)
    return m === nothing ? nothing : parse(Int, m[1])
end

"""
    parse_swap_devices(text) -> Vector{String}

The device names (first column) of the swap entries of a `/proc/swaps` text.
"""
function parse_swap_devices(text::AbstractString)::Vector{String}
    rows = [split(l) for l in split(text, '\n')[2:end]]
    return [String(r[1]) for r in rows if !isempty(r)]
end

"""
    parse_zram_mm_stat(text) -> Union{Int,Nothing}

The `compr_data_size` (bytes: the data held compressed right now) of a
`/sys/block/zramN/mm_stat` text (the second column), `nothing` for a text of another shape.
"""
function parse_zram_mm_stat(text::AbstractString)::Union{Int,Nothing}
    f = split(text)
    return length(f) >= 2 ? tryparse(Int, f[2]) : nothing
end

"""
    compressed_figure(dir; swaps = "/proc/swaps", read_file = ...) -> NamedTuple

The compressed memory of Linux, the first mechanism the system has, as a MiB `value`
(`nothing` when there is none) with its `kind`, `scope` and `source` text. `zswap` (the
stage's cgroup, `memory.stat` `zswap`: the compressed bytes at the end of the stage) is
tried first; then `zram` (a swap device that is a compressed RAM block device, listed in
`/proc/swaps`; its `compr_data_size` summed over the devices, machine-wide). Both are
current values at the end, not peaks. Without either: `n/a`, no value.
"""
function compressed_figure(
    dir::AbstractString;
    swaps::AbstractString = "/proc/swaps",
    read_file = f -> read(f, String),
)
    z = try
        parse_stat_bytes(read_file(string(dir, "/memory.stat")), "zswap")
    catch
        nothing
    end
    if z !== nothing && z > 0
        return (value = z ÷ 1024^2, kind = "zswap", scope = "cgroup",
            source = "zswap, cgroup, current at end")
    end
    devices = try
        filter(d -> startswith(d, "/dev/zram"), parse_swap_devices(read_file(swaps)))
    catch
        String[]
    end
    sizes = [
        try
            parse_zram_mm_stat(read_file("/sys/block/" * basename(d) * "/mm_stat"))
        catch
            nothing
        end for d in devices
    ]
    known = [s for s in sizes if s !== nothing]
    if !isempty(known) && sum(known) > 0
        return (value = sum(known) ÷ 1024^2, kind = "zram", scope = "machine-wide",
            source = "zram compr_data_size, machine-wide, current at end")
    end
    return (value = nothing, kind = "none", scope = "none",
        source = "no compressed swap backend (zswap, zram)")
end

na_linux(why::AbstractString) = (
    ram = nothing, ram_quality = "n/a", ram_source = why,
    swap = nothing, swap_quality = "n/a", swap_source = why,
    compressed = nothing, compressed_quality = "n/a", compressed_source = why,
)

function finish_stage(acc::JobAccount; job_figures = job_figures)
    try
        stop_job_watch(acc)
        drain_job(acc)
        handles = collect(values(acc.handles))
        processes = length(handles)
        if acc.spawned == 0 || processes == 0
            return (
                pid_peaks = Dict{Int,Int}(),
                processes = processes,
                ram = nothing, ram_quality = "n/a", ram_source = "no process spawned",
                swap = nothing, swap_quality = "n/a",
                swap_source = "no per-stage swap counter on Windows",
                compressed = nothing, compressed_quality = "n/a",
                compressed_source = "no per-stage compressed counter on Windows",
                commit = nothing, commit_quality = "n/a",
                commit_source = "no process spawned",
            )
        end
        commit, wss = job_figures(acc.job, handles)
        ram = all(!isnothing, wss) ? sum(wss) ÷ 1024^2 : nothing
        ok_commit = commit !== nothing && acc.assigned
        # `keys` and `values` of one dictionary come in the same order
        pid_peaks = Dict{Int,Int}(
            Int(pid) => Int(w) for (pid, w) in zip(keys(acc.handles), wss) if w !== nothing
        )
        return (
            pid_peaks = pid_peaks,
            processes = processes,
            ram = ram,
            ram_quality = ram === nothing ? "n/a" : "partial",
            ram_source = ram === nothing ? "a process working set not readable" :
                         "sum of per-process peaks over $processes processes, " *
                         "not simultaneous",
            swap = nothing,
            swap_quality = "n/a",
            swap_source = "no per-stage swap counter on Windows",
            compressed = nothing,
            compressed_quality = "n/a",
            compressed_source = "no per-stage compressed counter on Windows",
            commit = ok_commit ? commit ÷ 1024^2 : nothing,
            commit_quality = ok_commit ? "measured" : "n/a",
            commit_source = ok_commit ? "job PeakJobMemoryUsed" :
                            acc.assigned ? "job not readable" :
                            "a child was not put in the job",
        )
    finally
        foreach(close_handle, values(acc.handles))
        close_job(acc.job)
        close_handle(acc.port)
    end
end
function finish_stage(acc::RusageAccount; maxrss = children_maxrss)
    acc.spawned == 0 && return na_linux("no process spawned")
    now = maxrss()
    rose = now > acc.before && now > 0
    ram = rose ? maxrss_mib(now) : nothing
    return (
        ram = ram,
        ram_quality = rose ? "partial" : "n/a",
        ram_source = rose ? "largest child peak RSS" :
                     "no child above the earlier stages' peak",
        swap = nothing,
        swap_quality = "n/a",
        swap_source = "no cgroup memory.swap.peak",
        compressed = nothing,
        compressed_quality = "n/a",
        compressed_source = "no cgroup (zswap not read)",
    )
end

"""
    swapouts_pages() -> Union{Int,Nothing}

The machine's `swapouts` counter (pages moved out to swap since boot) from
`host_statistics64(HOST_VM_INFO64)`. UNVERIFIED on a real Mac: the buffer size (34
`natural_t`) and the offset of `swapouts` (byte 120) are taken from `mach/vm_statistics.h`
and not yet checked on the machine.
"""
function swapouts_pages()::Union{Int,Nothing}
    words = zeros(UInt64, 17)
    count = Ref{UInt32}(34)
    host = ccall(:mach_host_self, UInt32, ())
    kr = ccall(
        :host_statistics64,
        Cint,
        (UInt32, Cint, Ptr{UInt64}, Ptr{UInt32}),
        host, 4, words, count,
    )
    return kr == 0 ? Int(words[16]) : nothing
end

"The page size of the machine in bytes (`sysconf(_SC_PAGESIZE)`)."
page_size()::Int = Int(ccall(:getpagesize, Cint, ()))

function finish_stage(acc::MacAccount; swapouts = swapouts_pages, pagesize = page_size)
    acc.spawned == 0 && return (swapouts = nothing, swapouts_quality = "n/a",
        swapouts_source = "no process spawned")
    now = swapouts()
    moved =
        now === nothing || acc.before < 0 ? nothing :
        max(now - acc.before, 0) * pagesize() ÷ 1024^2
    return (
        swapouts = moved,
        swapouts_quality = "partial",
        swapouts_source = "machine-wide swap-out volume",
    )
end

function finish_stage(acc::NoAccount; kw...)
    return na_linux(acc.reason)
end

"""
    memory_figure(label, value, quality, source) -> String

One figure of a stage line: `peak RAM 635 MiB (measured: cgroup memory.peak)`, or
`swap n/a (n/a: why)` when there is no trustworthy value.
"""
function memory_figure(label::AbstractString, value, quality, source)::String
    value === nothing && return "$label n/a (n/a: $source)"
    return "$label $value MiB ($quality: $source)"
end

"""
    memory_line(figures) -> String

The memory part of a stage's report line, from the NamedTuple of [`finish_stage`](@ref):
`peak RAM`, then `swap` (Linux, macOS, Windows as n/a) and `commit` (Windows) when present.
"""
function memory_line(m::NamedTuple)::String
    # the figures this system has, each with its meaning: a system that keeps a RAM peak
    # names it (a missing one says why); the other figures are printed only with a value
    parts = String[]
    # a sampled concurrent peak, where a monitor ran, is the stage's peak RAM; the figure
    # `ram` then carries its own label (the sum over the processes is not a peak)
    haskey(m, :concurrent) &&
        push!(parts, "peak RAM $(m.concurrent) MiB ($(m.concurrent_source))")
    label = get(m, :ram_label, "peak RAM")
    haskey(m, :ram) && push!(
        parts,
        m.ram === nothing ?
        "$label n/a ($(m.ram_source))" :
        "$label $(m.ram) MiB ($(m.ram_quality): $(m.ram_source))",
    )
    for (key, label) in (("footprint", "footprint"), ("resident", "resident"),
        ("swapouts", "swap-outs"), ("swap", "swap"), ("commit", "commit"),
        ("compressed", "compressed"))
        haskey(m, Symbol(key)) || continue
        v = m[Symbol(key)]
        v === nothing && continue
        push!(
            parts,
            "$label $v MiB ($(m[Symbol(key * "_quality")]): " *
            "$(m[Symbol(key * "_source")]))",
        )
    end
    return join(parts, ", ")
end

"""
    parse_ps_cputime(text) -> Union{Float64,Nothing}

The seconds in a `ps` CPU time (`MM:SS.ss`, `H:MM:SS`, `D-HH:MM:SS`); `nothing` for text
in another shape.
"""
function parse_ps_cputime(text::AbstractString)::Union{Float64,Nothing}
    m = match(r"^(?:(\d+)-)?(?:(\d+):)?(\d+):(\d+(?:\.\d+)?)$", strip(text))
    m === nothing && return nothing
    d = m[1] === nothing ? 0 : parse(Int, m[1])
    h = m[2] === nothing ? 0 : parse(Int, m[2])
    return ((d * 24 + h) * 60 + parse(Int, m[3])) * 60 + parse(Float64, m[4])
end

"""
    parse_ps_table(text) -> NamedTuple

The processes of `ps -axo pid=,ppid=,cputime=` (macOS): `parents` and `cpu` (`pid =>
seconds`, the lines whose time [`parse_ps_cputime`](@ref) reads).
"""
function parse_ps_table(text::AbstractString)
    parents = Dict{Int,Int}()
    cpu = Dict{Int,Float64}()
    for line in split(text, '\n')
        f = split(line)
        length(f) == 3 || continue
        pid, ppid = tryparse(Int, f[1]), tryparse(Int, f[2])
        (pid === nothing || ppid === nothing) && continue
        parents[pid] = ppid
        t = parse_ps_cputime(f[3])
        t === nothing || (cpu[pid] = t)
    end
    return (; parents, cpu)
end

"The clock ticks per second of `/proc/<pid>/stat` times (`sysconf(_SC_CLK_TCK)`, 100)."
linux_clock_ticks() = begin
    n = try
        ccall(:sysconf, Clong, (Cint,), 2)
    catch
        100
    end
    n > 0 ? Int(n) : 100
end

"""
    process_table(os = Platform.os()) -> NamedTuple

`(parents, cpu)` of every process: `pid => parent pid` and `pid => CPU seconds so far`
(`cpu` is empty where the system gives none: Windows). Linux reads `/proc`, macOS `ps`,
Windows [`windows_process_csv`](@ref). Unreadable processes are left out; a probe that
fails gives empty tables.
"""
function process_table(os::Symbol = Platform.os())
    parents = Dict{Int,Int}()
    cpu = Dict{Int,Float64}()
    try
        if os === :linux
            tick = linux_clock_ticks()
            for d in readdir("/proc")
                all(isdigit, d) || continue
                try
                    m = match(r"^\d+ \(.*\) \S (\d+) (?:\S+ ){10}(\d+) (\d+)"s,
                        read("/proc/$d/stat", String))
                    m === nothing && continue
                    pid = parse(Int, d)
                    parents[pid] = parse(Int, m[1])
                    cpu[pid] = (parse(Int, m[2]) + parse(Int, m[3])) / tick
                catch
                end
            end
        elseif os === :windows
            text = windows_process_csv()
            text === nothing || (parents = parse_windows_processes(text).parents)
        else
            t = parse_ps_table(read(`ps -axo pid=,ppid=,cputime=`, String))
            parents, cpu = t.parents, t.cpu
        end
    catch
    end
    return (; parents, cpu)
end

"""
    tree_cpu_seconds(root; table = process_table(), include_root = true)
        -> Union{Float64,Nothing}

The CPU seconds used so far by `root` and the processes below it; `nothing` when the
system gives no CPU time (Windows) or none of them is in the table. The hang detector
only needs it to grow, so the figure of a process that ended drops out of the sum.
"""
function tree_cpu_seconds(
    root::Integer;
    table = process_table(),
    include_root::Bool = true,
)::Union{Float64,Nothing}
    isempty(table.cpu) && return nothing
    pids = descendants(table.parents, root; include_root)
    found = [table.cpu[p] for p in pids if haskey(table.cpu, p)]
    return isempty(found) ? nothing : sum(found)
end

"""
    kill_pid(pid; os = Platform.os())

Ends the process `pid` at once: `SIGKILL` on Linux and macOS, `taskkill /F` on Windows.
Never an error (the process may be gone). Always by PID, never by name.
"""
function kill_pid(pid::Integer; os::Symbol = Platform.os())::Nothing
    try
        if os === :windows
            Base.run(
                pipeline(ignorestatus(`taskkill /PID $pid /F`); stdout = devnull,
                    stderr = devnull),
            )
        else
            ccall(:kill, Cint, (Cint, Cint), pid, 9)
        end
    catch
    end
    return nothing
end

"""
    kill_tree(root; include_root = true, table = process_table(), killer = kill_pid)
        -> Vector{Int}

Ends `root` (unless `include_root` is false) and every process below it, deepest first, by
PID (never `pkill -f`, which also matches the calling shell). `killer` is called with each
PID.

# Returns
The PIDs it was called with.
"""
function kill_tree(
    root::Integer;
    include_root::Bool = true,
    table = process_table(),
    killer = kill_pid,
)::Vector{Int}
    pids = reverse(descendants(table.parents, root; include_root))
    foreach(killer, pids)
    return pids
end

# --- timeouts and the hang detector

"Minutes after which one fit of the trace stage is ended (`BAYSOL_PKG_FIT_TIMEOUT_MIN`)."
const FIT_TIMEOUT_MIN = 480

"""
Minutes after which one other step of the trace
stage is ended (`BAYSOL_PKG_STEP_TIMEOUT_MIN`).
"""
const STEP_TIMEOUT_MIN = 360

"""
Minutes without output and without CPU time after which a step is ended as hung
(`BAYSOL_PKG_HANG_MIN`). The hang seen under Rosetta 2 sat at 0% CPU for hours.
"""
const HANG_MIN = 30

"""
CPU seconds the tree of a step has to gain to count as working (see [`hang_update!`](@ref)).
"""
const HANG_CPU_MIN_S = 1.0

"Seconds between two looks of the watchdog."
const WATCH_PERIOD_S = 30

"""
    minutes_setting(name, default; env = ENV) -> Float64

The minutes in the environment variable `name` (`0` turns the limit off), `default` when it
is not set.

# Exceptions
A `ToolError` for a value that is not a number of at least 0.
"""
function minutes_setting(name::AbstractString, default::Real; env = ENV)::Float64
    haskey(env, name) || return Float64(default)
    v = tryparse(Float64, strip(env[name]))
    (v === nothing || v < 0 || !isfinite(v)) &&
        throw(ToolError("$WHO: $name=$(env[name]) is not a number of minutes (0 = off)", 1))
    return v
end

fit_timeout_min(; env = ENV) =
    minutes_setting("BAYSOL_PKG_FIT_TIMEOUT_MIN", FIT_TIMEOUT_MIN; env)
step_timeout_min(; env = ENV) =
    minutes_setting("BAYSOL_PKG_STEP_TIMEOUT_MIN", STEP_TIMEOUT_MIN; env)
hang_min(; env = ENV) = minutes_setting("BAYSOL_PKG_HANG_MIN", HANG_MIN; env)

"""
The state of the hang detector: a step is hung when for `window` seconds its log did not
grow and its process tree did not gain [`HANG_CPU_MIN_S`](@ref) of CPU time.
"""
mutable struct HangState
    window::Float64
    last_active::Float64
    cpu::Union{Float64,Nothing}
    size::Int
end

HangState(window::Real, t::Real) = HangState(Float64(window), Float64(t), nothing, 0)

"""
    hang_update!(h, t, cpu, size; cpu_min = HANG_CPU_MIN_S) -> Bool

Feeds one look (time `t`, tree CPU seconds `cpu` or `nothing`, log size `size`) to `h`;
true when the step has been idle for the whole window. A CPU figure that is `nothing`
(the system gives none) never reports a hang: without it a quiet step cannot be told from
a busy one that prints nothing. A CPU sum that fell (a process ended) counts as activity.
"""
function hang_update!(
    h::HangState,
    t::Real,
    cpu::Union{Real,Nothing},
    size::Integer;
    cpu_min::Real = HANG_CPU_MIN_S,
)::Bool
    active = size > h.size
    if cpu === nothing
        active = true   # unknown: never a hang
    elseif h.cpu === nothing || cpu < h.cpu || cpu - h.cpu >= cpu_min
        active = true
    end
    h.size = Int(size)
    if active
        h.last_active = Float64(t)
        h.cpu = cpu === nothing ? nothing : Float64(cpu)
        return false
    end
    return t - h.last_active >= h.window
end

"""
    watch_verdict(elapsed_s, limit_min, hung, hang_minutes) -> String

The reason a step is to be ended, or `""`: `timeout after N min` when `limit_min` (> 0) is
used up, else `hang: no output and no CPU for N min` when `hung`.
"""
function watch_verdict(elapsed_s::Real, limit_min::Real, hung::Bool, hang_minutes::Real)
    limit_min > 0 && elapsed_s >= limit_min * 60 &&
        return "timeout after $(round(limit_min; digits = 1)) min"
    hung && return "hang: no output and no CPU for $(round(hang_minutes; digits = 1)) min"
    return ""
end

"The `(step, reason)` of the steps the watchdog ended in this run, for the build log."
const WATCHDOG_KILLS = Tuple{String,String}[]

"The log file of the step that started last (the one a running program writes to)."
current_log() = isempty(STEP_LOGS) ? "" : last(STEP_LOGS).second

"The name of the step that started last."
current_step() = isempty(STEP_LOGS) ? "" : first(last(STEP_LOGS))

"""
    watched(f; name, limit_min, hang_minutes, root = getpid(), include_root = false,
        period = WATCH_PERIOD_S, ...) -> Any

Calls `f()` while a watcher looks every `period` seconds at the processes below
`root`: past `limit_min` minutes, or after `hang_minutes` without growth of the step
log and without CPU time ([`HangState`](@ref)), it ends them by PID
([`kill_tree`](@ref)), adds a `timeout:` line to the report and a row to
[`WATCHDOG_KILLS`](@ref). The killed programs exit with an error, so `f` returns
false (a failed step or fit, which `--resume` runs again); if `f` returns anything
else after a kill, `false` is returned. A limit of 0 is off, both off runs `f` alone.

The keywords `log`, `tree_cpu`, `killer`, `clock` and `sleeper` are the system's calls,
replaced by fakes in the tests.
"""
function watched(
    f;
    name::AbstractString,
    limit_min::Real,
    hang_minutes::Real,
    root::Integer = getpid(),
    include_root::Bool = false,
    period::Real = WATCH_PERIOD_S,
    log = current_log,
    tree_cpu = r -> tree_cpu_seconds(r; include_root),
    killer = r -> kill_tree(r; include_root),
    clock = time,
    sleeper = sleep_unless,
)
    (limit_min <= 0 && hang_minutes <= 0) && return f()
    running = Ref(true)
    reason = Ref("")
    t0 = clock()
    state = HangState(hang_minutes * 60, t0)
    watcher = @async while running[]
        sleeper(running, period)
        running[] || break
        t = clock()
        path = log()
        size = isfile(path) ? filesize(path) : 0
        hung = hang_minutes > 0 && hang_update!(state, t, tree_cpu(root), size)
        why = watch_verdict(t - t0, limit_min, hung, hang_minutes)
        if !isempty(why)
            reason[] = why
            killed = killer(root)
            push!(WATCHDOG_KILLS, (String(name), why))
            note("  timeout: $name: $why; ended $(length(killed)) process(es)";
                terminal = true)
            break
        end
    end
    value = try
        f()
    finally
        running[] = false
        wait(watcher)
    end
    isempty(reason[]) || return false
    return value
end

# --- build paths in the bundle

"""
What a build does when the bundle still holds build paths: `warn` (a line
in the report and the `buildPathStrings` row of the LOG). Fixed: the
paths are overwritten before the scan ([`path_scrub_step`](@ref)), so a
path that is left is news, but not a reason to lose a build of hours.
"""
const PATH_SCAN_MODE = "warn"

"""
    path_needles(paths; wide = false) -> Vector{Pair{String,Vector{UInt8}}}

The byte strings to look for, for each folder of `paths` (the home folder, the work
folder, the repository): the path as written and with its other separator style (`/`,
`\\`), as `label => bytes`; with `wide` also as UTF-16LE (how a Windows executable may hold
a string), labelled `<path> (utf-16)`. A path that is empty, or shorter than 5 characters,
is left out, and so is every path that starts with another one of the list (the repository
below the home folder is already counted by the home folder, so a hit is counted once).
"""
function path_needles(paths; wide::Bool = false)
    given =
        unique(filter(p -> length(p) >= 5, [rstrip(String(p), ['/', '\\']) for p in paths]))
    keep = filter(p -> !any(q -> q != p && startswith(p, q), given), given)
    out = Pair{String,Vector{UInt8}}[]
    for p in keep
        for v in unique([p, replace(p, '\\' => '/'), replace(p, '/' => '\\')])
            push!(out, v => Vector{UInt8}(codeunits(v)))
            wide && push!(
                out,
                "$v (utf-16)" =>
                    reinterpret(UInt8, transcode(UInt16, String(v))) |> collect,
            )
        end
    end
    return out
end

"""
    find_bytes(needle, buf, from) -> Union{UnitRange{Int},Nothing}

The first place at or after `from` where the bytes `needle` occur in `buf`. It finds the
first byte with `findnext` (a `memchr` for bytes) and compares the rest there, which is
much faster on a binary than the generic search for a vector.
"""
function find_bytes(
    needle::AbstractVector{UInt8},
    buf::AbstractVector{UInt8},
    from::Integer,
)
    n = length(needle)
    n == 0 && return nothing
    b0 = needle[1]
    i = Int(from)
    last_start = length(buf) - n + 1
    while (i = something(findnext(==(b0), buf, i), 0)) != 0 && i <= last_start
        all(k -> @inbounds(buf[i+k-1] == needle[k]), 2:n) && return i:(i+n-1)
        i += 1
    end
    return nothing
end

"""
    foreach_hit(f, path, needles; chunk = 16 * 2^20)

Calls `f(i, buf, r, offset)` for every occurrence of `needles[i]` in the file `path`: `r` is
its range in the chunk `buf` and `offset` the file position (0-based) of `buf[1]`. The
file is read in chunks with an overlap, so a match across two chunks is reported once.
Read only.
"""
function foreach_hit(f, path::AbstractString, needles; chunk::Integer = 16 * 2^20)
    isempty(needles) && return nothing
    keep = maximum(length, needles) - 1
    carry = UInt8[]
    consumed = 0
    open(path, "r") do io
        while !eof(io)
            fresh = read(io, chunk)
            buf = isempty(carry) ? fresh : vcat(carry, fresh)
            offset = consumed - length(carry)
            for (i, n) in enumerate(needles)
                from = 1
                while (r = find_bytes(n, buf, from)) !== nothing
                    # a match that ends inside the carry was reported with the last chunk
                    last(r) > length(carry) && f(i, buf, r, offset)
                    from = last(r) + 1
                end
            end
            consumed += length(fresh)
            carry = buf[max(1, end-keep+1):end]
        end
    end
    return nothing
end

"""
    scan_file(path, needles; chunk = 16 * 2^20) -> Vector{Int}

How many times each of `needles` (byte vectors) occurs in the file `path`, read in chunks
(a sysimage is hundreds of MiB) with an overlap so a match across two chunks counts once.
Read only.
"""
function scan_file(path::AbstractString, needles; chunk::Integer = 16 * 2^20)::Vector{Int}
    counts = zeros(Int, length(needles))
    foreach_hit((i, _, _, _) -> counts[i] += 1, path, needles; chunk)
    return counts
end

"The characters of a path a neutral replacement keeps, so it still looks like a path."
const PATH_KEEP = UInt8['/', '\\', ':']

"""
    neutral_bytes(needle; wide = false) -> Vector{UInt8}

A replacement of the same length as `needle` (a path as bytes, UTF-8 or, with `wide`,
UTF-16LE): every byte (UTF-16 code unit) that is not `/`, `\\` or `:` becomes `x`, so
`/home/ann` is `/xxxx/xxx`. The same length, so no offset of the file moves.
"""
function neutral_bytes(needle::AbstractVector{UInt8}; wide::Bool = false)::Vector{UInt8}
    out = collect(needle)
    if wide
        for k in 1:2:(length(out)-1)
            keep = out[k+1] == 0 && out[k] in PATH_KEEP
            keep || (out[k] = UInt8('x'); out[k+1] = 0)
        end
    else
        for k in eachindex(out)
            out[k] in PATH_KEEP || (out[k] = UInt8('x'))
        end
    end
    return out
end

"""
    scrub_file(path, needles; chunk = 16 * 2^20) -> Int

Overwrites every occurrence of the `label => bytes` `needles` ([`path_needles`](@ref)) in
the file `path` by its neutral replacement ([`neutral_bytes`](@ref); a label ending in
`(utf-16)` is a wide needle) and returns how many it replaced. The file is made writable
first (the read-only DLLs of a JLL artifact), and a file without a hit is not opened for
writing. The length of the file never changes. A macOS binary has to be signed again
afterwards.
"""
function scrub_file(path::AbstractString, needles; chunk::Integer = 16 * 2^20)::Int
    bytes = [last(n) for n in needles]
    repl = [neutral_bytes(last(n); wide = endswith(first(n), "(utf-16)")) for n in needles]
    hits = Tuple{Int,Int}[]    # (file position, needle)
    foreach_hit((i, _, r, off) -> push!(hits, (off + first(r) - 1, i)), path, bytes; chunk)
    isempty(hits) && return 0
    chmod(path, filemode(path) | 0o200)
    open(path, "r+") do io
        for (pos, i) in hits
            seek(io, pos)
            write(io, repl[i])
        end
    end
    return length(hits)
end

"""
    scrub_paths(files, needles) -> Int

[`scrub_file`](@ref) of each of `files` that exists; the total number replaced.
"""
scrub_paths(files, needles)::Int =
    sum((scrub_file(f, needles) for f in files if isfile(f)); init = 0)

"""
    hit_contexts(path, needles; limit = 5, width = 100) -> Vector{String}

The printable text around the first `limit` distinct hits of `needles` in `path` (up to
`width` bytes each side, cut at the first non-printable byte): what a build path is part
of (a depot package file name, an artifact folder, the work folder), so the report tells
where the strings come from. Read only.
"""
function hit_contexts(
    path::AbstractString,
    needles;
    limit::Integer = 5,
    width::Integer = 100,
)
    seen = String[]
    printable(b) = 0x20 <= b < 0x7f
    try
        foreach_hit(path, [last(n) for n in needles]) do _, buf, r, _
            length(seen) >= limit && return
            a = first(r)
            while a > max(1, first(r) - width) && printable(buf[a-1])
                a -= 1
            end
            z = last(r)
            while z < min(length(buf), last(r) + width) && printable(buf[z+1])
                z += 1
            end
            c = String(buf[a:z])
            c in seen || push!(seen, c)
        end
    catch
    end
    return seen
end

"""
Environment variables that name the person or the machine; the build process of the image
runs without them (`scrub_env_edits`). Not the home folder (`HOME`, `USERPROFILE`): Julia
and the depot need it.
"""
const IDENTITY_VARS = Regex(
    "^(USER|USERNAME|LOGNAME|HOSTNAME|COMPUTERNAME|USERDOMAIN.*|LOGONSERVER|SESSIONNAME|" *
    "ONEDRIVE.*|MAIL|SUDO_USER|SSH_.*)\$",
    "i",
)

"""
    scrub_env_edits(env = ENV) -> Vector{Pair{String,Nothing}}

`name => nothing` (what `addenv` takes to remove a variable) for each variable of `env`
whose name is in [`IDENTITY_VARS`](@ref), to merge into the environment of the juliac
process so that nothing of the person or the machine is there for the image to keep.
"""
scrub_env_edits(env = ENV) =
    [String(k) => nothing for k in sort!(collect(keys(env))) if occursin(IDENTITY_VARS, k)]

"""
    scan_paths(dir, needles; chunk = 16 * 2^20, top = 10) -> NamedTuple

Counts the occurrences of the `label => bytes` `needles` ([`path_needles`](@ref)) in every
file below `dir` (binary and text, symbolic links not followed). Read only; the bundle is
never changed.

# Returns
`(total, counts, files, scanned)`: the sum, `label => count` for the needles that occur,
the `top` files with most hits as `relative path => hits`, and the number of files read.
"""
function scan_paths(
    dir::AbstractString,
    needles;
    chunk::Integer = 16 * 2^20,
    top::Integer = 10,
)
    bytes = [last(n) for n in needles]
    labels = [first(n) for n in needles]
    counts = zeros(Int, length(needles))
    hits = Pair{String,Int}[]
    scanned = 0
    for (d, _, fs) in walkdir(dir), f in fs
        p = joinpath(d, f)
        (islink(p) || !isfile(p)) && continue
        c = try
            scan_file(p, bytes; chunk)
        catch
            continue
        end
        scanned += 1
        counts .+= c
        sum(c) > 0 && push!(hits, relpath(p, dir) => sum(c))
    end
    sort!(hits; by = last, rev = true)
    return (
        total = sum(counts),
        counts = Dict(labels[i] => counts[i] for i in eachindex(labels) if counts[i] > 0),
        files = first(hits, top),
        scanned,
    )
end

"""
    path_scan_decision(total, mode) -> Tuple{Symbol,String}

`(:ok | :warn | :fail, text)` for `total` build-path strings found under `mode`
([`PATH_SCAN_MODE`](@ref)): none is ok, some are a warning except under `fail`, `off`
is always ok.
"""
function path_scan_decision(total::Integer, mode::AbstractString)
    mode == "off" && return (:ok, "not scanned")
    total == 0 && return (:ok, "no build path in the bundle")
    text =
        "$total strings with a build path (home, work folder or repository) " *
        "in the bundle"
    return (mode == "fail" ? :fail : :warn, text)
end

"The number of build-path strings the last scan found (`nothing`: not scanned)."
const PATH_SCAN_TOTAL = Ref{Union{Int,Nothing}}(nothing)

"""
    path_scan_step(bundle; home = homedir(), work, root = Common.root()) -> Bool

The build step after the bundle is made: scans the folder `bundle` for the home folder,
the work folder and the repository path ([`scan_paths`](@ref)), notes the result in the
report (the three files with most hits too) and in [`PATH_SCAN_TOTAL`](@ref) for the
`buildPathStrings` LOG row.

# Returns
True (the mode is `warn`).
"""
function path_scan_step(
    bundle::AbstractString;
    home::AbstractString = homedir(),
    work::AbstractString,
    root::AbstractString = Common.root(),
)::Bool
    mode = PATH_SCAN_MODE
    PATH_SCAN_TOTAL[] = nothing
    needles = path_needles([home, work, root]; wide = Platform.iswindows())
    r = scan_paths(bundle, needles)
    PATH_SCAN_TOTAL[] = r.total
    status, text = path_scan_decision(r.total, mode)
    note("  build paths: $text ($(r.scanned) files read)"; terminal = status !== :ok)
    for (f, n) in first(r.files, 3)
        note("      $n x $f")
        # what the strings are part of, to find their source (a few per file)
        for c in hit_contexts(joinpath(bundle, f), needles; limit = 4)
            note("          " * c)
        end
    end
    return status !== :fail
end

"""
    juliac_debug_args() -> Vector{String}

`--debug-info=0` for the Julia that runs `juliac.jl` (fixed; `1` is the stock level
and keeps the line tables). `juliac.jl` starts the compile process with
`Base.julia_cmd()`, which repeats the debug level of the Julia that runs it (checked:
a Julia started with `-g0` gives `-g0` there, one without gives `-g1`), so the level
reaches the compile with no change of `juliac.jl`. `0` leaves out the debug-info line
tables of the LLVM code (source file names of every method that is compiled in); see
the README of `dev/` ("Build paths in the binary") for what it does not remove.

# Exceptions
None.
"""
juliac_debug_args()::Vector{String} = ["--debug-info=0"]

# --- the archiver

"The 7-Zip programs looked for on the PATH, in this order."
const SEVEN_ZIP_NAMES = ("7zz", "7z", "7za")

"""
    seven_zip_works(path) -> Bool

Whether the program `path` starts and says it is 7-Zip when run without arguments (it
prints its usage; the exit status does not matter). A program that cannot be spawned (no
execute bit, a x86_64 program that the machine cannot run, a missing library) is false.
"""
function seven_zip_works(path::AbstractString)::Bool
    try
        text = read(pipeline(ignorestatus(`$path`); stderr = devnull), String)
        return occursin(r"7-Zip|p7zip|7zz|7za", text)
    catch
        return false
    end
end

"""
    archiver_candidates(; bundled, which = Platform.which, os = Platform.os())
        -> Vector{String}

The 7-Zip programs to try, in order: [`SEVEN_ZIP_NAMES`](@ref) on the PATH, then `bundled`
(the `7za` of the npm package `7zip-bin`, `nothing` when there is none).
"""
function archiver_candidates(;
    bundled::Union{AbstractString,Nothing},
    which = Platform.which,
    os::Symbol = Platform.os(),
)::Vector{String}
    found = String[]
    for n in SEVEN_ZIP_NAMES
        p = which(n)
        p === nothing || push!(found, String(p))
    end
    bundled === nothing || push!(found, String(bundled))
    return unique(found)
end

"""
    pick_archiver(candidates; probe = seven_zip_works) -> Union{String,Nothing}

The first of `candidates` for which `probe(path)` is true; `nothing` when none is.
"""
function pick_archiver(candidates; probe = seven_zip_works)::Union{String,Nothing}
    for c in candidates
        probe(c) && return String(c)
    end
    return nothing
end

"The 7-Zip [`find_7z`](@ref) chose and kept for the run."
const ARCHIVER_PATH = Ref{Union{String,Nothing}}(nothing)

"""
What the build uses to pack and unpack (`archiver` LOG row), `nothing` before it is chosen.
"""
const ARCHIVER = Ref{Union{String,Nothing}}(nothing)

# --- the log rows of this file

"""
    machine_log_rows() -> Vector{Pair{String,String}}

The rows of this file for the build log: `archiver`, `buildPathStrings`, `minFreeDisk`
(macOS and Windows), `timeouts` (the steps the watchdog ended) and `juliacDebugInfo`. A row
without a value is left out, except `buildPathStrings`, which says `not scanned`.
"""
function machine_log_rows()::Vector{Pair{String,String}}
    rows = Pair{String,String}[]
    ARCHIVER[] === nothing || push!(rows, "archiver" => ARCHIVER[])
    push!(
        rows,
        "buildPathStrings" =>
            (PATH_SCAN_TOTAL[] === nothing ? "not scanned" : string(PATH_SCAN_TOTAL[])),
    )
    MIN_FREE_DISK_SEEN[] === nothing ||
        push!(rows, "minFreeDisk" => "$(MIN_FREE_DISK_SEEN[]) MiB")
    isempty(WATCHDOG_KILLS) ||
        push!(rows, "timeouts" => join(("$n ($r)" for (n, r) in WATCHDOG_KILLS), "; "))
    push!(rows, "juliacDebugInfo" => something(
        let a = juliac_debug_args()
            isempty(a) ? nothing : a[1]
        end, "stock"))
    return rows
end

# --- parallel jobs (opt-in)

"The default of `BAYSOL_PKG_JOBS`: one job at a time, as the build always ran."
const PKG_JOBS = 1

"Memory (MiB) kept free when a job is admitted, for the system and the driver."
const JOB_RESERVE_MIB = 2048

"The peak (MiB) assumed for a job no earlier build log has a figure for."
const JOB_DEFAULT_PEAK_MIB = 4096

"""
    pkg_jobs(; env = ENV, cores = logical_cores()) -> Int

`BAYSOL_PKG_JOBS`: how many independent jobs may run at once (default [`PKG_JOBS`](@ref),
1 = one at a time); never more than `cores`.

# Exceptions
A `ToolError` for a value that is not a positive integer.
"""
function pkg_jobs(; env = ENV, cores::Integer = logical_cores())::Int
    haskey(env, "BAYSOL_PKG_JOBS") || return PKG_JOBS
    n = tryparse(Int, strip(env["BAYSOL_PKG_JOBS"]))
    (n === nothing || n < 1) &&
        throw(
            ToolError(
                "$WHO: BAYSOL_PKG_JOBS=$(env["BAYSOL_PKG_JOBS"]) is not a " *
                "positive integer", 1),
        )
    return min(n, max(cores, 1))
end

"""
    fits_memory(peak, running, free_ram_mib, backing_mib; reserve = JOB_RESERVE_MIB) -> Bool

Whether a job of `peak` MiB may start while the jobs in `running` (their summed peaks)
run: the peaks, with `reserve`, must fit into the free RAM plus `backing_mib` (free swap
on Linux, the free disk above the floor on macOS and Windows).
"""
fits_memory(peak, running, free_ram_mib, backing_mib; reserve = JOB_RESERVE_MIB) =
    running + peak + reserve <= free_ram_mib + backing_mib

"""
    known_peaks(logs::AbstractVector{<:AbstractString}) -> Dict{String,Int}

The highest `peak RAM` (MiB) of each step name over the build logs (the text of each),
read with [`parse_build_log`](@ref): what the earlier builds measured for a step.
"""
function known_peaks(logs)::Dict{String,Int}
    peaks = Dict{String,Int}()
    for text in logs
        for s in parse_build_log(text).stages
            s.ram === nothing || (peaks[s.name] = max(get(peaks, s.name, 0), s.ram))
        end
    end
    return peaks
end

"""
    current_backing_mib(os = Platform.os()) -> Int

The memory a job may spill into: the free swap on Linux, the free disk above
[`MIN_FREE_DISK_MIB`](@ref) on macOS and Windows; 0 when unknown (so a job waits).
"""
function current_backing_mib(os::Symbol = Platform.os())::Int
    if os === :linux
        return get(parse_meminfo(read("/proc/meminfo", String)), "SwapFree", 0) ÷ 1024
    end
    free = free_disk_mib(swap_volume(os))
    return free === nothing ? 0 : max(free - MIN_FREE_DISK_MIB, 0)
end

"""
One job of [`run_jobs`](@ref): its `name`, the `peak` MiB it is expected to need, and `run`
(a function without arguments returning true when the job passed).
"""
struct Job
    name::String
    peak::Int
    run::Function
end

"""
    run_jobs(jobs, slots; admit = (peak, running) -> true, first_alone = false,
        poll = 0.2) -> Vector{Bool}

Runs the `jobs` with at most `slots` at once and returns whether each passed, in the order
of `jobs`. With `slots <= 1` they run one after the other in the calling task, in order:
exactly the old behaviour. Otherwise jobs START in the order of the list, each as soon as a
slot is free and `admit(peak, running)` (`running`: the summed peaks of the jobs running)
agrees; a job is always admitted when none is running, so the run finishes whatever the
memory says (it degrades to sequential). With `first_alone` the first job completes before
any other starts (to warm a cache they share). Jobs finish in any order; a job that throws
counts as failed. The caller prints the results afterwards, in order.
"""
function run_jobs(
    jobs::AbstractVector{Job},
    slots::Integer;
    admit = (peak, running) -> true,
    first_alone::Bool = false,
    poll::Real = 0.2,
)::Vector{Bool}
    results = fill(false, length(jobs))
    safe(j) =
        try
            j.run() === true
        catch
            false
        end
    if slots <= 1
        for (i, j) in enumerate(jobs)
            results[i] = safe(j)
        end
        return results
    end
    running = Dict{Int,Task}()
    next = 1
    while next <= length(jobs) || !isempty(running)
        for (i, t) in collect(running)
            istaskdone(t) && delete!(running, i)
        end
        while next <= length(jobs) && length(running) < slots
            held = sum((jobs[i].peak for i in keys(running)); init = 0)
            alone =
                first_alone && next == 1 ||
                (first_alone && !isempty(running) && 1 in keys(running))
            (isempty(running) || (!alone && admit(jobs[next].peak, held))) || break
            i = next
            running[i] = @async(results[i] = safe(jobs[i]))
            next += 1
            first_alone && i == 1 && break
        end
        isempty(running) || sleep(poll)
    end
    return results
end

"The Julia code of a cold-depot install."
const INSTANTIATE = "using Pkg; Pkg.instantiate()"

"""
    instantiate_jobs(julia, projects, work, run_cmd) -> Vector{Job}

One [`Job`](@ref) per project folder of `projects` (`rel => path`) that runs
`Pkg.instantiate()` in it with `julia` and writes the output to the step log
`<name>.log` of the step "julia packages <rel> (cold depot)". `run_cmd(cmd, log)` runs a
command into a file and returns true on status 0 (replaced in the tests). The peak of each
job is `peaks[name]` when an earlier build log knew it, else [`JOB_DEFAULT_PEAK_MIB`](@ref).
"""
function instantiate_jobs(
    julia::AbstractString,
    projects,
    peaks::AbstractDict,
    run_cmd,
)::Vector{Job}
    return [
        Job(
            "julia packages $rel (cold depot)",
            get(peaks, "julia packages $rel (cold depot)", JOB_DEFAULT_PEAK_MIB),
            () -> run_cmd(
                `$julia --startup-file=no --project=$path -e $INSTANTIATE`,
                step_log("julia packages $rel (cold depot)"),
            ),
        ) for (rel, path) in projects
    ]
end

"""
    parallel_depot(julia, projects, jobs; peaks, admit, run_cmd) -> Bool

The cold-depot installs of `projects` with up to `jobs` at once ([`run_jobs`](@ref), the
first one ALONE so it makes the registry and the shared packages that the others then find
in the depot: Pkg locks the depot, but two cold clones of the same registry are not
worth the risk). The jobs write their own logs; the report lines follow in order once all
are done (the step logs of `step` redirect the whole process, so `step` cannot run
twice at once). Julia precompilation is NOT done twice: `Pkg.instantiate` of the cold
depot precompiles, and every job precompiles only its own project.

# Returns
True when every install passed.
"""
function parallel_depot(
    julia::AbstractString,
    projects,
    jobs::Integer;
    peaks::AbstractDict = Dict{String,Int}(),
    admit = (peak, running) ->
        fits_memory(peak, running, free_memory_mib(), current_backing_mib()),
    run_cmd = (cmd, log) -> success(spawn_active(ignorestatus(cmd); io = log)),
)::Bool
    js = instantiate_jobs(julia, projects, peaks, run_cmd)
    t0 = time()
    results = run_jobs(js, jobs; admit, first_alone = true)
    for (j, ok) in zip(js, results)
        push!(STEP_LOGS, j.name => step_log(j.name))
        note(
            string(rpad(j.name, 10), ok ? " ok    " : " FAIL  ",
                lpad(round(time() - t0; digits = 1), 8), " s (parallel, jobs=$jobs)");
            terminal = true)
    end
    return all(results)
end

"The free RAM in MiB (`Sys.free_memory`)."
free_memory_mib() = Int(Sys.free_memory()) ÷ 1024^2

"""
    earlier_peaks(dir) -> Dict{String,Int}

[`known_peaks`](@ref) over the `*.LOG` files under the folder `dir` (the tracked build logs,
one folder per release: [`all_build_logs`](@ref));
empty when there is none.
"""
function earlier_peaks(dir::AbstractString)::Dict{String,Int}
    return known_peaks(read(f, String) for f in all_build_logs(dir))
end

"""
    reset_machine_state()

Clears what a run of this file remembers (the chosen archiver, the scan total, the lowest
free disk, the watchdog's kills), because the dev daemon keeps the module between runs.
"""
function reset_machine_state()::Nothing
    ARCHIVER_PATH[] = nothing
    ARCHIVER[] = nothing
    PATH_SCAN_TOTAL[] = nothing
    MIN_FREE_DISK_SEEN[] = nothing
    empty!(WATCHDOG_KILLS)
    return nothing
end

"""
    path_scrub_step(files; home = homedir(), work, root = Common.root()) -> Bool

The build step after juliac, and for the frozen tools in the bundle stage: overwrites the
home folder, the work folder and the repository path in `files` ([`scrub_file`](@ref): same
length, `x` for the letters) and notes how many. Always: no variable turns it off. That
nothing in an image reads those strings back is checked by the smoke test and the smoke
fits of every build.

# Returns
True.
"""
function path_scrub_step(
    files;
    home::AbstractString = homedir(),
    work::AbstractString,
    root::AbstractString = Common.root(),
)::Bool
    needles = path_needles([home, work, root]; wide = Platform.iswindows())
    n = scrub_paths(files, needles)
    note("  build paths: $n strings overwritten in $(length(files)) file(s)")
    return true
end
