# SPDX-License-Identifier: LGPL-3.0-or-later

# The memory figures of a stage, the process table and killing a process tree.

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
Windows x86_64 a Toolhelp32 snapshot ([`windows_toolhelp_parents`](@ref)) and other
Windows processors [`windows_process_csv`](@ref). Unreadable processes are left out; a
probe that fails gives empty tables.
"""
function process_table(os::Symbol = Platform.os(), arch::Symbol = Platform.arch())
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
            p = arch === :x86_64 ? windows_toolhelp_parents() : nothing
            if p === nothing
                text = windows_process_csv()
                text === nothing || (p = parse_windows_processes(text).parents)
            end
            p === nothing || (parents = p)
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
