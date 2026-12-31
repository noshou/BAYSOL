# SPDX-License-Identifier: GPL-3.0-or-later

# The trace stage: the workload fits run at build time, on the built program's code.

"""
    workload_folder(work, given; ids = WORKLOAD) -> String

The workload folder: `bysl fits export` of the entries `ids` (default: every entry of
[`WORKLOAD`](@ref)). Only the projects that the folder lacks are exported. A project whose
fit did not run here cannot be exported: that is an error, so a build never goes on with a
part of the workload.
"""
function workload_folder(work, given; ids = WORKLOAD)
    given === nothing || return given
    dir = joinpath(work, "workload")
    missing_ids = [id for id in ids if !isdir(joinpath(dir, id))]
    isempty(missing_ids) ||
        need(
            run_step(
                false,
                ["bysl", "fits", "export", missing_ids..., "--out", dir,
                    "--from", joinpath(work, "trace", "results")],
            ),
            "export of the workload projects")
    return dir
end

"""
    app_modules() -> Set{String}

The names of the top-level modules the packaged program holds: `Base`, `Core` and every
package of the manifest of `tui/julia` (the app's own packages, their dependencies and the
standard libraries). A trace statement that names any other module (a test helper, JET, a
test-only package) cannot be compiled into `baysol`.

# Returns
The names, as a `Set{String}`.

# Exceptions
An error when `tui/julia/Manifest.toml` cannot be read.
"""
function app_modules()::Set{String}
    text = read(joinpath(Common.root(), "tui", "julia", "Manifest.toml"), String)
    names = [m.captures[1] for m in eachmatch(r"^\[\[deps\.([^\]]+)\]\]"m, text)]
    return Set(vcat(["Base", "Core"], names))
end

# `Char(0x67000000)` is how a trace file prints a `Char`. The constructor refuses it
# (`CodePointError`), but `reinterpret(Char, ...)` gives the same value. Every fit's Printf
# formats are written that way, so they are rewritten, not lost.
const _CHAR_LITERAL = r"\bChar\((0x[0-9a-fA-F]+)\)"

# The module a statement names: an identifier that starts with a capital letter and is
# followed by a dot, not itself part of a longer name (`Base.string`, `Printf.Spec`).
const _MODULE_NAME = r"(?<![\w.])([A-Z][A-Za-z0-9_]*)\."

"""
    merge_statements(lines; allowed = nothing) -> Vector{String}

The `precompile(...)` statements of the `--trace-compile` files (`lines`, all files
joined), first occurrence kept, in order. Statements that name code the packaged program
does not hold are dropped: `Main.`, `Test.`, `Dev.`, the test scripts' closures, and, when
`allowed` is a set of module names ([`app_modules`](@ref)), every module outside it (the
test helper modules of the unit suite, JET, Aqua and the like). A printed `Char(0x...)` is
rewritten to `reinterpret(Char, 0x...)` so that the statement can be evaluated.

# Returns
The statements, one `String` each.

# Exceptions
None.
"""
function merge_statements(lines; allowed = nothing)::Vector{String}
    seen = Set{String}()
    out = String[]
    for l in lines
        startswith(l, "precompile(") || continue
        occursin(r"\b(Main|Test|Dev|PkgTool)\.", l) && continue
        l = replace(l, _CHAR_LITERAL => s"reinterpret(Char, \1)")
        allowed === nothing ||
            all(m -> m.captures[1] in allowed, eachmatch(_MODULE_NAME, l)) || continue
        l in seen && continue
        push!(seen, l)
        push!(out, l)
    end
    return out
end

"The environment of every program the trace stage runs: the frozen Python and scaffold
tools, 4 threads. The interface's
runs read `BAYSOL_THREADS` (their launcher passes `--threads=auto,1` otherwise, which
overrides `JULIA_NUM_THREADS`): with 8 threads two of five of them hung for ever under
Rosetta 2, and the fits and command-line runs at 4 threads never did."
function trace_env(work)
    return Dict(
        "BAYSOL_PYTOOLS" => joinpath(work, "pytools", "baysol-pytools.dist",
            exe("baysol-pytools")),
        "JULIA_NUM_THREADS" => "4",
        "BAYSOL_THREADS" => "4", fit_env()...)
end

"Runs `cmd` with the environment `env`; true on status 0."
function run_env(cmd::Cmd, env)
    c = addenv(Cmd(cmd; dir = Common.root(), ignorestatus = true), env...)
    # a step past its time, or silent with no CPU, is ended by PID and fails (see `watched`)
    return watched(; name = current_step(), limit_min = step_timeout_min(),
        hang_minutes = hang_min()) do
        # without `io`, a process that is not waited for writes to devnull
        success(spawn_active(c; io = stdout))
    end
end

"""
    unpack_references(project) -> Int

Unpacks `<project>/reference-fit.7z` (what `bysl fits export` writes and the interface
reads) into `<project>/reference-fit/`, the folder the command line (`baysol run`) and
`runProject` read, so a traced run takes the reference path a user's run takes. A project
that has the folder, or no archive, is left alone.

# Returns
The number of files unpacked.

# Exceptions
A `ToolError` when no 7-Zip is found or the archive does not unpack.
"""
function unpack_references(project)::Int
    archive = joinpath(project, "reference-fit.7z")
    target = joinpath(project, "reference-fit")
    (isfile(archive) && !isdir(target)) || return 0
    sevenzip = find_7z()
    need(sevenzip !== nothing, "no 7-Zip found to unpack $archive")
    need(rc(`$sevenzip x -y -o$target $archive`), "unpacking $archive")
    return length(readdir(target))
end

"""
    check_no_skipped_reference(name)

Fails the build when the log of the step `name` says a reference fit was skipped: the
workload exists to compile that code, so a skip means it was not exercised.

# Exceptions
A `ToolError` naming the step, when its log has a "reference fit was skipped" line.
"""
function check_no_skipped_reference(name)
    path = step_log(name)
    isfile(path) || return nothing
    occursin("reference fit was skipped", read(path, String)) &&
        throw(ToolError("$WHO: $name skipped its reference fit (see $path)", 1))
    return nothing
end

"""
    trace_output_variants(work, dir, julia, env)

Fits a copy of the first `WORKLOAD` entry (under `<dir>/projects/outputs`), with a second
model so that the comparison is drawn, five times with other settings (`OUTPUT_DRIVER`),
under `--trace-compile`; the trace is `<dir>/outputs/outputs.jl`, and `outputs.done` marks
the step as finished. The rendered variants need `lualatex` and `pdftocairo`; without
them the figures are written as `.tex` only. A failed driver is reported and does not stop
the build.
"""
function trace_output_variants(work, dir, julia, env)
    out = mkpath(joinpath(dir, "outputs"))
    isfile(joinpath(out, "outputs.done")) && return nothing
    project = joinpath(mkpath(joinpath(dir, "projects")), "outputs")
    rm(project; recursive = true, force = true)
    id = first(WORKLOAD)
    cp(joinpath(workload_folder(work, nothing; ids = [id]), id), project)
    unpack_references(project)
    models = joinpath(project, "models")
    first_model = joinpath(models, only(filter(endswith(".pdb"), readdir(models))))
    cp(first_model, replace(first_model, r"\.pdb$" => "-2.pdb"))
    driver = joinpath(work, "output-driver.jl")
    write(driver, OUTPUT_DRIVER)
    compile =
        Platform.which("lualatex") !== nothing && Platform.which("pdftocairo") !== nothing
    label = "output variants $(first(WORKLOAD)) (rendered: $compile)"
    ok = step(label,
        () -> run_env(
            `$julia --startup-file=no --threads=4
            --trace-compile=$(joinpath(out, "outputs.jl"))
            --project=$(joinpath(Common.root(), "tui", "julia")) $driver $project 20
            $compile`,
            env))
    # a failed variant run is a build error, and a rerun must not skip it as done
    ok || throw(ToolError("$WHO: the output variants failed (see $(step_log(label)))", 1))
    check_no_skipped_reference(label)
    write(joinpath(out, "outputs.done"), "")
    return nothing
end

"""
    trace_project_runs(work, dir, julia, env)

Runs every project of [`WORKLOAD`](@ref) twice for real, each on its own copy under
`<dir>/projects`, one program at a time: through the command line (`runProjectCli`, what
`baysol run` calls) and through the code of the interface (`test/support/trace-run.ts`,
which starts the run as the run screen does, with `BAYSOL_TRACE_COMPILE` set so the Julia
child writes its trace). The traces go to `<dir>/runs`. `<name>.done` marks a run that
passed, so an interrupted build resumes at the run it was in and runs a failed one again.
Before each run the build checks the deadline of the job ([`time_for`](@ref)); a run that
does not fit ends the loop, and the stage stops for a second job. Returns the names of the
runs that failed.
"""
function trace_project_runs(work, dir, julia, env; mine = _ -> true)
    root = Common.root()
    runs = mkpath(joinpath(dir, "runs"))
    projects = mkpath(joinpath(dir, "projects"))
    node = Platform.which("node")
    need(node !== nothing, "node is needed to run the interface's run code")
    app = joinpath(root, "tui", "julia")
    cli = "using BAYSOLRun; exit(BAYSOLRun.runProjectCli(ARGS; io = stderr))"
    failed = String[]
    for id in WORKLOAD, how in ("cli", "tui")
        name = "$id-$how"
        mine("$how run $id") || continue
        isfile(joinpath(runs, name * ".done")) && continue
        time_for("trace-run", "$how run $id") || break
        copy = joinpath(projects, name)
        rm(copy; recursive = true, force = true)
        # made when a run needs it: a job that merges the traces of the others has no fits
        cp(joinpath(workload_folder(work, nothing; ids = [id]), id), copy)
        how == "cli" && unpack_references(copy)  # the interface reads the archive itself
        ok = step("$how run $id",
            () -> if how == "cli"
                run_env(
                    `$julia --startup-file=no $(fit_flags()) --threads=4
                    --trace-compile=$(joinpath(runs, name * ".jl")) --project=$app -e $cli
                    $copy --temperature 20`, env)
            else
                driver = joinpath(root, "tui", "test", "support", "trace-run.ts")
                run_env(`$node --import tsx $driver $copy 20`,
                    merge(
                        env,
                        Dict("BAYSOL_TRACE_COMPILE" => runs,
                            "BAYSOL_JULIA_TARGET" => join(fit_flags()[2:end])),
                    ))
            end)
        check_no_skipped_reference("$how run $id")
        ok ? write(joinpath(runs, name * ".done"), "") : push!(failed, "$how run $id")
    end
    return failed
end

"The `WORKLOAD` project whose curve and buffer the scaffold run takes (DNA)."
const SCAFFOLD_TRACE_PROJECT = "SASDAN8"

"""
    trace_scaffold_run(work, dir, julia, env) -> Vector{String}

Runs one scaffold model through the command line under `--trace-compile`: an oxDNA input of
two frames (`test/fixtures/scaffold/`, one configuration twice) in place of the models of
[`SCAFFOLD_TRACE_PROJECT`](@ref). The trace goes to `<dir>/runs/scaffold.jl`, and
`scaffold.done` marks a run that passed.

# Returns
The name of the run when it failed, else nothing in the vector.

# Exceptions
A `ToolError` when the project does not unpack; file errors.
"""
function trace_scaffold_run(work, dir, julia, env; mine = _ -> true)::Vector{String}
    runs = mkpath(joinpath(dir, "runs"))
    mine("scaffold run") || return String[]
    isfile(joinpath(runs, "scaffold.done")) && return String[]
    time_for("trace-run", "scaffold run") || return String[]
    project = joinpath(mkpath(joinpath(dir, "projects")), "scaffold")
    rm(project; recursive = true, force = true)
    id = SCAFFOLD_TRACE_PROJECT
    cp(joinpath(workload_folder(work, nothing; ids = [id]), id), project)
    unpack_references(project)
    models = joinpath(project, "models")
    rm(models; recursive = true, force = true)
    mkpath(models)
    fixtures = joinpath(Common.root(), "test", "fixtures", "scaffold")
    frame = read(joinpath(fixtures, "ring.dat"), String)
    write(joinpath(models, "ring.dat"), frame * frame)
    cp(joinpath(fixtures, "ring.top"), joinpath(models, "ring.top"))
    app = joinpath(Common.root(), "tui", "julia")
    cli = "using BAYSOLRun; exit(BAYSOLRun.runProjectCli(ARGS; io = stderr))"
    ok = step("scaffold run",
        () -> run_env(
            `$julia --startup-file=no $(fit_flags()) --threads=4
            --trace-compile=$(joinpath(runs, "scaffold.jl")) --project=$app -e $cli
            $project --temperature 20`, env))
    ok || return ["scaffold run"]
    write(joinpath(runs, "scaffold.done"), "")
    return String[]
end

"""
    trace_scaffold_formats(dir, julia, env; mine = _ -> true) -> Vector{String}

Runs the scaffold test file `test/unit-tests/units/test-scaffold-real.jl` with the frozen
tools (`env`, which sets `BAYSOL_PYTOOLS`): every format of the scaffold chain on a real
file, through the app project (`tui/julia`). It has no `--trace-compile`. The
`scaffold-formats.done` marker in `<dir>/runs` marks a test that passed.

# Returns
The name of the unit when it failed, else nothing in the vector.

# Exceptions
File errors.
"""
function trace_scaffold_formats(dir, julia, env; mine = _ -> true)::Vector{String}
    runs = mkpath(joinpath(dir, "runs"))
    mine("scaffold formats") || return String[]
    isfile(joinpath(runs, "scaffold-formats.done")) && return String[]
    time_for("trace-run", "scaffold formats") || return String[]
    root = Common.root()
    test = joinpath(root, "test", "unit-tests", "units", "test-scaffold-real.jl")
    app = joinpath(root, "tui", "julia")
    ok = step("scaffold formats",
        () -> run_env(`$julia --startup-file=no --project=$app $test`, env))
    ok || return ["scaffold formats"]
    write(joinpath(runs, "scaffold-formats.done"), "")
    return String[]
end

"The variable that gives a CI job its part of the trace units: `<k>/<n>`."
const PART_ENV = "BAYSOL_TRACE_PART"

"The number of parts of the trace units in a CI build (the matrix of `system.yml`)."
const TRACE_PARTS = 4

"""
    trace_part(env = ENV) -> Union{Nothing,Tuple{Int,Int}}

The part `(k, n)` of this run in the trace units, from `BAYSOL_TRACE_PART` (`2/4`: the
second of four), or `nothing` when the variable is not set: the run does every unit and
merges. A CI job of a part runs only its units, writes no merge and stops after the stage
([`part_owner`](@ref)).

# Exceptions
A `ToolError` for a text that is not `<k>/<n>` with `1 ≤ k ≤ n`.
"""
function trace_part(env::AbstractDict = ENV)::Union{Nothing,Tuple{Int,Int}}
    text = get(env, PART_ENV, "")
    isempty(text) && return nothing
    m = match(r"^([1-9][0-9]*)/([1-9][0-9]*)$", text)
    m === nothing && throw(ToolError("$WHO: $PART_ENV is `<k>/<n>`, not `$text`", 2))
    k, n = parse(Int, m[1]), parse(Int, m[2])
    k <= n || throw(ToolError("$WHO: $PART_ENV has k above n: `$text`", 2))
    return (k, n)
end

"The systems of the columns of [`UNIT_SECONDS`](@ref), as `(system, arm64)`."
const UNIT_SYSTEMS = ((:linux, false), (:linux, true), (:windows, false),
    (:macos, false), (:macos, true))

"""
The seconds of the slow trace units on each system (columns: [`UNIT_SYSTEMS`](@ref)), from
the job logs of run 193 (macos-arm64: the build LOG of 0.7.0). They set only how the units
are shared, never what runs. The systems differ much: `fit SASDVA2` takes 4 min on Linux
and 69 min on macos-x64. A fit of `TRACE_FITS` takes 40 s, a synthetic fit 10 s and every
other unit 60 s unless its name is here.
"""
const UNIT_SECONDS = Dict(
    "fit SASDAN8" => (85, 105, 35, 140, 20),
    "fit SASDVA2" => (270, 165, 270, 4160, 1040),
    "fit SASDMC6" => (660, 315, 245, 965, 380),
    "fit SASDUX3" => (780, 535, 680, 1435, 720),
    "fit SASDX52" => (90, 75, 40, 125, 75),
    "fit SASDP74" => (195, 195, 115, 325, 80),
    "fit SASDAP8" => (35, 125, 350, 40, 20),
    "fit SASDT65" => (300, 280, 270, 385, 240),
    "fit SASDTV4" => (1110, 755, 370, 1780, 980),
    "fit SASDCE8" => (320, 260, 335, 665, 225),
    "tui test cli.test.jl" => (70, 90, 65, 120, 60),
    "tui test run-project.test.jl" => (170, 180, 155, 255, 130),
    "cli run SASDAN8" => (115, 70, 100, 190, 40),
    "tui run SASDAN8" => (115, 65, 95, 210, 45),
    "cli run SASDVA2" => (800, 990, 3110, 620, 690),
    "tui run SASDVA2" => (770, 1070, 3020, 825, 890),
    "cli run SASDMC6" => (85, 330, 315, 150, 70),
    "tui run SASDMC6" => (85, 455, 430, 135, 60),
    "scaffold run" => (190, 130, 140, 230, 115),
    "output variants" => (75, 75, 75, 125, 55),
)

"The expected seconds of the unit `name` on the system `sys`, or `default`."
function unit_seconds(name::AbstractString, default::Real, sys)::Float64
    i = findfirst(==(sys), UNIT_SYSTEMS)
    (i === nothing || !haskey(UNIT_SECONDS, name)) && return Float64(default)
    return Float64(UNIT_SECONDS[name][i])
end

"""
    trace_units(root = Common.root(); sys) -> Vector{Tuple{String,Float64}}

The units of the trace stage with their expected seconds: every fit (`fit <ID>`), every TUI
test (`tui test <file>`), every project run (`cli run <ID>`, `tui run <ID>`), the scaffold
run, the scaffold formats (`scaffold formats`, 300 s unless [`UNIT_SECONDS`](@ref) has it)
and the output variants. The names are those of the build steps.
"""
function trace_units(root::AbstractString = Common.root();
    sys = (Platform.os(), Platform.isarm64()))::Vector{Tuple{String,Float64}}
    units = Tuple{String,Float64}[]
    add(name, default) = push!(units, (name, unit_seconds(name, default, sys)))
    for id in vcat(TRACE_FITS, Common.synthetic_ids())
        add("fit $id", id in TRACE_FITS ? 40 : 10)
    end
    for f in sort(filter(endswith(".test.jl"), readdir(joinpath(root, "tui", "test"))))
        add("tui test $f", 60)
    end
    for id in WORKLOAD, how in ("cli", "tui")
        add("$how run $id", 60)
    end
    add("scaffold run", 60)
    add("scaffold formats", 300)
    add("output variants", 60)
    return units
end

"""
    unit_need(name) -> Union{Nothing,String}

The fit whose exported project the unit `name` copies (`fit SASDVA2` for `cli run
SASDVA2`), or `nothing`. The fit runs in the same job before the unit.
"""
function unit_need(name::AbstractString)::Union{Nothing,String}
    m = match(r"^(?:cli|tui) run (\S+)$", name)
    m === nothing || return "fit $(m[1])"
    name == "scaffold run" && return "fit $SCAFFOLD_TRACE_PROJECT"
    name == "output variants" && return "fit $(first(WORKLOAD))"
    return nothing
end

"""
    split_units(units, n) -> Dict{String,Int}

The number (1 to `n`) of the part of each unit: the slowest unit first, each to the part
that ends first with it (a tie goes to the lower number), so the same input gives the same
parts in every job. A unit that needs the project of a fit ([`unit_need`](@ref)) brings
the seconds of that fit into a part that does not have it. Such a fit belongs to the first
part that needs it.
"""
function split_units(units::AbstractVector{<:Tuple}, n::Integer)::Dict{String,Int}
    seconds = Dict{String,Float64}(units)
    needed = Set(f for f in (unit_need(u[1]) for u in units) if f !== nothing)
    load = zeros(Float64, n)
    fits = [Set{String}() for _ in 1:n]
    owner = Dict{String,Int}()
    need_seconds(name) = get(seconds, something(unit_need(name), ""), 0.0)
    with(name, k) =
        load[k] + seconds[name] +
        (something(unit_need(name), "") in fits[k] ? 0.0 : need_seconds(name))
    others = [u[1] for u in units if !(u[1] in needed)]
    for name in sort(others; by = x -> (-seconds[x] - need_seconds(x), x))
        ends = [with(name, k) for k in 1:n]
        k = argmin(ends)
        owner[name] = k
        load[k] = ends[k]
        fit = unit_need(name)
        fit === nothing || push!(fits[k], fit)
    end
    for name in sort([u[1] for u in units if u[1] in needed])
        k = findfirst(f -> name in f, fits)
        if k === nothing
            k = argmin(load)
            load[k] += seconds[name]
        end
        owner[name] = k
    end
    return owner
end

"""
    part_owner(part; units = trace_units()) -> Function

`name -> Bool`: whether the unit `name` is in the part `part` (`nothing`: every unit is).
A name that is not a unit is an error, so a unit that is renamed cannot get lost. A fit of
`WORKLOAD` is also in each part that has a run of its project ([`unit_need`](@ref)): its
workbook makes the project folder that the run copies (`workload_folder`).
"""
function part_owner(part; units = trace_units())
    part === nothing && return _ -> true
    owner = split_units(units, part[2])
    needed = Set(unit_need(name) for (name, k) in owner if k == part[1])
    return name ->
        name in needed ||
        get(owner, name) do
            throw(ArgumentError("$WHO: $name is not a trace unit"))
        end == part[1]
end

"""
    part_projects(part; units = trace_units()) -> Vector{String}

The projects of `WORKLOAD` that the part `part` gives to the next job: those whose fit
belongs to it in [`split_units`](@ref), so each project comes from exactly one part.
`nothing` (no part) gives every project.
"""
function part_projects(part; units = trace_units())::Vector{String}
    part === nothing && return copy(WORKLOAD)
    owner = split_units(units, part[2])
    return [id for id in WORKLOAD if owner["fit $id"] == part[1]]
end

"""
    fit_pending(fits, results, id) -> Bool

Whether the trace fit `id` has to run: it has no `<ID>.done` marker in `fits`, or it has
one but no workbook (`*.xlsx`) in a folder named `id` below `results` (a marker left by an
interrupted or failed run, or a scratch folder that lost its results). A fit with a
`<ID>.part` marker ran in another job ([`trace_part`](@ref)): its trace came with the
marker, its workbook did not, and it does not run again.
"""
function fit_pending(
    fits::AbstractString,
    results::AbstractString,
    id::AbstractString,
)::Bool
    isfile(joinpath(fits, id * ".done")) || return true
    isfile(joinpath(fits, id * ".part")) && return false
    for (d, _, fs) in walkdir(results)
        basename(d) == id && any(endswith(".xlsx"), fs) && return false
    end
    return true
end

"""
Stage `trace`: runs everything once with `--trace-compile` (one file per program under
`<work>/trace`), in this order, one program at a time: the fits of `TRACE_FITS` and every
synthetic fit (`bysl fits run --scratch <work>/trace/results`, so their workbooks, LOGs
and plots land in the scratch folder and the repository's stay untouched), the Julia tests
of the TUI, then every project of `WORKLOAD` once through the command line and once
through the interface's run code (`trace_project_runs`), a scaffold model
(`trace_scaffold_run`), the scaffold test with the frozen tools (`trace_scaffold_formats`),
and the output variants (`trace_output_variants`). A fit that fails
is reported and does not stop the stage, but the stage ends in an error after everything
ran unless every failed fit ended with a saturated c1 ([`trace_failures`](@ref), a
warning). A TUI test or a project run that fails also ends the stage in an error. A fit
that finished before an interruption (its `<ID>.done` marker) is not run again. The merged
statements are `<work>/statements.jl` (`merge_statements`, restricted to `app_modules`).
With `BAYSOL_TRACE_PART=<k>/<n>` ([`trace_part`](@ref)) only the units of part `k` run
(`split_units`); the stage writes no merge and stops before the next one, with the marker of
a handover. The job that continues the build gets the traces and markers of every part
(`<ID>.part` for a fit), runs the stage again, finds every unit done, and merges.
"""
function stage_trace(work)
    root = Common.root()
    julia = find_julia()
    env = trace_env(work)
    need(isfile(env["BAYSOL_PYTOOLS"]), "the trace stage needs the pytools stage first")
    dir = mkpath(joinpath(work, "trace"))
    fits = mkpath(joinpath(dir, "fits"))
    # Workbooks, run logs and plots of the fits go here, not in the repository. The folder
    # goes with the scratch folder (kept by `--keep-work`).
    results = mkpath(joinpath(dir, "results"))
    # One fit at a time. `<ID>.done` marks a fit that ended, well or not, so an interrupted
    # build resumes at the fit it was in, and its partial trace is overwritten.
    part = trace_part()
    mine = part_owner(part)
    pending = filter(id -> mine("fit $id") && fit_pending(fits, results, id),
        vcat(TRACE_FITS, Common.synthetic_ids()))
    note("  trace: $(length(pending)) fits to run")
    failed = String[]
    saturated = Dict{String,String}()
    for id in pending
        time_for("fit", "fit $id") || return true    # not done: no finish
        ok = step("fit $id",
            () -> watched(; name = "fit $id", limit_min = fit_timeout_min(),
                hang_minutes = hang_min()) do
                withenv(env...) do
                    Common.run_step(
                        false,
                        ["bysl", "fits", "run", id, "--trace-compile", fits,
                            "--scratch", results, "--threads", "4"],
                    )
                end
            end)
        # Only a fit that passed is done. A resume runs a failed one again.
        ok && write(joinpath(fits, id * ".done"), "")
        ok && part !== nothing && write(joinpath(fits, id * ".part"), "")
        if !ok
            push!(failed, id)
            # A saturated c1 is deterministic (the same seed saturates again): done.
            c1 = c1_saturated(step_log("fit $id"))
            if c1 !== nothing
                saturated[id] = c1
                write(joinpath(fits, id * ".done"), "")
                part === nothing || write(joinpath(fits, id * ".part"), "")
            end
        end
    end
    time_for("trace-step", "trace-tests") || return true
    tests = joinpath(dir, "tests")
    mkpath(tests)
    broken = String[]
    for f in sort(filter(endswith(".test.jl"), readdir(joinpath(root, "tui", "test"))))
        out = joinpath(tests, "tui-" * f)
        mine("tui test $f") || continue
        isfile(out) && continue
        ok = step("tui test $f",
            () -> run_env(`$julia --startup-file=no --trace-compile=$out
                --project=$(joinpath(root, "test")) $(joinpath(root, "tui", "test", f))`,
                env))
        # the trace is the marker of a done test: a failed one has none
        ok || (rm(out; force = true); push!(broken, "tui test $f"))
    end
    time_for("trace-step", "trace-projects") || return true
    append!(broken, trace_project_runs(work, dir, julia, env; mine))
    append!(broken, trace_scaffold_run(work, dir, julia, env; mine))
    append!(broken, trace_scaffold_formats(dir, julia, env; mine))
    # a run that did not fit before the deadline stops the stage here, for a second job
    isempty(HANDED_OVER[]) || return true
    time_for("trace-step", "trace-variants") || return true
    mine("output variants") && trace_output_variants(work, dir, julia, env)
    if part === nothing
        lines = String[]
        for (d, _, fs) in walkdir(dir), f in fs
            endswith(f, ".jl") && append!(lines, eachline(joinpath(d, f)))
        end
        extra = joinpath(Common.root(), "tui", "julia", "app", "extra-statements.txt")
        append!(lines, eachline(extra))
        statements = merge_statements(lines; allowed = app_modules())
        write(joinpath(work, "statements.jl"), join(statements, "\n") * "\n")
        note("  trace: $(length(statements)) merged statements")
    end
    fatal, warned = trace_failures(failed; saturated = collect(keys(saturated)))
    for id in warned
        haskey(saturated, id) && note(
            "  trace: WARNING, $id ended with c1 saturated (C1SaturatedError, c1 = " *
            "$(saturated[id])): the model is not to be trusted, the build goes on";
            terminal = true)
    end
    if !isempty(fatal)
        # the partial work is kept: a resume reruns only the fits without a marker
        throw(
            ToolError(
                "$WHO: trace fits failed: " * join(fatal, ", ") * " (logs: " *
                join([step_log("fit $id") for id in fatal], ", ") * ")", 1),
        )
    end
    isempty(broken) || throw(
        ToolError(
            "$WHO: trace runs failed: " * join(broken, ", ") * " (logs: " *
            join(step_log.(broken), ", ") * ")", 1),
    )
    if part !== nothing    # a job of a part: no merge, no `trace.done`; the next job merges
        # the exported projects of the part go to the next job (the stage `julia` compiles
        # from all of them, and that job has no fit results to export them from)
        workload_folder(work, nothing; ids = part_projects(part))
        HANDED_OVER[] = "trace part $(part[1])/$(part[2])"
        return true
    end
    finish(work, "trace")
end
