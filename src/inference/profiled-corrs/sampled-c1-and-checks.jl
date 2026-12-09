# SPDX-License-Identifier: LGPL-3.0-or-later

# The profiled likelihood, part 3: the derivative in c1 and the centring of a sampled
# c1 (`_dllDc1`, `_c1Centre`), the profile entry point (`profiledCorrs`), and the checks
# on c1: saturation and piling at the bounds, and the kink check (`_c1Kinked`).

"""
∂ℓ/∂c1 at fixed ξ and c1, needed by the five-parameter model. The envelope theorem does not
apply at a sampled c1. With m, b the scale and background fitted at that c1,

    ∂ℓ/∂c1 = m · Σᵢ pᵢ (Bᵢ + 2 gᵢ Cᵢ) ∂gᵢ/∂c1,    ∂g/∂c1 = g (3/c1 − 2 c1 q² EV rM²),

for g = c1³ exp(−q² k(c1)), k = (c1² − 1) EV rM² (`EV` = `EV_EXP_COEFF`), the same g as
[`_envelope!`](@ref), and pᵢ as in [`_profileLlGrad`](@ref).

# Returns
- `Float64`: ∂ℓ/∂c1.

# Exceptions
- `WLSError`: as [`wlsFit`](@ref), if the model is flat.
"""
function _dllDc1(
    wls::WLSData, ξ::SVector{N,Float64}, fw::ForwardCache, tab::_C1Tables, c1::Float64,
) where {N}
    Q = size(fw.gc, 1)
    w = wls.weights
    y = wls.iObs
    q = tab.qvals
    dk = 2c1 * EV_EXP_COEFF * tab.rM^2
    s = 0.0
    @no_escape begin
        A, B, C = @alloc(Float64, Q), @alloc(Float64, Q), @alloc(Float64, Q)
        _intensityTerms!(A, B, C, fw.gc, ξ[1], _contrasts(ξ))
        fit = _wlsFromSums(_sumsAt(A, B, C, tab, wls, c1)..., Q, wls)
        gv = _envelope!(@alloc(Float64, Q), tab, c1)
        @inbounds for i in 1:Q
            g = gv[i]
            p = w[i] * (y[i] - fit.scale * (A[i] + g * (B[i] + g * C[i])) - fit.bkgrndCorr)
            s += p * (B[i] + 2g * C[i]) * g * (3 / c1 - q[i]^2 * dk)
        end
        s *= fit.scale
    end
    return s
end

"""
[`_profileLlGrad`](@ref) of the five-parameter ξ = (ρₑ, δρ₁, δρ₂, δρ₃, c1): ℓ and its
gradient at the sampled c1. There is no profile search.

# Returns
- `(ll::Float64, ∇ℓ::SVector{5,Float64})`.
"""
function _llGradC1(
    wls::WLSData, ξ::SVector{5,Float64}, fw::ForwardCache, tab::_C1Tables, tol::Float64,
)
    ξ4 = SVector{4}(ξ[1], ξ[2], ξ[3], ξ[4])
    ll, g = _profileLlGrad(wls, ξ4, fw, tab, tol; c1 = ξ[5])
    return ll, SVector{5}(g..., _dllDc1(wls, ξ4, fw, tab, ξ[5]))
end

"""
d/dt of the log density of t given ξ₄, with c1 = lo + W·σ(t): ∂ℓ/∂c1 · W σ(t)(1 − σ(t)) +
(1 − 2σ(t)). Its root is the mode of t given ξ₄ ([`_c1Centre`](@ref)).
"""
function _dLogDensT(
    wls::WLSData, ξ4::SVector{4,Float64}, fw::ForwardCache, tab::_C1Tables,
    t::Float64, lo::Float64, W::Float64,
)
    σ = logistic(t)
    return _dllDc1(wls, ξ4, fw, tab, lo + W * σ) * W * σ * (1 - σ) + (1 - 2σ)
end

"""
    _c1Centre(wls, ξ₄, fw, tab, lo, W) -> t̂

The c1 coordinate that the NUTS runs of a kinked fit are centred on. This is the mode
t̂(ξ₄) of t = logit((c1 − lo)/W) given ξ₄: the likelihood times the logistic prior
density, which is finite even when the likelihood wants c1 at a bound. The run samples z =
t − t̂(ξ₄). This is a shift with Jacobian 1 that turns the narrow c1–δρ ridge into a round
blob. Any t̂ leaves the target exact, and a better t̂ gives better conditioning.

Newton from the profiled c1, with central differences for the curvature. A dual ξ₄ gets the
partials of t̂ from the implicit function theorem, ∂t̂/∂ξⱼ = −(∂f/∂ξⱼ)/(∂f/∂t), with
f = [`_dLogDensT`](@ref).

# Arguments
- `wls`, `ξ₄`, `fw`, `tab`: as [`profiledCorrs`](@ref); `ξ₄` is a Float64 or dual vector.
- `lo`, `W`: the bounds of the c1 prior, `c1 = lo + W·σ(t)`.

# Returns
- `t̂`: a Float64 (a dual with the partials of t̂ for a dual ξ₄).

# Exceptions
- `WLSError`: as [`wlsFit`](@ref), if the model is flat.
"""
function _c1Centre(
    wls::WLSData, ξ4::SVector{4,Float64}, fw::ForwardCache, tab::_C1Tables,
    lo::Float64, W::Float64,
)
    c1Star = profiledCorrs(wls, ξ4, fw; tables = tab, tol = EXCL_VOL_CORR_TOL)[3]
    tMax = C1_CENTRE_T_MAX
    t = clamp(logit(clamp((c1Star - lo) / W, 1.0e-6, 1 - 1.0e-6)), -tMax, tMax)
    h = C1_CENTRE_FD_STEP
    for _ in 1:C1_CENTRE_MAX_ITER
        f = _dLogDensT(wls, ξ4, fw, tab, t, lo, W)
        fp =
            (
                _dLogDensT(wls, ξ4, fw, tab, t + h, lo, W) -
                _dLogDensT(wls, ξ4, fw, tab, t - h, lo, W)
            ) / 2h
        # Newton where the log density is concave in t. Elsewhere, a fixed uphill step.
        dt = clamp(fp < -1.0e-8 ? -f / fp : 0.1 * sign(f), -1.0, 1.0)
        t = clamp(t + dt, -tMax, tMax)
        abs(dt) < C1_CENTRE_TOL && break
    end
    return t
end

function _c1Centre(
    wls::WLSData, ξ4::SVector{4,D}, fw::ForwardCache, tab::_C1Tables,
    lo::Float64, W::Float64,
) where {D<:ForwardDiff.Dual{<:Any,Float64}}
    x = SVector{4,Float64}(ForwardDiff.value.(ξ4))
    t = _c1Centre(wls, x, fw, tab, lo, W)
    h = C1_CENTRE_FD_STEP
    fp =
        (
            _dLogDensT(wls, x, fw, tab, t + h, lo, W) -
            _dLogDensT(wls, x, fw, tab, t - h, lo, W)
        ) / 2h
    g = SVector{4,Float64}(
        ntuple(
            j -> begin
                hj = h * max(1.0, abs(x[j]))
                e = SVector{4,Float64}(ntuple(k -> k == j ? hj : 0.0, Val(4)))
                dfj =
                    (
                        _dLogDensT(wls, x + e, fw, tab, t, lo, W) -
                        _dLogDensT(wls, x - e, fw, tab, t, lo, W)
                    ) / 2hj
                -dfj / fp
            end,
            Val(4),
        ),
    )
    return _dualOf(t, g, ξ4)
end

"""
[`profiledCorrs`](@ref) for a plain Float64 ξ. A, B, C and the c1 search's work
vectors come from the Bumper buffer, and ŷ is written in one fused pass. The only
heap allocation, besides the returned fit, is ŷ itself. No dual numbers are used.

# Returns
-   `(ŷ::Vector{Float64}, fit::WLSFit, c1Star::Float64)`,
    as [`profiledCorrs`](@ref).
"""
function _profiledValue(
    wls::WLSData,
    ξ::SVector{N,Float64},
    fw::ForwardCache,
    tab::_C1Tables,
    tol::Float64,
) where {N}
    Q = length(tab.qvals)
    ŷ = Vector{Float64}(undef, Q)
    c1Star = 0.0
    @no_escape begin
        A, B, C = @alloc(Float64, Q), @alloc(Float64, Q), @alloc(Float64, Q)
        _intensityTerms!(A, B, C, fw.gc, ξ[1], _contrasts(ξ))
        c1Star = _c1Search(A, B, C, tab, wls, tol)
        gv = _envelope!(@alloc(Float64, Q), tab, c1Star)
        @inbounds @fastmath @simd for i in 1:Q
            g = gv[i]
            ŷ[i] = A[i] + g * (B[i] + g * C[i])
        end
    end
    return ŷ, wlsFit(ŷ, wls), c1Star
end

"""
Profiles out the scale, background and excluded-volume correction c1.

Scale and background are fitted by WLS at each trial c1. c1 is nonlinear in I(q) (see
`Scattering.excludedVolumeFactor`), so it needs an iterative 1-D search. The search
has two steps. A gradient-free coarse pre-scan over `(cmin-eps):eps:(cmax+eps)`
cannot miss a second basin at the resolution `eps`. Then a `Brent()` polish runs
inside the bracket of the best grid point, to absolute tolerance `tol` on c1. A bare
`Brent()` over the whole window could converge to the wrong basin without noticing.

# Arguments
- `wls::WLSData`: precomputed data-only weighted sums, from [`WLSData`](@ref).
- `ξ::SVector{N,<:Real}`: (ρₑ, δρ₁, δρ₂, δρ₃), held fixed during the c1 search.
- `fw::ForwardCache`: the geometry-only cache: Gram matrix `gc` and mean radius `rM`.

# Keywords
- `cmin, cmax = nothing`: the physical c1 bounds; `nothing` takes
    `EXCL_VOL_CORR_BOUNDS` (or, with `tables`, the bounds the tables were built for).
- `eps = nothing`: the padding past `(cmin, cmax)` and the pre-scan step; `nothing` takes
    `EXCL_VOL_CORR_EPS` (or the tables').
- `tol = EXCL_VOL_CORR_TOL`: absolute tolerance on c1 of the `Brent()` polish, which sets
    the accuracy of the gradient taken through this function (see
    [`EXCL_VOL_CORR_TOL`](@ref)).
- `tables::Union{Nothing,_C1Tables} = nothing`: static tables for `fw` and these scan
    settings, built once per run by [`seedSampler`](@ref). `nothing` builds them here.

# Implementation

ŷ(q; c1) = A(q) + g(q; c1)·B(q) + g(q; c1)²·C(q), with A, B, C depending on ξ only. The scan
uses the precomputed g table. Each Brent step takes one exp per q, instead of a full forward
pass per trial c1.

# Exceptions
- `ArgumentError`: `tables` were built for a different q grid, `rM` or a given scan
    setting.
- `WLSError`: as [`wlsFit`](@ref).

# Returns
- `(ŷ::Vector, fit::WLSFit, c1Star::Float64)`: the `c1Star`-corrected
    model curve (at the caller's real ξ), its WLS fit, and the profiled
    c1. The hot-path likelihood call in `posterior.jl` drops `ŷ` and
    `c1Star`. The posterior-draw curve and report loop needs all three.
"""
function profiledCorrs end

function profiledCorrs(
    wls::WLSData,
    ξ::SVector{N,<:Real},
    fw::ForwardCache;
    cmin::Union{Nothing,Float64} = nothing,
    cmax::Union{Nothing,Float64} = nothing,
    eps::Union{Nothing,Float64} = nothing,
    tol::Float64 = EXCL_VOL_CORR_TOL,
    tables::Union{Nothing,_C1Tables} = nothing,
) where {N}
    # the tables carry the scan settings they were built for, and a given setting must match
    tab =
        tables === nothing ?
        _C1Tables(
            fw;
            cmin = something(cmin, EXCL_VOL_CORR_BOUNDS[1]),
            cmax = something(cmax, EXCL_VOL_CORR_BOUNDS[2]),
            eps = something(eps, EXCL_VOL_CORR_EPS),
        ) : tables
    (
        (cmin === nothing || tab.cmin == cmin) && (cmax === nothing || tab.cmax == cmax) &&
        (eps === nothing || tab.eps == eps) &&
        tab.rM == fw.rM && tab.qvals == fw.qvals
    ) ||
        throw(
            ArgumentError(
                "profiledCorrs: tables were built for a different q grid, " *
                "rM or scan settings",
            ),
        )

    # plain Float64 ξ: no dual numbers
    ξ isa SVector{N,Float64} && return _profiledValue(wls, ξ, fw, tab, tol)

    # c1 comes from the same A, B, C construction as
    # the value path, so value and gradient agree
    ξ_val = ForwardDiff.value.(ξ)
    Q = length(tab.qvals)
    c1Star = 0.0
    @no_escape begin
        A, B, C = @alloc(Float64, Q), @alloc(Float64, Q), @alloc(Float64, Q)
        _intensityTerms!(A, B, C, fw.gc, ξ_val[1], _contrasts(ξ_val))
        c1Star = _c1Search(A, B, C, tab, wls, tol)
    end

    # the one fit that matters: at the caller's real ξ, which may be Dual
    ad, bd, cd = intensityTerms(fw, ξ[1], ntuple(k -> ξ[k+1], Val(N - 1)))
    ŷ = modelIntensity(ad, bd, cd, excludedVolumeFactor(tab.qvals, tab.rM, c1Star))
    return ŷ, wlsFit(ŷ, wls), c1Star
end

"""
Classifies a profiled `c1Star` (from [`profiledCorrs`](@ref)) against the physical bounds
`(cmin, cmax)`:

- `-1`: `c1Star` < cmin, i.e. the search wanted to go lower than the
    physical bound even with `eps` of extra room.
- `+1`: `c1Star` > cmax, symmetric case.
- `0`: `c1Star` ∈ [cmin, cmax], not saturated.

With `tol` > 0 the bounds are `(cmin - tol, cmax + tol)`: a c1 within `tol` past a bound
is a small miss and is not saturated. The default 0 gives the strict test above.

Call it once, on a single reported value (e.g. the MAP draw's c1). Do not call it per
posterior draw or inside the sampler's hot path.
"""
function exclVolSaturation(
    c1::Real;
    cmin::Float64 = EXCL_VOL_CORR_BOUNDS[1],
    cmax::Float64 = EXCL_VOL_CORR_BOUNDS[2],
    tol::Float64 = 0.0,
)::Int
    c1 < cmin - tol && return -1
    c1 > cmax + tol && return 1
    return 0
end

"""
    exclVolPiling(c1s; cmin, cmax, share) -> Int

Whether the draws `c1s` of a SAMPLED c1 pile up on a bound. It returns `-1` when at least
`share` of them lie below `cmin`, and `+1` when at least `share` lie above `cmax` (the
larger share when both). It returns `0` otherwise, and for no draws.
"""
function exclVolPiling(
    c1s::AbstractVector{<:Real};
    cmin::Float64 = EXCL_VOL_CORR_BOUNDS[1],
    cmax::Float64 = EXCL_VOL_CORR_BOUNDS[2],
    share::Float64 = EXCL_VOL_PILE_SHARE,
)::Int
    isempty(c1s) && return 0
    lo = count(<(cmin), c1s) / length(c1s)
    hi = count(>(cmax), c1s) / length(c1s)
    max(lo, hi) >= share || return 0
    return hi >= lo ? 1 : -1
end

"""
    _twoBranches(ll) -> Bool

Whether the log-likelihood scan `ll` over c1 has two prominent interior
maxima. Each must have a prominence of at least `C1_KINK_PROMINENCE` nats,
and their tops must lie within `C1_KINK_GAP` nats of each other. That is a
second branch the sampler would pick up. A low-mass branch is not a kink.

# Returns
- `Bool`.

# Exceptions
- None.
"""
function _twoBranches(ll::AbstractVector{<:Real})::Bool
    peaks = peakproms(findmaxima(ll); min = C1_KINK_PROMINENCE)
    length(peaks.indices) ≥ 2 || return false
    tops = sort(ll[peaks.indices]; rev = true)
    return tops[2] ≥ tops[1] - C1_KINK_GAP
end

"""
Whether the c1 profile has a kink at the draws `ξs`. A kink is the signature of a
profile that switches between basins. At up to `C1_KINK_DRAWS` draws taken evenly from
`ξs`, the scan is searched for prominent maxima. The profile is kinked when at least a
share `C1_KINK_SHARE` of the draws has two maxima whose tops lie within `C1_KINK_GAP`
nats. A basin pinned at a bound is not a basin (see `EXCL_VOL_CORR_BOUNDS`).

This is asked every few hundred draws of a profiled run after warm-up (see `_chainRunner`).
A kink stops the run, and `runModel` then samples c1 instead.

# Returns
- `Bool`.
"""
function _c1Kinked(
    fw::ForwardCache, wls::WLSData, tab::_C1Tables, ξs::AbstractVector{<:SVector},
)::Bool
    r = _c1KinkCount(fw, wls, tab, ξs)
    return r.nLooked > 0 && r.nKinked ≥ C1_KINK_SHARE * r.nLooked
end

"""
The count behind [`_c1Kinked`](@ref): of the draws it looks at, how many have two basins.

# Returns
- `(; nLooked, nChecked, nKinked)`: the draws looked at, those of them with a finite scan,
    and the ones whose scan has two or more competing basins.
"""
function _c1KinkCount(
    fw::ForwardCache, wls::WLSData, tab::_C1Tables, ξs::AbstractVector{<:SVector},
)
    isempty(ξs) && return (nLooked = 0, nChecked = 0, nKinked = 0)
    Q = size(fw.gc, 1)
    dof = Q - 2
    A, B, C = zeros(Q), zeros(Q), zeros(Q)
    chis = zeros(length(tab.cs))
    ll = zeros(length(tab.cs))
    idx = unique(round.(Int, range(1, length(ξs); length = min(C1_KINK_DRAWS, length(ξs)))))
    nKinked = 0
    nChecked = 0
    for i in idx
        ξ = ξs[i]
        _intensityTerms!(A, B, C, fw.gc, ξ[1], _contrasts(ξ))
        _scanChi2!(chis, A, B, C, tab, wls)
        # Cheap pre-check, no allocation: fewer than two local maxima cannot be two basins,
        # so the allocating peak search runs only on scans that might have them
        half = dof / 2
        finite = true
        @inbounds for j in eachindex(chis)
            v = -half * chis[j]
            ll[j] = v
            finite &= isfinite(v)
        end
        finite || continue
        nChecked += 1
        nTop = 0
        @inbounds for j in (firstindex(ll)+1):(lastindex(ll)-1)
            nTop += (ll[j] ≥ ll[j-1]) & (ll[j] ≥ ll[j+1])
        end
        nTop ≥ 2 && _twoBranches(ll) && (nKinked += 1)
    end
    return (nLooked = length(idx), nChecked, nKinked)
end
