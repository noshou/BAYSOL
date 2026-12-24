# SPDX-License-Identifier: GPL-3.0-or-later

# runModel: NUTS on a Seed, then the MAP draw and the posterior quantiles.

"""
The quantile levels of a run's interval, and the label of its sheet,
from the `sigma` given to [`runModel`](@ref). `nothing` means
`INTERVAL_SIGMA`. The levels are those a Normal has at ±`sigma` σ.

# Returns
- `(pLo, pHi, label)`: the levels in [0, 1] and the label, `"<k>sigma"`.

# Exceptions
- `DomainError` if `sigma` is not a finite number above 0.
"""
function _sigmaSpec(sigma)
    k = sigma === nothing ? INTERVAL_SIGMA : Float64(sigma)
    (isfinite(k) && k > 0) || throw(DomainError(k, "sigma must be a finite number above 0"))
    return cdf(Normal(), -k), cdf(Normal(), k), _sigmaLabel(k)
end

"The sheet label of a `sigma` interval: `2sigma`, `0.5sigma` (ASCII, as sheet names are)."
_sigmaLabel(k::Real) = (isinteger(k) ? string(Int(k)) : string(k)) * "sigma"

"""
The posterior band of the predicted curve at every q. For the draws `curves[q, :]` of each
q, it gives the `pLo` and `pHi` empirical quantiles, and the smallest and largest draw
inside them. Each q's draws are sorted once (on a contiguous copy, q's in parallel), and
the quantiles and the bounds both read the sorted draws.

# Arguments
- `qvals::AbstractVector`: the q grid.
- `curves::AbstractMatrix`: the predicted curves, `Q × draws`.
- `pLo`, `pHi`: the quantile levels in [0, 1].

# Returns
- `(quantiles, bounds)`: two `Q × 3` matrices with the columns (q, low, high).

# Exceptions
- `ErrorException` if no draw lies between the two quantiles of some q.
"""
function _curveBands(qvals::AbstractVector, curves::AbstractMatrix, pLo::Real, pHi::Real)
    Q, n = size(curves)
    draws = Matrix{Float64}(undef, n, Q)                      # one q per column, contiguous
    @inbounds for q in 1:Q, i in 1:n
        draws[i, q] = curves[q, i]
    end
    quantiles = Matrix{Float64}(undef, Q, 3)
    bounds = Matrix{Float64}(undef, Q, 3)
    tmapBlocks(Q, 32) do blk
        for q in blk
            col = view(draws, :, q)
            sort!(col)
            lo, hi = quantile(col, (pLo, pHi); sorted = true)
            firstIn, lastIn = searchsortedfirst(col, lo), searchsortedlast(col, hi)
            firstIn ≤ lastIn || error(
                "no posterior draw lies between the quantile bounds at q index $q ",
                "(are the draws non-finite?)",
            )
            quantiles[q, :] .= (qvals[q], lo, hi)
            bounds[q, :] .= (qvals[q], col[firstIn], col[lastIn])
        end
        nothing
    end
    return quantiles, bounds
end

"""
The raw points the measured χ² sums over: those inside the fitted range, `q[1] ≤ qRaw ≤
q[end]` (the first and last bin centres). A raw point below the first fitted bin, or above
the last, is one the fit never used. The model there is only an extrapolation. An unusable
point (negative intensity with a large σ at the beam stop) would count tens to hundreds of
σ² against a model that was never fitted to it, and the χ² would not be comparable with
the depositor's, which covers the program's own range.

# Returns
- `BitVector`, one entry per raw point; `true` where the point enters the χ².
"""
function _chisqMask(sh::DataGrid.ShannonInfo)::BitVector
    return (sh.qRaw .>= first(sh.q)) .& (sh.qRaw .<= last(sh.q))
end

"""
The reduced χ² of the model curve `y` (on the fitted grid of `sh`) against the measured
curve. `y` is interpolated onto the measured q points
([`DataGrid.modelOnRaw`](@ref BAYSOL.DataGrid.modelOnRaw)). The sum of squared normalized
residuals over the raw points inside the fitted range ([`_chisqMask`](@ref)) is divided by
their number less three: the parameters fitted to the curve by minimization (scale,
background and the excluded-volume correction c1). This is the χ² on the grid that a
program such as CRYSOL or FoXS evaluates, whatever binning the fit used.
"""
function _chisqMeasured(sh::DataGrid.ShannonInfo, y::AbstractVector{<:Real})::Float64
    use = _chisqMask(sh)
    r = ((sh.iRaw .- DataGrid.modelOnRaw(sh, y)) ./ sh.σ_raw)[use]
    return sum(abs2, r) / (length(r) - 3)
end

"""
[`_chisqMeasured`](@ref) of every column of `curves` (models on the fitted grid), in
one matrix product with [`DataGrid.rawInterpolation`](@ref) instead of a spline per
column, in blocks of columns so that the measured-grid residuals stay small.

# Returns
- `Vector{Float64}`, one reduced χ² per column.
"""
function _chisqMeasuredAll(sh::DataGrid.ShannonInfo, curves::AbstractMatrix{<:Real})
    use = findall(_chisqMask(sh))
    M = DataGrid.rawInterpolation(sh)[use, :]
    iUse = sh.iRaw[use]
    σ_use = sh.σ_raw[use]
    nUse = length(use)
    out = Vector{Float64}(undef, size(curves, 2))
    block = max(1, 1_000_000 ÷ max(nUse, 1))
    for cols in Iterators.partition(axes(curves, 2), block)
        R = (iUse .- M * curves[:, cols]) ./ σ_use
        out[cols] = vec(sum(abs2, R; dims = 1)) ./ (nUse - 3)
    end
    return out
end

"""
Run NUTS on the seed's posterior. Returns the posterior draws of ξ = (ρₑ, δρ₁, δρ₂, δρ₃),
the per-draw scale, background, c1 and curve, and AdvancedHMC.jl's diagnostics. The sampler
itself is described in [`Inference.infer`](@ref).

# Arguments
- `seed::Seed`: priors, initial point, forward cache, and data.
- `nSamples::Int64=N_ADAPT + N_DRAWS`: total NUTS iterations (including the `nAdapt`
    warm-up steps); the default is 1000.
- `nAdapt::Int64=N_ADAPT`: warm-up iterations spent adapting the step size and mass
    matrix; the default is 300.

# Keywords
- `sigma::Union{Nothing,Real}=nothing`: the half-width, in σ, of the interval of the
    "quantiles"/"bounds" entries: the empirical quantiles at the percentiles a Normal has
    at ±`sigma` σ (`2` gives 2.28 – 97.72, `1` gives 15.87 – 84.13). `nothing` means
    `INTERVAL_SIGMA` (2).
- `δ::Real=TARGET_ACCEPT`: target acceptance rate as a percentage, (0, 100) exclusive.
- `rngSeed::Union{Nothing,Integer}=Inference.RNG_SEED` (0): the run's random seed (see
    [`Inference.infer`](@ref)); `nothing` picks a fresh one.
- `nChains::Int=Inference.N_CHAINS`: number of NUTS chains (see [`Inference.infer`](@ref)).
- `retry::Bool=Inference.RETRY` (true; a CLI and developer switch, not a setting): rerun
    the sampler once, longer, when the run does not count as converged. If the run is
    still not converged, `runModel` throws [`Inference.NotConvergedError`](@ref) and
    nothing is reported. `retry = false` skips both the rerun and the error.
- `kinkFallback::Bool=true` (a developer switch): when the profiled c1 has a kink and the
    sampled-c1 run then misses a gate, run the profiled four-parameter run once without
    the kink watch and keep it if it passes (LOG rows `c1KinkFallback`, `c1KinkProblems`).
- `c1SaturationFatal::Bool=true`: a best-fit c1 on a bound of its range (or, for a sampled
    c1, a pile-up of its draws against one) throws [`Inference.C1SaturatedError`](@ref) at
    once, with no retry: the model is compensating through c1 and cannot be trusted. `false`
    only warns (the fitting scripts of entries known to saturate).
- `ladder=LADDER` (the setting `LADDER`; needs `retry`): when a run does not converge after
    its retry and the fallback, the failure is classified (see [`LADDER`](@ref) and
    `_failureClass`) and the fit is rerun with the next rung of that class. A rung changes
    only the settings it names. Accepts a map from class to a list of `(name, overrides)`
    rungs, a JSON text or file of one, `true` (the default ladder), `false` or `"off"`. The
    winning rung and every failed attempt are in the LOG rows `ladder*` and `ladderRung`.
- `callerSet=nothing`: the names of the settings the caller set (a set of `Symbol`s). A
    rung never changes `CHAIN_START_RADII`, `RETRY_N_ADAPT` or `RETRY_N_DRAWS` when that
    name is in it. With `nothing`, a value still at its default counts as unset.
- `retryNAdapt`, `retryNDraws`, `chainStartRadii`, `optimumChainCap`,
    `optimumMinChains`, `optimumChainRadius`, `optimumChainFraction`, `mapMaxIter`,
    `mapNStarts`, `mapStopIters`, `mapOptimaKept`, `mapJitterRadii`,
    `mapJitterDirections`, `mapJitterMaxOptima`, `mapJitterWithinNats`,
    `basinRestartNats`, `harvestCover`, `harvestDivergent`: the sampler's settings,
    the lower-case keywords of the `SamplerOptions` fields, each defaulting to its
    constant. They are checked as `loadSettings` checks the setting of the same
    name, and a bad value throws [`InvalidSettingsError`](@ref).

# Returns
A 4-tuple (fit, divergencerate, map, curve):

-   `fit::Inference.Inferred`: the warm-up free
    posterior, the pooled chains' draws together.
-   `divergenceRate::Float64`: fraction of fit's draws AdvancedHMC.jl
    flagged as numerically divergent, [0, 1].
-   `map/curve`: either both nothing or a [`MAPResult`](@ref)/[`QuantileResult`](@ref) pair.

# Exceptions
- [`Inference.NotConvergedError`](@ref) if the run is not converged after its retry
    (`retry = true`): nothing is returned, so nothing can be reported.
- `DomainError` if `nAdapt < 1`, `nSamples ≤ nAdapt`, `sigma` is not a finite number
    above 0, or `δ` is not strictly inside (0, 100); `nChains < 1`.
- [`InvalidSettingsError`](@ref) if one of the keywords from `retryNAdapt` on is outside
    its limits (a count below its least, a radius at or below 0, a fraction outside (0, 1],
    a `chainStartRadii` or `mapJitterRadii` that is not three positive numbers).
"""
function runModel(
    seed::Inference.Seed,
    nSamples::Int64 = N_ADAPT + N_DRAWS,
    nAdapt::Int64 = N_ADAPT;
    sigma::Union{Nothing,Real} = nothing,
    δ::Real = TARGET_ACCEPT,
    rngSeed::Union{Nothing,Integer} = Inference.RNG_SEED,
    nChains::Int = Inference.N_CHAINS,
    retry::Bool = Inference.RETRY,
    retryNAdapt = Inference.RETRY_N_ADAPT,
    retryNDraws = Inference.RETRY_N_DRAWS,
    chainStartRadii = Inference.CHAIN_START_RADII,
    optimumChainCap = Inference.OPTIMUM_CHAIN_CAP,
    optimumMinChains = Inference.OPTIMUM_MIN_CHAINS,
    optimumChainRadius = Inference.OPTIMUM_CHAIN_RADIUS,
    optimumChainFraction = Inference.OPTIMUM_CHAIN_FRACTION,
    mapMaxIter = Inference.MAP_MAX_ITER,
    mapNStarts = Inference.MAP_N_STARTS,
    mapStopIters = Inference.MAP_STOP_ITERS,
    mapOptimaKept = Inference.MAP_OPTIMA_KEPT,
    mapJitterRadii = Inference.MAP_JITTER_RADII,
    mapJitterDirections = Inference.MAP_JITTER_DIRECTIONS,
    mapJitterMaxOptima = Inference.MAP_JITTER_MAX_OPTIMA,
    mapJitterWithinNats = Inference.MAP_JITTER_WITHIN_NATS,
    basinRestartNats = Inference.BASIN_RESTART_NATS,
    harvestCover = Inference.HARVEST_COVER,
    harvestDivergent = Inference.HARVEST_DIVERGENT,
    kinkFallback::Bool = true,
    c1SaturationFatal::Bool = true,
    ladder = LADDER,
    callerSet::Union{Nothing,AbstractSet{Symbol}} = nothing,
)::Union{
    Tuple{Inference.Inferred,Float64,MAPResult,QuantileResult},
    Tuple{Inference.Inferred,Float64,Nothing,Nothing},
}
    kw = (;
        sigma,
        δ,
        rngSeed,
        nChains,
        retry,
        retryNAdapt,
        retryNDraws,
        chainStartRadii,
        optimumChainCap,
        optimumMinChains,
        optimumChainRadius,
        optimumChainFraction,
        mapMaxIter,
        mapNStarts,
        mapStopIters,
        mapOptimaKept,
        mapJitterRadii,
        mapJitterDirections,
        mapJitterMaxOptima,
        mapJitterWithinNats,
        basinRestartNats,
        harvestCover,
        harvestDivergent,
        kinkFallback,
        c1SaturationFatal,
        sampleC1 = false,
    )
    return _runLadder(
        seed, nSamples, nAdapt, kw, _checkedLadder(ladder); callerSet,
    )
end


# The keyword of `runModel` that carries each setting of a rung. `N_ADAPT` and `N_DRAWS` are
# the positional arguments; `RNG_SEED_STEP` and `SAMPLE_C1` are ladder-only keys.
const _RUNG_KEYWORD = Dict(
    r.setting => r.keyword for r in SETTING_KEYWORDS if r.entry === :runModel
)

# Settings a rung changes only when the caller did not set them, with their
# defaults. Without `callerSet` a value still at its default counts as unset.
const _CALLER_FIRST = Dict(
    :CHAIN_START_RADII => Inference.CHAIN_START_RADII,
    :RETRY_N_ADAPT => Inference.RETRY_N_ADAPT,
    :RETRY_N_DRAWS => Inference.RETRY_N_DRAWS,
)

_sameValue(a, b) = a isa Union{Tuple,AbstractVector} ? Tuple(a) == Tuple(b) : a == b

# Thresholds that classify a failed attempt (`_failureClass`): heuristics, not settings.

"""
The worst R̂ from which a failure counts as far from converged, not marginal: 1.05. The
marginal band is R̂ 1.01 to 1.05.
"""
const LADDER_RHAT_FAR = 1.05

"""
The median adapted step size below which the step counts as collapsed: 0.01 (a collapsed
step is about 0.002, a healthy one 0.1 to 0.3).
"""
const LADDER_COLLAPSE_STEP = 0.01

"""
The mean tree depth that counts as at the limit (the maximum depth is 10): 8. It is a
supporting signal of a collapse when R̂ is far. Depth alone is no collapse.
"""
const LADDER_COLLAPSE_DEPTH = 8.0

"""
The divergent share from which divergences that survive a raised `TARGET_ACCEPT` count as
structural, not as a step that is too large: 1 %.
"""
const LADDER_STRUCTURAL_SHARE = 0.01

"""
    _noteC1Saturation!(seed, err, fit, chisq)

Records a saturated c1 in the stage log before `runModel` throws `err`, so the run's log
section (`status failed`) carries the facts next to the statistics of the run: `c1Saturated`
(`lower` or `upper`), `c1Mode` (`sampled` or `profiled`), `c1` and its range, the reduced χ²
of the best draw (`chisqRed`), the worst R̂ (`rhatMax`), the smallest ESS (`essMin`) and the
divergent share (`divergenceRate`).
"""
function _noteC1Saturation!(seed, err::Inference.C1SaturatedError, fit, chisq)
    seed.timing === nothing && return nothing
    info = seed.timing.info
    sm = fit === nothing ? nothing : _attemptSummary(fit)
    info["c1Saturated"] = String(err.side)
    info["c1Mode"] = err.sampled ? "sampled" : "profiled"
    info["c1"] = err.c1
    info["c1Min"], info["c1Max"] = err.bounds
    info["chisqRed"] = chisq
    if sm !== nothing
        info["rhatMax"] = sm.rhat
        info["essMin"] = sm.ess
        info["divergenceRate"] = sm.divergentShare
    end
    return nothing
end

"""
The failure `summary` of an attempt, as a map of what `_failureClass` reads: the fit's own
diagnostics after its warm-up. Fields: `rhat`; `ess`, the smaller of the bulk and tail ESS;
`divergentShare`; `treeDepthAvg`, `treeDepthMax`, `meanNSteps`, `meanAccept`; `stepSize`,
the median over the chains of the adapted step size; `stepSizeMin`; `modes`.

# Returns
- A `NamedTuple`, or `nothing` when the fit has no draws after the warm-up.

# Exceptions
- None.
"""
function _attemptSummary(fit::Inference.Inferred)
    d = fit.diagnostics
    kept = findall(>(d.nAdapt), fit.iteration)
    isempty(kept) && return nothing
    st = fit.stats[kept]
    steps = _chainStepSizes(st, fit.chain[kept])
    return (;
        rhat = Inference._worstRhat(d),
        ess = min(Inference._worstEss(d.ess), Inference._worstEss(d.essTail)),
        divergentShare = count(s -> s.numerical_error, st) / length(st),
        treeDepthAvg = mean(s -> s.tree_depth, st),
        treeDepthMax = maximum(s -> s.tree_depth, st),
        meanNSteps = mean(s -> s.n_steps, st),
        meanAccept = mean(s -> s.acceptance_rate, st),
        stepSize = median(steps),
        stepSizeMin = minimum(steps),
        modes = length(d.modeWeight),
    )
end

"""
The class of a failed attempt, from its `summary` (see `_attemptSummary`), in this order
(the c1 kink is handled inside the attempt and never gets here):

1. `:stepCollapse`: R̂ not below the gate and the median step size below
   `LADDER_COLLAPSE_STEP`, or R̂ at `LADDER_RHAT_FAR` and the mean tree depth at
   `LADDER_COLLAPSE_DEPTH`;
2. `:splitChains`: R̂ at `LADDER_RHAT_FAR`, more than one mode, an ESS not above the gate
   (and, by the order, no collapse);
3. `:divergent`: a divergent share at the gate (`MAX_DIVERGENT_RATE`) with R̂ below
   `LADDER_RHAT_FAR`; `:structural` instead when `deltaRaised` (an earlier rung of this
   walk raised `TARGET_ACCEPT`) and the share is at `LADDER_STRUCTURAL_SHARE`;
4. `:marginal`: R̂ below `LADDER_RHAT_FAR`, no divergence at the gate;
5. `:generic`: everything else, and an attempt without a summary.

# Returns
- The class as a `Symbol` of `LADDER_CLASSES`.

# Exceptions
- None.
"""
function _failureClass(summary; deltaRaised::Bool = false)
    summary === nothing && return :generic
    s = summary
    far = s.rhat >= LADDER_RHAT_FAR
    gate = s.rhat >= Inference.RHAT_OK
    collapsed = s.stepSize < LADDER_COLLAPSE_STEP
    deep = far && s.treeDepthAvg >= LADDER_COLLAPSE_DEPTH
    ((gate && collapsed) || deep) && return :stepCollapse
    far && s.modes > 1 && s.ess <= Inference.ESS_MIN && return :splitChains
    if s.divergentShare >= Inference.MAX_DIVERGENT_RATE && !far
        deltaRaised && s.divergentShare >= LADDER_STRUCTURAL_SHARE && return :structural
        return :divergent
    end
    far || return :marginal
    return :generic
end

"The name of a rung: its own, else its overrides as `KEY=value` words."
function _rungLabel(r)
    isempty(r.name) || return r.name
    return join(("$k=$(v)" for (k, v) in pairs(r.overrides)), " ")
end

"""
The ladder as one readable line (the LOG row `ladderRungs`): per failure class, its rungs
by name (`_rungLabel`), classes separated by ` | `, e.g.
`stepCollapse: delta 70, delta 35 | splitChains: starts (2,4,6), close starts + longer`.
The overrides of a rung are in the ladder definition (`LADDER`) and the attempts
that ran are in the rows `ladder` and `ladderAttempts`, so they are not repeated here.
"""
function _ladderText(ladder)::String
    return join(
        ("$class: " * join(_rungLabel.(rungs), ", ") for (class, rungs) in pairs(ladder)),
        " | ",
    )
end

"""
The arguments of `runModel` that the rung `rung` changes: the keywords `kw`, `nSamples`
and `nAdapt` of the caller, with the rung's overrides applied. `CHAIN_START_RADII`,
`RETRY_N_ADAPT` and `RETRY_N_DRAWS` are applied only when the caller did not set that
setting (`_CALLER_FIRST`): its name is not in `callerSet`, or, when `callerSet` is
`nothing`, its value is still the default. `RNG_SEED_STEP` is added to `rngSeed` (nothing
when the seed is `nothing`, a fresh draw). `SAMPLE_C1` sets `sampleC1`.

# Returns
- `(kw, nSamples, nAdapt)`.
"""
function _applyRung(
    rung, kw::NamedTuple, nSamples::Int, nAdapt::Int; callerSet = nothing,
)
    draws = nSamples - nAdapt
    for (name, v) in pairs(rung.overrides)
        if name === :RNG_SEED_STEP
            kw.rngSeed === nothing || (kw = merge(kw, (; rngSeed = kw.rngSeed + v)))
        elseif name === :SAMPLE_C1
            kw = merge(kw, (; sampleC1 = v))
        elseif name === :N_ADAPT
            nAdapt = v
        elseif name === :N_DRAWS
            draws = v
        elseif haskey(_CALLER_FIRST, name)
            # the caller's own value wins: only a setting the caller did not set is replaced
            key = _RUNG_KEYWORD[name]
            unset =
                callerSet === nothing ? _sameValue(kw[key], _CALLER_FIRST[name]) :
                !(name in callerSet)
            unset && (kw = merge(kw, NamedTuple{(key,)}((v,))))
        else
            kw = merge(kw, NamedTuple{(_RUNG_KEYWORD[name],)}((v,)))
        end
    end
    return kw, nAdapt + draws, nAdapt
end

"""
Run `runner` (one attempt of [`runModel`](@ref), `_runModelOnce`). When the run does not
converge, walk the ladder `ladder` (a map from failure class to rungs, see [`LADDER`](@ref))
before giving up. The failed attempt is classified (`_failureClass`) and the next unused
rung of that class is run. The class is taken anew from each failed rerun, so the walk can
change class. The walk ends when a rerun passes, or when the class of the last failure has
no unused rung left. Every rung is used at most once, so the walk always ends. A rung that
would change nothing for the caller's settings is skipped. Every attempt, the class that
triggered it, its settings and why it failed are in the run's timing info (LOG rows
`ladder`, `ladderClass`, `ladderAttempts`, `ladderRungs`, `ladderRung`). When no rung is
left, a [`Inference.NotConvergedError`](@ref) is thrown, with the attempts listed and the
last attempt's summary. With the ladder off, or with `retry` off, the base run's error is
rethrown as it is.

# Returns
- What `runModel` returns.

# Exceptions
- [`Inference.NotConvergedError`](@ref) when no rung is left.
"""
function _runLadder(
    seed, nSamples, nAdapt, kw::NamedTuple, ladder; runner = _runModelOnce,
    callerSet = nothing,
)
    active = kw.retry && any(!isempty, ladder)
    attempts = String[]
    classes = String[]
    sbuf = Inference.statBuffer(seed.timing)
    Inference.statReset!(sbuf)
    function record(label, e)
        push!(attempts, "$label: " * join(e.problems, "; "))
        Inference.statNext!(sbuf, "not converged at $label: " * join(e.problems, "; "))
        return nothing
    end
    err = nothing
    try
        res = runner(seed, nSamples, nAdapt; kw...)
        _noteLadder(seed, attempts, classes, "base", 0, ladder)
        return res
    catch e
        e isa Inference.NotConvergedError && active || rethrow()
        record("base", e)
        err = e
    end
    next = Dict(c => 1 for c in LADDER_CLASSES)
    deltaRaised = false
    reruns = 0
    while true
        class = _failureClass(err.summary; deltaRaised)
        rungs = ladder[class]
        # the next rung of the class that changes something for this caller
        rung = nothing
        applied = nothing
        while next[class] <= length(rungs) && rung === nothing
            r = rungs[next[class]]
            next[class] += 1
            a = _applyRung(r, kw, nSamples, nAdapt; callerSet)
            (a[1] == kw && a[2] == nSamples && a[3] == nAdapt) && continue
            rung, applied = r, a
        end
        rung === nothing && break
        kw2, n2, a2 = applied
        reruns += 1
        label = _rungLabel(rung)
        push!(classes, String(class))
        Inference.statLabel!(sbuf, "ladder rung " * label, "failure class " * String(class);
            class = String(class), rung = label)
        haskey(rung.overrides, :TARGET_ACCEPT) &&
            rung.overrides.TARGET_ACCEPT > kw.δ && (deltaRaised = true)
        @warn "not converged; ladder rung" class label
        try
            res = runner(seed, n2, a2; kw2...)
            _noteLadder(seed, attempts, classes, label, reruns, ladder)
            return res
        catch e
            e isa Inference.NotConvergedError || rethrow()
            record("$label [$class]", e)
            err = e
        end
    end
    _noteLadder(seed, attempts, classes, "failed", -1, ladder)
    throw(Inference.NotConvergedError(vcat(["ladder exhausted:"], attempts), err.summary))
end

function _noteLadder(seed, attempts, classes, outcome, rung, ladder)
    seed.timing === nothing && return nothing
    seed.timing.info["ladder"] = outcome
    seed.timing.info["ladderClass"] = join(classes, " | ")
    seed.timing.info["ladderAttempts"] = join(attempts, " | ")
    seed.timing.info["ladderRungs"] = _ladderText(ladder)
    seed.timing.info["ladderRung"] = rung
    # how many rungs the ladder defines (the LOG row `retryRungs`)
    seed.timing.info["retryRungs"] = sum(length, values(ladder); init = 0)
    return nothing
end

function _runModelOnce(
    seed::Inference.Seed,
    nSamples::Int64,
    nAdapt::Int64;
    sigma, δ, rngSeed, nChains, retry,
    retryNAdapt,
    retryNDraws,
    chainStartRadii,
    optimumChainCap,
    optimumMinChains,
    optimumChainRadius,
    optimumChainFraction,
    mapMaxIter,
    mapNStarts,
    mapStopIters,
    mapOptimaKept,
    mapJitterRadii,
    mapJitterDirections,
    mapJitterMaxOptima,
    mapJitterWithinNats,
    basinRestartNats,
    harvestCover,
    harvestDivergent,
    kinkFallback,
    c1SaturationFatal,
    sampleC1::Bool,
)::Union{
    Tuple{Inference.Inferred,Float64,MAPResult,QuantileResult},
    Tuple{Inference.Inferred,Float64,Nothing,Nothing},
}

    nAdapt ≥ 1 || throw(DomainError(nAdapt, "nAdapt must be at least 1"))
    nSamples > nAdapt ||
        throw(DomainError(nSamples, "nSamples must exceed nAdapt, to leave draws"))
    q1, q2, quantileLabel = _sigmaSpec(sigma)
    # the checks of loadSettings on the keywords that are settings of the sampler
    ck = _checkedKeywords(
        :runModel,
        (; retryNAdapt, retryNDraws, chainStartRadii, optimumChainCap,
            optimumMinChains, optimumChainRadius, optimumChainFraction,
            mapMaxIter, mapNStarts, mapStopIters, mapOptimaKept,
            mapJitterRadii, mapJitterDirections, mapJitterMaxOptima,
            mapJitterWithinNats, basinRestartNats, harvestCover,
            harvestDivergent),
    )
    options = Inference.SamplerOptions(; ck...)

    if seed.timing !== nothing
        seed.timing.info["nAtoms"]        = seed.fw.nAtoms
        seed.timing.info["lMax"]          = seed.fw.lMax
        seed.timing.info["nQ"]            = length(seed.fw.qvals)
        seed.timing.info["nSamples"]      = nSamples
        seed.timing.info["nAdapt"]        = nAdapt
        seed.timing.info["quantileLabel"] = quantileLabel
        seed.timing.info["quantileLoPct"] = 100 * q1
        seed.timing.info["quantileHiPct"] = 100 * q2
    end

    # Fit without filtering. c1 is profiled; a kinked profile stops the run (`KinkDetected`)
    # and c1 is sampled as a fifth parameter instead (LOG row `c1Kink`).
    seed.timing === nothing || (seed.timing.info["c1Kink"] = false)
    runInfer =
        s -> Inference.infer(s, nSamples, nAdapt; δ = δ, rngSeed = rngSeed,
            nChains = nChains, retry = retry, options = options)
    seed4 = seed
    sampledC1 = false
    if sampleC1        # a ladder rung (`SAMPLE_C1`): c1 is sampled from the start
        seed = Inference.sampleC1(seed)
        sampledC1 = true
        seed.timing === nothing || (seed.timing.info["c1Kink"] = true)
    end
    fitUnfiltered = try
        runInfer(seed)
    catch e
        e isa Inference.KinkDetected || rethrow()
        @warn "the profiled c1 has a kink; sampling c1 as a fifth parameter"
        sb = Inference.statBuffer(seed.timing)
        Inference.statStopped!(sb, "KinkDetected: the profiled c1 is kinked")
        Inference.statStages!(sb, seed.timing)
        Inference.statNext!(sb, "restart with c1 sampled as a fifth parameter")
        Inference.statLabel!(sb, "sampled-c1 restart", "KinkDetected";
            class = "kink", rung = "c1 sampled as a fifth parameter")
        seed = Inference.sampleC1(seed)
        sampledC1 = true
        seed.timing === nothing || (seed.timing.info["c1Kink"] = true)
        runInfer(seed)
    end
    # If the kink detector fired but the sampled-c1 run misses a gate, the profiled run
    # without the watch is the fit when it passes (LOG: `c1KinkFallback`).
    gateProblems =
        f -> begin
            ps = Inference._convergenceProblems(f.diagnostics)
            kept = f.stats[findall(>(f.diagnostics.nAdapt), f.iteration)]
            nDiv = count(st -> st.numerical_error, kept)
            if !isempty(kept) && nDiv >= Inference.MAX_DIVERGENT_RATE * length(kept)
                push!(
                    ps,
                    "$(round(100 * nDiv / length(kept); digits = 2)) % of the " *
                    "transitions diverged",
                )
            end
            return ps
        end
    if retry && sampledC1 && kinkFallback
        problems = gateProblems(fitUnfiltered)
        if !isempty(problems)
            @warn "the sampled-c1 run missed its gates; trying the profiled run" problems
            plain = Inference.SamplerOptions(; ck..., watchKink = false)
            sb = Inference.statBuffer(seed.timing)
            Inference.statNext!(
                sb,
                "profiled run without the kink watch: " *
                join(problems, "; "),
            )
            Inference.statLabel!(
                sb, "profiled fallback", "the sampled-c1 run missed its gates";
                class = "convergence", rung = "profiled run without the kink watch",
            )
            alt = Inference.infer(seed4, nSamples, nAdapt; δ = δ, rngSeed = rngSeed,
                nChains = nChains, retry = retry, options = plain)
            if isempty(gateProblems(alt))
                fitUnfiltered = alt
                seed = seed4
                Inference.statKeep!(sb, Inference.statAttempts(sb),
                    "the profiled fallback passed the gates the sampled-c1 run missed")
                if seed.timing !== nothing
                    seed.timing.info["c1Kink"] = false
                    seed.timing.info["c1KinkFallback"] = true
                    seed.timing.info["c1KinkProblems"] = join(problems, "; ")
                end
            else
                seed.timing === nothing ||
                    (
                        seed.timing.info["c1KinkFallbackFailed"] =
                            join(gateProblems(alt), "; ")
                    )
            end
        end
    end
    if retry
        problems = Inference._convergenceProblems(fitUnfiltered.diagnostics)
        isempty(problems) ||
            throw(Inference.NotConvergedError(problems, _attemptSummary(fitUnfiltered)))
    end
    tPost = tick()

    # Drop the warm-up draws of every chain. A rerun for R̂ has its own warm-up length.
    keep = findall(>(fitUnfiltered.diagnostics.nAdapt), fitUnfiltered.iteration)
    fit = Inference.Inferred(
        fitUnfiltered.samples[keep],
        fitUnfiltered.stats[keep],
        fitUnfiltered.scale[keep],
        fitUnfiltered.bkgrndCorr[keep],
        fitUnfiltered.c1[keep],
        fitUnfiltered.chisqRed[keep],
        fitUnfiltered.curves[:, keep],
        fitUnfiltered.chain[keep],
        fitUnfiltered.iteration[keep],
        fitUnfiltered.diagnostics,
        fitUnfiltered.timing,
    )

    # The χ² every program compares is the reduced χ² on the measured points. For a
    # Shannon-binned fit that is not the fit's own χ²: the fitted grid is the binned curve,
    # whose smaller σ makes a smooth misfit count several times more. So it is evaluated on
    # the measured grid for every draw, from the curve interpolated onto it.
    binned = seed.shannon !== nothing && seed.shannon.rebin > 0
    chisqMeas = if binned
        sh_ = seed.shannon
        _chisqMeasuredAll(sh_, fit.curves)
    else
        fit.chisqRed
    end

    # Divergent draws are excluded from the MAP selection and the quantiles.
    filter = trues(length(fit.stats))
    maxLlh = -Inf
    maxIdx = 0
    diverged = 0
    @inbounds for i in 1:length(fit.stats)
        if fit.stats[i].numerical_error
            diverged += 1
            filter[i] = false
        elseif fit.stats[i].log_density > maxLlh
            maxLlh = fit.stats[i].log_density
            maxIdx = i
        end
    end
    if retry && diverged >= Inference.MAX_DIVERGENT_RATE * length(fit.stats)
        pct = round(100 * diverged / length(fit.stats); digits = 2)
        limit = 100 * Inference.MAX_DIVERGENT_RATE
        throw(
            Inference.NotConvergedError(
                ["$pct % of the transitions diverged, not below $limit %"],
                _attemptSummary(fitUnfiltered),
            ),
        )
    end
    if diverged == length(fit.stats)
        println("WARNING: all runs diverged; MAP and quantiles not run!")
        res = (fit, 1.0, nothing, nothing)
    else
        divergenceRate = diverged / length(fit.stats)

        # MAP params and curve; zMap is the MAP's distance from each prior in prior SDs.
        ξ_map = fit.samples[maxIdx]
        zMap = Inference.priorZScores(ξ_map, seed.pr)
        mapParams = Dict{String,Float64}(
            "logDensity"      => maxLlh,
            "cavityShellFrac" => Scattering.cavityShellFraction(seed.fw),
            "scale"           => fit.scale[maxIdx],
            "bkgrndCorr"      => fit.bkgrndCorr[maxIdx],
            "exclVolCorr"     => fit.c1[maxIdx],
            "chisqRed"        => chisqMeas[maxIdx],
        )
        pkeys = Inference.paramKeys(seed.pr, length(ξ_map))
        for (k, key) in enumerate(pkeys)
            mapParams[key] = ξ_map[k]
            mapParams["z"*uppercasefirst(key)] = zMap[k]
        end
        # c1 saturation is checked once, on the MAP value only (transient saturation during
        # warm-up is expected, see EXCL_VOL_CORR_BOUNDS). Both a profiled and a sampled c1
        # search the range padded by `eps`. Past a bound is a miss that is flagged and
        # warned about (`exclVolSat`); past it by more than `EXCL_VOL_SAT_TOL` it fails.
        c1Sampled = length(ξ_map) == 5
        c1Best = fit.c1[maxIdx]
        c1Bounds = (Float64(seed.c1tab.cmin), Float64(seed.c1tab.cmax))
        exclVolSat = Inference.exclVolSaturation(
            c1Best; cmin = c1Bounds[1], cmax = c1Bounds[2],
        )
        exclVolFail = Inference.exclVolSaturation(
            c1Best; cmin = c1Bounds[1], cmax = c1Bounds[2],
            tol = Inference.EXCL_VOL_SAT_TOL,
        )
        mapParams["exclVolSat"] = Float64(exclVolSat)
        if exclVolSat != 0
            side = exclVolSat > 0 ? "upper" : "lower"
            kind = c1Sampled ? "sampling" : "profiling"
            if exclVolFail != 0 && c1SaturationFatal
                c1Fatal = Inference.C1SaturatedError(
                    Symbol(side), c1Best, c1Sampled, c1Bounds,
                )
                _noteC1Saturation!(seed, c1Fatal, fitUnfiltered, chisqMeas[maxIdx])
                throw(c1Fatal)
            end
            @warn(
                "excluded-volume correction c1 saturated at the $side $kind bound",
                c1 = c1Best,
            )
        end
        mapCurve = hcat(seed.fw.qvals, fit.curves[:, maxIdx])
        map = (mapParams, mapCurve)

        # filter out all divergent curves
        llFilt      = getproperty.(fit.stats, :log_density)[filter]
        samplesFilt = fit.samples[filter]
        scaleFilt   = fit.scale[filter]
        bkgrndFilt  = fit.bkgrndCorr[filter]
        c1Filt      = fit.c1[filter]
        chisqFilt   = chisqMeas[filter]
        curves      = fit.curves[:, filter]

        # a sampled c1 that piles up on a bound (a share of its draws past it) is saturated
        # too, even when the MAP draw is not past it
        if c1Sampled && mapParams["exclVolSat"] == 0
            piling = Inference.exclVolPiling(c1Filt; cmin = c1Bounds[1], cmax = c1Bounds[2])
            if piling != 0
                mapParams["exclVolSat"] = Float64(piling)
                if c1SaturationFatal
                    pileErr = Inference.C1SaturatedError(
                        piling > 0 ? :upper : :lower, c1Best, true, c1Bounds,
                    )
                    _noteC1Saturation!(seed, pileErr, fitUnfiltered, chisqMeas[maxIdx])
                    throw(pileErr)
                end
                @warn(
                    "excluded-volume correction c1 piles up at the " *
                    "$(piling > 0 ? "upper" : "lower") sampling bound",
                )
            end
        end

        # per-parameter draws, quantiles and prior z-scores, one entry per coordinate of ξ
        ξ_filt = [getindex.(samplesFilt, k) for k in eachindex(pkeys)]
        ξ_q    = [quantile(v, [q1, q2]) for v in ξ_filt]
        N      = length(pkeys)
        zLo    = Inference.priorZScores(SVector{N,Float64}(first.(ξ_q)), seed.pr)
        zHi    = Inference.priorZScores(SVector{N,Float64}(last.(ξ_q)), seed.pr)

        # Quantiles of the remaining quantities.
        llLo, llHi         = quantile(llFilt, [q1, q2])
        scaleLo, scaleHi   = quantile(scaleFilt, [q1, q2])
        bkgrndLo, bkgrndHi = quantile(bkgrndFilt, [q1, q2])
        c1Lo, c1Hi         = quantile(c1Filt, [q1, q2])
        chisqLo, chisqHi   = quantile(chisqFilt, [q1, q2])

        # The (low, high) bounds of the draws inside
        # the quantile interval. Fails loudly if none.
        function mapBounds(lo, hi, x)
            filtered = (item for item in x if lo ≤ item ≤ hi)
            if (isempty(filtered))
                error(
                    "no value lies between the bounds $lo and $hi, so the interval ",
                    "is empty ",
                    "(are the draws non-finite?)",
                )
            end
            return extrema(filtered)
        end

        # Parameters.
        params = Dict{String,Dict{String,Tuple{Float64,Float64}}}(
            "logDensity" => Dict{String,Tuple{Float64,Float64}}(
                "quantiles" => (llLo, llHi),
                "bounds"    => mapBounds(llLo, llHi, llFilt),
            ),
            "scale" => Dict{String,Tuple{Float64,Float64}}(
                "quantiles" => (scaleLo, scaleHi),
                "bounds"    => mapBounds(scaleLo, scaleHi, scaleFilt),
            ),
            "bkgrndCorr" => Dict{String,Tuple{Float64,Float64}}(
                "quantiles" => (bkgrndLo, bkgrndHi),
                "bounds"    => mapBounds(bkgrndLo, bkgrndHi, bkgrndFilt),
            ),
            "exclVolCorr" => Dict{String,Tuple{Float64,Float64}}(
                "quantiles" => (c1Lo, c1Hi),
                "bounds"    => mapBounds(c1Lo, c1Hi, c1Filt),
            ),
            "chisqRed" => Dict{String,Tuple{Float64,Float64}}(
                "quantiles" => (chisqLo, chisqHi),
                "bounds"    => mapBounds(chisqLo, chisqHi, chisqFilt),
            ),
        )
        for (k, key) in enumerate(pkeys)
            lo, hi = ξ_q[k]
            params[key] = Dict{String,Tuple{Float64,Float64}}(
                "quantiles" => (lo, hi),
                "bounds"    => mapBounds(lo, hi, ξ_filt[k]),
                "z"         => (zLo[k], zHi[k]),
            )
        end

        # Curve bands, each Q × 3: (q, low, high).
        qvals = seed.fw.qvals
        curveQuantiles, curveBounds = _curveBands(qvals, curves, q1, q2)

        curve = Dict{String,Matrix{Float64}}(
            "quantiles" => curveQuantiles,
            "bounds"    => curveBounds,
        )

        res = (fit, divergenceRate, map, (params, curve))
    end

    tock!(seed.timing, :sampling, 1, "MAP + quantiles", tPost)
    return res

end
