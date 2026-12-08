# SPDX-License-Identifier: LGPL-3.0-or-later

# the group-correction model (module Model)

"the group-correction model"
module Model

using ...Common
using ..Config
using ..Tables
using ..Layout
using LinearAlgebra
using OrderedCollections: OrderedDict
using Random: AbstractRNG, randperm
using RDKitMinimalLib
using Statistics: std

export BUFFER, GRID, TOL, CH2, ANCHOR, ANCHOR_SMILES, EXTRA_SD, MIN_SD, PATTERNS, NAMES,
    RIDGE_LAMBDA, SD_GROUP, SD_CH2, A0, S0, ALKANOLS, features, calibration, prior, ridge,
    posterior, rms, predictive_sd, coefficient_sd, loo_bayes, kfold_bayes, fit_arrays,
    fit, load_model, correction, combine, conformer_error, total_sd, estimate, anchored,
    holdout

"""3D-RISM box buffer (A), grid spacing and tolerance."""
const BUFFER, GRID, TOL = "25", "0.5", "1e-6"

"""CH2 increment, cm3/mol (measured sulfonates, PEG)."""
const CH2 = 15.93

"""Decyl beta-maltoside is the validation anchor."""
const ANCHOR, ANCHOR_SMILES = ("DM", 373.3, 3.9),
"CCCCCCCCCCO[C@H]1[C@@H]([C@H]" *
"([C@@H]([C@H](O1)CO)O[C@@H]2[C@@H]([C@H]([C@@H]([C@H](O2)CO)O)O)O)O)O"

""""Extra variance terms in quadrature (cm3/mol)"."""
const EXTRA_SD, MIN_SD = 2.0, 4.0

"""
Group features of the correction: the value is the SMARTS, or `nothing` for the ring
count.
"""
const PATTERNS = [
    "CH3_CH2" => "[CX4;H2,H3]",
    "CH_C" => "[CX4;H1,H0]",
    "OH" => "[OX2H]",
    "ether_O" => "[OX2;H0]",
    "carbonyl_O" => "[OX1]=[#6,#16]",
    "N_neutral" => "[NX3;+0]",
    "arom_C" => "[c]",
    "charged" => "[+,-]",
    "S" => "[#16]",
    "nitrile" => "[CX2]#[NX1]",
    "rings" => nothing,
]

const NAMES = first.(PATTERNS)
const RIDGE_LAMBDA = 1e-3

"""
Bayesian priors: the CH2 correction is centred on CH2 minus the RISM slope per CH2
(fitted on the n-alkanols of the set); every other group on 0, sd 5;
s ~ InvGamma(2, 2*3^2).
"""
const SD_GROUP, SD_CH2, A0, S0, ALKANOLS = 5.0,
1.5,
2.0,
3.0,
Dict(
    "ethanol"    => 2,
    "1-propanol" => 3,
    "1-butanol"  => 4,
    "1-pentanol" => 5,
    "1-hexanol"  => 6,
)

"""
    features(smiles) -> Vector{Float64}

Group counts (`NAMES` order) of a molecule: SMARTS matches (RDKit, unique) and the ring
count.
"""
function features(smiles::AbstractString)::Vector{Float64}
    m = get_mol(smiles)
    m === nothing && throw(ToolError("pmv: RDKit cannot read the SMILES $smiles", 1))
    return [
        p === nothing ? Float64(get_descriptors(m)["NumRings"]) :
        Float64(length(get_substruct_matches(m, get_qmol(p)))) for (_, p) in PATTERNS
    ]
end

"""
    calibration(; fit_only = true, res = nothing) -> (rows, X, y, R)

The rows of the calibration set with a finished RISM run (RISM name = the id column);
rows with fit = 0 are held out unless `fit_only` is false. `y = V - R`.
"""
function calibration(; fit_only::Bool = true, res = nothing)
    res = res === nothing ? read_results() : res
    rows = Dict{String,String}[]
    X = Vector{Float64}[]
    y = Float64[]
    R = Float64[]
    for r in calibration_table()
        (!haskey(res, r["id"]) || (fit_only && r["fit"] != "1")) && continue
        push!(rows, r)
        push!(X, features(r["smiles"]))
        push!(R, res[r["id"]][2])
        push!(y, parse(Float64, r["v_meas"]) - R[end])
    end
    return rows, _matrix(X), y, R
end

# The rows `X` as a matrix (zero rows allowed).
_matrix(X) = isempty(X) ? zeros(0, length(NAMES)) : Matrix(reduce(hcat, X)')

"""
    prior(names, R) -> (m0, sd, slope)

Prior centre and sd of the group corrections, and the RISM slope per CH2. `names` are the
solute names (alkanols give the slope), `R` their raw values.
"""
function prior(names, R)
    pts = [(ALKANOLS[n], R[i]) for (i, n) in enumerate(names) if haskey(ALKANOLS, n)]
    slope = CH2
    if length(pts) >= 3
        x = Float64[p[1] for p in pts]
        yy = Float64[p[2] for p in pts]
        slope = ([x ones(length(x))]\yy)[1]
    end
    m0 = zeros(length(NAMES))
    sd = fill(SD_GROUP, length(NAMES))
    k = findfirst(==("CH3_CH2"), NAMES)
    m0[k], sd[k] = CH2 - slope, SD_CH2
    return m0, sd, Float64(slope)
end

"Ridge coefficients and the leave-one-out residuals (hat-matrix shortcut)."
function ridge(X, y, lam = RIDGE_LAMBDA)
    A = X' * X + lam * I
    b = A \ (X' * y)
    W = A \ X'
    h = vec(sum(X' .* W; dims = 1))
    return b, (y - X * b) ./ (1 .- h)
end

"Normal-inverse-gamma posterior (mean, covariance factor, shape, scale)."
function posterior(X, y, m0, sd)
    P0 = Diagonal(1 ./ (sd ./ S0) .^ 2)
    Pn = P0 + X' * X
    Vn = inv(Pn)
    mn = Vn * (P0 * m0 + X' * y)
    an = A0 + length(y) / 2
    bn = A0 * S0^2 + 0.5 * (y' * y + m0' * P0 * m0 - mn' * Pn * mn)
    return mn, Vn, an, bn
end

"Root mean square of a sequence."
rms(e) = sqrt(sum(abs2, e) / length(e))

"Predictive sd of the correction of a molecule with group counts `x`."
predictive_sd(x, Vn, an, bn) = sqrt(bn / an * (1 + x' * Vn * x))

"Posterior sd of each coefficient (Student-t marginal)."
coefficient_sd(Vn, an, bn) = sqrt.(bn / an .* diag(Vn) .* an / (an - 1))

"Leave-one-out residual and standardised residual (z) of the Bayesian fit."
function loo_bayes(X, y, m0, sd)
    res = Float64[]
    z = Float64[]
    for i in eachindex(y)
        k = [1:(i-1); (i+1):length(y)]
        m, V, a, b = posterior(X[k, :], y[k], m0, sd)
        push!(res, y[i] - X[i, :]' * m)
        push!(z, res[end] / predictive_sd(X[i, :], V, a, b))
    end
    return res, z
end

"numpy's `array_split` of `idx` into `k` parts: the first `length % k` parts one longer."
function _array_split(idx, k)
    n, r = divrem(length(idx), k)
    parts = Vector{Vector{Int}}()
    start = 1
    for i in 1:k
        len = n + (i <= r ? 1 : 0)
        push!(parts, idx[start:(start+len-1)])
        start += len
    end
    return parts
end

"Out-of-fold residuals of the Bayesian fit for one random k-fold split."
function kfold_bayes(X, y, m0, sd, k, rng::AbstractRNG)
    out = zeros(length(y))
    for f in _array_split(randperm(rng, length(y)), k)
        keep = setdiff(1:length(y), f)
        m = posterior(X[keep, :], y[keep], m0, sd)[1]
        out[f] = y[f] - X[f, :] * m
    end
    return out
end

"Bayesian and ridge fits with every quantity the reports need."
function fit_arrays(X, y, m0, sd)
    mn, Vn, an, bn = posterior(X, y, m0, sd)
    rb, loo_r = ridge(X, y)
    loo_b, z = loo_bayes(X, y, m0, sd)
    return (; mn, Vn, an, bn, rb, fitted = X * mn, loo_bayes = loo_b, loo_ridge = loo_r, z)
end

# A Python-style dictionary line of `pairs` (`{'n': 88, 'x': 2.5}`), as the fit prints it.
function _pydict(pairs)
    shown = [
        "'$k': " * (v isa Integer ? string(v) : pyfloat(v)) for (k, v) in pairs
    ]
    return "{" * join(shown, ", ") * "}"
end

"""
    fit() -> OrderedDict

Ridge (sanity check) and conjugate Bayesian fit; writes `<out>/coefficients.json`, prints
the RMS numbers and returns the dictionary written.
"""
function fit()
    rows, X, y, R = calibration()
    names = [r["name"] for r in rows]
    m0, sd, slope = prior(names, R)
    f = fit_arrays(X, y, m0, sd)
    byname(v) = OrderedDict(zip(NAMES, Float64.(v)))
    out = OrderedDict{String,Any}(
        "n" => length(y),
        "features" => NAMES,
        "smarts" => OrderedDict(PATTERNS),
        "ridge_lambda" => RIDGE_LAMBDA,
        "rism_ch2_slope" => slope,
        "prior_centre" => byname(m0),
        "prior_sd" => byname(sd),
        "A0" => A0,
        "S0" => S0,
        "bayes_mean" => byname(f.mn),
        "bayes_an" => f.an,
        "bayes_bn" => f.bn,
        "bayes_Vn" => [Float64.(f.Vn[i, :]) for i in axes(f.Vn, 1)],
        "ridge_coef" => byname(f.rb),
        "raw_bias_rms_R_minus_V" => rms(y),
        "in_rms_bayes" => rms(y - f.fitted),
        "in_rms_ridge" => rms(y - X * f.rb),
        "loo_rms_bayes" => rms(f.loo_bayes),
        "loo_rms_ridge" => rms(f.loo_ridge),
        "loo_z_sd_bayes" => std(f.z; corrected = false),
        "loo" => OrderedDict(
            n => [a, b] for (n, a, b) in zip(names, f.loo_bayes, f.loo_ridge)
        ),
    )
    write(joinpath(ensure_out(), "coefficients.json"), dumps(out; indent = 1))
    keys = ("n", "in_rms_bayes", "in_rms_ridge", "loo_rms_bayes", "loo_rms_ridge",
        "loo_z_sd_bayes")
    println(_pydict([k => out[k] for k in keys]))
    return out
end

"<out>/coefficients.json (written by `fit`) as nested dictionaries."
function load_model()
    p = joinpath(out_dir(), "coefficients.json")
    isfile(p) && return loads(read(p, String))
    throw(ToolError("pmv: $p does not exist: run `bysl extract pmv fit` first", 1))
end

"Posterior mean and predictive sd (cm3/mol) of V - R_mean for one molecule."
function correction(smiles, model)
    x = features(smiles)
    mn = Float64[model["bayes_mean"][k] for k in NAMES]
    Vn = _matrix([Float64.(r) for r in model["bayes_Vn"]])
    return x' * mn, predictive_sd(x, Vn, model["bayes_an"], model["bayes_bn"])
end

"Quadrature sum."
combine(sds...) = sqrt(sum(s * s for s in sds))

"Standard error of a conformer mean (0 for one conformer)."
conformer_error(n, csd) = isnan(csd) ? 0.0 : csd / sqrt(n)

"sd of a direct estimate: predictive, conformer error, unmodelled chemistry."
total_sd(psd, n, csd) = max(MIN_SD, combine(psd, conformer_error(n, csd), EXTRA_SD))

"V = R_mean + correction (direct); sd from the predictive sd, conformer SD, extra."
function estimate(name, smiles, model, res)
    n, mu, csd = res[name]
    corr, psd = correction(smiles, model)
    return mu + corr, total_sd(psd, n, csd)
end

"""
    anchored(name, anchor, res; class_sd = 2.0) -> (V, sd)

V = V_a + (R_t - R_a): the difference against an anchored analogue, same pipeline.
`anchor` is (rism_name, V, sd). sd = anchor sd, both conformer errors of the mean, the
class term and the unmodelled-chemistry term in quadrature (at least `MIN_SD`). The
group-correction difference is not added: it is zero within one family.
"""
function anchored(name, anchor, res; class_sd = 2.0)
    an, av, asd = anchor
    n, mu, csd = res[name]
    n2, mu2, csd2 = res[an]
    sd = combine(asd, conformer_error(n, csd), conformer_error(n2, csd2), class_sd,
        EXTRA_SD)
    return av + (mu - mu2), max(MIN_SD, sd)
end

"Direct vs anchored estimates of the held-out solutes (fit = 0) and the anchor."
function holdout(model, res)
    out = OrderedDict{String,Any}()
    for r in calibration_table()
        (r["fit"] != "0" || !haskey(res, r["id"]) || !haskey(res, ANCHOR[1])) && continue
        vd, _ = estimate(r["id"], r["smiles"], model, res)
        va, _ = anchored(r["id"], ANCHOR, res)
        meas = parse(Float64, r["v_meas"])
        out[r["name"]] = OrderedDict(
            "measured" => meas,
            "direct" => vd,
            "direct_err" => vd - meas,
            "anchored_on_DM" => va,
            "anchored_err" => va - meas,
        )
    end
    if haskey(res, ANCHOR[1])
        vd, sdd = estimate(ANCHOR[1], ANCHOR_SMILES, model, res)
        out["decyl maltoside (anchor, direct model)"] = OrderedDict(
            "measured" => ANCHOR[2],
            "direct" => vd,
            "direct_sd" => sdd,
            "direct_err" => vd - ANCHOR[2],
        )
    end
    return out
end

end

using .Model
