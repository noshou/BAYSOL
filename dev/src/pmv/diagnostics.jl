# SPDX-License-Identifier: LGPL-3.0-or-later

# read-only reports on the fit, the runs and the tables (module Diagnostics)

"read-only reports on the fit, the runs and the tables"
module Diagnostics

using ...Common
using ..Config
using ..Tables
using ..Model
using ..Layout
using LinearAlgebra
using OrderedCollections: OrderedDict
using Printf: @sprintf
using Random: MersenneTwister, randperm
using Statistics: mean, median, std

export REPORTS, NOTE_RE, check_row, match_runs, emit, status, tables_report, main

const SPREAD_FLAG = 1.0   # cm3/mol: conformer SD above this is flagged
const Z_FLAG = 2.5        # |LOO z| above this is flagged
# The note `Rows.make_row` writes; only such rows can be reproduced from a run.
const NOTE_RE = Regex(
    "3D-RISM raw value (?<raw>[-\\d.]+) \\(SD (?<sd>[-\\d.]+|nan) over (?<n>\\d+) " *
    "conformers\\) plus the Bayesian group correction (?<corr>[-+\\d.]+) " *
    "\\(predictive sd (?<psd>[\\d.]+)\\)",
)

const USAGE = """
Read-only reports on the fit, the runs and the tables.

    bysl extract pmv --out DIR diagnostics REPORT [options]

    residuals     per solute and per group feature: fit, LOO residual, z score
    cv            LOO and repeated k-fold RMS (Bayesian and ridge); --k N, --repeats N
    holdout       held-out solutes (fit = 0) against the model, direct and anchored
    conformers    spread of the conformer volumes of every run; --flag SD
    coefficients  prior, posterior mean and sd, ridge coefficient per group feature
    tables        every `estimated` row of the tables against results.tsv; --specs FILE
    status        rows with no finished run (calibration, tables, spec files); --specs FILE
    all           residuals, cv, holdout, conformers, coefficients, tables

Each prints an aligned table and writes it to <out>/diagnostics/<report>.tsv.
"""

# The value after `flag` in the argument list, or nothing.
function _after(a, flag)
    i = findfirst(==(flag), a)
    return i === nothing || i == length(a) ? nothing : a[i+1]
end

"A table cell as text: strings as they are, numbers with two decimals."
_cell(c) = c isa AbstractString ? String(c) : ff(2, c)

"Pads `s` to `w` characters on the right (by character count, as Python's `ljust`)."
_ljust(s, w) = s * " "^max(0, w - length(s))

"""
    emit(report, header, rows, title = nothing)

Prints an aligned table and writes it to `<out>/diagnostics/<report>.tsv`.
"""
function emit(report, header, rows, title = nothing)
    cells = [String[_cell(c) for c in r] for r in rows]
    widths = [
        max(length(h),
            (length(r[i]) for r in cells)...) for (i, h) in enumerate(header)
    ]
    title === nothing || println("\n== ", title)
    println(join([_ljust(h, w) for (h, w) in zip(header, widths)], "  "))
    for r in cells
        println(join([_ljust(c, w) for (c, w) in zip(r, widths)], "  "))
    end
    d = joinpath(ensure_out(), "diagnostics")
    mkpath(d)
    body = [join(header, "\t"); [join(r, "\t") for r in cells]]
    write(joinpath(d, "$report.tsv"), join(body, "\n") * "\n")
    return nothing
end

# The fitted calibration: (rows, names, X, y, R, prior centre, prior sd, fit).
function setup()
    rows, X, y, R = calibration()
    length(y) < length(NAMES) && throw(
        ToolError(
            "pmv: only $(length(y)) calibration solutes have a run in $(results_path()): " *
            "nothing to diagnose", 1),
    )
    names = [r["name"] for r in rows]
    m0, sd, _ = prior(names, R)
    return rows, names, X, y, R, m0, sd, fit_arrays(X, y, m0, sd)
end

"Per solute (worst LOO first) and per group feature residuals."
function residuals(_a)
    rows, names, X, y, R, _, _, f = setup()
    out = Vector{Any}[]
    for i in sortperm(-abs.(f.loo_bayes))
        flag = abs(f.z[i]) > Z_FLAG ? "!" : ""
        push!(
            out,
            Any[rows[i]["id"], names[i], R[i], y[i]+R[i], y[i]-f.fitted[i],
                f.loo_bayes[i], f.loo_ridge[i], f.z[i], flag],
        )
    end
    emit("residuals_solutes",
        ["id", "name", "R", "V_meas", "resid_in", "resid_loo", "resid_loo_ridge", "z",
            "flag"],
        out, "per solute (V_meas - R - x.beta; worst leave-one-out first)")
    g = Vector{Any}[]
    for (j, k) in enumerate(NAMES)
        m = X[:, j] .> 0
        if any(m)
            push!(
                g,
                Any[k, string(sum(m)), f.mn[j], mean((y-f.fitted)[m]),
                    rms((y-f.fitted)[m]), rms(f.loo_bayes[m])],
            )
        else
            push!(g, Any[k, "0", f.mn[j], NaN, NaN, NaN])
        end
    end
    emit("residuals_groups",
        ["group", "n_solutes", "coef", "mean_resid_in", "rms_resid_in", "rms_resid_loo"],
        g, "per group feature (solutes that contain the group)")
    return 0
end

"LOO and repeated k-fold RMS; options --k N (default 10), --repeats N (default 20)."
function cv(a)
    k = parse(Int, something(_after(a, "--k"), "10"))
    reps = parse(Int, something(_after(a, "--repeats"), "20"))
    _, _, X, y, _, m0, sd, f = setup()
    rng = MersenneTwister(0)
    folds = [rms(kfold_bayes(X, y, m0, sd, k, rng)) for _ in 1:reps]
    ridge_folds = Float64[]
    for _ in 1:reps
        e = zeros(length(y))
        for s in Model._array_split(randperm(rng, length(y)), k)
            keep = setdiff(1:length(y), s)
            b, _ = ridge(X[keep, :], y[keep])
            e[s] = y[s] - X[s, :] * b
        end
        push!(ridge_folds, rms(e))
    end
    sdp(v) = std(v; corrected = false)
    emit("cv", ["scheme", "bayes_rms", "ridge_rms", "note"],
        [
            Any["in-sample", rms(y - f.fitted), rms(y - X * f.rb), "n=$(length(y))"],
            Any["LOO", rms(f.loo_bayes), rms(f.loo_ridge), ""],
            Any["$k-fold mean", mean(folds), mean(ridge_folds), "$reps random splits"],
            Any["$k-fold sd over splits", sdp(folds), sdp(ridge_folds), ""],
        ],
        "cross-validation (RMS of V_meas - V_predicted, cm3/mol)")
    return 0
end

"The held-out table: direct and anchored errors."
function holdout_report(_a)
    h = holdout(load_model(), read_results())
    if isempty(h)
        println("no held-out solute (fit = 0) has a run, or the anchor DM has none")
        return 1
    end
    out = [
        Any[n, d["measured"], d["direct"], d["direct_err"],
            get(d, "anchored_on_DM", NaN), get(d, "anchored_err", NaN)] for (n, d) in h
    ]
    emit("holdout",
        ["solute", "measured", "direct", "direct_err", "anchored",
            "anchored_err"], out, "held-out solutes (not in the fit)")
    return 0
end

"Conformer spread of every run; `--flag X` changes the SD threshold (default 1.0)."
function conformers(a)
    flag = parse(Float64, something(_after(a, "--flag"), string(SPREAD_FLAG)))
    res = read_results()
    out = Vector{Any}[]
    # a stable sort, so equal spreads keep the order of results.tsv
    order = sort(collect(res); by = kv -> -(isnan(kv[2][3]) ? 0.0 : kv[2][3]),
        alg = Base.Sort.MergeSort)
    for (name, (n, mu, sd)) in order
        sem = conformer_error(n, sd)
        why = n == 1 ? "single conformer, no spread" : sd > flag ? "SD above threshold" : ""
        push!(out, Any[name, string(n), mu, sd, sem, why])
    end
    emit("conformers", ["run", "n", "mean", "sd", "sem", "flag"], out,
        "conformer spread (flag: SD > $(pyfloat(flag)) or one conformer); " *
        "$(length(res)) runs")
    spread = [v[3] for v in values(res) if !isnan(v[3])]
    if !isempty(spread)
        println("median SD ", ff(2, median(spread)), ", max ", ff(2, maximum(spread)),
            ", ", count(v -> v[1] == 1, values(res)), " single-conformer runs")
    end
    return 0
end

"Coefficient table with posterior sds (marginal Student-t)."
function coefficients(_a)
    _, _, _, _, _, m0, sd, f = setup()
    psd = coefficient_sd(f.Vn, f.an, f.bn)
    out = [
        Any[k, m0[j], sd[j], f.mn[j], psd[j], (f.mn[j]-m0[j])/sd[j], f.rb[j]]
        for (j, k) in enumerate(NAMES)
    ]
    emit("coefficients",
        ["group", "prior_mean", "prior_sd", "post_mean", "post_sd",
            "shift_in_prior_sd", "ridge"], out,
        "coefficients (cm3/mol per group); residual scale s = " *
        ff(2, sqrt(f.bn / (f.an - 1))))
    return 0
end

# (table, row) of every `estimated` row of the polymers and nonbiological tables.
estimated_rows() = [
    (t, r) for (t, p) in TABLES() for r in read_tsv(p) if get(r, "basis", nothing) ==
                        "estimated"
]

"Names of the runs with n conformers and a mean within rounding of `raw`."
match_runs(res, raw, n) =
    [k for (k, (kn, mu, _)) in res if kn == n && abs(mu - raw) <= 0.051]

"id -> smiles from a spec TSV (the `batch` format)."
spec_smiles(path) = Dict(r["id"] => r["smiles"] for r in read_tsv(path))

"""
    check_row(table, r, res, smiles) -> (status, run, detail)

One estimated row: status OK, MISMATCH, NO_RUN or FREE_TEXT (the note is not the format
`make_row` writes, so the row cannot be reproduced).
"""
function check_row(table, r, res, smiles)
    m = match(NOTE_RE, get(r, "doi", ""))
    m === nothing && return "FREE_TEXT", "",
    "note is not the format `row` writes (hand-derived or anchored)"
    raw, n = parse(Float64, m[:raw]), parse(Int, m[:n])
    corr, psd = parse(Float64, m[:corr]), parse(Float64, m[:psd])
    csd = m[:sd] == "nan" ? NaN : parse(Float64, m[:sd])
    runs = match_runs(res, raw, n)
    isempty(runs) && return "NO_RUN", "",
    "no run with n=$n and mean $(pyfloat(raw)) in the results"
    v = parse(Float64, r["v0_cm3_per_mol"])
    sd = parse(Float64, r["uncertainty_cm3_per_mol"])
    bad = String[]
    abs(raw + corr - v) > 0.11 &&
        push!(bad, "V $(pyfloat(v)) != raw+corr $(ff(2, raw + corr))")
    abs(total_sd(psd, n, csd) - sd) > 0.1 &&
        push!(bad, "sd $(pyfloat(sd)) != $(ff(2, total_sd(psd, n, csd))) from the note")
    drift = ""
    for run in runs
        if haskey(smiles, run)
            c, p = correction(smiles[run], load_model())
            drift =
                "; current model: corr $(ffs(2, c)) (note $(ffs(1, corr))), " *
                "psd $(ff(2, p))"
            abs(c - corr) > 0.06 && push!(bad, "correction drifted to $(ffs(2, c))")
        end
    end
    return isempty(bad) ? "OK" : "MISMATCH", join(runs, "/"), join(bad, "; ") * drift
end

"The counts of the statuses as Python prints a dictionary: {'OK': 66, 'FREE_TEXT': 1}."
_pycounts(counts) = "{" * join(["'$k': $v" for (k, v) in counts], ", ") * "}"

"Checks every estimated row; `--specs FILE` adds SMILES and recomputes corrections."
function tables_report(a)
    res = read_results()
    f = _after(a, "--specs")
    smiles = f === nothing ? Dict{String,String}() : spec_smiles(f)
    out = Vector{Any}[]
    counts = OrderedDict{String,Int}()
    for (t, r) in estimated_rows()
        status, run, detail = check_row(t, r, res, smiles)
        counts[status] = get(counts, status, 0) + 1
        push!(out, Any[status, t, r["common_name"], r["v0_cm3_per_mol"], run, detail])
    end
    emit("tables", ["status", "table", "row", "V", "run", "detail"], out,
        "estimated rows against $(results_path())")
    println(_pycounts(counts))
    return get(counts, "MISMATCH", 0) > 0 || get(counts, "NO_RUN", 0) > 0 ? 1 : 0
end

"Rows with no finished run: calibration solutes, table rows, spec-file rows."
function status(a)
    res = read_results()
    out = Vector{Any}[
        Any["calibration", r["id"], r["name"], r["fit"] == "1" ? "fit" : "holdout"]
        for r in calibration_table() if !haskey(res, r["id"])
    ]
    for (t, r) in estimated_rows()
        s, _, d = check_row(t, r, res, Dict{String,String}())
        s == "NO_RUN" && push!(out, Any[t, r["common_name"], r["v0_cm3_per_mol"], d])
    end
    f = _after(a, "--specs")
    if f !== nothing
        for r in read_tsv(f)
            haskey(res, r["id"]) || push!(out,
                Any["spec", r["id"], first(r["smiles"], 40), get(r, "tier", "")])
        end
    end
    emit("status", ["kind", "id_or_row", "name_or_V", "detail"], out,
        "no finished run in $(results_path()) ($(length(res)) runs there)")
    return 0
end

"residuals, cv, holdout, conformers, coefficients, tables; the worst status."
function all_reports(a)
    worst = 0
    for fn in (residuals, cv, holdout_report, conformers, coefficients, tables_report)
        worst = max(worst, fn(a))
    end
    return worst
end

const REPORTS = [
    "residuals" => residuals,
    "cv" => cv,
    "holdout" => holdout_report,
    "conformers" => conformers,
    "coefficients" => coefficients,
    "tables" => tables_report,
    "status" => status,
    "all" => all_reports,
]

"`diagnostics REPORT [options]`: the exit status."
function main(argv::Vector{String})::Int
    i = isempty(argv) ? nothing : findfirst(p -> first(p) == first(argv), REPORTS)
    if i === nothing
        print(isempty(argv) ? stdout : stderr, USAGE)
        return isempty(argv) ? 0 : 2
    end
    return last(REPORTS[i])(argv[2:end])
end

end

using .Diagnostics
