# SPDX-License-Identifier: LGPL-3.0-or-later

# The opt-in parallel jobs (BAYSOL_PKG_JOBS) and the reset of the machine state.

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

Clears what a run of this file remembers (the chosen archiver, the
scan total, the lowest free disk, the watchdog's kills), because a
test or a tool may call the module twice in one process.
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
