# SPDX-License-Identifier: LGPL-3.0-or-later

# Several posterior modes. Chains are grouped by mode, each mode's mass is estimated by
# bridge sampling, and the pooled draws are thinned to the modes' mass shares. NUTS chains
# do not jump between modes, so the chain count alone would weight them wrongly.

using LogExpFunctions: logsumexp


"""
Groups the chains into modes. `cube` is `draws × chains × quantities` (the parameters and
log π, after warm-up). Two chains are linked when their pairwise R̂ ([`convergence`](@ref))
is at most [`MODE_RHAT`](@ref). A mode is a connected group of linked chains.

# Returns
- `Vector{Int}`: the mode of every chain, numbered
    in order of the first chain that belongs to it.

# Exceptions
- None.
"""
function chainModes(cube::AbstractArray{<:Real,3})::Vector{Int}
    m = size(cube, 2)
    # No shortcut on the all-chain R̂. One far chain only raises it to about the limit.
    m == 1 && return ones(Int, m)
    mode = zeros(Int, m)
    nmodes = 0
    for start in 1:m
        mode[start] == 0 || continue
        nmodes += 1
        stack = [start]
        mode[start] = nmodes
        while !isempty(stack)
            a = pop!(stack)
            for b in 1:m
                mode[b] == 0 || continue
                r = convergence(view(cube, :, [a, b], :)).rhat
                # a pair is linked when every quantity agrees.
                # NaN (too few draws) counts as agreeing.
                if all(x -> isnan(x) || x ≤ MODE_RHAT, r)
                    mode[b] = nmodes
                    push!(stack, b)
                end
            end
        end
    end
    return mode
end

"""
The mass shares of the modes from their log masses: `softmax(logZ)`. A mode whose log
mass is not finite gets a zero share.

# Returns
- `Vector{Float64}` summing to 1.

# Exceptions
- None.
"""
function modeWeights(logZ::AbstractVector{<:Real})::Vector{Float64}
    lz = [isfinite(x) ? Float64(x) : -Inf for x in logZ]
    all(==(-Inf), lz) && return fill(1 / length(lz), length(lz))
    w = exp.(lz .- logsumexp(lz))
    return w ./ sum(w)
end

"""
Whether the mode weights cannot be trusted. Some mode's log mass has a
bridge-sampling error above [`BRIDGE_MAX_ERR`](@ref), and that error matters:
the mode's share would reach at least [`MODE_NEGLIGIBLE`](@ref) when its log
mass moves up or down by the error. A mode whose share stays negligible even
at its optimistic estimate cannot change the pool, whatever its error.

# Arguments
- `logZ`, `err`: the log mass and its error of every mode ([`bridgeLogmass`](@ref)).

# Returns
- `Bool`.

# Exceptions
- None.
"""
function weightsUncertain(logZ::AbstractVector{<:Real}, err::AbstractVector{<:Real})::Bool
    for m in eachindex(logZ)
        (isfinite(err[m]) && err[m] ≤ BRIDGE_MAX_ERR) && continue
        isfinite(logZ[m]) || continue
        for sgn in (-1, 1)
            lz = Float64.(logZ)
            lz[m] += sgn * (isfinite(err[m]) ? err[m] : 0.0)
            modeWeights(lz)[m] ≥ MODE_NEGLIGIBLE && return true
        end
    end
    return false
end

"""
The weights when the bridge-sampling errors are too large to apply the shares
([`weightsUncertain`](@ref)). A mode that is negligible even at its most optimistic estimate
(its log mass raised by its error, every other mode's lowered by theirs) gets weight 0. The
others are weighted by their chain counts, so the chains of the modes that can matter are
pooled as they came.

# Arguments
- `logZ`, `err`: the log mass and its error of every mode.
- `nchains::AbstractVector{Int}`: the chains of every mode.

# Returns
- `Vector{Float64}` summing to 1.

# Exceptions
- None.
"""
function uncertainWeights(
    logZ::AbstractVector{<:Real},
    err::AbstractVector{<:Real},
    nchains::AbstractVector{<:Integer},
)::Vector{Float64}
    e = [isfinite(x) ? Float64(x) : 0.0 for x in err]
    live = map(eachindex(logZ)) do m
        lz = [
            i == m ? Float64(logZ[i]) + e[i] : Float64(logZ[i]) - e[i] for
            i in eachindex(logZ)
        ]
        modeWeights(lz)[m] ≥ MODE_NEGLIGIBLE
    end
    any(live) || (live = trues(length(logZ)))
    w = Float64.(nchains) .* live
    return w ./ sum(w)
end

"""
How many post-warm-up draws per chain each mode keeps, so that the pooled draws carry the
modes' mass shares without repeating a draw. The mode most under-represented by its chain
count keeps all its draws. The others are thinned evenly to their share. A mode below
[`MODE_NEGLIGIBLE`](@ref) keeps none.

# Arguments
- `weights::AbstractVector`: the mass share of every mode.
- `nchains::AbstractVector{Int}`: the chains of every mode.
- `nPost::Int`: post-warm-up draws per chain.

# Returns
- `Vector{Int}`: draws kept per chain, per mode (at most `nPost`).

# Exceptions
- None.
"""
function drawsPerChain(
    weights::AbstractVector{<:Real},
    nchains::AbstractVector{<:Integer},
    nPost::Int,
)::Vector{Int}
    # share carried by one chain's whole run
    perChain = weights ./ nchains
    live = weights .≥ MODE_NEGLIGIBLE
    top = maximum(perChain[live]; init = 0.0)
    return [
        live[m] && top > 0 ? clamp(round(Int, nPost * perChain[m] / top), 0, nPost) : 0
        for m in eachindex(weights)
    ]
end

"""
`n` indices evenly spread over `1:total` (the thinning of one chain's draws).

# Returns
- `Vector{Int}`, increasing; empty for `n = 0`.
"""
function evenIndices(total::Int, n::Int)::Vector{Int}
    n ≤ 0 && return Int[]
    n ≥ total && return collect(1:total)
    return [clamp(round(Int, (i - 0.5) * total / n), 1, total) for i in 1:n]
end
