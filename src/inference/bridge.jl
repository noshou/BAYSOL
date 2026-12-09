# SPDX-License-Identifier: LGPL-3.0-or-later

# Bridge sampling (Meng and Wong): the log mass of one posterior mode from its draws.

using ..Runtime: tmapBlocks
using LinearAlgebra: LowerTriangular, cholesky, diag, inv, issuccess, Symmetric
using Random: AbstractRNG
using Statistics: median

"""
`q[p] = ‖L⁻¹(W[p, :] − μ)‖²` for every row of `W`, where `linv` is L⁻¹ (lower triangular).
It is vectorized across the rows. The columns of `W` are contiguous, so every inner loop
runs down a column.
"""
function _quadform!(q::AbstractVector{Float64}, t::AbstractVector{Float64},
    W::AbstractMatrix{Float64}, μ::Vector{Float64},
    linv::Matrix{Float64})
    n, d = size(W)
    fill!(q, 0.0)
    for i in 1:d
        fill!(t, 0.0)
        for j in 1:i
            c = linv[i, j]
            m = μ[j]
            @inbounds @fastmath @simd for p in 1:n
                t[p] += c * (W[p, j] - m)
            end
        end
        @inbounds @fastmath @simd for p in 1:n
            q[p] += t[p] * t[p]
        end
    end
    return q
end

"""
`P[p, :] = μ + L·Z[p, :]` for every row: points of N(μ, LLᵀ) drawn from standard normal
rows, vectorized across the rows.
"""
function _affine!(
    P::Matrix{Float64},
    Z::Matrix{Float64},
    μ::Vector{Float64},
    L::Matrix{Float64},
)
    n, d = size(Z)
    for i in 1:d
        m = μ[i]
        @inbounds @simd for p in 1:n
            P[p, i] = m
        end
        for j in 1:i
            c = L[i, j]
            @inbounds @fastmath @simd for p in 1:n
                P[p, i] += c * Z[p, j]
            end
        end
    end
    return P
end

"""
Exponentials of the log ratios `l` relative to `shift`. The exponent is clamped to
±`BRIDGE_CLAMP`, so no sum can overflow and no infinity reaches the `@fastmath` loops.
A zero density (`l = -Inf`) becomes the smallest weight.
"""
function _weights(l::Vector{Float64}, shift::Float64)
    w = similar(l)
    @inbounds for p in eachindex(l)
        x = l[p] - shift
        w[p] = exp(isnan(x) ? -BRIDGE_CLAMP : clamp(x, -BRIDGE_CLAMP, BRIDGE_CLAMP))
    end
    return w
end


"""
One bridge-sampling estimate of log Z from the draws `Wb` of the mode, with log densities
`logpB`. A Gaussian proposal g is fitted to the other half, `Wa`. Meng and Wong's optimal
bridge iteration then runs to its fixed point,

    r ← (N₁/N₂) Σⱼ lⱼ / (s₁lⱼ + s₂r)  /  Σᵢ 1 / (s₁lᵢ + s₂r),    l = p/g,

with `i` over the draws, `j` over the proposal points and `s₁ = N₁/(N₁+N₂)`,
`s₂ = N₂/(N₁+N₂)`. The ratios are taken relative to the median draw ratio.

# Arguments
- `Wa`, `Wb::AbstractMatrix{Float64}`: the fitting half and
    the estimating half of the mode's draws, one draw per row.
- `logpB::AbstractVector`: log π at the rows of `Wb`.
- `logp`: `w -> log π(w)`, called on a `Vector{Float64}`;
    a non-finite value counts as zero density.
- `rng::AbstractRNG`: the source of the proposal points.

# Returns
- `Float64`: the estimate of log Z (`NaN` if the proposal
    covariance is singular or a draw's density is `NaN`).

# Exceptions
- None.
"""
function _bridgeHalf(wa::AbstractMatrix{Float64}, wb::AbstractMatrix{Float64},
    logpB::AbstractVector{<:Real}, logp,
    rng::AbstractRNG)::Float64
    n1, d = size(wb)
    na = size(wa, 1)
    any(isnan, logpB) && return NaN
    # the proposal: the Gaussian fitted to the fitting half
    μ = [sum(view(wa, :, j)) / na for j in 1:d]
    X = wa .- μ'
    Σ = (X' * X) ./ (na - 1)
    F = cholesky(Symmetric(Σ + 1e-10 * max(1.0, maximum(diag(Σ))) * one(Σ)); check = false)
    issuccess(F) || return NaN
    L = Matrix(F.L)
    linv = Matrix(inv(LowerTriangular(L)))
    # log of the Gaussian's normalization
    c0 = sum(log, diag(L)) + d / 2 * LOG_TWO_PI
    n2 = n1
    q = Vector{Float64}(undef, max(n1, n2))
    t = similar(q)

    # the log ratios l = log p − log g at the draws
    l1 = Vector{Float64}(undef, n1)
    _quadform!(view(q, 1:n1), view(t, 1:n1), wb, μ, linv)
    @inbounds @fastmath @simd for i in 1:n1
        l1[i] = logpB[i] + q[i] / 2 + c0
    end
    # and at the proposal points
    Z = randn(rng, n2, d)
    P = Matrix{Float64}(undef, n2, d)
    _affine!(P, Z, μ, L)
    lp2 = Vector{Float64}(undef, n2)
    tmapBlocks(n2, 128) do blk
        w = Vector{Float64}(undef, d)
        for p in blk
            for i in 1:d
                w[i] = P[p, i]
            end
            v = logp(w)
            lp2[p] = isfinite(v) ? v : -Inf
        end
        nothing
    end
    _quadform!(view(q, 1:n2), view(t, 1:n2), P, μ, linv)
    l2 = Vector{Float64}(undef, n2)
    @inbounds for p in 1:n2
        # −Inf stays −Inf, handled by _weights
        l2[p] = lp2[p] + q[p] / 2 + c0
    end
    # the fixed point, in the scale of the median draw ratio
    shift = median(l1)
    e1 = _weights(l1, shift)
    e2 = _weights(l2, shift)
    s1 = n1 / (n1 + n2)
    s2 = n2 / (n1 + n2)
    r = 1.0
    for _ in 1:BRIDGE_MAX_ITER
        num = 0.0
        den = 0.0
        @inbounds @fastmath @simd for p in 1:n2
            num += e2[p] / (s1 * e2[p] + s2 * r)
        end
        @inbounds @fastmath @simd for i in 1:n1
            den += 1 / (s1 * e1[i] + s2 * r)
        end
        new = (n1 / n2) * num / den
        (isfinite(new) && new > 0) || return NaN
        done = abs(log(new) - log(r)) < BRIDGE_TOL
        r = new
        done && break
    end
    return log(r) + shift
end

"""
Bridge-sampling estimate of the log mass of one mode from its draws. [`_bridgeHalf`](@ref)
runs twice, each half of the draws fitting the proposal for the other, and the two estimates
are averaged. Half the difference of the two halves gives the error.

# Arguments
-  `W::AbstractMatrix`: the mode's draws in the sampler's whitened coordinates, one draw per
    row, in sampling order (the halves are the first and the second half of the sequence).
-  `logpDraws::AbstractVector`: log π at the rows of `W`.
-  `logp`: `w -> log π(w)`.
-  `rng::AbstractRNG`: the source of the proposal points.

# Returns
-   `NamedTuple` `(logZ, err)`: the estimate of log Z and half the difference between
    the two halves' estimates (an approximate standard error of the mean, in nats).

# Exceptions
- None.
"""
function bridgeLogmass(
    W::AbstractMatrix,
    logpDraws::AbstractVector,
    logp,
    rng::AbstractRNG,
)
    n = size(W, 1)
    h = n ÷ 2
    a = _bridgeHalf(
        view(W, 1:h, :),
        view(W, (h+1):n, :),
        view(logpDraws, (h+1):n),
        logp,
        rng,
    )
    b = _bridgeHalf(view(W, (h+1):n, :), view(W, 1:h, :), view(logpDraws, 1:h), logp, rng)
    return (logZ = (a + b) / 2, err = abs(a - b) / 2)
end
