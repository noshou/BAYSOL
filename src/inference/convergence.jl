# SPDX-License-Identifier: GPL-3.0-or-later

# Chain diagnostics: what a run reports, the convergence gates, which chains are pooled.

"""
Convergence statistics of the post-warm-up draws, from MCMCDiagnosticTools.jl (Vehtari et
al., 2021, doi:10.1214/20-ba1221). They are the rank-normalized split R̂ (the larger of its
location and its folded scale-and-tail versions), the bulk ESS, and the tail ESS for the
5 % and 95 % quantiles.
Each chain is split in halves first, so a drifting chain shows up as two halves that
disagree.

# Arguments
- `x::AbstractArray{<:Real,3}`: the draws, `draws × chains × quantities`.

# Returns
    -   `NamedTuple` `(rhat, ess, essTail)` of vectors with one entry per quantity; all
        `NaN` when a chain has fewer than 8 draws (the stats need at least 4 per half).

# Exceptions
- None.
"""
function convergence(x::AbstractArray{<:Real,3})
    n, _, q = size(x)
    n < 8 && return (rhat = fill(NaN, q), ess = fill(NaN, q), essTail = fill(NaN, q))
    return (rhat = vec(MCMCDiagnosticTools.rhat(x; kind = :rank)),
        ess = vec(MCMCDiagnosticTools.ess(x; kind = :bulk)),
        essTail = vec(MCMCDiagnosticTools.ess(x; kind = :tail)))
end

"""
    OptimumReport

An optimum of the posterior that carries mass, i.e. a Laplace share of at least
[`OPTIMUM_MIN_SHARE`](@ref). [`infer`](@ref) found it by the MAP search, by its jittered
starts, or by L-BFGS from the draws of the first round of chains.

# Fields
- `ξ::Vector{Float64}`: the optimum, in the sampled parameters (ρₑ, δρ₁, δρ₂, δρ₃).
- `logmass::Float64`, `share::Float64`: its Laplace log-mass and its share of the
    total over the optima with a mass.
- `chains::Int`: chains at it at the end. A chain counts when at least
    [`OPTIMUM_CHAIN_FRACTION`](@ref) of its draws lie within [`OPTIMUM_CHAIN_RADIUS`](@ref)
    of the optimum, under its own Hessian.
- `started::Int`: of those, how many `infer` started there because fewer than
    [`OPTIMUM_MIN_CHAINS`](@ref) chains were.
"""
struct OptimumReport
    ξ::Vector{Float64}
    logmass::Float64
    share::Float64
    chains::Int
    started::Int
end

"""
    ChainDiagnostics

What the chains of one [`infer`](@ref) call looked like.

# Fields
- `nChains::Int`: chains run, those started at optima included (the last `nExtra`).
- `startScale::Vector{Float64}`: per chain, the signed distance of its start from the MAP,
    in posterior standard deviations, after any halving
    ([`CHAIN_JITTER_MAX_HALVINGS`](@ref)).
- `pooled::Vector{Bool}`: per chain, whether it was pooled.
- `reason::Vector{String}`: per chain, `"ok"` or why it was not pooled.
- `rhat::Vector{Float64}`: [`convergence`](@ref)'s R̂ over each mode's draws, the worst over
    the modes that keep draws. One entry per coordinate of ξ, then one for log π.
- `ess::Vector{Float64}`: the bulk effective sample size, same layout.
- `essTail::Vector{Float64}`: the tail effective sample size, same layout.
- `rewhitened::Float64`: 0, or the nats by which the first round found a better basin than
    the MAP search ([`BASIN_RESTART_NATS`](@ref)). The diagnostics then describe the second
    round.
- `mode::Vector{Int}`: per chain, the posterior mode it settled in (chains that agree,
    [`chainModes`](@ref)). It is 0 for a chain that was not pooled.
- `modeWeight::Vector{Float64}`: per mode, its share of the posterior mass. The pooled draws
    carry these shares.
- `modeLogmass::Vector{Float64}`: per mode, the bridge-sampling estimate of the log mass
    ([`bridgeLogmass`](@ref)).
- `modeErr::Vector{Float64}`: per mode, its approximate standard error in nats.
- `weightsUncertain::Bool`: whether a bridge-sampling error was too large to apply the
    weights ([`weightsUncertain`](@ref)). If so, the chains of the modes that can matter
    were pooled as they came, and `modeWeight` is each mode's share of those chains. A mode
    that is negligible even at its most optimistic estimate gets 0.
- `nAdapt::Int`: warm-up iterations per chain of the run these draws come from. This is the
    caller's `nAdapt`, or [`RETRY_N_ADAPT`](@ref) when the rerun was kept.
- `firstRhat::Float64`: the worst R̂ of the first run when [`infer`](@ref) reran (see
    [`RHAT_OK`](@ref)). NaN when it did not rerun.
- `retryKept::Bool`: whether the rerun's draws are the ones returned. False if there was no
    rerun, or if the first run's R̂ was no worse.
- `nExtra::Int`: chains started at an optimum that carries mass but had fewer than
    [`OPTIMUM_MIN_CHAINS`](@ref) chains at it after the first round. They are the last
    `nExtra` chains, and `startScale` is the distance of the optimum from the MAP.
- `optima::Vector{OptimumReport}`: the optima that carry mass, the best first.
"""
struct ChainDiagnostics
    nChains::Int
    startScale::Vector{Float64}
    pooled::Vector{Bool}
    reason::Vector{String}
    rhat::Vector{Float64}
    ess::Vector{Float64}
    essTail::Vector{Float64}
    rewhitened::Float64
    mode::Vector{Int}
    modeWeight::Vector{Float64}
    modeLogmass::Vector{Float64}
    modeErr::Vector{Float64}
    weightsUncertain::Bool
    nAdapt::Int
    firstRhat::Float64
    retryKept::Bool
    nExtra::Int
    optima::Vector{OptimumReport}
end

"""
The largest R̂ of `d`. It is `Inf` if there is none or any is NaN, since an R̂ that could
not be computed counts as not converged. A run that could not be judged then never beats
one that could.
"""
function _worstRhat(d::ChainDiagnostics)
    (isempty(d.rhat) || any(isnan, d.rhat)) && return Inf
    return maximum(d.rhat)
end

"""
The smallest of the effective sample sizes `v`. It is NaN if there are none or any is NaN,
since an ESS that could not be computed counts as not converged.
"""
_worstEss(v::AbstractVector) = (isempty(v) || any(isnan, v)) ? NaN : minimum(v)

"""
Why a run does not count as converged, from its worst R̂, smallest bulk ESS, and smallest
tail ESS. The problems are an R̂ not below [`RHAT_OK`](@ref) or not computable, and an ESS
not above [`ESS_MIN`](@ref) or not computable. NaN means "could not be computed" and is
never read as fine.

# Returns
- `Vector{String}`: one sentence per problem, empty for a converged run.
"""
function _convergenceProblems(rhat::Real, ess::Real, essTail::Real)
    out = String[]
    if !isfinite(rhat)
        push!(out, "R̂ could not be computed (too few draws, or a constant quantity)")
    elseif rhat >= RHAT_OK
        push!(out, "the worst R̂, $(round(rhat; digits = 3)), is not below $RHAT_OK")
    end
    for (name, v) in (("bulk", ess), ("tail", essTail))
        if isnan(v)
            push!(out, "the $name effective sample size could not be computed")
        elseif v <= ESS_MIN
            essText = round(v; digits = 1)
            push!(out, "the smallest $name ESS, $essText, is not above $ESS_MIN")
        end
    end
    return out
end

function _convergenceProblems(d::ChainDiagnostics)
    return _convergenceProblems(_worstRhat(d), _worstEss(d.ess), _worstEss(d.essTail))
end

"""
Which chains are pooled: every chain that ran, unless it failed or more than
[`CHAIN_MAX_DIVERGENT`](@ref) of its post-warm-up transitions diverged. `divRate[j]` is the
divergent fraction of chain `j`. `error[j]` is `nothing`, or why the chain could not run.

# Returns
- `(pooled::Vector{Bool}, reason::Vector{String})`,
    the reason being `"ok"` for a pooled chain.

# Exceptions
- None.
"""
function selectChains(divRate::AbstractVector{<:Real}, error::AbstractVector)
    pooled = fill(true, length(error))
    reason = fill("ok", length(error))
    for j in eachindex(error)
        if error[j] !== nothing
            pooled[j] = false
            reason[j] = "sampler error: $(error[j])"
        elseif divRate[j] > CHAIN_MAX_DIVERGENT
            pooled[j] = false
            reason[j] = "$(round(Int, 100 * divRate[j])) % of transitions diverged"
        end
    end
    return pooled, reason
end
