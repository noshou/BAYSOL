# SPDX-License-Identifier: GPL-3.0-or-later

# the fits subcommands run, list and diagnose (modules Fit, Diagnose, List)

module Fit

using ...Common
using ...Fixtures
using Base.ScopedValues: with

const WHO = "bysl fits run"

const USAGE = """
Runs the fitting tests (test/fitting_tests/<ID>/) and what follows them.

    bysl fits run [ID ...] [options]

    ID          fitting-test folders (default: all of them), or synthetic entries
                (SYN-*, run only: no --report, --table or --fixme)
    --no-fit    skip the fits
    --report    then print the Results-table rows of the fits
    --table     then rewrite the Results table of the README
    --fixme     then run the sampler diagnostics (`fits diagnose --report`)
    --trace-compile DIR
                run each fit with Julia's --trace-compile=DIR/<ID>.jl (one file per fit:
                the flag truncates its file at the start of every process)
    --scratch DIR
                run a copy of each entry under DIR (the script, `common.jl` and a link to
                `test/fixtures`), so that the workbook, the run log and the plots of the
                fit land in DIR and the tracked files of the repository stay as they are
    --threads N Julia threads (4, auto, 4,1); default one
    --keep-fixtures
                keep the unpacked fixtures of each fit (default: removed after the fit)
    --dry-run   print the commands, run nothing

Before each fit its fixtures are unpacked (`bysl fixtures unpack`, outside the fit's timing;
\$BAYSOL_FIXTURES tells the script where; SYN-* entries use the `synthetic` set and
\$BAYSOL_FIXTURES_SYNTHETIC) and afterwards the copy is removed.

A failing step does not stop the others; the exit status is 1 if any failed.

A fit that seems stuck (far past its time in the entry's LOG, one thread busy, no output)
or does not converge: stop it and try a new seed, `runModel(...; rngSeed = 1)` in a copy
of the script (the default seed is 0). A few entries are seed-sensitive (SASDP74, SASDVQ8,
SASDAP8); the retry ladder only helps within a seed.
"""

const FLAG_NAMES = [
    "--no-fit", "--report",
    "--table", "--fixme",
    "--keep-fixtures", "--dry-run"]

# The options that take a value.
const VALUED = ["--trace-compile", "--scratch"]

# The command that runs another tool of this package by its task name: `bysl <task> args`.
tool(task, args...) = vcat(["bysl", task], collect(String, args))

"""
    mirror_entry(id, scratch) -> String

Copies the entry `id` (a fitting test or a `SYN-*` entry) into `scratch` with the layout
the scripts rely on (`test/fitting_tests/<id>/` or `test/synthetic_tests/<id>/`,
`test/fitting_tests/common.jl`, `test/fixtures`) and returns the path of the copied script.
What an earlier fit wrote (`plots/`, `.xlsx` workbooks, `.LOG` files) is not copied; the
fixtures folder is symlinked, and copied only where a link cannot be made.

# Returns
The script's path in `scratch`.

# Exceptions
`ToolError` when the entry has no script.
"""
function mirror_entry(id, scratch)
    script = script_of(id)
    tree = id in synthetic_ids() ? SYNTHETIC_DIR : FIT_DIR
    dest = mkpath(joinpath(scratch, tree, id))
    for f in readdir(dirname(script))
        src = joinpath(dirname(script), f)
        (f == "plots" || endswith(f, ".xlsx") || endswith(f, ".LOG")) && continue
        cp(src, joinpath(dest, f); force = true)
    end
    mkpath(joinpath(scratch, FIT_DIR))
    cp(in_root(FIT_DIR, "common.jl"), joinpath(scratch, FIT_DIR, "common.jl"); force = true)
    fixtures = joinpath(scratch, "test", "fixtures")
    if !ispath(fixtures)
        try
            symlink(in_root("test", "fixtures"), fixtures)
        catch
            cp(in_root("test", "fixtures"), fixtures)
        end
    end
    return joinpath(dest, basename(script))
end

# The steps to run, in order, as (label, failure name, command, fixture id or nothing).
function steps(flag, selected, requested, julia, trace, scratch = nothing)
    out = Tuple{String,String,Vector{String},Union{Nothing,String}}[]
    # 1. the fits: one Julia process per fitting test, in the fitting-test project
    if !flag("--no-fit")
        for id in selected
            push!(
                out,
                (
                    "fit: $id",
                    "fit $id",
                    # the script runs through `BAYSOL.Pipeline._runLogged`, so a failure
                    # still writes its section of the run log
                    vcat([julia, "--startup-file=no"], fit_flags(),
                        trace === nothing ? String[] :
                        ["--trace-compile=" * joinpath(trace, id * ".jl")],
                        ["--project=" * in_root(FIT_DIR), "-e",
                            "using BAYSOL; BAYSOL.Pipeline._runLogged(ARGS[1])",
                            scratch === nothing ? script_of(id) : mirror_entry(id, scratch),
                        ]),
                    id,
                ),
            )
        end
    end
    # 2. the report: the Results-table rows of the selected fits
    flag("--report") &&
        push!(out, ("report", "report", tool("results", "table", requested...), nothing))
    # 3. the Results table of the fitting tests' README
    flag("--table") &&
        push!(out, ("table", "table", tool("results", "table", "--update"), nothing))
    # 4. the diagnostics
    flag("--fixme") && push!(
        out,
        ("diagnostics", "diagnostics",
            tool("fits", "diagnose", "--report", specs_of(selected)...), nothing),
    )
    return out
end

"""
Runs `f()` (a fit) with the fixtures of `id` unpacked and `BAYSOL_FIXTURES` exported to the
programs it starts. The unpacking happens before `f` is called, so the fit's own clock
does not include it; the copy is removed afterwards, also when the fit failed, unless
`keep`. A failed unpacking counts as a failed fit.
"""
function fit_with_fixtures(f, id, dry, keep)::Bool
    set = startswith(id, "SYN-") ? "synthetic" : "experiments"
    root = Fixtures.FixtureStore.tmp_root(set)
    var = Fixtures.FixtureStore.env_var(set)
    if dry
        println("\$ bysl fixtures unpack ", id, " --set ", set, "   (", var, "=", root, ")")
        return f()
    end
    fresh = false
    try
        _, fresh = Fixtures.fixture_dir(id; set)
    catch err
        err isa ToolError || rethrow()
        println(stderr, err.message)
        return false
    end
    try
        return with(
            Common.EXTRA_ENV => merge(Common.EXTRA_ENV[], Dict(var => root)),
        ) do
            f()
        end
    finally
        fresh && !keep && Fixtures.FixtureStore.release(id; set, root)
    end
end

"The tool's main program for the argument list `argv`; returns the exit status."
function run(argv::Vector{String})::Int
    if any(a -> a in ("--help", "-h"), argv)
        usage(USAGE)
        return 0
    end
    (; opts, flags, specs) = split_args(WHO, VALUED, FLAG_NAMES, argv; word = "one of")
    flag(f) = f in flags
    trace =
        haskey(Dict(opts), "--trace-compile") ?
        abspath(Dict(opts)["--trace-compile"]) : nothing
    # every folder asked for must exist; none asked for means all of them
    synthetic = filter(in(synthetic_ids()), specs)
    check_folders(WHO, filter(!in(synthetic), specs), false)
    isempty(synthetic) || !any(flag, ("--report", "--table", "--fixme")) ||
        fail(
            WHO,
            "synthetic entries ($(join(synthetic, ", "))) only run: no --report, " *
            "--table or --fixme",
        )
    selected = isempty(specs) ? ids() : specs
    julia = find_julia()
    dry = flag("--dry-run")
    trace === nothing || dry || mkpath(trace)
    # a failing step does not stop the others
    failed = String[]
    keep = flag("--keep-fixtures")
    scratch = haskey(Dict(opts), "--scratch") ? abspath(Dict(opts)["--scratch"]) : nothing
    for (label, failure, cmd, id) in steps(flag, selected, specs, julia, trace, scratch)
        println("\n=== ", label)
        if id === nothing
            run_step(dry, cmd) || push!(failed, failure)
        else
            ok = fit_with_fixtures(id, dry, keep) do
                withenv(() -> run_step(dry, cmd), fit_env()...)
            end
            ok || push!(failed, failure)
        end
    end
    isempty(failed) && return 0
    println(stderr, "\n", WHO, ": failed: ", join(failed, ", "))
    return 1
end

end

module Diagnose

using ...Common

const WHO = "bysl fits diagnose"

const USAGE = """
Sampler diagnostics on fits, without rerunning them.

    bysl fits diagnose [PART ...] [options] [ID[:tag] ...]

    --report    MAP starts, Hessian, step size, tree depth, modes
    --residuals are the residuals at the MAP white; reduced chi-squared
    --chains    every chain of a run: start, mode, divergences, steps, acceptance
                (no part named: all three, in this order)
    --samples N --adapt N   NUTS iterations (default: those of runModel)
    --seeds 1,2,3           RNG seeds for --chains (default 7)
    --retry 0|1             --chains: also the rerun made when R-hat is high
    --out DIR   write DIR/<part>.txt instead of stdout
    --threads N Julia threads (4, auto, 4,1); default one
    --dry-run   print the commands, run nothing
"""

# The parts, in the order they run (the slow ones last), each with the options it accepts.
const PARTS = [("report", ["--out", "--samples", "--adapt"]), ("residuals", ["--out"]),
    ("chains", ["--out", "--samples", "--adapt", "--seeds", "--retry"])]

integer_text(s) = occursin(r"^[-+]?\d+$", s)

# Stops with a message if the value of option `k` is bad.
function check_option((k, v))
    if k in ("--samples", "--adapt")
        (integer_text(v) && parse(Int, v) >= 1) ||
            fail(WHO, "$k needs a positive integer, got '$v'")
    elseif k == "--seeds"
        all(integer_text, split(v, ','; keepempty = true)) ||
            fail(WHO, "--seeds needs integers separated by commas, got '$v'")
    elseif k == "--retry"
        v in ("0", "1") || fail(WHO, "--retry needs 0 or 1, got '$v'")
    end
end

# The command that runs `part` on `specs` with the options `opts` (pairs): diagnose.jl in
# the fitting-test project.
command(julia, part, opts, specs) = vcat(
    [julia, "--startup-file=no"], fit_flags(),
    ["--project=" * in_root(FIT_DIR), in_root("dev", "scripts", "diagnose.jl"),
        "--" * part],
    reduce(vcat, [[k, v] for (k, v) in opts]; init = String[]), specs)

# The options that go to `part`: those it accepts, in command-line order, and its own
# output file under `outdir` when one was asked for.
function part_options(part, opts, outdir)
    accepted = last(only(filter(p -> first(p) == part, PARTS)))
    chosen = [(k, v) for (k, v) in opts if k in accepted]
    outdir === nothing || push!(chosen, ("--out", joinpath(outdir, part * ".txt")))
    return chosen
end

# Runs one part (or, with `dry`, prints its command); true if it succeeded.
function run_part(julia, part, opts, outdir, specs, dry)
    cmd = command(julia, part, part_options(part, opts, outdir), specs)
    println("\n=== diagnose: ", part)
    dry && (println(join(cmd, " ")); return true)
    # a seed found here must hold in the fit: the same code target and BLAS kernel
    return withenv(() -> run_cmd(cmd), fit_env()...)
end

"The tool's main program for the argument list `argv`; returns the exit status."
function run(argv::Vector{String})::Int
    if isempty(argv) || any(a -> a in ("--help", "-h"), argv)
        usage(USAGE)
        return 0
    end
    part_flags = ["--" * first(p) for p in PARTS]
    (; opts, flags, specs) = split_args(WHO, unique(reduce(vcat, last.(PARTS))),
        vcat(part_flags, ["--dry-run"]), argv)
    outdir = get(Dict(opts), "--out", nothing)
    # --out is per part, set by `part_options`
    opts = filter(o -> first(o) != "--out", opts)
    isempty(specs) && (specs = specs_of(ids()))
    # the parts asked for, in the order given; none: all, in order
    asked = [f[3:end] for f in flags if f in part_flags]
    chosen = isempty(asked) ? first.(PARTS) : asked
    dry = "--dry-run" in flags
    # the command line is checked before Julia is looked for or started
    foreach(check_option, opts)
    check_specs(WHO, specs)
    julia = find_julia()
    outdir !== nothing && !dry && mkpath(outdir)
    # every part runs even if one fails; the failures are named
    failed = [p for p in chosen if !run_part(julia, p, opts, outdir, specs, dry)]
    isempty(failed) && return 0
    println(stderr, "\n", WHO, ": failed: ", join(failed, ", "))
    return 1
end

end

"The fitting tests with the tags each accepts."
module List
using ...Common
"`bysl fits list`: one line per fitting test, with its tags."
function run(argv::Vector{String})::Int
    if !isempty(argv)
        any(a -> a in ("--help", "-h"), argv) &&
            (
                println(
                    "Lists the fitting tests with the tags each accepts.\n\n" *
                    "    bysl fits list",
                );
                return 0
            )
        fail("bysl fits list", "takes no argument")
    end
    list_fits()
    return 0
end
end
