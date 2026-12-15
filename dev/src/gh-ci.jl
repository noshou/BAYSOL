# SPDX-License-Identifier: LGPL-3.0-or-later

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
The CI run on GitHub, started and watched from this machine. It runs the workflow on a
snapshot of the working tree for the chosen systems, waits for the result and prints a
summary. Your branch, index and files are not changed.

    bysl gh-ci [SYSTEM ...] [--only STEP,...] [--fit ID,...] [--seeds S,...]
               [--dry-run] [--no-wait]

SYSTEM is one of linux-x64, linux-arm64, windows-x64, macos-arm64, macos-x64, or all.
No SYSTEM means all five. Any subset is allowed; a name given twice counts once.

    --only STEP,...   run only these CI steps (deps and packages always run first)
    --fit ID,...      run the fitting tests ID... (no build, unless --only names build)
    --seeds S,...     with --fit: run each fit once per seed (1 to 40 integers)

The options go to the run through the branch name (`__only=...`, `__fit=...`,
`__seeds=...`). A fit ID may not contain `__`. Read "Rerun only what failed" in the CI
guide.

`bysl daemon status` shows the state of each system while the run goes on.

Steps, in order:
    1. take the lock of each chosen system in the daemon (exit status 3 when one is busy)
    2. commit a snapshot of the working tree, with the HEAD commit as its parent
    3. push the snapshot to the branch gh-ci/<UTC time>-<systems>
    4. find the GitHub Actions run of that commit (up to 2 minutes)
    5. watch the run; print one line when a job or its current step changes, and
       `released: <system>` when the jobs of a system end (its lock is free again)
    6. print the summary; cancel the run when it still runs; delete the branch

    --dry-run   print the systems, the branch and every command; run nothing, take no lock
    --no-wait   stop after step 4 and print the run URL. The run and the branch are kept,
                because the run needs the branch. Delete the branch when the run ends.

Exit status: 0 when every chosen system and its clean job passed; 1 when one failed or
when gh is missing or not logged in (gh auth login); 2 for a wrong name or option;
3 when a chosen system is busy, held by another run.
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
    build_result(jobs, system; builds = true) -> String

The result of the build of `system`: that of its job and, when `builds`, of its
`LATER_JOBS`. They end a build that stopped near the time limit of the job before; each
passes at once when there is nothing to continue.
"""
function build_result(jobs, system::AbstractString; builds::Bool = true)::String
    result = job_result(named_job(jobs, system))
    builds || return result
    for later in LATER_JOBS
        result == "ok" || break
        result = job_result(named_job(jobs, "$later $system"))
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

"Did every row pass: the build and the clean job of each system?"
all_passed(rows) = all(r -> r.result == "ok" && r.clean in ("ok", "-"), rows)

"""
    summary_text(rows, number; builds = true) -> String

The summary table of the run `number`, and the draft release tag when a build passed. The
tag is left out when `builds` is false.
"""
function summary_text(rows, number; builds::Bool = true)::String
    lines = ["", "=== summary (run $number)",
        "  " * rpad("system", 14) * rpad("build", 36) * "clean"]
    for r in rows
        push!(lines, "  " * rpad(r.system, 14) * rpad(r.result, 36) * r.clean)
    end
    if builds && any(r -> r.result == "ok", rows)
        push!(lines, "  draft release tag: build-$number")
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
    text(get(build, :status, nothing)) == "completed" || return false
    text(get(build, :conclusion, nothing)) == "success" || return true
    builds || return true
    for later in LATER_JOBS
        rest = named_job(jobs, "$later $system")
        rest !== nothing && text(get(rest, :status, nothing)) == "completed" ||
            return false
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
`released: <system>` once, so the daemon gives back that lock.
"""
function watch(view, systems; interval::Real = 30, sleeper = sleep, clock = time,
    out::IO = stdout, builds::Bool = true)
    start = clock()
    names = wanted_jobs(systems; builds)
    seen = Dict{String,String}()
    released = String[]
    while true
        v = view()
        jobs = something(get(v, :jobs, nothing), [])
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

# Writes the state file (when the daemon gave one): the branch, the root and the run.
function save_state(ctx::Ctx)
    isempty(ctx.statefile) && return nothing
    open(ctx.statefile, "w") do io
        JSON3.write(io, (branch = ctx.branch, root = ctx.root, run = ctx.run))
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
        final = watch(
            () -> begin
                s, o, err = runner(run_view_command(found.id); dir = root,
                    env = Dict{String,String}())
                s == 0 || throw(
                    Common.ToolError(
                        "$WHO: gh run view failed: " * strip(err), 1),
                )
                JSON3.read(o)
            end,
            systems; interval, sleeper, out, builds,
        )
        ctx.done = true
        rows = summary_rows(systems, something(get(final, :jobs, nothing), []); builds)
        print(out, summary_text(rows, found.number; builds))
        return all_passed(rows) ? 0 : 1
    finally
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
