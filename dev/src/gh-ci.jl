# SPDX-License-Identifier: GPL-3.0-or-later

# `bysl gh-ci`: the controller on the developer's machine. It pushes a snapshot of
# the working tree to a branch `gh-ci/<stamp>-<systems>`. GitHub Actions runs the
# workflow of that branch. The controller waits for the run, prints its progress and
# a summary, then ends the run and deletes the branch. The daemon takes the locks of
# the systems first (`Jobs.SYSTEM_TOOLS`); this module only runs git and gh. When the jobs
# of one system end, it prints `released: <system>`; the daemon gives back that lock.
module GhCi

using ..Common
using ..Platform: Platform
using ..CiRun
using ..CiBuilds: CiBuilds
using Dates
using JSON3

const WHO = "bysl gh-ci"

"The options that take a value (the CI run's steps and fit IDs)."
const VALUE_OPTIONS = ["--only", "--fit", "--seeds"]

"The options that take no value."
const FLAG_OPTIONS = ["--dry-run", "--no-wait"]

"The runners of the workflow (`.github/workflows/ci.yml`), in the fixed order."
const RUNNERS = (
    (name = "linux-x64", os = "ubuntu-24.04", defer = false, clean = false, ext = "run"),
    (name = "linux-arm64", os = "ubuntu-24.04-arm", defer = false, clean = false,
        ext = "run"),
    (name = "windows-x64", os = "windows-2025", defer = true, clean = true, ext = "exe"),
    (name = "macos-arm64", os = "macos-15", defer = true, clean = true, ext = "dmg"),
    (name = "macos-x64", os = "macos-15-intel", defer = true, clean = true, ext = "dmg"),
)

"The five system names, in the fixed order."
const SYSTEMS = Tuple(r.name for r in RUNNERS)

const USAGE = """
Run the CI on GitHub from this machine and wait for the result. The command pushes a
snapshot of the working tree. It does not change your branch, index or files.

    bysl gh-ci [SYSTEM ...] [--only STEP,...] [--fit ID,...] [--seeds S,...]
               [--dry-run] [--no-wait]

SYSTEM: linux-x64, linux-arm64, windows-x64, macos-arm64, macos-x64, or all.
With no SYSTEM, the command runs all five.

    --only STEP,...   run only these steps (deps and packages always run first)
    --fit ID,...      run only these fitting tests (no build, unless --only has build)
    --seeds S,...     with --fit: run each fit once for each seed (1 to 40)
    --dry-run         show the systems, the branch and the commands; run nothing
    --no-wait         stop when the run starts and print its URL

A fit ID must not contain `__`. See "Rerun only what failed" in the CI guide.

`bysl daemon status` shows each system while the run goes on. A system that waits for a
machine is `polling`. If GitHub gives no machine in 15 minutes, the system runs again
alone (up to 24 tries). This is not a failure.

With --no-wait, the run and its branch stay. Delete the branch when the run ends.

Exit status:
    0  every chosen system passed
    1  a system failed, or gh is missing or not logged in (gh auth login)
    2  a wrong name or option
    3  a chosen system is busy
"""

"""
    parse_systems(names) -> Vector{String}

The chosen systems in the fixed order. No name, or `all`, gives all five. A name that is not
one of the five fails with status 2 and the list of the valid names.
"""
function parse_systems(names::AbstractVector{<:AbstractString})::Vector{String}
    (isempty(names) || "all" in names) && return collect(SYSTEMS)
    for n in names
        n in SYSTEMS || Common.fail(WHO,
            "unknown system $n; the systems are: all, " * join(SYSTEMS, ", "))
    end
    return [s for s in SYSTEMS if s in names]
end

"""
    lock_systems(argv) -> Vector{String}

The systems that a call takes the locks of in the daemon. None for a dry run, the help, or
the end of a run left by a client. None for a wrong name too: the command then fails with
status 2 by itself.
"""
function lock_systems(argv::AbstractVector{<:AbstractString})::Vector{String}
    any(a -> a in ("--dry-run", "--help", "-h", "--finish"), argv) && return String[]
    try
        args = split_args(WHO, VALUE_OPTIONS, FLAG_OPTIONS, String[argv...])
        return parse_systems(args.specs)
    catch e
        e isa Common.ToolError && return String[]
        rethrow()
    end
end

"""
    branch_name(systems, t = now(UTC); only = nothing, fit = String[]) -> String

The branch of the snapshot: `gh-ci/<yyyymmddHHMMSS>-<systems>`, where the systems are `all`
or their names joined with `+`. Each option adds `__only=<steps>`, `__fit=<IDs>` or
`__seeds=<seeds>` (the names, IDs or seeds joined with `,`), in that order.
"""
function branch_name(systems, t::DateTime = now(UTC); only = nothing,
    fit = String[], seeds = Int[])::String
    label = length(systems) == length(SYSTEMS) ? "all" : join(systems, "+")
    opts = String[]
    only === nothing || push!(opts, "__only=" * join(only, ","))
    isempty(fit) || push!(opts, "__fit=" * join(fit, ","))
    isempty(seeds) || push!(opts, "__seeds=" * join(seeds, ","))
    return "gh-ci/" * Dates.format(t, "yyyymmddHHMMSS") * "-" * label * join(opts)
end

"""
    matrix_text(systems) -> (build, clean)

The two matrices of the workflow for the chosen systems, as JSON text. The `plan` job of
ci.yml writes the same entries. `build` has name, os and defer. `clean` has name, os and
ext, and holds only the systems that have a clean job.
"""
function matrix_text(systems)
    chosen = [r for r in RUNNERS if r.name in systems]
    build = [(name = r.name, os = r.os, defer = r.defer) for r in chosen]
    clean = [
        (name = r.name, os = r.os, ext = r.ext) for r in chosen
                                                    if r.clean
    ]
    return (JSON3.write(build), JSON3.write(clean))
end

"The git command that writes the commit of the tree `tree` on top of `head`."
commit_command(tree, head, short) = [
    "git", "commit-tree", String(tree), "-p", String(head),
    "-m", "gh-ci snapshot of $short",
]

"The git command that pushes the commit `sha` to the branch `branch`."
push_command(sha, branch) = ["git", "push", "origin", "$sha:refs/heads/$branch"]

"The git command that deletes the remote branch `branch`."
delete_command(branch) = ["git", "push", "origin", "--delete", String(branch)]

"The gh command that lists the runs of `branch`; the commit's run has its `headSha`."
run_list_command(branch) = ["gh", "run", "list", "--branch", String(branch), "--json",
    "databaseId,headSha,status,conclusion,number,url"]

"The gh command that gives the status and the jobs of the run `id`."
run_view_command(id) = ["gh", "run", "view", string(id), "--json",
    "status,conclusion,jobs,number,url"]

"The gh command that cancels the run `id`."
run_cancel_command(id) = ["gh", "run", "cancel", string(id)]

"""
    snapshot_commands(head, short) -> Vector{Vector{String}}

The git commands of the snapshot, in order, for the commit `head` (short form `short`). They
use a temporary index (`GIT_INDEX_FILE`), so the index of the user does not change. The
tree of `write-tree` is shown as `<tree>`.
"""
function snapshot_commands(head::AbstractString, short::AbstractString)
    return [
        ["git", "read-tree", String(head)],
        ["git", "add", "-A"],
        ["git", "write-tree"],
        commit_command("<tree>", head, short),
    ]
end

"""
    job_result(job) -> String

`ok` for a job that succeeded, else `FAILED (<name of the first failed step>)`. A job the
run did not make is `FAILED (not run)`. `job` is a job object of `gh run view`.
"""
function job_result(job)::String
    job === nothing && return "FAILED (not run)"
    conclusion = text(get(job, :conclusion, nothing))
    conclusion == "success" && return "ok"
    steps = something(get(job, :steps, nothing), [])
    for s in steps
        text(get(s, :conclusion, nothing)) in ("failure", "timed_out", "cancelled") &&
            return "FAILED (" * text(get(s, :name, nothing)) * ")"
    end
    return "FAILED (" * (isempty(conclusion) ? "not finished" : conclusion) * ")"
end

# The text of a JSON value, `""` for null.
text(x)::String = x === nothing ? "" : string(x)

"The jobs that end a build which stopped near the time limit of the job before, in order."
const LATER_JOBS = ("continue", "finish")

"""
The trace jobs of a system (`trace <system> <k>`, in the matrix of `system.yml`), which run
after the build and before `continue`. The count is `TRACE_PARTS` of the build tool.
"""
const TRACE_JOBS = 4

"The jobs of the run named `trace <system> <k>` (a skipped matrix has one template name)."
trace_jobs(jobs, system::AbstractString) =
    [j for j in jobs if startswith(text(get(j, :name, nothing)), "trace $system ")]

"""
    build_result(jobs, system; builds = true) -> String

The result of the build of `system`: that of its job and, when `builds`, of its
`LATER_JOBS`. They end a build that stopped near the time limit of the job before. A
later job that the run skipped (the build did not stop, so there is nothing to continue)
is no failure.
"""
function build_result(jobs, system::AbstractString; builds::Bool = true)::String
    result = job_result(named_job(jobs, system))
    builds || return result
    # the tools job runs beside the build and before the trace jobs; a failure of it is the
    # failure of the build (the trace jobs are skipped then)
    tools = named_job(jobs, "tools $system")
    if result == "ok" && tools !== nothing &&
       text(get(tools, :conclusion, nothing)) != "skipped"
        result = job_result(tools)
    end
    # the trace jobs follow the build; a skipped one has nothing to do
    for j in trace_jobs(jobs, system)
        result == "ok" || break
        text(get(j, :conclusion, nothing)) == "skipped" && continue
        result = job_result(j)
    end
    for later in LATER_JOBS
        result == "ok" || break
        rest = named_job(jobs, "$later $system")
        rest !== nothing && text(get(rest, :conclusion, nothing)) == "skipped" && continue
        result = job_result(rest)
    end
    # the tests and the tools run at the same time as the build, in jobs of their own
    for beside in ("tools", "tests")
        result == "ok" || break
        job = named_job(jobs, "$beside $system")
        job === nothing && continue
        text(get(job, :conclusion, nothing)) == "skipped" && continue
        result = job_result(job)
    end
    return result
end

"The job of the run named `name`, or `nothing`."
function named_job(jobs, name::AbstractString)
    for j in jobs
        text(get(j, :name, nothing)) == name && return j
    end
    return nothing
end

"""
    plain_jobs(jobs) -> Vector

The jobs with plain names. A job of a called workflow (`.github/workflows/system.yml`) is
named `<system> / <job>` on GitHub; the part up to the last ` / ` goes, so `linux-x64 /
continue linux-x64` is `continue linux-x64`. A plain name stays as it is. GitHub does
not fill in the name of a job that it skips: `linux-x64 / continue \${{ inputs.name }}`
becomes `continue linux-x64` (the system is the part before the ` / `).
"""
function plain_jobs(jobs)
    plain(j) = begin
        name = text(get(j, :name, nothing))
        i = findlast(" / ", name)
        i === nothing && return j
        d = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(j))
        d[:name] = replace(
            name[(last(i)+1):end],
            "\${{ inputs.name }}" => name[1:(first(i)-1)],
        )
        return d
    end
    return Any[plain(j) for j in jobs]
end

"The names of the jobs of one system in a run, in the order they run."
system_job_names(system::AbstractString) =
    vcat(system, ["trace $system $k" for k in 1:TRACE_JOBS],
        ["$j $system" for j in LATER_JOBS], "tests $system", "tools $system",
        "clean $system")

"""
    no_steps_cancelled(job) -> Bool

True for a job that ended `cancelled` and ran no step. No machine took
such a job (a job that reached its time limit has steps). It is the
cheap test of a lost runner; `capacity_lost` asks GitHub for the proof.
"""
function no_steps_cancelled(job)::Bool
    job === nothing && return false
    text(get(job, :conclusion, nothing)) == "cancelled" || return false
    return isempty(something(get(job, :steps, nothing), []))
end

"The text that GitHub puts on a job that no runner took, after its wait of 15 minutes."
const CAPACITY_NOTE = "not acquired by Runner"

"The most tries (the first run and its retries) for a system that gets no runner."
const MAX_TRIES = 24

"The gh command that gives the notes of the job `id`."
annotations_command(id) = ["gh", "api", "repos/:owner/:repo/check-runs/$id/annotations",
    "--jq", ".[].message"]

"""
    capacity_lost(job, runner, root) -> Bool

True when GitHub gave no machine to `job`: it is `no_steps_cancelled` and its notes name the
missing runner. The run is not a failure then; the controller runs the system again.
"""
function capacity_lost(job, runner, root)::Bool
    no_steps_cancelled(job) || return false
    id = get(job, :databaseId, nothing)
    id === nothing && return false
    s, out, _ = runner(annotations_command(id); dir = root, env = Dict{String,String}())
    return s == 0 && occursin(CAPACITY_NOTE, out)
end

"""
    lost_job(jobs, system, runner, root, checked) -> Union{Nothing,Int}

The id of the first job of `system` in `jobs` that lost its runner, else `nothing`.
`checked` holds the ids that were asked already, so GitHub is asked once for each job.
"""
function lost_job(jobs, system, runner, root, checked::Set{Int})
    for n in system_job_names(system)
        j = named_job(jobs, n)
        no_steps_cancelled(j) || continue
        id = Int(get(j, :databaseId, 0))
        id in checked && continue
        push!(checked, id)
        capacity_lost(j, runner, root) && return id
    end
    return nothing
end

"""
    summary_rows(systems, jobs) -> Vector{NamedTuple}

One row per chosen system: the result of its build job and of its clean job. The clean
column is `-` when the system has no clean job, or when `builds` is false (a run with no
build makes no installer, so its clean jobs do not run). `jobs` are the job objects of the
run.
"""
function summary_rows(systems, jobs; builds::Bool = true)
    return [
        (
            system = s,
            result = build_result(jobs, s; builds),
            clean = builds && s in [r.name for r in RUNNERS if r.clean] ?
                    job_result(named_job(jobs, "clean $s")) : "-",
        ) for s in systems
    ]
end

"""
    unpushed_logs(systems, jobs) -> Vector{String}

The systems whose job `logs <system>` (it pushes the build log to master) ran and did not
pass, as `<system>: <result>`. A job that is not in `jobs` or was skipped (the chain of the
system did not pass, or the run makes no build) is no problem of its own.
"""
function unpushed_logs(systems, jobs)::Vector{String}
    bad = String[]
    for s in systems
        j = named_job(jobs, "logs $s")
        j === nothing && continue
        text(get(j, :conclusion, nothing)) in ("success", "skipped") && continue
        push!(bad, "$s: " * job_result(j))
    end
    return bad
end

"Did every row pass: the build and the clean job of each system?"
all_passed(rows) = all(r -> r.result == "ok" && r.clean in ("ok", "-"), rows)

"""
    summary_text(rows, number; builds = true) -> String

The summary table of the run `number`, and the draft release tag when a build passed. The
tag is left out when `builds` is false.
"""
function summary_text(rows, number; builds::Bool = true,
    retried::AbstractDict = Dict{String,Int}())::String
    lines = ["", "=== summary (run $number)",
        "  " * rpad("system", 14) * rpad("build", 36) * "clean"]
    for r in rows
        push!(lines, "  " * rpad(r.system, 14) * rpad(r.result, 36) * r.clean)
    end
    if builds && any(r -> r.result == "ok" && !haskey(retried, r.system), rows)
        push!(lines, "  draft release tag: build-$number")
    end
    for r in rows
        haskey(retried, r.system) || continue
        push!(
            lines,
            "  $(r.system): last try in run $(retried[r.system])" *
            (
                builds && r.result == "ok" ?
                ", draft release tag: build-$(retried[r.system])" : ""
            ),
        )
    end
    return join(lines, "\n") * "\n"
end

"""
    wanted_jobs(systems; builds = true) -> Vector{String}

The names of the jobs the summary follows: each system, and when `builds` its
`LATER_JOBS` and its clean job.
"""
wanted_jobs(systems; builds::Bool = true) = vcat(collect(systems),
    ["$j $s" for s in systems if builds for j in LATER_JOBS],
    ["tests $s" for s in systems if builds],
    ["tools $s" for s in systems if builds],
    ["trace $s $k" for s in systems if builds for k in 1:TRACE_JOBS],
    ["clean $(r.name)" for r in RUNNERS if builds && r.clean && r.name in systems])

"The step of a job that runs now: the first one not completed, else the last one."
function current_step(job)
    steps = something(get(job, :steps, nothing), [])
    for s in steps
        text(get(s, :status, nothing)) == "completed" || return s
    end
    return isempty(steps) ? nothing : last(steps)
end

"""
    system_done(system, jobs; builds = true) -> Bool

True when the work on `system` has ended: its build job is completed, and either that job
failed, or one of its `LATER_JOBS` failed, or all of them are completed and the system has
no clean job, or its clean job is completed. With `builds` false none of them runs, so the
job alone ends the work. A system whose build job is not in `jobs` is not done.
"""
function system_done(system::AbstractString, jobs; builds::Bool = true)::Bool
    build = named_job(jobs, system)
    build === nothing && return false
    # the tests run at the same time as the build: the work ends when they end too
    tests = builds ? named_job(jobs, "tests $system") : nothing
    tests !== nothing && text(get(tests, :status, nothing)) != "completed" && return false
    tools = builds ? named_job(jobs, "tools $system") : nothing
    tools !== nothing && text(get(tools, :status, nothing)) != "completed" && return false
    # a job that got no machine is not the end of the work: the system runs again
    any(n -> no_steps_cancelled(named_job(jobs, n)), system_job_names(system)) &&
        return false
    text(get(build, :status, nothing)) == "completed" || return false
    text(get(build, :conclusion, nothing)) == "success" || return true
    builds || return true
    # the trace jobs: wait for them, and a failed one ends the work (`continue` is skipped)
    parts = trace_jobs(jobs, system)
    any(j -> text(get(j, :status, nothing)) != "completed", parts) && return false
    any(j -> text(get(j, :conclusion, nothing)) in ("failure", "cancelled", "timed_out"),
        parts) && return true
    for later in LATER_JOBS
        rest = named_job(jobs, "$later $system")
        rest !== nothing && text(get(rest, :status, nothing)) == "completed" ||
            return false
        # a skipped job has nothing to do: the build did not stop
        text(get(rest, :conclusion, nothing)) == "skipped" && continue
        text(get(rest, :conclusion, nothing)) == "success" || return true
    end
    system in [r.name for r in RUNNERS if r.clean] || return true
    clean = named_job(jobs, "clean $system")
    return clean !== nothing && text(get(clean, :status, nothing)) == "completed"
end

const RELEASED = "released: "

"""
    released_system(line) -> Union{String,Nothing}

The system of a line `released: <system> (...)` that the controller prints when the work on
a system ends. The daemon reads it to give back that system lock. Else `nothing`.
"""
function released_system(line::AbstractString)::Union{String,Nothing}
    startswith(line, RELEASED) || return nothing
    words = split(line[(ncodeunits(RELEASED)+1):end])
    return isempty(words) ? nothing : String(words[1])
end

"""
    watch(view, systems; interval, sleeper, clock, out) -> the final run object

Calls `view()` until the run is completed. Each time a followed job or its current step
changes, prints one line with the seconds since the start. Waits `interval` seconds
between two calls with `sleeper`. When the work on a system ends (see `system_done`), prints
`released: <system>` once, so the daemon gives back that lock. `tick(jobs)` is called after
each look, with the jobs (the controller starts the run again of a system with no runner).
"""
function watch(view, systems; interval::Real = 30, sleeper = sleep, clock = time,
    out::IO = stdout, builds::Bool = true, tick = jobs -> nothing)
    start = clock()
    names = wanted_jobs(systems; builds)
    seen = Dict{String,String}()
    released = String[]
    while true
        v = view()
        jobs = plain_jobs(something(get(v, :jobs, nothing), []))
        for job in jobs
            name = text(get(job, :name, nothing))
            name in names || continue
            step = current_step(job)
            stepname = step === nothing ? "" : text(get(step, :name, nothing))
            state = if step === nothing
                text(get(job, :status, nothing))
            elseif text(get(step, :status, nothing)) == "completed"
                "completed " * text(get(step, :conclusion, nothing))
            else
                text(get(step, :status, nothing))
            end
            key = join([text(get(job, :status, nothing)), stepname, state], "|")
            get(seen, name, "") == key && continue
            seen[name] = key
            println(out, "  ", lpad(round(Int, clock() - start), 6), " s  ",
                rpad(name, 22), isempty(stepname) ? "" : stepname * ": ", state)
        end
        for s in systems
            s in released && continue
            system_done(s, jobs; builds) || continue
            push!(released, s)
            println(out, RELEASED, s, " (its jobs ended; the lock is free)")
            flush(out)
        end
        tick(jobs)
        text(get(v, :status, nothing)) == "completed" && return v
        sleeper(interval)
    end
end

"""
    real_runner(cmd; dir, env) -> (status, stdout, stderr)

Runs the program `cmd` in `dir` with the variables `env` added. Every test passes a fake
with the same arguments. A program that cannot start gives status 127.
"""
function real_runner(cmd::Vector{String}; dir::AbstractString, env::AbstractDict)
    out = IOBuffer()
    err = IOBuffer()
    try
        c = addenv(Cmd(Cmd(cmd); dir = String(dir)),
            Dict{String,String}(String(k) => String(v) for (k, v) in env))
        p = Base.run(pipeline(ignorestatus(c); stdin = devnull, stdout = out,
            stderr = err))
        return (p.exitcode, String(take!(out)), String(take!(err)))
    catch e
        return (127, "", sprint(showerror, e))
    end
end

"The state of one run that this controller started (kept in the state file)."
mutable struct Ctx
    branch::String
    root::String
    run::Union{Nothing,Int}
    done::Bool
    pushed::Bool
    statefile::String
end

# Writes the state file (when the daemon gave one): the branch, the root and the run, and
# the branch and run of each later run of a system that got no runner.
function save_state(ctx::Ctx, others::AbstractVector{Ctx} = Ctx[])
    isempty(ctx.statefile) && return nothing
    open(ctx.statefile, "w") do io
        JSON3.write(
            io,
            (branch = ctx.branch, root = ctx.root, run = ctx.run,
                others = [(branch = o.branch, run = o.run) for o in others]),
        )
    end
    return nothing
end

"""
    finish!(ctx, runner; keep, out)

Ends the run of `ctx` and deletes its branch, unless `keep` (the run and the branch stay,
for `--no-wait`). The run is cancelled only while it is not completed. The state file is
removed in every case.
"""
function finish!(ctx::Ctx, runner; keep::Bool, out::IO = stdout)
    try
        if !keep
            if ctx.run !== nothing && !ctx.done
                s, _, err = runner(run_cancel_command(ctx.run); dir = ctx.root,
                    env = Dict{String,String}())
                println(
                    out,
                    s == 0 ? "cancelled run $(ctx.run)" :
                    "could not cancel run $(ctx.run): " * strip(err),
                )
            end
            if ctx.pushed
                s, _, err = runner(delete_command(ctx.branch); dir = ctx.root,
                    env = Dict{String,String}())
                println(
                    out,
                    s == 0 ? "deleted branch $(ctx.branch)" :
                    "could not delete branch $(ctx.branch): " * strip(err),
                )
            end
        end
    finally
        isempty(ctx.statefile) || rm(ctx.statefile; force = true)
    end
    return nothing
end

"Ends the run that a client left behind: the daemon runs `bysl gh-ci --finish FILE`."
function finish_file(file::AbstractString; runner = real_runner, out::IO = stdout)::Int
    st = JSON3.read(read(file, String))
    run = get(st, :run, nothing)
    ctx = Ctx(text(get(st, :branch, nothing)), text(get(st, :root, nothing)),
        run === nothing ? nothing : Int(run), false, true, String(file))
    for o in something(get(st, :others, nothing), [])
        orun = get(o, :run, nothing)
        finish!(
            Ctx(text(get(o, :branch, nothing)), ctx.root,
                orun === nothing ? nothing : Int(orun), false, true, ""), runner;
            keep = false, out)
    end
    finish!(ctx, runner; keep = false, out)
    return 0
end

# Runs one git command; its output without the line end. A failure throws.
function git_text(runner, root, cmd; env = Dict{String,String}())::String
    s, out, err = runner(cmd; dir = root, env)
    s == 0 || throw(Common.ToolError(
        "$WHO: " * join(cmd, " ") * " failed: " * strip(err), 1))
    return strip(out)
end

# The author and committer of the snapshot: the git setting, else a fixed identity.
function identity_env(runner, root)::Dict{String,String}
    name = git_setting(runner, root, "user.name", "bysl gh-ci")
    mail = git_setting(runner, root, "user.email", "gh-ci@localhost")
    return Dict("GIT_AUTHOR_NAME" => name, "GIT_AUTHOR_EMAIL" => mail,
        "GIT_COMMITTER_NAME" => name, "GIT_COMMITTER_EMAIL" => mail)
end

function git_setting(runner, root, key, fallback)::String
    s, out, _ = runner(["git", "config", key]; dir = root, env = Dict{String,String}())
    value = strip(out)
    return s == 0 && !isempty(value) ? value : fallback
end

"Makes the snapshot commit and pushes it to `branch`. Returns the commit."
function push_snapshot(ctx::Ctx, runner, branch::AbstractString)::String
    root = ctx.root
    head = git_text(runner, root, ["git", "rev-parse", "HEAD"])
    short = git_text(runner, root, ["git", "rev-parse", "--short", "HEAD"])
    env = identity_env(runner, root)
    index = tempname()
    env["GIT_INDEX_FILE"] = index
    try
        git_text(runner, root, ["git", "read-tree", head]; env)
        git_text(runner, root, ["git", "add", "-A"]; env)
        tree = git_text(runner, root, ["git", "write-tree"]; env)
        commit = git_text(runner, root, commit_command(tree, head, short); env)
        git_text(runner, root, push_command(commit, branch))
        ctx.pushed = true
        return commit
    finally
        rm(index; force = true)
    end
end

"""
    find_run(runner, root, branch, commit; attempts, pause, sleeper) -> run or nothing

The run of `commit` on `branch`: its `id`, `url` and run `number`. Looks `attempts` times,
`pause` seconds apart (up to 2 minutes with the defaults).
"""
function find_run(runner, root, branch, commit; attempts::Int = 24, pause::Real = 5,
    sleeper = sleep)
    for i in 1:attempts
        s, out, err = runner(run_list_command(branch); dir = root,
            env = Dict{String,String}())
        s == 0 || throw(Common.ToolError("$WHO: gh run list failed: " * strip(err), 1))
        runs = isempty(strip(out)) ? [] : JSON3.read(out)
        for r in runs
            text(get(r, :headSha, nothing)) == commit || continue
            return (id = Int(r.databaseId), url = text(get(r, :url, nothing)),
                number = Int(r.number))
        end
        i < attempts && sleeper(pause)
    end
    return nothing
end

"A later run of one system that got no runner: its state, run number, URL and tries."
mutable struct Retry
    ctx::Ctx
    number::Int
    url::String
    tries::Int
end

"""
    start_retry!(system, commit, root, runner, sleeper; options...) -> Retry

Runs `system` again after GitHub gave it no machine: pushes the same snapshot `commit` to a
new branch of that system and finds its run. The other systems go on in their own run.
"""
function start_retry!(system, commit, root, runner, sleeper, out::IO, tries::Int;
    registry = nothing, builds::Bool = true, only = nothing, fit = String[],
    seeds = Int[], attempts::Int = 24, pause::Real = 5)
    branch = branch_name([system], now(UTC); only, fit, seeds)
    ctx = Ctx(branch, root, nothing, false, false, "")
    s, _, err = runner(push_command(commit, branch); dir = root,
        env = Dict{String,String}())
    s == 0 || throw(Common.ToolError(
        "$WHO: git push of $branch failed: " * strip(err), 1))
    ctx.pushed = true
    found = find_run(runner, root, branch, commit; attempts, pause, sleeper)
    found === nothing && throw(Common.ToolError(
        "$WHO: no run of $commit on $branch after the wait", 1))
    ctx.run = found.id
    builds && registry !== nothing && CiBuilds.register(registry, found.id, branch)
    println(out, "capacity: no runner for $system; it runs again (try $tries of ",
        MAX_TRIES, "): ", found.url)
    return Retry(ctx, found.number, found.url, tries)
end

# The look at one run: its `gh run view` object. A call that fails (a server error of
# GitHub lasts seconds) is made again after `pause` seconds, up to `tries` times in a row;
# then it throws.
function run_viewer(runner, root, id; sleeper = sleep, tries::Int = 20, pause::Real = 30)
    return () -> begin
        s, o, err = 1, "", ""
        for n in 1:tries
            s, o, err = runner(run_view_command(id); dir = root,
                env = Dict{String,String}())
            (s == 0 || n == tries) && break
            sleeper(pause)
        end
        s == 0 || throw(Common.ToolError("$WHO: gh run view failed: " * strip(err), 1))
        v = JSON3.read(o)
        (; (k => get(v, k, nothing) for k in (:status, :conclusion, :number, :url))...,
            jobs = plain_jobs(something(get(v, :jobs, nothing), [])))
    end
end

"The gh command that runs the job `id` of the run `run` again, with the jobs that need it."
rerun_job_command(run, id) = ["gh", "run", "rerun", string(run), "--job", string(id)]

"True when the job `id` is the job `system` itself (the build), the first of its chain."
function is_build_job(jobs, system, id::Int)::Bool
    j = named_job(jobs, system)
    return j !== nothing && Int(get(j, :databaseId, 0)) == id
end

"""
    rerun_lost(system, run, jobs, runner, root, sleeper, out; interval, builds, tries)

A later job of `system` (not its build) that got no machine runs again alone, in the same
run: the finished build stays, and the other jobs do not run again. GitHub allows this only
when the whole run has ended. Repeats while a job loses its machine again, up to
[`MAX_TRIES`](@ref) tries. Returns the jobs of the run at the end.
"""
function rerun_lost(system, run, jobs, runner, root, sleeper, out; interval::Real,
    builds::Bool = true, tries::Int = 1, pause::Real = 5)
    while true
        id = lost_job(jobs, system, runner, root, Set{Int}())
        id === nothing && return jobs
        if tries >= MAX_TRIES
            println(out, "capacity: no runner for a job of $system after $tries tries")
            return jobs
        end
        tries += 1
        println(out, "capacity: no runner for a job of $system; only that job runs ",
            "again (try $tries of ", MAX_TRIES, ")")
        s, _, err = runner(rerun_job_command(run, id); dir = root,
            env = Dict{String,String}())
        s == 0 || throw(Common.ToolError("$WHO: gh run rerun failed: " * strip(err), 1))
        view = run_viewer(runner, root, run; sleeper)
        # for a moment the view can still show the old job
        for _ in 1:12
            now = Any[j for j in something(get(view(), :jobs, nothing), [])]
            any(
                j ->
                    Int(get(j, :databaseId, 0)) == id &&
                    text(get(j, :status, nothing)) == "completed", now) || break
            sleeper(pause)
        end
        ended = watch(view, [system]; interval, sleeper, out, builds)
        jobs = Any[j for j in something(get(ended, :jobs, nothing), [])]
    end
end

"The gh login check: gh is missing or not logged in when it fails."
function check_gh(runner, root)
    s, _, _ = runner(["gh", "auth", "status"]; dir = root, env = Dict{String,String}())
    s == 0 || throw(
        Common.ToolError(
            "$WHO: gh is missing or not logged in (run: gh auth login)", 1),
    )
    return nothing
end

"The options that the run gives to `bysl ci-run`, as text: `--only a,b --fit X`."
function options_text(only, fit, seeds = Int[])::String
    parts = String[]
    only === nothing || push!(parts, "--only " * join(only, ","))
    isempty(fit) || push!(parts, "--fit " * join(fit, ","))
    isempty(seeds) || push!(parts, "--seeds " * join(seeds, ","))
    return isempty(parts) ? "(none: every step)" : join(parts, " ")
end

"Prints the systems, the branch, the matrices and every command. Runs nothing."
function print_plan(io::IO, systems, branch::AbstractString, nowait::Bool;
    only = nothing, fit = String[], seeds = Int[])
    build, clean = matrix_text(systems)
    println(io, "systems: ", join(systems, ", "))
    println(io, "branch:  ", branch)
    println(io, "matrix build: ", build)
    println(
        io,
        "matrix clean: ",
        CiRun.runs_build(only, !isempty(fit)) ? clean :
        "[] (no build: the clean jobs do not run)",
    )
    println(io, "ci-run:  ", options_text(only, fit, seeds))
    println(io, "\nThe commands, in order (nothing runs):")
    say(c; env = "") = println(io, "\$ ", env, join(c, " "))
    say(["gh", "auth", "status"])
    say(["git", "rev-parse", "HEAD"])
    say(["git", "rev-parse", "--short", "HEAD"])
    say(["git", "config", "user.name"]; env = "(fixed identity when unset) ")
    for c in snapshot_commands("<HEAD>", "<short>")
        say(c; env = "GIT_INDEX_FILE=<temp index> ")
    end
    say(push_command("<snapshot>", branch))
    println(io, "(find the run: up to 24 times, 5 s apart)")
    say(run_list_command(branch))
    if nowait
        println(io, "--no-wait: stop here. The run and the branch are kept.")
        return nothing
    end
    println(io, "(watch: every 30 s until the run is completed)")
    say(run_view_command("<run>"))
    println(io, "(only while the run is not completed)")
    say(run_cancel_command("<run>"))
    say(delete_command(branch))
    return nothing
end

"""
    control(argv; runner, sleeper, interval, attempts, pause, out) -> Int

The whole command: the snapshot, the run, the watch, the summary and the end. `runner` runs
git and gh; `sleeper` waits between two calls (tests pass a fake). Returns the exit status.
"""
function control(argv::Vector{String}; runner = real_runner, sleeper = sleep,
    interval::Real = 30, attempts::Int = 24, pause::Real = 5, out::IO = stdout,
    registry::Union{Nothing,AbstractString} = nothing)::Int
    if any(a -> a in ("--help", "-h"), argv)
        usage(USAGE)
        return 0
    end
    args = split_args(WHO, VALUE_OPTIONS, FLAG_OPTIONS, argv)
    systems = parse_systems(args.specs)
    opts = Dict(args.opts)
    only = haskey(opts, "--only") ? CiRun.parse_only(opts["--only"]; who = WHO) : nothing
    fit = haskey(opts, "--fit") ? CiRun.parse_fit(opts["--fit"]; who = WHO) : String[]
    seeds = haskey(opts, "--seeds") ? CiRun.parse_seeds(opts["--seeds"]; who = WHO) : Int[]
    isempty(seeds) || !isempty(fit) ||
        Common.fail(WHO, "--seeds needs --fit (the seeds run the fits)")
    builds = CiRun.runs_build(only, !isempty(fit))
    dry = "--dry-run" in args.flags
    nowait = "--no-wait" in args.flags
    branch = branch_name(systems; only, fit, seeds)
    if dry
        print_plan(out, systems, branch, nowait; only, fit, seeds)
        return 0
    end
    root = Common.root()
    check_gh(runner, root)
    ctx = Ctx(branch, root, nothing, false, false, get(ENV, "BYSL_GHCI_STATE", ""))
    others = Ctx[]
    try
        println(out, "systems: ", join(systems, ", "))
        println(out, "branch:  ", branch)
        commit = push_snapshot(ctx, runner, branch)
        save_state(ctx)
        found = find_run(runner, root, branch, commit; attempts, pause, sleeper)
        found === nothing && throw(Common.ToolError(
            "$WHO: no run of $commit on $branch after the wait", 1))
        ctx.run = found.id
        save_state(ctx)
        println(out, "run: ", found.url)
        # the daemon lists it, and the precommit fails while it runs
        builds && registry !== nothing && CiBuilds.register(registry, found.id, branch)
        nowait && return 0
        # A system that got no machine is not a failure: it runs again in a run of its own
        # while the others go on, and its result is that of its last try.
        retries = Dict{String,Retry}()
        checked = Set{Int}()
        ropts = (; registry, builds, only, fit, seeds, attempts, pause)
        begin_retry(s, tries) = begin
            r = start_retry!(s, commit, root, runner, sleeper, out, tries; ropts...)
            retries[s] = r
            push!(others, r.ctx)
            save_state(ctx, others)
            return r
        end
        final = watch(run_viewer(runner, root, found.id; sleeper), systems;
            interval, sleeper, out, builds,
            tick = jobs -> begin
                for s in systems
                    haskey(retries, s) && continue
                    id = lost_job(jobs, s, runner, root, checked)
                    id === nothing && continue
                    # a later job runs again alone, when the run has ended (`rerun_lost`)
                    is_build_job(jobs, s, id) || continue
                    begin_retry(s, 2)
                end
            end)
        jobs = Any[j for j in something(get(final, :jobs, nothing), [])]
        for s in systems
            haskey(retries, s) && continue
            jobs = rerun_lost(s, found.id, jobs, runner, root, sleeper, out;
                interval, builds)
        end
        ctx.done = true
        retried = Dict{String,Retry}()
        for s in systems
            haskey(retries, s) || continue
            r = retries[s]
            rjobs = Any[]
            while true
                ended = watch(run_viewer(runner, root, r.ctx.run; sleeper), [s];
                    interval, sleeper, out, builds)
                r.ctx.done = true
                rjobs = Any[j for j in something(get(ended, :jobs, nothing), [])]
                id = lost_job(rjobs, s, runner, root, Set{Int}())
                id === nothing && break
                if !is_build_job(rjobs, s, id)
                    rjobs = rerun_lost(s, r.ctx.run, rjobs, runner, root, sleeper, out;
                        interval, builds, tries = r.tries)
                    break
                end
                if r.tries >= MAX_TRIES
                    println(out, "capacity: no runner for $s after $(r.tries) tries")
                    println(out, RELEASED, s, " (no runner; the lock is free)")
                    break
                end
                finish!(r.ctx, runner; keep = false, out)
                sleeper(interval)
                r = begin_retry(s, r.tries + 1)
            end
            retried[s] = r
            filter!(j -> !(text(get(j, :name, nothing)) in system_job_names(s)), jobs)
            append!(jobs, rjobs)
        end
        rows = summary_rows(systems, jobs; builds)
        print(
            out,
            summary_text(rows, found.number; builds,
                retried = Dict(s => r.number for (s, r) in retried)),
        )
        unpushed = unpushed_logs(systems, jobs)
        foreach(l -> println(out, "  build log not pushed: ", l), unpushed)
        return all_passed(rows) && isempty(unpushed) ? 0 : 1
    finally
        for o in others
            finish!(o, runner; keep = false, out)
        end
        finish!(ctx, runner; keep = nowait && ctx.run !== nothing, out)
    end
end

"`bysl gh-ci`: the controller; `--finish FILE` ends a run that a client left (the daemon)."
function run(argv::Vector{String})::Int
    i = findfirst(==("--finish"), argv)
    if i !== nothing
        i < length(argv) || Common.fail(WHO, "--finish needs the state file")
        return finish_file(argv[i+1])
    end
    return control(argv; registry = CiBuilds.registry_path())
end

end
