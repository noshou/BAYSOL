# SPDX-License-Identifier: GPL-3.0-or-later

using Printf: Printf
using Statistics: mean

"""
A number formatted by `fmt` (a `printf` format with one
conversion), or `unavailable` if it is not finite.
"""
_pf(fmt::AbstractString, x::Real) =
    isfinite(x) ? Printf.format(Printf.Format(fmt), x) : "unavailable"
_pf(fmt::AbstractString, ::Missing) = "unavailable"

"A vector as `[a, b, c]`, each entry to 4 significant figures."
fmtVec(v) = "[" * join((_pf("%.4g", x) for x in v), ", ") * "]"

"The rule that opens a diagnosis."
const DIAG_RULE = "="^100

"""
The opening lines of a diagnosis: the rule, then the label, the problem size and the c1
tolerance.

# Returns
- `Vector{String}`.

# Exceptions
- None.
"""
fmtDiagHeader(label, nQ, nAtoms, lMax, c1Tol) =
    [DIAG_RULE, "$label   nQ=$nQ  nAtoms=$nAtoms " * " lMax=$lMax  c1 tol=$c1Tol"]

"""
The line with the supports of the contrasts: `lo3`, `hi3` for δρ₃, `lo12`, `hi12` for δρ₁,₂.

# Returns
- `String`.

# Exceptions
- None.
"""
fmtDiagSupport(lo3, hi3, lo12, hi12) =
    "δρ₃ support = [" * _pf("%.4g", lo3) * ", " * _pf("%.4g", hi3) *
    "]   δρ₁,₂ support = [$lo12, $hi12]"

"The line of the MAP search (seconds, starts that reached an optimum, starts, modes)."
fmtDiagMap(seconds, nOk, nStarts, nModes, whitened) =
    _pf("MAP search: %.1f", seconds) * "s  nOk=$nOk/$nStarts  nModes=$nModes  " *
    "whitened=$whitened"

"""
The NUTS line: seconds, initial and final step size, mean leapfrog steps and tree depth
after warm-up, the share at depth 10 or more, and the divergent transitions.

# Returns
- `String`.

# Exceptions
- None.
"""
fmtDiagNuts(seconds, ε0, ε, steps, depth, fracDeep, nDiv) =
    _pf("NUTS: %.1f", seconds) * "s  init ε=" * _pf("%.4g", ε0) * "  final ε=" *
    _pf("%.4g", ε) * "  mean nSteps=" * _pf("%.1f", steps) * " mean depth=" *
    _pf("%.2f", depth) * "  frac(depth≥10)=" * _pf("%.3f", fracDeep) * "  diverged=$nDiv"

"""
Stan's warm-up windows (initial buffer, doubling windows, final buffer) and the sampling,
clipped to the run. A window that does not fit a short warm-up is left out. Each is a
`(first, last)` iteration pair.

# Returns
- `Vector{Tuple{Int,Int}}`.

# Exceptions
- None.
"""
diagWindows(nSamples::Integer, nAdapt::Integer) = [
    (a, min(b, nSamples)) for (a, b) in (
        (1, 75), (76, 450), (451, nAdapt - 50), (nAdapt - 49, nAdapt),
        (nAdapt + 1, nSamples),
    ) if 1 ≤ a ≤ min(b, nSamples) && b ≤ nSamples + 450
]

"""
The line of the mean leapfrog steps by warm-up window. `ns` holds the mean number of steps
of every iteration; its length is `nSamples`.

# Returns
- `String`.

# Exceptions
- None.
"""
fmtDiagWindows(ns, nSamples, nAdapt) =
    "mean nSteps by window: " * join(
        (
            "[$a:$b]=" * _pf("%.0f", mean(@view ns[a:b])) for
            (a, b) in diagWindows(nSamples, nAdapt)
        ), "  ")

"The line of the mean acceptance rate and mean |ΔH| of the post-warm-up draws."
fmtDiagAccept(accept, absdH) =
    "mean accept = " * _pf("%.3f", accept) * "   mean |ΔH| = " * _pf("%.3f", absdH)

"""
The line of one L-BFGS start of the MAP search: its number, objective, iterations, stopping
rules, evaluations and final gradient. An infeasible start says so.

# Returns
- `String`.

# Exceptions
- None.
"""
fmtDiagStart(k, feasible, f, iters, gConverged, iterLimit, evals, gNorm) =
    feasible ?
    "  start $k: f=" * _pf("%.4f", f) * " iters=" * lpad(iters, 3) *
    " g_conv=$gConverged iter_limit=$iterLimit evals=$evals |∇f|∞=" * _pf("%.2e", gNorm) :
    "  start $k: infeasible (no finite optimum)"

"The line of the MAP Hessian eigenvalues (first pass, floored at `floor`)."
fmtDiagHessian(floor, λ) =
    "MAP Hessian eigenvalues (floor $floor): pass 1 = " * fmtVec(λ)

"The line of the standard deviations of the pooled draws in w."
fmtDiagPostW(sd) =
    "post-warmup w: sd = " * fmtVec(sd) * "   (1 = the Laplace whitening is right)"

"The line of the covariance eigenvalues, skewness and ESS of the draws in w."
fmtDiagCov(eig, skew, ess) =
    "  cov(w) eigenvalues = " * fmtVec(eig) * "   skew = " * fmtVec(skew) * "   ESS = " *
    fmtVec(ess)

"The line of log π at the MAP, the best draw and the median draw. `d` is the dimension."
fmtDiagEll(ℓ0, best, med, d, shift) =
    "ℓπ at L-BFGS mode = " * _pf("%.4f", ℓ0) * "   best draw = " * _pf("%.4f", best) *
    "   median draw = " * _pf("%.4f", med) *
    "   ($d-D Gaussian: median ≈ mode − " * _pf("%.1f", shift) * ")"

"The line of the sampled sd in z over the Laplace σ_z."
fmtDiagSdZ(r) = "sampled sd in z / Laplace σ_z = " * fmtVec(r)

"The scales `s` of the axis ratios in `bysl fits diagnose`."
const DIAG_AXIS_S = (-10, -5, -3, -2, -1, -0.5, 0.5, 1, 2, 3, 5, 10)

"The heading of the axis ratios."
fmtDiagAxesHeading() =
    "Δf/(s²/2) along whitened axes (1 = Gaussian), s = " *
    join(("$s" for s in DIAG_AXIS_S), ",")

"The line of the ratios of one axis."
fmtDiagAxis(a, ratio) =
    "  w$a: " * join((lpad(_pf("%.3g", x), 8) for x in ratio), " ")

"The scan line of one axis (`noise` is not measured by the log: `unavailable`)."
fmtDiagScan(a, noise, f2med, f2max, f2at, c1lo, c1hi, jumps) =
    "  w$a scan: c1-tol noise=" * _pf("%.2e", noise) * "  f''(median)=" *
    _pf("%.3g", f2med) * " f''(max)=" * _pf("%.3g", f2max) * " at s=" *
    _pf("%.2f", f2at) * "  c1 range=[" * _pf("%.4f", c1lo) * "," * _pf("%.4f", c1hi) *
    "] jumps=" * (jumps < 0 ? "unavailable" : string(jumps))

"The curvature bound line. The λ values are lower bounds on λ_max (see the log's note)."
fmtDiagCurvature(λ, ε_stable, ε) =
    "local λ_max(−∇²ℓπ) min/median/max = " * fmtVec(λ) * "  → stable ε < " *
    fmtVec(ε_stable) * " (worst, median);  adapted ε = " * _pf("%.4g", ε)

"""
The optima: the count, then one line each. `modes` holds `(f, ξ, λ, logMass)`, best first.
`λ` are the eigenvalues of the Hessian of −log π at each optimum.

# Returns
- `Vector{String}`.

# Exceptions
- None.
"""
function fmtDiagModes(modes)
    out = ["distinct optima: $(length(modes))"]
    isempty(modes) && return out
    for (k, m) in enumerate(modes)
        push!(out,
            "  mode $k: f=" * _pf("%.3f", m.f) * " ξ=" * fmtVec(m.ξ) * "  H-eig=" *
            fmtVec(m.λ) * "  log Laplace mass=" * _pf("%.3f", m.logMass) *
            " (Δ vs best = " * _pf("%.3g", m.logMass - first(modes).logMass) * " nats)")
    end
    return out
end

"""
The columns of the chain table in `bysl fits diagnose`: the warm-up's divergent draws, the
energy-error spread, the share of deep trees, BFMI, the share of draws with c1 at a bound,
and the gradient evaluations and non-finite ones.
"""
const CHAIN_COLUMNS = [
    "chain", "start σ", "mode", "pooled", "kept", "div", "div%", "warm-up div",
    "warm-up div%", "ε", "steps", "accept", "mean log π", "energy error sd", "depth≥10",
    "BFMI", "c1 at bound", "gradient evals", "non-finite", "note",
]

_ci(x::Integer) = string(x)
_ci(::Missing) = "unavailable"

"""
The cells of one chain. `r` is `(; k, start, mode, pooled, nPost, div, warmDiv, warmN, ε,
steps, accept, logπ, eSd, deep, bfmi, pin, grads, bad, note)`. A quantity the chain did not
produce is written as `unavailable`, never as zero.

# Returns
- `Vector{String}`, one per column of [`CHAIN_COLUMNS`](@ref).

# Exceptions
- None.
"""
fmtChainRow(r) = [
    string(r.k), _pf("%+.2f", r.start), string(r.mode), r.pooled ? "yes" : "no",
    string(r.nPost), _ci(r.div), _pf("%.1f", 100r.div / r.nPost), _ci(r.warmDiv),
    _pf("%.1f", 100r.warmDiv / r.warmN), _pf("%.4f", r.ε), _pf("%.1f", r.steps),
    _pf("%.3f", r.accept), _pf("%.2f", r.logπ), _pf("%.3g", r.eSd), _pf("%.3f", r.deep),
    _pf("%.3f", r.bfmi), _pf("%.3f", r.pin), _ci(r.grads), _ci(r.bad), r.note,
]
