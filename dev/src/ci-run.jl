# SPDX-License-Identifier: GPL-3.0-or-later

# `bysl ci-run`: the one command a GitHub Actions job runs. The steps are the same on a
# runner and on a developer's machine: the tools, the tests, the build and its clean room,
# then the list of the installers. The `--clean DIR` mode is the job that runs the clean
# room of an installer downloaded from the draft release, on a fresh runner (guides/ci.md).
module CiRun

using ..Common
using ..Platform: Platform
using ..PkgTool: PkgTool
using Dates
using SHA

const WHO = "bysl ci-run"

const USAGE = """
The CI run of one system: the developer tools, the tests, the packaged build and the list
of the installers it made. With --clean, the clean room of one downloaded installer.

    bysl ci-run [--out DIR] [--skip-build | --defer-cleanroom] [--dry-run] [--threads N]
                [--only STEP,...] [--fit ID,...] [--seeds S,...]
    bysl ci-run --continue DIR [--parts DIR] [--defer-cleanroom] [--out DIR] [--threads N]
    bysl ci-run --clean DIR [--parts DIR] [--dry-run] [--threads N] [--only STEP,...]
                [--fit ID,...]

Steps, in order. The run stops at the first failed step; the steps after it are skipped
and the exit status is 1:
    deps, packages, tool-tests, unit-tests, tui-tests, wizard-tests, fits, build, report

    --out DIR           the folder of the installers (default: gh-ci-out in the repository)
    --skip-build        run the first six steps only (no build, no report)
    --defer-cleanroom   the build skips its clean room (bysl pkg --defer-cleanroom)
    --only STEP,...     run only these steps; deps and packages always run first
    --fit ID,...        run bysl fits run ID... (the fits step); with no --only, only
                        deps, packages and fits run, and no build
    --seeds S,...       with --fit: run the fits once for each seed, in the given order,
                        with BAYSOL_FIT_SEED set to that seed (1 to 40 non-negative
                        integers; duplicates allowed). A failed seed does not stop the
                        next one. The fits step prints a table and passes when one seed
                        passed.
    --clean DIR         the clean-room mode: packages, workload, cleanroom, marker
    --continue DIR      the second job of a build that stopped near the time limit of
                        its job: unpacks DIR/handover.tar.zst, then resumes the build
    --tools             the job of the Python tools and the squashfuse programs, beside the
                        build: runs deps and `bysl pkg --stage pytools`, then packs them
                        into `tools-pack.tar.zst` in --out
    --tools-from DIR    with --continue: first unpacks DIR/tools-pack.tar.zst over the build
    --parts DIR        with --continue: first adds the traces of the trace parts in DIR (one
                        `trace-part.tar.zst` for each of the parts) to the unpacked build.
                        A job with BAYSOL_TRACE_PART=<k>/<n> runs only its part of the trace
                        units and packs them into `trace-part.tar.zst` in --out.
                        With --clean: takes the workload project from the parts, and the
                        steps packages and workload do not run
    --dry-run           print the steps, run nothing
    --threads N         Julia threads (4, auto, 4,1); default one

The --clean mode finds the one installer of this system in DIR and runs its clean room
(bysl cleanroom --installer FILE). When every step before the marker passed, it writes
FILE.clean-ok: the system, the SHA-256 of the installer, the UTC time and the GitHub run
number (none outside GitHub). --clean is exclusive with --out, --skip-build and
--defer-cleanroom. In the --clean mode, --only, --fit and --seeds are checked and not used.
"""

"The step names that `--only` takes, in the order of the run. The fits step is `--fit`."
const STEP_NAMES = ("deps", "packages", "tool-tests", "unit-tests", "tui-tests",
    "wizard-tests", "build", "report")

"The steps that every selection runs, first."
const ALWAYS_STEPS = ("deps", "packages")

"A fit ID starts with a letter or a digit, then letters, digits, `-` and `_`."
const FIT_ID = r"^[A-Za-z0-9][A-Za-z0-9_-]*$"

"A seed is a non-negative integer of at most 18 digits (it fits an `Int`)."
const SEED = r"^[0-9]{1,18}$"

"The most seeds of one `--seeds` list (gh-ci checks the same limit)."
const MAX_SEEDS = 40

"The environment variable that sets the `rngSeed` of every fit of a seed run."
const SEED_ENV = "BAYSOL_FIT_SEED"

"""
    parse_only(text; who = WHO) -> Vector{String}

The step names of `--only` (`a,b`), in the order of the run, each one once. A name that is
not a step name fails with status 2 and the list of the step names.
"""
function parse_only(text::AbstractString; who = WHO)::Vector{String}
    names = split(text, ","; keepempty = true)
    for n in names
        n in STEP_NAMES || fail(
            who,
            "unknown step '$n' in --only; the steps are: " *
            join(STEP_NAMES, ", ") * " (use --fit for the fits)",
        )
    end
    return [s for s in STEP_NAMES if s in names]
end

"""
    parse_fit(text; who = WHO) -> Vector{String}

The fit IDs of `--fit` (`A,B`), in the given order, each one once. An ID is checked with
`FIT_ID` and may not contain `__` (the separator of the branch name). A bad ID fails with
status 2.
"""
function parse_fit(text::AbstractString; who = WHO)::Vector{String}
    ids = String[String(x) for x in split(text, ","; keepempty = true)]
    for id in ids
        occursin(FIT_ID, id) && !occursin("__", id) || fail(who,
            "bad fit ID '$id': use letters, digits, '-' and '_', start with a letter " *
            "or digit, and no '__'")
    end
    return unique(ids)
end

"""
    parse_seeds(text; who = WHO) -> Vector{Int}

The seeds of `--seeds` (`S1,S2,...`), in the given order. Duplicates stay, so a seed can run
twice. A seed that is not a non-negative integer of at most 18 digits, or a list of more
than `MAX_SEEDS` seeds, fails with status 2.
"""
function parse_seeds(text::AbstractString; who = WHO)::Vector{Int}
    parts = split(text, ","; keepempty = true)
    all(p -> occursin(SEED, p), parts) && length(parts) <= MAX_SEEDS || fail(who,
        "bad --seeds '$text': give 1 to $MAX_SEEDS non-negative integers, separated " *
        "by commas")
    return [parse(Int, p) for p in parts]
end

"""
    runs_build(only = nothing, fit = false) -> Bool

True when the run makes installers: every run, or a run with `build` in `only`. A run with
`fit` and no `build` makes none, so its clean jobs are not run.
"""
function runs_build(only::Union{Nothing,Vector{String}} = nothing, fit::Bool = false)::Bool
    only === nothing && return !fit
    return "build" in only
end

"The installer extension of a system: the file `bysl pkg` makes there."
function installer_extension(system::Symbol = Platform.os())
    system === :windows && return ".exe"
    system === :linux && return ".run"
    system === :macos && return ".dmg"
    return nothing
end

"""
One step of the run: `commands` run in order (a `bysl` command, or a program), `dir` is
the folder they run in (nothing: the tool's own). `kind` is `:commands`, `:report` (the
installers are listed), `:marker` (the marker of `file` is written) or `:seeds`. A
`:seeds` step runs all its commands but the
last one, then the last one once for each seed of `seeds`, each with `SEED_ENV` set.
"""
struct Step
    name::String
    commands::Vector{Vector{String}}
    dir::Union{Nothing,String}
    kind::Symbol
    file::String
    seeds::Vector{Int}
end

Step(name, commands, dir, kind::Symbol, file::AbstractString = "") =
    Step(name, commands, dir, kind, String(file), Int[])

"""
    selected(all_steps; only = nothing, fit = false) -> Vector{Step}

The steps of a run with the options `only` (the names, or nothing) and `fit`, in the order
of `all_steps`. With no option every step runs. Otherwise `deps` and `packages` run, then
the named steps and `fits` when `fit` is true. `build` brings `report` with it: that step
packs a build that stopped for the second job.
"""
function selected(all_steps::Vector{Step}; only::Union{Nothing,Vector{String}} = nothing,
    fit::Bool = false)::Vector{Step}
    only === nothing && !fit && return all_steps
    wanted = Set{String}(ALWAYS_STEPS)
    only === nothing || union!(wanted, only)
    fit && push!(wanted, "fits")
    "build" in wanted && push!(wanted, "report")
    chosen = [s for s in all_steps if s.name in wanted]
    all(s -> s.name in BUILD_STEPS, chosen) || return chosen
    return map(s -> s.name == "packages" ? without_commands(s) : s, chosen)
end

"The steps of a job that builds and runs no test: the build needs no installed projects."
const BUILD_STEPS = ("deps", "packages", "build", "report")

"""
    without_commands(s) -> Step

The step `s` with no command. The build installs the packages of its own projects in its
cold depot (`ensure_depot`), and the runner sets up the developer tool, so a job that only
builds needs none of the projects that the tests need (on a macOS runner they took 40 min).
"""
without_commands(s::Step) = Step(s.name, Vector{String}[], s.dir, s.kind, s.file, s.seeds)

"The Julia projects whose packages the steps need (folders under the repository)."
const PROJECTS = ((), ("dev",), ("test",), ("docs",), ("setup-wizard",), ("tui", "julia"))

"""
The Julia code that installs and precompiles the packages of a project. `Pkg.instantiate`
prints a failed precompile and still ends with status 0, and the build then runs for hours
before it fails. `Pkg.precompile()` throws when a package of the project fails.
"""
const INSTANTIATE_CODE = "using Pkg; Pkg.instantiate(); Pkg.precompile()"

"The command that instantiates the Julia project in the folder `parts` of the repository."
function instantiate_command(julia::AbstractString, parts...)::Vector{String}
    return String[String(julia), "--startup-file=no", "--project="*in_root(parts...),
        "-e", INSTANTIATE_CODE]
end

"""
    steps(system = Platform.os(); out, threads = nothing, julia = "julia", defer = false)
        -> Vector{Step}

The steps of the run on `system`, in order. A pure function: it runs nothing and reads no
environment. `threads` is the `--threads` value of the `bysl` steps (nothing: none given).
`defer` gives the build the `--defer-cleanroom` option. `fits` is the list of fit IDs of
the fits step; with no ID that step is not in the list. `seeds` (with `fits`) makes the
fits step a `:seeds` step: one fits run for each seed.
"""
function steps(system::Symbol = Platform.os(); out::AbstractString = "gh-ci-out",
    threads::Union{Nothing,AbstractString} = nothing, julia::AbstractString = "julia",
    defer::Bool = false, fits::Vector{String} = String[], seeds::Vector{Int} = Int[])
    npm = system === :windows ? "npm.cmd" : "npm"
    th = threads === nothing ? String[] : ["--threads", String(threads)]
    bysl(args...) = ["bysl", args..., th...]
    wizard = in_root("setup-wizard")
    base = ["--startup-file=no", "--project=" * wizard]
    build = defer ? ["--out", String(out), "--defer-cleanroom"] : ["--out", String(out)]
    fit =
        isempty(fits) ? Step[] :
        [
            Step(
                "fits",
                [
                    instantiate_command(julia, "test", "fitting_tests"),
                    bysl("fits", "run", fits...),
                ],
                nothing,
                isempty(seeds) ? :commands : :seeds,
                "",
                seeds,
            ),
        ]
    return [
        Step("deps", [bysl("deps", "--yes")], nothing, :commands),
        Step("packages", [instantiate_command(julia, p...) for p in PROJECTS], nothing,
            :commands),
        Step("tool-tests", [bysl("test")], nothing, :commands),
        Step("unit-tests", [bysl("unit")], nothing, :commands),
        Step("tui-tests", [[npm, "test"]], in_root("tui"), :commands),
        Step("wizard-tests",
            [
                String[String(julia), base..., "-e", INSTANTIATE_CODE],
                String[
                    String(julia),
                    base...,
                    in_root("setup-wizard", "test", "runtests.jl"),
                ],
            ], nothing, :commands),
        fit...,
        Step("build", [bysl("pkg", build...)], nothing, :commands),
        Step("report", Vector{String}[], nothing, :report),
    ]
end

"""
    tools_steps(; out, threads = nothing) -> Vector{Step}

The steps of the `--tools` job: the tools of the system, the stage `pytools` of the build
(it builds the squashfuse programs too, on Linux), and the pack. A pure function.
"""
function tools_steps(; out::AbstractString = "gh-ci-out",
    threads::Union{Nothing,AbstractString} = nothing)
    th = threads === nothing ? String[] : ["--threads", String(threads)]
    bysl(args...) = ["bysl", args..., th...]
    return [
        Step("deps", [bysl("deps", "--yes")], nothing, :commands),
        Step("tools", [bysl("pkg", "--stage", "pytools", "--out", String(out))], nothing,
            :commands),
        Step("pack", Vector{String}[], nothing, :tools),
    ]
end

"The project of `WORKLOAD` whose short fit the clean room runs."
const CLEAN_PROJECT = "SASDMJ9"

"""
    clean_steps(; installer, threads = nothing, julia = "julia", workload = nothing)
        -> Vector{Step}

The steps of the `--clean` mode for the installer file `installer`, in order. A pure
function: it runs nothing and reads no environment. The clean room of a GitHub runner
uses the runner target by itself (see `bysl cleanroom --help`). `workload` is a folder that
holds the exported project already (the build made it): the steps `packages` and
`workload`, which only make that project, are then not in the list.
"""
function clean_steps(; installer::AbstractString,
    threads::Union{Nothing,AbstractString} = nothing, julia::AbstractString = "julia",
    workload::Union{Nothing,AbstractString} = nothing)
    th = threads === nothing ? String[] : ["--threads", String(threads)]
    bysl(args...) = ["bysl", args..., th...]
    file = String(installer)
    made = something(workload, joinpath(dirname(file), "workload"))
    last_steps = [
        Step("cleanroom",
            [bysl("cleanroom", "--installer", file, "--workload", made)],
            nothing, :commands),
        Step("marker", Vector{String}[], nothing, :marker, file),
    ]
    workload === nothing || return last_steps
    # the clean room runs a short fit of one project, made here (export needs a fit)
    needed = (("dev",), ("test", "fitting_tests"))
    return [
        Step("packages", [instantiate_command(julia, p...) for p in needed], nothing,
            :commands),
        Step("workload",
            [bysl("fits", "run", CLEAN_PROJECT),
                ["bysl", "fits", "export", CLEAN_PROJECT, "--out", made]],
            nothing, :commands),
        last_steps...,
    ]
end

"The marker file of an installer: the installer name with `.clean-ok` added."
marker_path(installer::AbstractString)::String = String(installer) * ".clean-ok"

"The system label of a marker and of the installer names: `windows-x64`, `macos-arm64`."
function system_label(system::Symbol = Platform.os(), arch::Symbol = Platform.arch())
    a = arch === :aarch64 ? "arm64" : arch === :x86_64 ? "x64" : string(arch)
    return string(system, "-", a)
end

"""
    marker_text(; system, sha256, utc, run) -> String

The text of a marker file: one `key=value` line each for the system, the SHA-256 of the
installer, the UTC time and the run number. A pure function.
"""
function marker_text(; system::AbstractString, sha256::AbstractString,
    utc::AbstractString, run::AbstractString)::String
    return join(["system=$system", "sha256=$sha256", "utc=$utc", "run=$run"], "\n") * "\n"
end

"The SHA-256 of the file `path` as lowercase hex digits."
file_sha256(path::AbstractString)::String = open(io -> bytes2hex(sha256(io)), path, "r")

"The UTC time as `yyyy-mm-ddTHH:MM:SSZ`."
utc_stamp(t::DateTime = now(UTC))::String = Dates.format(t, "yyyy-mm-ddTHH:MM:SS") * "Z"

"""
    write_marker(installer, env; system, utc) -> String

Writes the marker file of `installer` next to it and returns its path. `env` gives the
`GITHUB_RUN_ID` (`none` when it is not set).
"""
function write_marker(installer::AbstractString, env::AbstractDict;
    system::AbstractString = system_label(), utc::AbstractString = utc_stamp())::String
    path = marker_path(installer)
    text = marker_text(; system, sha256 = file_sha256(installer), utc,
        run = get(env, "GITHUB_RUN_ID", "none"))
    write(path, text)
    return path
end

"The installer files of `system` in `out`, sorted by name (a file, not a folder)."
function installers(out::AbstractString, system::Symbol = Platform.os())
    ext = installer_extension(system)
    (ext === nothing || !isdir(out)) && return String[]
    names = sort(readdir(out))
    return [joinpath(out, n) for n in names if endswith(n, ext) && isfile(joinpath(out, n))]
end

"Prints one line per installer in `out`: its path and size in bytes. False when none."
function report(out::AbstractString, system::Symbol = Platform.os(); io::IO = stdout)::Bool
    files = installers(out, system)
    if isempty(files)
        println(io, "FAILED: no installer file of this system in ", out)
        return false
    end
    for f in files
        println(io, f, "  ", filesize(f), " bytes")
    end
    return true
end

"Runs one command of a step: a `bysl` tool in this process, a program with our terminal."
run_command(cmd::Vector{String}) = run_step(false, cmd)

"Writes the marker of `file` (the step's output line). False when it cannot be written."
function marker_step(file::AbstractString, env::AbstractDict)::Bool
    try
        println("marker: ", write_marker(file, env))
        return true
    catch e
        println("FAILED: marker: ", sprint(showerror, e))
        return false
    end
end

"The summary table of the run: one line per step."
function print_summary(results)
    println("\n=== summary")
    for (name, state, secs) in results
        quiet = state == "skipped"
        println("  ", rpad(name, 14), " ", rpad(state, 8), " ",
            quiet ? "" : fmt("%.1f", secs) * " s")
    end
end

"The lines that a dry run prints for `s`: each command; a seed run with its variable."
function dry_lines(s::Step)::Vector{String}
    s.kind === :seeds || return ["\$ " * join(c, " ") for c in s.commands]
    head = ["\$ " * join(c, " ") for c in s.commands[1:(end-1)]]
    seeded = ["\$ $SEED_ENV=$seed " * join(s.commands[end], " ") for seed in s.seeds]
    return vcat(head, seeded)
end

"""
    seed_table(rows) -> String

The table of a seed run: one line per seed, its result (`ok` or `FAILED`) and the seconds.
`rows` holds `(seed, passed, seconds)` tuples, in the order of the run.
"""
function seed_table(rows)::String
    lines = ["", "=== seed table", "  " * rpad("seed", 14) * rpad("result", 9) * "seconds"]
    for (seed, passed, secs) in rows
        push!(
            lines,
            "  " * rpad(string(seed), 14) * rpad(passed ? "ok" : "FAILED", 9) *
            fmt("%.1f", secs) * " s",
        )
    end
    return join(lines, "\n") * "\n"
end

"""
    run_seeds(step, runner; io = stdout) -> Bool

Runs the setup commands of a `:seeds` step (all but its last command) with
`runner`, then the last command once for each seed, with `SEED_ENV` set to that
seed for that command only. A failed seed does not stop the next one. Prints the
table after the last seed. True when the setup passed and at least one seed passed.
"""
function run_seeds(s::Step, runner; io::IO = stdout)::Bool
    all(runner, s.commands[1:(end-1)]) || return false
    rows = Tuple{Int,Bool,Float64}[]
    for seed in s.seeds
        t0 = time()
        scoped = merge(Common.EXTRA_ENV[], Dict(SEED_ENV => string(seed)))
        passed = Common.with(Common.EXTRA_ENV => scoped) do
            runner(s.commands[end])
        end
        push!(rows, (seed, passed, time() - t0))
    end
    print(io, seed_table(rows))
    return any(r -> r[2], rows)
end

"The line that names the machine: the CPU model, the CPU target and the threads."
machine_line(cpus = Sys.cpu_info())::String =
    "machine: " * strip(first(cpus).model) * " (" * Sys.CPU_NAME * ", " *
    string(length(cpus)) * " CPU threads)"

"""
    execute(all_steps, out, system; dry, env, runner) -> Int

Runs the steps in order, or prints them when `dry`. The run stops at the first failed step
(the rest show `skipped`). Returns the exit status: 0 only when no step failed. `runner`
runs one command (the default runs it, see `run_command`).
"""
function execute(all_steps::Vector{Step}, out::AbstractString, system::Symbol;
    dry::Bool = false, env::AbstractDict = ENV, runner = run_command)::Int
    if dry
        for s in all_steps
            println("\n=== ", s.name)
            s.kind === :report &&
                println("(list the installers of this system in ", out, ")")
            s.kind === :marker && println("(write ", marker_path(s.file), ")")
            for line in dry_lines(s)
                println(line)
            end
        end
        return 0
    end
    # the CPU of the runner: a fit near a pass limit can end otherwise on another CPU
    println(machine_line())
    results = Tuple{String,String,Float64}[]
    failed = false
    for s in all_steps
        if failed
            push!(results, (s.name, "skipped", 0.0))
            continue
        end
        println("\n=== ", s.name)
        t0 = time()
        ok = if s.kind === :tools
            pack_tools(out, env)
        elseif s.kind === :report
            # a build that stopped has no installer: pack it for the second job
            if !isfile(handover_marker(out))
                report(out, system)
            elseif PkgTool.trace_part(env) === nothing
                pack_handover(out, env)
            else
                pack_part(out; workload = PkgTool.part_projects(PkgTool.trace_part(env)))
            end
        elseif s.kind === :marker
            marker_step(s.file, env)
        elseif s.kind === :seeds
            Common.with(Common.CMD_DIR => s.dir) do
                run_seeds(s, runner)
            end
        else
            Common.with(Common.CMD_DIR => s.dir) do
                all(runner, s.commands)
            end
        end
        push!(results, (s.name, ok ? "ok" : "FAILED", time() - t0))
        failed = !ok
    end
    print_summary(results)
    println(failed ? "NOT passed: a step failed" : "every step passed")
    return failed ? 1 : 0
end

include("ci-handover.jl")

"`bysl ci-run`: the run; returns its exit status."
function run(argv::Vector{String})::Int
    if any(a -> a in ("--help", "-h"), argv)
        usage(USAGE)
        return 0
    end
    args =
        split_args(WHO,
            ["--out", "--clean", "--continue", "--parts", "--tools-from", "--only",
                "--fit", "--seeds"],
            ["--skip-build", "--defer-cleanroom", "--dry-run", "--tools"], argv)
    isempty(args.specs) || fail(WHO, "unexpected argument $(first(args.specs))")
    opts = Dict(args.opts)
    only = haskey(opts, "--only") ? parse_only(opts["--only"]) : nothing
    fit = haskey(opts, "--fit") ? parse_fit(opts["--fit"]) : String[]
    seeds = haskey(opts, "--seeds") ? parse_seeds(opts["--seeds"]) : Int[]
    threads = get(Common.EXTRA_ENV[], "JULIA_NUM_THREADS", nothing)
    dry = "--dry-run" in args.flags
    system = Platform.os()
    julia = dry ? "JULIA" : find_julia()
    if haskey(opts, "--clean")
        for flag in ("--skip-build", "--defer-cleanroom", "--out")
            flag in args.flags || haskey(opts, flag) || continue
            fail(WHO, "--clean is exclusive with $flag: the clean room needs no build")
        end
        dir = abspath(opts["--clean"])
        found = installers(dir, system)
        if !dry && length(found) != 1
            println("FAILED: need one installer of this system in ", dir, ", found ",
                length(found))
            return 1
        end
        file = dry && length(found) != 1 ? joinpath(dir, "<installer>") : Base.only(found)
        workload = nothing
        if haskey(opts, "--parts")
            workload = joinpath(part_work(dir), "workload")
            dry || overlay_parts(abspath(opts["--parts"]); base = dir) || return 1
            if !dry && !isdir(joinpath(workload, CLEAN_PROJECT))
                println("FAILED: no project ", CLEAN_PROJECT, " in the trace parts")
                return 1
            end
        end
        plan = clean_steps(; installer = file, threads, julia, workload)
        return execute(plan, dir, system; dry)
    end
    if "--skip-build" in args.flags && (only !== nothing || !isempty(fit))
        fail(WHO, "--skip-build is exclusive with --only and --fit")
    end
    isempty(seeds) || !isempty(fit) ||
        fail(WHO, "--seeds needs --fit (the seeds run the fits)")
    out = abspath(get(opts, "--out", in_root("gh-ci-out")))
    defer = "--defer-cleanroom" in args.flags
    if "--tools" in args.flags
        return execute(tools_steps(; out, threads), out, system; dry)
    end
    all_steps = steps(system; out, threads, julia, defer, fits = fit, seeds)
    all_steps = selected(all_steps; only, fit = !isempty(fit))
    haskey(opts, "--parts") && !haskey(opts, "--continue") &&
        fail(WHO, "--parts needs --continue or --clean")
    haskey(opts, "--tools-from") && !haskey(opts, "--continue") &&
        fail(WHO, "--tools-from needs --continue")
    if haskey(opts, "--continue")
        dry || unpack_handover(abspath(opts["--continue"]), ENV) || return 1
        dry || !haskey(opts, "--tools-from") ||
            unpack_tools(abspath(opts["--tools-from"]), ENV) || return 1
        dry || !haskey(opts, "--parts") ||
            overlay_parts(abspath(opts["--parts"])) || return 1
        return execute(continue_steps(all_steps), out, system; dry)
    end
    if "--skip-build" in args.flags
        all_steps = filter(s -> !(s.name in ("build", "report")), all_steps)
    end
    return execute(all_steps, out, system; dry)
end

end
