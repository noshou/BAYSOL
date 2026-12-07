# SPDX-License-Identifier: LGPL-3.0-or-later

# command line of `bysl extract pmv`: usage, argument helpers, commands, main

# --- the command line

const USAGE = """
3D-RISM partial molar volumes (PMV) with a Bayesian group correction.

    bysl extract pmv --out DIR SUBCOMMAND [args]

    run NAME SMILES NCONF CHARGE [--seed N]
        conformers -> 3D-RISM -> results.tsv                      (heavy, AmberTools)
    batch FILE.tsv [--tier T ...] [--nice N]
        run every row of a spec TSV (id, smiles, charge, nconf [, tier]) in file order,
        one at a time, skipping ids already in results.tsv; --tier (repeatable) keeps
        those tiers, --nice N (1-19) lowers the priority of the AmberTools programs
        (heavy)
    fit
        ridge + Bayesian model on the calibration set -> <out>/coefficients.json
    holdout
        the held-out solutes against the model
    estimate NAME SMILES
        V and sd of a finished run, from the model
    row NAME SMILES COMMON IUPAC FORMULA CHARGE [--alias A ...] [--apply]
        a polymers row for a finished run
    diagnostics REPORT [options]
        residuals | cv | holdout | conformers | coefficients | tables | status | all
        (read-only; `diagnostics` alone lists them)
    status [--specs FILE]
        rows with no finished run (same as `diagnostics status`)
    selftest
        the regression on a synthetic table, no RISM

Global option, before the subcommand: --out DIR (required; no default inside the
repository). Everything the tool generates lives in it: the scratch of the runs
(`DIR/work`), the results file (`DIR/results.tsv`, which `batch` resumes from), the model
(`coefficients.json`) and the diagnostics. Environment: AMBERHOME (default
~/.conda/envs/amber26: antechamber, parmchk2, tleap, rism3d.snglpnt); RDKit is
RDKitMinimalLib.jl (no MMFF, so conformers are ETKDG embeddings from several seeds). A
3D-RISM job takes every core: run one at a time, on a quiet machine. Nothing is written
to the package tables unless `row --apply` is given.
"""

const WHO = "bysl extract pmv"

# The value after `flag` in the argument list `a`, or `default`.
function _opt(a, flag, default = nothing)
    i = findfirst(==(flag), a)
    return i === nothing || i == length(a) ? default : a[i+1]
end

"Every value following `flag` in `a`."
_opt_values(a, flag) = [a[i+1] for (i, x) in enumerate(a) if x == flag && i < length(a)]

"The arguments `a` must hold at least `n` positional values."
_need(a, n, what) = length(a) >= n || fail(WHO, "usage: $what")

"The AmberTools programs `run` and `batch` start, under `AMBERHOME/bin`."
const AMBER_PROGRAMS = ("antechamber", "parmchk2", "tleap", "rism3d.snglpnt")

"The [`AMBER_PROGRAMS`](@ref) that are not in `home/bin` (a Windows `.exe` counts)."
missing_amber(home = amber_home()) = String[
    p for p in AMBER_PROGRAMS if
    !isfile(joinpath(home, "bin", p)) && !isfile(joinpath(home, "bin", p * ".exe"))
]

"Stops a command that needs AmberTools, before it starts, when the programs are not there."
function require_amber()
    gone = missing_amber()
    isempty(gone) && return
    where = joinpath(amber_home(), "bin")
    fail(
        WHO,
        "AmberTools is not installed: no " * join(gone, ", ") * " in " * where *
        " (set AMBERHOME, or see `bysl deps`)",
    )
end

function cmd_run(a)
    _need(a, 4, "run NAME SMILES NCONF CHARGE [--seed N]")
    require_amber()
    seed = parse(Int, _opt(a, "--seed", "1"))
    return run_molecule(
        a[1], a[2], parse(Int, a[3]), parse(Int, a[4]), seed) === nothing ? 1 : 0
end

function cmd_batch(a)
    _need(a, 1, "batch FILE.tsv [--tier T ...] [--nice N]")
    nice = parse(Int, _opt(a, "--nice", "0"))
    0 <= nice <= 19 || fail(WHO, "--nice must be 0 to 19")
    require_amber()
    return isempty(batch(a[1], _opt_values(a, "--tier"); nice)) ? 0 : 1
end

function cmd_fit(_a)
    fit()
    return 0
end

function cmd_holdout(_a)
    println(dumps(holdout(load_model(), read_results()); indent = 1))
    return 0
end

"The results of the run `name`, or nothing after printing why there is none."
function finished(name)
    res = read_results()
    haskey(res, name) && return res
    println(stderr, "no finished run named ", name, " in ", results_path())
    return nothing
end

function cmd_estimate(a)
    _need(a, 2, "estimate NAME SMILES")
    res = finished(a[1])
    res === nothing && return 1
    mdl = load_model()
    v, sd = estimate(a[1], a[2], mdl, res)
    corr, psd = correction(a[2], mdl)
    println(a[1], ": R ", ff(2, res[a[1]][2]), " correction ", ffs(2, corr), " (sd ",
        ff(2, psd), ") -> V ", ff(2, v), " +- ", ff(2, sd))
    return 0
end

function cmd_row(a)
    _need(a, 6, "row NAME SMILES COMMON IUPAC FORMULA CHARGE [--alias A ...] [--apply]")
    res = finished(a[1])
    res === nothing && return 1
    names = (a[3], a[4], a[5], parse(Int, a[6]))
    row = make_row(a[1], a[2], names, _opt_values(a, "--alias"), load_model(), res)
    wire([row], "--apply" in a)
    return 0
end

const COMMANDS = [
    "run" => cmd_run,
    "batch" => cmd_batch,
    "fit" => cmd_fit,
    "holdout" => cmd_holdout,
    "estimate" => cmd_estimate,
    "row" => cmd_row,
    "diagnostics" => Diagnostics.main,
    "status" => a -> Diagnostics.status(a),
    "selftest" => SelfTest.main,
]

"""
    run(argv) -> Int

`bysl extract pmv --out DIR SUBCOMMAND [args]`: the
global options first (they apply to this call only), then the subcommand; the exit status.
"""
function run(argv::Vector{String})::Int
    a = argv
    scoped = Pair[]
    options = ["--out" => OUT]
    while length(a) >= 2 && any(p -> first(p) == a[1], options)
        push!(
            scoped,
            last(options[findfirst(p -> first(p) == a[1], options)]) =>
                abspath(a[2]),
        )
        a = a[3:end]
    end
    if isempty(a) || a[1] in ("-h", "--help")
        usage(USAGE)
        return 0
    end
    i = findfirst(p -> first(p) == a[1], COMMANDS)
    if i === nothing
        println(stderr, WHO, ": unknown subcommand ", a[1])
        return 2
    end
    return with(scoped...) do
        last(COMMANDS[i])(a[2:end])
    end
end
