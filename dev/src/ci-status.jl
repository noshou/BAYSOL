# SPDX-License-Identifier: GPL-3.0-or-later

# The state of the five CI runners for `bysl daemon status`. It asks GitHub, so it shows a
# run of `bysl gh-ci`, of a plain `git push` and of another machine alike. The client of the
# daemon runs it (`dev/bysl.jl`), so it does not depend on the code of the daemon.
module CiStatus

using ..CiBuilds: CiBuilds
using ..GhCi: GhCi
using JSON3

"The number of runs, newest first, that are searched for the last run of each system."
const LIMIT = 20

"The gh command that lists the last runs of the CI workflow."
list_command() = ["gh", "run", "list", "--workflow", "ci.yml", "--limit", string(LIMIT),
    "--json", "databaseId,status,conclusion,headBranch"]

"The systems that the run of `branch` covers. A branch that names none covers all five."
function systems_of(branch::AbstractString)::Vector{String}
    m = match(r"^gh-ci/\d{14}-(.+)$", branch)
    m === nothing && return collect(GhCi.SYSTEMS)
    label = first(split(m[1], "__"))
    chosen = label == "all" ? collect(GhCi.SYSTEMS) : String.(split(label, '+'))
    occursin("__clean=", branch) || return chosen
    return [r.name for r in GhCi.RUNNERS if r.clean && r.name in chosen]
end

# The jobs of one system in a run, in the order they run.
function system_jobs(jobs, system)
    names = vcat(system, ["$j $system" for j in GhCi.LATER_JOBS], "clean $system")
    found = (GhCi.named_job(jobs, n) for n in names)
    return [j for j in found if j !== nothing]
end

field(x, key) = GhCi.text(get(x, key, nothing))

# The part of the run that a job of a system does: build, continue, finish or clean.
function phase(job)::String
    words = split(field(job, :name))
    return length(words) > 1 ? String(words[1]) : "build"
end

"""
    state_of(system, branch, run, jobs) -> (state, part)

The state of `system` in one run: `polling` (it waits for a machine that GitHub has not
given yet; `bysl gh-ci` runs it again when GitHub gives none), `running`, `completed`,
`failed`, or `idle` (the run was cancelled). `part` is the job that runs or failed (see
`phase`), else a short reason or "". `run` has `status` and `conclusion`; `jobs` are the job
objects of the run.
"""
function state_of(system, branch, run, jobs)::Tuple{String,String}
    mine = system_jobs(jobs, system)
    for j in mine
        field(j, :conclusion) in ("failure", "timed_out") && return ("failed", phase(j))
    end
    # a job that no machine took: the controller runs the system again in a new run
    if field(run, :status) != "completed"
        for j in mine
            GhCi.no_steps_cancelled(j) && return ("polling", phase(j))
        end
    end
    for j in mine
        field(j, :status) == "completed" && continue
        field(j, :status) == "in_progress" && return ("running", phase(j))
        return ("polling", phase(j))
    end
    cancelled = field(run, :conclusion) == "cancelled"
    if field(run, :status) != "completed"
        builds = CiBuilds.can_build(branch)
        GhCi.system_done(system, jobs; builds) || return ("running", "queued")
    end
    for j in mine
        field(j, :conclusion) == "cancelled" || continue
        # a job that reached its time limit also ends as cancelled
        return cancelled ? ("idle", "cancelled") : ("failed", phase(j))
    end
    isempty(mine) || return ("completed", "")
    return cancelled ? ("idle", "cancelled") : ("failed", "no job")
end

"""
    states(runs, view) -> Dict(system => (state, detail))

The state of each system from its newest run in `runs`. `view(id)` gives the run object with
its jobs, or nothing when gh cannot answer (then the result is nothing). A system with no
run is `idle`.
"""
function states(runs, view)
    found = Dict{String,Tuple{String,String}}()
    for r in runs
        branch = field(r, :headBranch)
        open = [s for s in systems_of(branch) if !haskey(found, s)]
        isempty(open) && continue
        v = view(Int(r.databaseId))
        v === nothing && return nothing
        jobs = GhCi.plain_jobs(something(get(v, :jobs, nothing), []))
        for s in open
            state, part = state_of(s, branch, r, jobs)
            found[s] = (state, rpad(part, 11) * "run $(r.databaseId)")
        end
        length(found) == length(GhCi.SYSTEMS) && break
    end
    for s in GhCi.SYSTEMS
        get!(found, s, ("idle", "no run"))
    end
    return found
end

function gh_view(id)
    text = CiBuilds.gh_text(GhCi.run_view_command(id))
    return text === nothing ? nothing : JSON3.read(text)
end

"The lines of the runner table. `list` and `view` are arguments, so a test needs no GitHub."
function lines(; list = () -> CiBuilds.gh_text(list_command()), view = gh_view)
    text = list()
    found = text === nothing ? nothing : states(JSON3.read(text), view)
    found === nothing && return ["ci runners: unknown (gh cannot list the runs)"]
    rows = [
        "  " * rpad(s, 13) * rpad(found[s][1], 11) * found[s][2] for s in GhCi.SYSTEMS
    ]
    return vcat("ci runners:", rows)
end

"Prints the runner table, indented as the other lines of `bysl daemon status`."
print_status(io::IO = stdout) = foreach(l -> println(io, "  ", l), lines())

end
