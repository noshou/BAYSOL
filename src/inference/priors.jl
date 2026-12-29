# SPDX-License-Identifier: GPL-3.0-or-later

# The priors of ξ = (ρₑ, δρ₁, δρ₂, δρ₃), and the map to the unconstrained θ.

using Distributions
using StaticArrays
using LogExpFunctions: logit, logistic, loglogistic
using ..PhysicalConstants: UNIT_OF_δρ


"""
The report key of each coordinate of ξ, in ξ order. These are the keys of `runModel`'s
parameter dictionaries.
"""
paramKeys(::ξ_priors) = ("slvntEDns", "deltaRho1", "deltaRho2", "deltaRho3")

"[`paramKeys`](@ref) of a run with `N` sampled parameters: c1 is the fifth when `N = 5`."
paramKeys(p::ξ_priors, N::Integer) =
    N == 5 ? (paramKeys(p)..., "exclVolCorr") : paramKeys(p)

# ---------------------------------------------------------------------------
#   Prior on the bulk electron density
# ---------------------------------------------------------------------------

"""
Prior distribution for the bulk electron density ρₑ: a LogNormal whose mean and standard
deviation match those of [`BulkElectronDensity.ρₑ`](@ref BAYSOL.BulkElectronDensity.ρₑ).

With μ = ρₑ and σ its standard deviation, the LogNormal parameters are:

    σ_ln = √(ln(1 + σ²/μ²))
    μ_ln = ln(μ) − σ_ln²/2

# Arguments
- `pH::Real`: pH of the solution; forwarded to `BulkElectronDensity.ρₑ`.
- `σ_pH::Real`: standard uncertainty on pH; must be ≥ 0.
- `solutes::Vector{Solute}`: the buffer's components, **excluding the measured
    macromolecule** (see [`Solute`](@ref)). Empty means pure water.

# Keywords
- `t::Real=DEFAULT_TEMPERATURE_C`: sample temperature in °C, forwarded to
    `BulkElectronDensity.ρₑ`.
- `pmvFallbackUncert::Real=PMV_FALLBACK_UNCERT`: uncertainty, cm³ mol⁻¹, of a
    non-biological solute whose table row states none; forwarded to
    `BulkElectronDensity.ρₑ`.

# Returns
- `LogNormal{Float64}`: prior distribution over ρₑ.

# Exceptions
- `DomainError`: thrown if `σ_pH` < 0, or if `pmvFallbackUncert` is not finite and
    above 0.
"""
function ρₑ_prior(
    pH::Real,
    σ_pH::Real,
    solutes::Vector{Solute};
    t::Real = DEFAULT_TEMPERATURE_C,
    pmvFallbackUncert::Real = PMV_FALLBACK_UNCERT,
)::LogNormal{Float64}

    σ_pH < 0 && throw(DomainError(σ_pH, "σ_pH must be ≥ 0"))

    μ, σ = BulkElectronDensity.ρₑ(pH, σ_pH, solutes; t = t, pmvFallbackUncert)

    σ_ln = sqrt(log(1 + (σ / μ)^2))
    μ_ln = log(μ) - σ_ln^2 / 2

    return LogNormal(μ_ln, σ_ln)
end

# ---------------------------------------------------------------------------
#   Hydration-shell contrasts δρ₁, δρ₂, δρ₃
# ---------------------------------------------------------------------------

"""
Prior distributions for δρ₁ and δρ₂, the changes in bulk solvent electron density at the
surface for convex and concave beads respectively.

CRYSOL3 limits the bead contrasts to [`BOUNDS_δρ₁₂`](@ref) (in units of 0.03) and defaults
them to 1, the mode. δρ₁ and δρ₂ are Beta priors stretched onto those bounds. Their Beta
parameters come from the mode `m = (MODE_δρ₁₂ − X)/W` and the concentration κ:

    u ~ Beta(α, β),  δρ = X + W·u,  α = 1 + m·κ,  β = 1 + (1 − m)·κ,  W = Y − X

so the mode of δρ is [`MODE_δρ₁₂`](@ref) and κ sets the spread. δρ₃ uses the cavity bounds
instead (see [`_δρ₃_prior`](@ref)).

# Arguments
- `κ::Real`: the concentration κ = α + β − 2 > 0 shared by both priors
    (default in the sampler: [`κ_δρ₁₂`](@ref)).

# Keywords
- `bounds::NTuple{2,<:Real} = BOUNDS_δρ₁₂`: the support `(X, Y)` of both priors.
- `mode::Real = MODE_δρ₁₂`: their mode, strictly inside `bounds`.

# Returns
- `(δρ₁, δρ₂)::NTuple{2,BoundedBeta}`: two identical
    `LocationScale(-10, 12, Beta(1 + 11κ/12, 1 + κ/12))` priors on [-10, 2] (with the
    default keywords).

# Exceptions
- `DomainError`: κ ≤ 0, `bounds` not ordered or `mode` not strictly inside them.
"""
function _δρ₁₂_priors(
    κ::Real;
    bounds::NTuple{2,<:Real} = BOUNDS_δρ₁₂,
    mode::Real = MODE_δρ₁₂,
)::Tuple{BoundedBeta,BoundedBeta}
    if (κ <= 0)
        throw(DomainError(κ, "the prior concentration κ must be positive"))
    elseif !(bounds[1] < mode < bounds[2])
        throw(DomainError((bounds, mode), "mode must lie strictly inside the bounds"))
    end

    X = Float64(bounds[1])
    W = Float64(bounds[2] - bounds[1])

    # mode of u that puts δρ's mode at `mode` (11/12 for CRYSOL's 1 on [-10, 2])
    m = (mode - X) / W
    α = 1 + m * κ
    β = 1 + (1 - m) * κ
    u = Beta(α, β)

    return (LocationScale(X, W, u), LocationScale(X, W, u))
end


"""
Prior distribution for the change in solvent density in cavities, δρ₃.

"Cavity" is a SASA class: a shell point is CAVITY if it is an enclosed void the probe cannot
escape from. Let φ = ρ_cavity/ρₑ be the density of the water in cavities as a fraction of
bulk (φ = 1 is bulk-density water, φ = 0 an empty void). The cavity contrast is the excess
electron density over bulk, `UNIT_OF_δρ·δρ₃ = (φ − 1)·ρₑ`, in units of 0.03.

With ρₑ fixed at ρ̄ₑ and φ ∈ [0, `φ_max`], the bounds are
δρ₃ ∈ [−ρ̄ₑ/UNIT_OF_δρ, (φ_max − 1)·ρ̄ₑ/UNIT_OF_δρ]. δρ₃ is a Beta prior stretched onto
these bounds. Its mode is at δρ₃ = 0, i.e. `u = φ_max⁻¹`:

    u ~ Beta(α, β),  δρ₃ = X + W·u,  α = 1 + κ/φ_max,  β = 1 + (1 − φ_max⁻¹)·κ

The sampler draws δρ₃ directly on these fixed bounds. φ is not a parameter. It only sets the
bounds and the mode.

# Arguments
- `κ::Real`: the concentration κ = α + β − 2 > 0 (default in the sampler:
    [`κ_δρ₃`](@ref)).
- `ρ̄ₑ::Real`: the bulk solvent electron density fixing the bounds, e·Å⁻³
    (the sampler passes the mean of [`ρₑ_prior`](@ref)).

# Returns
- `δρ₃::BoundedBeta`:
    `LocationScale(−ρ̄ₑ/UNIT_OF_δρ, φ_max·ρ̄ₑ/UNIT_OF_δρ,
    Beta(1 + κ/φ_max, 1 + (1 − 1/φ_max)·κ))`.

# Exceptions
- `DomainError`: κ ≤ 0, ρ̄ₑ ≤ 0 or `φ_max` ≤ 0.
"""
function _δρ₃_prior(κ::Real, ρ̄ₑ::Real; φ_max::Real = φ_max)::BoundedBeta
    if (κ <= 0)
        throw(DomainError(κ, "the prior concentration κ must be positive"))
    elseif (ρ̄ₑ <= 0)
        throw(DomainError(ρ̄ₑ, "the mean electron density ρ̄ₑ must be positive"))
    elseif !(φ_max > 0)
        throw(DomainError(φ_max, "φ_max must be positive"))
    end

    X = -ρ̄ₑ / UNIT_OF_δρ
    W = φ_max * ρ̄ₑ / UNIT_OF_δρ

    α = 1 + κ/φ_max
    β = 1 + (1 - 1/φ_max) * κ
    u = Beta(α, β)

    return LocationScale(X, W, u)
end

"""
Priors on the three hydration-shell contrasts (δρ₁, δρ₂, δρ₃), in units of
[`UNIT_OF_δρ`](@ref). Each is a Beta stretched onto a bounded interval, with its mode at
CRYSOL3's default (1, 1, 0).

# Arguments
- `κ_δρ₁₂::Real`: concentration κ > 0 of the convex/concave (δρ₁/δρ₂) priors.
- `κ_δρ₃::Real`: concentration κ > 0 of the cavity (δρ₃) prior.
- `ρ̄ₑ::Real`: bulk solvent electron density fixing δρ₃'s bounds, e·Å⁻³.

# Keywords
- `bounds_δρ₁₂::NTuple{2,<:Real} = BOUNDS_δρ₁₂`, `mode_δρ₁₂::Real = MODE_δρ₁₂`:
    the support and mode of the δρ₁/δρ₂ priors, see [`_δρ₁₂_priors`](@ref).
- `φ_max::Real = φ_max`: the upper bound of the cavity occupancy, which sets δρ₃'s support.

# Returns
- `δρ₁::BoundedBeta`: convex-bead contrast prior on [-10, 2].
- `δρ₂::BoundedBeta`: concave-bead contrast prior on [-10, 2].
- `δρ₃::BoundedBeta`: cavity-bead contrast prior on
    [−`ρ̄ₑ/UNIT_OF_δρ`, (`φ_max` − 1)·`ρ̄ₑ/UNIT_OF_δρ`].

# Exceptions
- `DomainError`: `κ_δρ₁₂` ≤ 0, `κ_δρ₃` ≤ 0, ρ̄ₑ ≤ 0, `φ_max` ≤ 0, or `mode_δρ₁₂` not
    strictly inside `bounds_δρ₁₂`.
"""
function δρ_prior(
    κ_δρ₁₂::Real,
    κ_δρ₃::Real,
    ρ̄ₑ::Real;
    bounds_δρ₁₂::NTuple{2,<:Real} = BOUNDS_δρ₁₂,
    mode_δρ₁₂::Real = MODE_δρ₁₂,
    φ_max::Real = φ_max,
)::Tuple{
    BoundedBeta,
    BoundedBeta,
    BoundedBeta,
}
    δρ₁_prior, δρ₂_prior = _δρ₁₂_priors(κ_δρ₁₂; bounds = bounds_δρ₁₂, mode = mode_δρ₁₂)
    (δρ₁_prior, δρ₂_prior, _δρ₃_prior(κ_δρ₃, ρ̄ₑ; φ_max = φ_max))
end

"""
    c1Prior(lo::Real = EXCL_VOL_CORR_BOUNDS[1], hi::Real = EXCL_VOL_CORR_BOUNDS[2])

The prior of the excluded-volume correction c1: `Uniform` on `(lo, hi)`. To change the prior
family, change only this function.

# Returns
-   `ContinuousUnivariateDistribution`: the c1 prior, bounded (its `extrema` are the
    c1 bounds the logit transform uses).

# Exceptions
- `ArgumentError` if `lo ≥ hi`.
"""
function c1Prior(
    lo::Real = EXCL_VOL_CORR_BOUNDS[1],
    hi::Real = EXCL_VOL_CORR_BOUNDS[2],
)::ContinuousUnivariateDistribution
    lo < hi || throw(ArgumentError("c1 bounds need lo < hi, got ($lo, $hi)"))
    return Uniform(Float64(lo), Float64(hi))
end

# ---------------------------------------------------------------------------
#   Parameter transform and Jacobian
# ---------------------------------------------------------------------------

"""
log|dx/dt| of the scaled-logistic map x = L + W·σ(t): log W + log σ(t) + log(1 − σ(t)).
It is written with `loglogistic`, so it stays finite for any t.
"""
_tLogjac(t::Real, W::Real) = log(W) + loglogistic(t) + loglogistic(-t)

"""
    ξ ∈ (0,∞) × (-10,2) × (-10,2) × (L₃,L₃+W₃)  ⟶  θ ∈ ℝ⁴

Here (L, L + W) = `BOUNDS_δρ₁₂`, and (L₃, L₃ + W₃) is the support of the δρ₃ prior. The
sampler works in unconstrained coordinates, with σ(t) = 1/(1 + e⁻ᵗ):

    ρₑ = eᵃ,  δρₖ = Lₖ + Wₖ·σ(tₖ)  (k = 1, 2, 3),  θ = ⟨a, t₁, t₂, t₃⟩ ∈ ℝ⁴

    ln p(θ) = ln p(ξ(θ)) + a + Σₖ [ln Wₖ + ln σ(tₖ) + ln(1 − σ(tₖ))]

In θ-space, the Beta priors plus the Jacobian give
α ln σ(tₖ) + β ln(1 − σ(tₖ)) − ln B(α, β), with the ln Wₖ terms cancelled.

# Arguments
- `ξ::SVector{4,<:Real} = (ρₑ, δρ₁, δρ₂, δρ₃)`: the physical fit
    parameters, in ξ-space. ρₑ > 0; δρ₁, δρ₂ ∈ (-10, 2); δρ₃ ∈ (L₃, L₃ + W₃).
- `p::ξ_priors`: supplies (L, W) = (`p.δρ₁_prior.μ`, `p.δρ₁_prior.σ`) (and δρ₂'s) and
    (L₃, W₃) = (`p.δρ₃_prior.μ`, `p.δρ₃_prior.σ`).

# Returns
- `θ::SVector{4,<:Real} = (a, t₁, t₂, t₃)`: the unconstrained ℝ⁴ vector.
- `corr::Real = ln|det(∂ξ/∂θ)|`: the log-Jacobian correction.

# Exceptions
- `DomainError`: ξ lies outside the domain above.
"""
function Θ(ξ::SVector{4,<:Real}, p::ξ_priors)
    a  = log(ξ[1])
    t₁ = logit((ξ[2] - p.δρ₁_prior.μ) / p.δρ₁_prior.σ)
    t₂ = logit((ξ[3] - p.δρ₂_prior.μ) / p.δρ₂_prior.σ)
    t₃ = logit((ξ[4] - p.δρ₃_prior.μ) / p.δρ₃_prior.σ)
    θ  = SVector{4}(a, t₁, t₂, t₃)
    return θ, logjac(θ, p)
end

"""
[`Θ`](@ref) of the five-parameter ξ = (ρₑ, δρ₁, δρ₂, δρ₃, c1). c1 goes through the same
logit as the δρ, on its uniform prior's bounds: t₅ = logit((c1 − lo)/(hi − lo)).
"""
function Θ(ξ::SVector{5,<:Real}, p::ξ_priors)
    θ4, _ = Θ(SVector{4}(ξ[1], ξ[2], ξ[3], ξ[4]), p)
    lo, hi = extrema(p.c1Prior)
    θ = SVector{5}(θ4..., logit((ξ[5] - lo) / (hi - lo)))
    return θ, logjac(θ, p)
end

"""
Inverse of [`Θ`](@ref): θ-space (unconstrained ℝ⁴) back to ξ-space.

# Arguments
- `θ::SVector{4,<:Real} = (a, t₁, t₂, t₃)`: unconstrained ℝ⁴.
- `p::ξ_priors`: supplies (L, W) and (L₃, W₃), as in [`Θ`](@ref).

# Returns
- `ξ::SVector{4,<:Real} = (ρₑ, δρ₁, δρ₂, δρ₃)`
"""
function Ξ(θ::SVector{4,<:Real}, p::ξ_priors)
    return SVector{4}(
        exp(θ[1]),
        p.δρ₁_prior.μ + p.δρ₁_prior.σ * logistic(θ[2]),
        p.δρ₂_prior.μ + p.δρ₂_prior.σ * logistic(θ[3]),
        p.δρ₃_prior.μ + p.δρ₃_prior.σ * logistic(θ[4]),
    )
end

"""
[`Ξ`](@ref) of the five-parameter θ = (a, t₁, t₂, t₃, t₅), with c1 = lo + (hi − lo)·σ(t₅).
"""
function Ξ(θ::SVector{5,<:Real}, p::ξ_priors)
    lo, hi = extrema(p.c1Prior)
    return SVector{5}(
        Ξ(SVector{4}(θ[1], θ[2], θ[3], θ[4]), p)..., lo + (hi - lo) * logistic(θ[5]),
    )
end

"""
ln|det(∂ξ/∂θ)| of [`Ξ`](@ref) at θ: the Jacobian correction that [`_logπ`](@ref) adds. It is
the same as the `corr` that [`Θ`](@ref) returns for ξ = Ξ(θ):

    a + Σₖ [ln Wₖ + ln σ(tₖ) + ln(1 - σ(tₖ))]

# Arguments
- `θ::SVector{4,<:Real} = (a, t₁, t₂, t₃)`.
- `p::ξ_priors`: supplies W = `p.δρ₁_prior.σ`, `p.δρ₂_prior.σ` and W₃ = `p.δρ₃_prior.σ`.

# Returns
- `Real`: the log-Jacobian.
"""
logjac(θ::SVector{4,<:Real}, p::ξ_priors) =
    θ[1] + _tLogjac(θ[2], p.δρ₁_prior.σ) + _tLogjac(θ[3], p.δρ₂_prior.σ) +
    _tLogjac(θ[4], p.δρ₃_prior.σ)

logjac(θ::SVector{5,<:Real}, p::ξ_priors) =
    logjac(SVector{4}(θ[1], θ[2], θ[3], θ[4]), p) +
    _tLogjac(θ[5], maximum(p.c1Prior) - minimum(p.c1Prior))

# ---------------------------------------------------------------------------
#   The priors of ξ, their moments and z-scores
# ---------------------------------------------------------------------------

"""
Generates the physical prior distributions of ξ.

# Arguments
- `pH::Real`: pH of the solution, forwarded to `BulkElectronDensity.ρₑ`.
- `σ_pH::Real`: standard uncertainty on pH.
- `solutes::Vector{Solute}`: the species in solution.

# Keywords
- `t::Real = DEFAULT_TEMPERATURE_C`: sample temperature in °C, forwarded to
    [`ρₑ_prior`](@ref).
- `κ_δρ₁₂::Real = κ_δρ₁₂`: concentration of the δρ₁/δρ₂ priors, forwarded to
    [`δρ_prior`](@ref).
- `κ_δρ₃::Real = κ_δρ₃`: concentration of the δρ₃ prior, forwarded to [`δρ_prior`](@ref).
- `pmvFallbackUncert::Real = PMV_FALLBACK_UNCERT`: forwarded to [`ρₑ_prior`](@ref).
- `bounds_δρ₁₂`, `mode_δρ₁₂`, `φ_max`: the support and mode of the δρ priors, and the cavity
    occupancy bound (defaults `BOUNDS_δρ₁₂`, `MODE_δρ₁₂`, `φ_max`), forwarded to
    [`δρ_prior`](@ref).

# Returns
- `ξ_priors`: the priors. δρ₃'s bounds are fixed at the mean of the ρₑ prior.
"""
function _calc_ξ_priors(
    pH::Real,
    σ_pH::Real,
    solutes::Vector{Solute};
    t::Real = DEFAULT_TEMPERATURE_C,
    κ_δρ₁₂::Real = κ_δρ₁₂,
    κ_δρ₃::Real = κ_δρ₃,
    pmvFallbackUncert::Real = PMV_FALLBACK_UNCERT,
    bounds_δρ₁₂::NTuple{2,<:Real} = BOUNDS_δρ₁₂,
    mode_δρ₁₂::Real = MODE_δρ₁₂,
    φ_max::Real = φ_max,
)::ξ_priors
    ρₑ = ρₑ_prior(pH, σ_pH, solutes; t = t, pmvFallbackUncert = pmvFallbackUncert)
    δρ₁, δρ₂, δρ₃ = δρ_prior(
        κ_δρ₁₂, κ_δρ₃, mean(ρₑ); bounds_δρ₁₂ = bounds_δρ₁₂, mode_δρ₁₂ = mode_δρ₁₂,
        φ_max = φ_max,
    )
    return ξ_priors(ρₑ, δρ₁, δρ₂, δρ₃)
end

"""
    withC1Prior(p::ξ_priors, lo::Real, hi::Real) -> ξ_priors

`p` with the `Uniform` prior of c1 on `(lo, hi)`, the bounds the c1 tables were built for.
The prior matters only when c1 is sampled ([`sampleC1`](@ref)).

# Returns
- `ξ_priors`: the same δρ and ρₑ priors, a new c1 prior.

# Exceptions
- `ArgumentError` if `lo ≥ hi`.
"""
function withC1Prior(p::ξ_priors, lo::Real, hi::Real)::ξ_priors
    return ξ_priors(p.ρₑ_prior, p.δρ₁_prior, p.δρ₂_prior, p.δρ₃_prior, c1Prior(lo, hi))
end

"""
Generates an initial physical parameter vector ξ₀, one draw from each prior.

# Arguments
- `p::ξ_priors`: the priors to draw from.

# Returns
- `ξ₀::SVector{4,<:Real} = (ρₑ, δρ₁, δρ₂, δρ₃)`.
"""
function _ξ₀(p::ξ_priors, rng::AbstractRNG = Random.default_rng())::SVector{4,<:Real}
    ρₑ = rand(rng, p.ρₑ_prior)
    δρ₁ = rand(rng, p.δρ₁_prior)
    δρ₂ = rand(rng, p.δρ₂_prior)
    δρ₃ = rand(rng, p.δρ₃_prior)
    return SVector(ρₑ, δρ₁, δρ₂, δρ₃)
end

_ξ₀(p::ξ_priors, ::Val{4}, rng::AbstractRNG = Random.default_rng()) = _ξ₀(p, rng)
θ_prior_moments(p::ξ_priors, ::Val{4}) = θ_prior_moments(p)

"""
[`_ξ₀`](@ref) with c1 as a fifth coordinate: one more draw, from `p.c1Prior`.
"""
function _ξ₀(
    p::ξ_priors, ::Val{5}, rng::AbstractRNG = Random.default_rng(),
)::SVector{5,<:Real}
    ξ = _ξ₀(p, rng)
    return SVector(ξ..., rand(rng, p.c1Prior))
end

"""
[`θ_prior_moments`](@ref) of the five-parameter θ. The logit of c1's `Uniform` prior is that
of a Beta(1, 1) on the unit interval, so its moments are digamma(1) − digamma(1) = 0 and
√(2·trigamma(1)).
"""
function θ_prior_moments(p::ξ_priors, ::Val{5})
    μ, σ = θ_prior_moments(p)
    return SVector(μ..., 0.0), SVector(σ..., sqrt(2 * trigamma(1.0)))
end

"""
Per-coordinate prior mean and standard deviation in θ-space. [`_standardize`](@ref) and the
[`_SamplingSpace`](@ref) map use them to rescale θ before it goes to AdvancedHMC.jl, and
[`priorZScores`](@ref) uses them too.

These are exact. a = ln ρₑ is Normal(`μ_ln`, `σ_ln`). For tₖ = logit(uₖ) with
uₖ ~ Beta(α, β):

    E[t] = ψ(α) - ψ(β),    Var[t] = ψ₁(α) + ψ₁(β)

(ψ the digamma, ψ₁ the trigamma function).

# Arguments
- `p::ξ_priors`: the priors.

# Returns
- `(μ, σ)::Tuple{SVector{4,Float64},SVector{4,Float64}}`: per-coordinate
    θ-space prior mean and standard deviation.
"""
function θ_prior_moments(p::ξ_priors)::Tuple{SVector{4,Float64},SVector{4,Float64}}
    μ₁, σ₁ = _logitMoments(p.δρ₁_prior.ρ)
    μ₂, σ₂ = _logitMoments(p.δρ₂_prior.ρ)
    μ₃, σ₃ = _logitMoments(p.δρ₃_prior.ρ)
    μ = SVector(p.ρₑ_prior.μ, μ₁, μ₂, μ₃)
    σ = SVector(p.ρₑ_prior.σ, σ₁, σ₂, σ₃)
    return μ, σ
end

"Mean and standard deviation of logit(u), u ~ b: (ψ(α) - ψ(β), √(ψ₁(α) + ψ₁(β)))."
function _logitMoments(b::Beta)
    α, β = params(b)
    return digamma(α) - digamma(β), sqrt(trigamma(α) + trigamma(β))
end

"""
Affine map from θ-space to a prior-standardized z-space, z = (θ − μ) / σ, with (μ, σ) from
[`θ_prior_moments`](@ref).

Under the prior, each z coordinate is roughly standard Normal, so the MAP search sees O(1)
scales throughout. NUTS samples a further whitened coordinate w, with z = ẑ + S·w (inverse:
[`_θ_of_w`](@ref)). The Jacobian `∏ᵢ σᵢ` is constant, so it is left out of the log density.

# Arguments
- `θ::SVector{N,<:Real}`: a θ-space point.
- `p::ξ_priors`: supplies (μ, σ) via [`θ_prior_moments`](@ref).

# Returns
- `SVector{N,<:Real}`: z.
"""
function _standardize(θ::SVector{N,<:Real}, p::ξ_priors) where {N}
    μ, σ = θ_prior_moments(p, Val(N))
    return (θ .- μ) ./ σ
end

"""
How many prior standard deviations a physical-space point ξ = (ρₑ, δρ₁, δρ₂, δρ₃) lies from
the prior `p`.

z = (θ − μ) / σ in θ-space, where θ = Θ(ξ, p), and (μ, σ) are the prior's per-coordinate
θ-space mean and standard deviation ([`θ_prior_moments`](@ref)).

# Arguments
- `ξ::SVector{N,<:Real}`: the physical-space point to score.
- `p::ξ_priors`: supplies (μ, σ) via [`θ_prior_moments`](@ref).
"""
function priorZScores(ξ::SVector{N,<:Real}, p::ξ_priors)::SVector{N,Float64} where {N}
    θ, _ = Θ(ξ, p)
    μ, σ = θ_prior_moments(p, Val(N))
    return (θ .- μ) ./ σ
end
