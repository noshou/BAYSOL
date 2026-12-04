# SPDX-License-Identifier: LGPL-3.0-or-later

# ---------------------------------------------------------------------------
#   infer: the driver of a run (MAP search, chains, optima, modes, pooling, retry)
# ---------------------------------------------------------------------------
#
# The result of a run, what one chain returns, and `infer` with its retry. The pieces
# it calls are in map.jl (MAP search, chain starts, optima), modes.jl (modes, bridge
# sampling, gates) and posterior.jl (seed, NUTS chain runner, re-profile).

"""
    Inferred{S,N}

The result of [`infer`](@ref) (and, minus the warm-up draws, of
`BAYSOL.runModel`): the posterior draws of the physical parameters ξ =
(ρₑ, δρ₁, δρ₂, δρ₃), one (scale, `bkgrndCorr`, c1) triple and predicted
curve per draw, and AdvancedHMC.jl's own per-iteration diagnostics.

# Fields
- `samples`: posterior draws of ξ, stored chain after chain (pooled chains only).
- `stats`: AdvancedHMC.jl's per-iteration diagnostics, matching `samples`.
- `scale`, `bkgrndCorr`, `chisqRed`: the WLS estimates and reduced χ² at `samples[i]`.
- `c1::Vector{Float64}`: the profiled excluded-volume correction at `samples[i]`.
- `curves::Matrix{Float64}, (Q, nSamples)`: the predicted curve `I_calc(q)` =
    scale·`yModel(q)` + `bkgrndCorr` for each draw.
- `chain`, `iteration`: the chain of each draw and its iteration (the first `nAdapt`
    are warm-up).
- `diagnostics::ChainDiagnostics`: which chains were pooled and why not, and the R̂ and ESS.
- `timing::Union{Nothing,StageLog}`: the run's stage log (from the `Seed`), if timing is on.
"""
struct Inferred{S,N}
    samples::Vector{SVector{N,Float64}}
    stats::Vector{S}
    scale::Vector{Float64}
    bkgrndCorr::Vector{Float64}
    c1::Vector{Float64}
    chisqRed::Vector{Float64}
    curves::Matrix{Float64}
    chain::Vector{Int}
    iteration::Vector{Int}
    diagnostics::ChainDiagnostics
    timing::Union{Nothing,StageLog}
end

"""
What one NUTS chain tallied while it ran, for the run statistics: `ws` its draws in
whitened coordinates, `nGrad` the gradient evaluations, `nNonFinite` those with a
non-finite value or gradient, `curvature` the quotient ‖Δ∇ℓπ‖/‖Δw‖ of successive gradient
evaluations (each a lower bound of the largest eigenvalue of −∇²ℓπ), and `fromPost` the
index of the first sampling draw.
"""
struct _ChainTally
    ws::Vector{Vector{Float64}}
    nGrad::Int
    nNonFinite::Int
    curvature::Vector{Float64}
    fromPost::Int
end

"""
What one NUTS chain returned: its draws, its diagnostics, the step size the adaptation
started from (`ε0`), what it tallied (`tally`), or the error that stopped it (then `stats`
is `nothing`, `ε0` NaN and `tally` `nothing`).
"""
struct _ChainRun{N,S}
    k::Int
    ξ::Vector{SVector{N,Float64}}
    stats::S
    error::Union{Nothing,Exception}
    seconds::Float64
    ε0::Float64
    tally::Union{Nothing,_ChainTally}
end

# Without its step size or tally (a chain that stopped on an error): `unavailable` in the
# statistics, never a zero.
_ChainRun(k, ξ::Vector{SVector{N,Float64}}, stats, error, seconds) where {N} =
    _ChainRun(k, ξ, stats, error, seconds, NaN, nothing)
_ChainRun(k, ξ::Vector{SVector{N,Float64}}, stats, error, seconds, ε0) where {N} =
    _ChainRun(k, ξ, stats, error, seconds, ε0, nothing)

"""
Run NUTS on [`_logπ`](@ref) from the seed, returning posterior draws of ξ and
AdvancedHMC.jl's per-iteration diagnostics. The sampler is Hamiltonian Monte Carlo with
the No-U-Turn criterion: leapfrog integration of `H(θ, r) = −log π(θ) + ½ rᵀM⁻¹r`,
growing the trajectory until it doubles back, then sampling from the valid part of the
tree.

# MAP search and whitening

Before NUTS, [`_samplingSpace`](@ref) finds the mode by multi-start L-BFGS and takes a
Hessian there; NUTS then samples w with θ = μ + σ·(ẑ + S·w), where the posterior is
≈ N(0, I). The map is affine, so the target is unchanged.

# Step-size adaptation

δ is the target acceptance rate. During the first `nAdapt` iterations, StepSizeAdaptor
tunes the leapfrog step size ε by dual averaging. A gradient inconsistent with the value
(a loosely profiled c1, see [`EXCL_VOL_CORR_TOL`](@ref)) shows up as a step size far
below what the curvature allows. MassMatrixAdaptor learns the full covariance as the mass
matrix M.

# Arguments
- `seed::Seed`: priors, initial point, forward cache, and data.
- `nSamples::Int64`: total number of NUTS iterations.
- `nAdapt::Int64`: number of warm-up iterations spent adapting the step
                        size and mass matrix before sampling proper.

# Keywords
- `δ::Real=TARGET_ACCEPT`: target acceptance rate as a percentage,
                                (0, 100) exclusive; the default,
                                [`TARGET_ACCEPT`](@ref), is 95%.
- `nChains::Int=N_CHAINS`: number of NUTS chains (the threads only decide how many run
                                at once). Chain 1 starts at the MAP, the others at
                                deterministic distances from it ([`chainRadius`](@ref)).
                                Chains that did not fail are pooled, the modes weighted by
                                their mass (see [`bridgeLogmass`](@ref)). With `nChains = 1`
                                it is a single chain.
- `retry::Bool=RETRY`: when the run does not count as converged, sample once more with
                                [`RETRY_N_ADAPT`](@ref) warm-up and [`RETRY_N_DRAWS`](@ref)
                                post-warm-up iterations, from `rngSeed` offset
                                deterministically ([`RETRY_SEED_OFFSET`](@ref)), and keep
                                the run with the smaller worst R̂. `diagnostics.firstRhat`
                                and `retryKept` record what happened.
- `rngSeed::Union{Nothing,Integer}=RNG_SEED`: the run's random seed. Every random draw
                                comes from a stream derived from it by the draw's index, so
                                the same seed reproduces the run at any thread count.
                                `nothing` draws a fresh seed from the default RNG.
- `options::SamplerOptions = SamplerOptions()`: the tunable settings (see
                                [`SamplerOptions`](@ref)).

# Returns
An [`Inferred`](@ref) of the pooled chains, chain after chain. Includes the
`nAdapt` warm-up draws of each chain; a caller that wants a warm-up-free
posterior drops the draws with `iteration ≤ nAdapt` out of every field itself.

# Exceptions
- `DomainError` for `nChains < 1`, `δ` outside (0, 100) or `nAdapt ≥ nSamples`.
- The first chain's error if no chain could be run.
"""
function infer(
    seed::Seed,
    nSamples::Int64,
    nAdapt::Int64;
    δ::Real = TARGET_ACCEPT,
    rngSeed::Union{Nothing,Integer} = RNG_SEED,
    nChains::Int = N_CHAINS,
    retry::Bool = RETRY,
    options::SamplerOptions = SamplerOptions(),
)::Inferred
    nChains ≥ 1 || throw(DomainError(nChains, "nChains must be ≥ 1"))
    base = rngSeed === nothing ? drawBase() : (rngSeed % UInt64)
    # each run of the sampler leaves a record (the LOG rows `attempt<k>...`): what it was
    # given (by `_infer`) and how it ended (here)
    go =
        (ns, na, b) -> begin
            sb = statBuffer(seed.timing)
            t0 = time_ns()
            try
                r = withGcPaused(
                    () -> _infer(
                        seed, ns, na; δ = δ, base = b, nChains = nChains,
                        options = options,
                    ),
                )
                d = r.diagnostics
                statAttemptInfo!(sb; rhat = _worstRhat(d),
                    ess = min(_worstEss(d.ess), _worstEss(d.essTail)),
                    divergent = _divergentShare(r))
                return r
            finally
                statAttemptInfo!(sb; seconds = (time_ns() - t0) / NS_PER_S)
            end
        end
    r1 = go(nSamples, nAdapt, base)
    worst = _worstRhat(r1.diagnostics)
    if !_retryNeeded(r1.diagnostics, retry, _divergentShare(r1))
        sb = statBuffer(seed.timing)
        statKeep!(sb, statAttempts(sb), retry ? "it passed its gates" : "retry is off")
        return r1
    end

    # R̂ above the limit: once more, longer, from seeds derived from this run's
    info = seed.timing === nothing ? nothing : copy(seed.timing.info)
    sbuf = statBuffer(seed.timing)
    statNext!(
        sbuf,
        "retry with a longer warm-up: " *
        join(_convergenceProblems(r1.diagnostics), "; "),
    )
    statLabel!(sbuf, "retry, longer warm-up",
        join(_convergenceProblems(r1.diagnostics), "; ");
        class = "convergence", rung = "longer warm-up and run")
    r2 = go(
        options.retryNAdapt + options.retryNDraws, options.retryNAdapt,
        _retrySeed(base),
    )
    kept =
        (
            isempty(_convergenceProblems(r2.diagnostics)) &&
            _divergentShare(r2) < MAX_DIVERGENT_RATE
        ) || _worstRhat(r2.diagnostics) ≤ worst
    best = kept ? r2 : r1
    n2 = statAttempts(sbuf)
    statKeep!(sbuf, kept ? n2 : n2 - 1,
        kept ?
        "the retry passed its gates or was no worse in R̂ (worst R̂ " *
        "$(round(_worstRhat(r2.diagnostics); digits = 4)) against " *
        "$(round(worst; digits = 4)))" :
        "the retry was worse in R̂ ($(round(_worstRhat(r2.diagnostics); digits = 4))" *
        " against $(round(worst; digits = 4)))")
    if seed.timing !== nothing
        # what the report says about the run is that of the kept attempt, with the
        # caller's seed (the rerun's is derived from it)
        kept || merge!(seed.timing.info, info)
        seed.timing.info["rngSeed"] = base
        seed.timing.info["nAdapt"] = best.diagnostics.nAdapt
        seed.timing.info["nSamples"] =
            best.diagnostics.nAdapt + (kept ? options.retryNDraws : nSamples - nAdapt)
    end
    d = best.diagnostics
    return Inferred(best.samples, best.stats, best.scale, best.bkgrndCorr, best.c1,
        best.chisqRed, best.curves, best.chain, best.iteration,
        ChainDiagnostics(d.nChains, d.startScale, d.pooled, d.reason, d.rhat, d.ess,
            d.essTail, d.rewhitened, d.mode, d.modeWeight, d.modeLogmass, d.modeErr,
            d.weightsUncertain, d.nAdapt, worst, kept, d.nExtra, d.optima),
        best.timing)
end

"""
The `base` of the rerun [`infer`](@ref) does when the run is not converged,
derived from the run's own by [`RETRY_SEED_OFFSET`](@ref).
"""
_retrySeed(base::UInt64) = (base + RETRY_SEED_OFFSET) * 0x9e3779b97f4a7c15

"""
Whether [`infer`](@ref) reruns: `retry` is on and the run does not count as converged
(R̂ above [`RHAT_OK`](@ref) or not computable, or an ESS below [`ESS_MIN`](@ref) or
not computable) or the divergent share reaches [`MAX_DIVERGENT_RATE`](@ref). The
rerun always adapts again, whatever the length of the run.
"""
function _retryNeeded(d::ChainDiagnostics, retry::Bool, divergent::Real = 0.0)
    return retry && (!isempty(_convergenceProblems(d)) || divergent ≥ MAX_DIVERGENT_RATE)
end

"""
The share of the post-warm-up transitions of `r` flagged as divergent (numerical errors),
the same population as the divergence gate of the statistics: the warm-up transitions
(`r.iteration ≤ r.diagnostics.nAdapt`) do not count, since the step size is still being
found there and a few non-finite evaluations are routine.

# Returns
- The share in [0, 1], 0 if there is no post-warm-up transition.

# Exceptions
- None.
"""
function _divergentShare(r::Inferred)
    nAdapt = r.diagnostics.nAdapt
    n = 0
    bad = 0
    @inbounds for i in eachindex(r.stats)
        r.iteration[i] > nAdapt || continue
        n += 1
        bad += r.stats[i].numerical_error
    end
    return n == 0 ? 0.0 : bad / n
end

"""
The body of [`infer`](@ref), run with the garbage collector paused (see
[`withGcPaused`](@ref BAYSOL.Runtime.withGcPaused)).
"""
function _infer(
    seed::Seed{<:Real,N},
    nSamples::Int64,
    nAdapt::Int64;
    δ::Real = TARGET_ACCEPT,
    base::UInt64 = drawBase(),
    nChains::Int = N_CHAINS,
    options::SamplerOptions = SamplerOptions(),
)::Inferred where {N}

    if δ ≤ 0 || δ ≥ 100
        throw(DomainError(δ, "δ must satisfy: 0 < δ < 100"))
    end
    δ = δ / 100

    if nAdapt ≥ nSamples
        throw(DomainError((nAdapt, nSamples), "nAdapt must be < nSamples"))
    end

    # MAP search and whitening (map.jl)
    tMap = tick()
    seed.timing === nothing || (seed.timing.info["rngSeed"] = base)
    sbuf = statBuffer(seed.timing)
    statAttempt!(sbuf, seed.timing)
    statSettings!(sbuf, seed, nSamples, nAdapt, 100δ, base, nChains, options)
    c1Base = c1Counts(seed.c1tab.counts)
    sp = _samplingSpace(seed; base = base, options = options)
    statMapSearch!(sbuf, statProblem(seed), sp, (time_ns() - tMap[1]) / NS_PER_S)
    if seed.timing !== nothing
        seed.timing.info["mapModes"] = sp.nModes
        tock!(seed.timing, :sampling, 1,
            "MAP search + whitening ($(sp.nOk)/$(sp.nStarts) starts, $(sp.nModes) " *
            "mode$(sp.nModes == 1 ? "" : "s")$(sp.whitened ? "" : ", not whitened"))",
            tMap)
    end

    # If a chain's best draw beats the MAP by `basinRestartNats`, the MAP search missed a
    # better basin: re-whiten there and run the chains once more
    post = (nAdapt+1):nSamples
    chains = _runChains(
        seed, sp, nSamples, nAdapt, δ, base, nChains; options = options,
    )
    rewhitened = 0.0
    best = _bestDraw(chains.runs, post)
    if best.ld > sp.logπ + options.basinRestartNats
        tRe = tick()
        zBest = _standardize(_θOfξ(best.ξ, seed), seed.pr)
        sp2 = _samplingSpace(
            seed; base = base, extraStarts = [zBest], options = options,
        )
        tock!(seed.timing, :sampling, 1,
            @sprintf(
                "re-whitening: a chain found a basin %.1f nats above the MAP",
                best.ld - sp.logπ
            ), tRe)
        if sp2.logπ > sp.logπ
            rewhitened = sp2.logπ - sp.logπ
            sp = sp2
            statMapSearch!(sbuf, statProblem(seed), sp2, (time_ns() - tRe[1]) / NS_PER_S,
                "re-whitening after a chain beat the MAP")
            chains = _runChains(
                seed, sp, nSamples, nAdapt, δ, base, nChains; options = options,
            )
        end
    end
    tNuts = chains.tNuts

    # optima the chains visited that the search missed, and chains for those with too few
    tH = tick()
    ext = _withOptimaChains(
        seed, sp, chains.runs, chains.starts, post, nSamples, nAdapt, δ, base,
        nChains; options = options,
    )
    runs, starts, nExtra = ext.runs, ext.starts, ext.nExtra
    nTotal = length(runs)
    optimaReport = ext.optimaReport
    if seed.timing !== nothing
        seed.timing.info["optima"] = count(o -> o.share ≥ OPTIMUM_MIN_SHARE, optimaReport)
        tock!(seed.timing, :sampling, 1,
            "optima from the draws, $nExtra extra chain$(nExtra == 1 ? "" : "s")", tH)
    end
    nLf = sum(r -> r.stats === nothing ? 0 : sum(getproperty.(r.stats, :n_steps)), runs)

    # which chains are pooled (every chain that ran and did not mostly diverge)
    ran = [r.error === nothing for r in runs]
    # no chain ran: the error is the caller's to see
    any(ran) || throw(first(r.error for r in runs))
    ld = zeros(length(post), nTotal)
    divRate = zeros(nTotal)
    for r in runs
        r.error === nothing || continue
        ld[:, r.k] = getproperty.(r.stats[post], :log_density)
        divRate[r.k] = mean(getproperty.(r.stats[post], :numerical_error))
    end
    pooled, reason = selectChains(
        divRate,
        [r.error === nothing ? nothing : sprint(showerror, r.error) for r in runs],
    )
    if !any(pooled)
        # every chain that ran was rejected (e.g. all diverged): pool them all so
        # the caller's own all-diverged handling applies, as with a single chain
        for k in findall(ran)
            pooled[k] = true
            reason[k] = reason[k] * " (no chain passed: pooled anyway)"
        end
    end
    pk = findall(pooled)

    if seed.timing !== nothing
        seed.timing.info["nChains"] = nTotal
        seed.timing.info["nChainsPooled"] = length(pk)
        seed.timing.info["leapfrog"] = nLf
        # chain-seconds per leapfrog step
        ms = MS_PER_S * sum(r -> r.seconds, runs) / max(nLf, 1)
        tock!(seed.timing, :sampling, 1,
            @sprintf(
                "NUTS  (%s iters, %s leapfrog, %.3f ms/step)",
                fmtCount(nTotal * nSamples),
                fmtCount(nLf),
                ms
            ),
            tNuts)
    end

    # draws × chains × (ξ₁…ξ_N, log π) of the pooled chains, after the warm-up
    cube = Array{Float64,3}(undef, length(post), length(pk), N + 1)
    for (c, k) in enumerate(pk)
        for i in 1:N
            cube[:, c, i] = getindex.(runs[k].ξ[post], i)
        end
        cube[:, c, N+1] = ld[:, k]
    end

    # The modes the chains settled in, their bridge-sampled mass, and the draws each keeps.
    tModes = tick()
    modeOf = chainModes(cube)
    M = maximum(modeOf)
    logZ = zeros(M)
    err = zeros(M)
    if M > 1
        ℓπ = _valueTarget(seed, sp)
        for m in 1:M
            cs = findall(==(m), modeOf)
            W = reduce(vcat, (_drawsW(seed, sp, runs[pk[c]].ξ[post]) for c in cs))
            logZ[m], err[m] =
                bridgeLogmass(W, reduce(vcat, (ld[:, pk[c]] for c in cs)), ℓπ,
                    stream(base, _RNG_BRIDGE, m))
        end
    end
    chainsIn = [count(==(m), modeOf) for m in 1:M]
    uncertain = M > 1 && weightsUncertain(logZ, err)
    # an error too large to determine the shares: the chains of the modes that
    # can matter are pooled as they came, the modes that are negligible even
    # at their most optimistic estimate are dropped (and the report says so)
    weights =
        M == 1 ? [1.0] :
        uncertain ? uncertainWeights(logZ, err, chainsIn) : modeWeights(logZ)
    keep =
        uncertain ? [w > 0 ? length(post) : 0 for w in weights] :
        drawsPerChain(weights, chainsIn, length(post))
    if M > 1 && seed.timing !== nothing
        tock!(seed.timing, :sampling, 1,
            @sprintf(
                "%d posterior modes: mass by bridge sampling%s",
                M,
                uncertain ? " (weights uncertain, not applied)" : ""
            ),
            tModes)
    end

    # the rows each pooled chain contributes: its warm-up
    # rows, and the post-warm-up rows its mode keeps
    rows = [
        vcat(1:nAdapt, nAdapt .+ evenIndices(length(post), keep[modeOf[c]])) for
        c in eachindex(pk)
    ]

    tReprofile = tick()
    # Re-profile c1 at each posterior draw so the reported curve and χ² match the sampling.
    reprof = tmapItems(c -> _reprofile(seed, runs[pk[c]].ξ[rows[c]]), eachindex(pk))
    tock!(
        seed.timing,
        :sampling,
        1,
        "per-draw c1 re-profile + curves ($(sum(length, rows)) draws)",
        tReprofile,
    )

    # convergence within each live mode (between modes the chains differ by construction)
    live = [m for m in 1:M if weights[m] ≥ MODE_NEGLIGIBLE]
    cvs = [
        convergence(cube[:, findall(==(m), modeOf), :]) for
        m in (isempty(live) ? (1:M) : live)
    ]
    # (NaN entries, from modes too short to judge, are left out; NaN if nothing is left)
    worst(f, init) = [
        (
            v = filter(!isnan, getindex.(getproperty.(cvs, init), q));
            isempty(v) ? NaN : f(v)
        ) for q in 1:(N+1)
    ]
    diag = ChainDiagnostics(nTotal, [starts[k][2] for k in 1:nTotal], pooled, reason,
        worst(maximum, :rhat), worst(minimum, :ess), worst(minimum, :essTail),
        rewhitened, [k in pk ? modeOf[findfirst(==(k), pk)] : 0 for k in 1:nTotal],
        weights, logZ, err, uncertain, nAdapt, NaN, false, nExtra, optimaReport)
    statChains!(sbuf, seed.pr, sp, runs, diag, paramKeys(seed.pr, N), nSamples, nAdapt,
        100δ, base, seed.timing,
        (; pk, rows, c1 = [r.c1 for r in reprof], curves = [r.curves for r in reprof],
            c1base = c1Base, c1now = c1Counts(seed.c1tab.counts),
            iObs = seed.wls.iObs, weights = seed.wls.weights,
            cmin = seed.c1tab.cmin, cmax = seed.c1tab.cmax))

    return Inferred(
        reduce(vcat, (runs[pk[c]].ξ[rows[c]] for c in eachindex(pk))),
        reduce(vcat, (runs[pk[c]].stats[rows[c]] for c in eachindex(pk))),
        reduce(vcat, (r.scale for r in reprof)),
        reduce(vcat, (r.bkgrndCorr for r in reprof)),
        reduce(vcat, (r.c1 for r in reprof)),
        reduce(vcat, (r.χ² for r in reprof)),
        reduce(hcat, (r.curves for r in reprof)),
        reduce(vcat, (fill(pk[c], length(rows[c])) for c in eachindex(pk))),
        reduce(vcat, (rows[c] for c in eachindex(pk))),
        diag,
        seed.timing,
    )
end
