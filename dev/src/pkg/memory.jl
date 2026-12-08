# SPDX-License-Identifier: LGPL-3.0-or-later

# Memory probes (/proc/meminfo, free memory, process tree) and the guarded command runner.

# --- memory

"The `Key: value` lines of /proc/meminfo text as a Dict of kibibytes."
function parse_meminfo(text::AbstractString)::Dict{String,Int}
    d = Dict{String,Int}()
    for m in eachmatch(r"^(\w+):\s+(\d+)"m, text)
        d[m.captures[1]] = parse(Int, m.captures[2])
    end
    return d
end

"""
    swap_low(info; floor = MIN_FREE_SWAP_MIB) -> Bool

Whether the free swap of a [`parse_meminfo`](@ref) result is under `floor` MiB. A machine
without swap is never low (the watch has nothing to say).
"""
function swap_low(info; floor = MIN_FREE_SWAP_MIB)::Bool
    get(info, "SwapTotal", 0) > 0 || return false
    return get(info, "SwapFree", 0) ÷ 1024 < floor
end

"""
    largest_process(proc = "/proc") -> Union{Nothing,NamedTuple}

The process with the most memory (resident plus swapped out) under the Linux process
folder `proc`, as `(name, pid, mib)`, or `nothing` when none can be read.
"""
function largest_process(proc::AbstractString = "/proc")
    best = nothing
    isdir(proc) || return best
    for pid in readdir(proc)
        occursin(r"^\d+$", pid) || continue
        text = try
            read(joinpath(proc, pid, "status"), String)
        catch
            continue    # the process ended, or may not be read
        end
        info = parse_meminfo(text)
        mib = (get(info, "VmRSS", 0) + get(info, "VmSwap", 0)) ÷ 1024
        name = match(r"^Name:\s+(.+)$"m, text)
        (name === nothing || (best !== nothing && mib <= best.mib)) && continue
        best = (name = String(name.captures[1]), pid = parse(Int, pid), mib = mib)
    end
    return best
end

"""
    free_memory_row(info, largest = nothing) -> (ok, what, detail)

The preflight row of the free RAM plus free swap of a [`parse_meminfo`](@ref) result.
A row that fails names `largest`, a [`largest_process`](@ref) result.
"""
function free_memory_row(info, largest = nothing)::Tuple{Bool,String,String}
    mib = (get(info, "MemAvailable", 0) + get(info, "SwapFree", 0)) ÷ 1024
    ok = mib >= MIN_FREE_MEMORY_MIB
    detail = "$mib MiB, needs $MIN_FREE_MEMORY_MIB"
    ok || largest === nothing ||
        (
            detail *=
                "; largest process: $(largest.name) (pid $(largest.pid), " *
                "$(largest.mib) MiB)"
        )
    return (ok, "free RAM + swap for juliac", detail)
end

"""
    descendants(parents, root; include_root = true) -> Vector{Int}

`root` (unless `include_root` is false) and every process below it, from a
`pid => parent pid` map.
"""
function descendants(
    parents::AbstractDict{Int,Int},
    root::Integer;
    include_root::Bool = true,
)::Vector{Int}
    found = [Int(root)]
    i = 1
    while i <= length(found)
        for (pid, ppid) in parents
            ppid == found[i] && pid ∉ found && push!(found, pid)
        end
        i += 1
    end
    return include_root ? found : found[2:end]
end

"""
    machine_memory() -> (ram, swap)

The total RAM and swap of the machine in MiB (`nothing` for a value the system does not
give: the swap of Windows). Linux reads `/proc/meminfo`, macOS `vm.swapusage`.
"""
function machine_memory()
    ram = Int(Sys.total_memory()) ÷ 1024^2
    swap = if Platform.islinux()
        get(parse_meminfo(read("/proc/meminfo", String)), "SwapTotal", 0) ÷ 1024
    else
        s = Platform.swap_usage()
        s === nothing ? nothing : s[1] ÷ 1024^2
    end
    return (ram = ram, swap = swap)
end

"""
    logical_cores(; os = Platform.os(), sysctl = _sysctl_logicalcpu) -> Int

The logical cores of the machine: on macOS `sysctl -n hw.logicalcpu` (asked of the system
itself, not of the Julia process), elsewhere `Sys.CPU_THREADS`; `Sys.CPU_THREADS` also when
the system does not answer a positive integer. `sysctl` is a function returning its text.
"""
function logical_cores(; os::Symbol = Platform.os(), sysctl = _sysctl_logicalcpu)::Int
    if os === :macos
        n = try
            tryparse(Int, strip(sysctl()))
        catch
            nothing
        end
        n !== nothing && n > 0 && return n
    end
    return Sys.CPU_THREADS
end

_sysctl_logicalcpu() = read(`sysctl -n hw.logicalcpu`, String)

"A MiB value for the report, `unknown` when the system does not give it."
mib_or_unknown(v) = v === nothing ? "unknown" : "$v MiB"

"""
    sleep_unless(running, seconds; slice = 0.05)

Sleeps `seconds` in slices of `slice`, returning early once `running[]` is false, so a
watcher ends within about one slice of the signal instead of after its whole period.
"""
function sleep_unless(running::Ref{Bool}, seconds::Real; slice::Real = 0.05)
    t0 = time()
    while running[] && time() - t0 < seconds
        sleep(min(slice, max(seconds - (time() - t0), 0.0)))
    end
    return nothing
end

"""
    guarded(cmd; env = Dict(), dir = pwd(), log = nothing) -> Bool

Runs `cmd` (output to the file `log` when given) and kills it, by PID, when the swap runs
low; true when it finished with status 0. The watch is Linux only (elsewhere: none).
"""
function guarded(cmd::Cmd; env = Dict{String,String}(), dir = pwd(), log = nothing)::Bool
    c = addenv(Cmd(cmd; dir, ignorestatus = true), env...)
    out = log === nothing ? stdout : open(log, "w")
    proc = spawn_active(c; io = out)
    stopped = Ref("")
    watch = @async begin
        while process_running(proc)
            why = current_guard_reason()   # Linux: swap; macOS, Windows: free disk
            if why !== nothing
                stopped[] = why
                kill_tree(getpid(); include_root = false)   # by PID, never pkill -f
                kill(proc)
            end
            sleep(2)
        end
    end
    wait(proc)
    wait(watch)
    log === nothing || close(out)
    isempty(stopped[]) || throw(ToolError("$WHO: stopped, $(stopped[])", 1))
    return success(proc)
end
