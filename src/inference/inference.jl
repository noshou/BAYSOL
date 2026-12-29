# SPDX-License-Identifier: GPL-3.0-or-later

"""
Sampling and statistics for BAYSOL.
"""
module Inference

using ..BulkElectronDensity: BulkElectronDensity, Solute, DEFAULT_TEMPERATURE_C
using ..DataGrid: ShannonInfo
using AdvancedHMC: AdvancedHMC, DenseEuclideanMetric, Hamiltonian, MassMatrixAdaptor,
    find_good_stepsize, Leapfrog, StanHMCAdaptor, StepSizeAdaptor,
    HMCKernel, Trajectory, MultinomialTS, GeneralisedNoUTurn, pm_next!
using FastClosures, StaticArrays, Distributions, ForwardDiff, DiffResults
using FiniteDiff: FiniteDiff
using Peaks: findmaxima, peakproms
using SpecialFunctions: digamma, trigamma
using ..Scattering: ForwardCache
using ..PhysicalConstants: NS_PER_S, MS_PER_S, LOG_TWO_PI
using Printf: @sprintf
using MCMCDiagnosticTools: MCMCDiagnosticTools
using Statistics: mean
using ..Runtime:
    withGcPaused, gcCheckpoint, drawBase, stream, tmapItems, StageLog,
    tick, tock!, fmtCount
using Random: Random, AbstractRNG

#----------------
# Priors
#----------------

include("params.jl")

# Fixed internals. They are not settings, since changing them could break a run.

"""
Absolute tolerance on c1 of [`Inference.profiledCorrs`](@ref
`BAYSOL.Inference.profiledCorrs`)'s `Brent()` polish, used everywhere c1 is profiled
(the MAP search, its Hessian, and every NUTS log-density and gradient call).

The tolerance must be judged on the *gradient*, not the value. The profiled log-likelihood
is accurate to O(δ²), but its envelope gradient is off by (∂²f/∂c1∂ξ)·δ, which is first
order in the c1 error δ. In whitened coordinates, on the fits that ran at the tree-depth
limit, the median gradient error is 1.0–1.5 at 1e-5, 0.02–0.18 at 1e-6, and at most 0.007
at 1e-8. A wrong gradient shrinks the step size ε from about 0.6 to 0.001–0.03 and grows
the trees to 100–1000 steps. The tight tolerance costs 15–40 % per profiled evaluation.
"""
const EXCL_VOL_CORR_TOL = 1e-8

"""
The rank-normalized split R̂ must be strictly below this for the pooled chains to count as
converged (Stan's recommendation). Every gate is strict: a value equal to the limit fails.
"""
const RHAT_OK = 1.01

"""
The bulk and tail effective sample sizes must both be strictly above this to count as
converged (Vehtari et al. (2021), doi:10.1214/20-ba1221). Otherwise the run is retried.
If it is still below, a [`NotConvergedError`](@ref) is thrown.
"""
const ESS_MIN = 400.0

"""
Default `retry` of [`infer`](@ref) and [`runModel`](@ref BAYSOL.Pipeline.runModel). If it is
true and a run's worst R̂ is not below [`RHAT_OK`](@ref), the run is sampled once more,
longer ([`RETRY_N_ADAPT`](@ref), [`RETRY_N_DRAWS`](@ref)).
"""
const RETRY = true

"""
Gradient tolerance (max-norm of ∇ log π in prior-standardized z-space) at which an
L-BFGS start of the MAP search counts as converged.
"""
const MAP_G_TOL = 1e-6

"""
Absolute decrease of −log π (nats) below which an L-BFGS start of the MAP search counts as
stalled, once it has stayed below it for `MAP_STOP_ITERS` iterations. The z-space problem
is conditioned at ~1e6, so the gradient test alone ([`MAP_G_TOL`](@ref)) keeps iterating
long after f stops changing. 1e-5 stopped some starts too early (SASDMZ9 model 2 missed its
best mode).
"""
const MAP_F_ABSTOL = 1e-6

"""
Mahalanobis distance (under the MAP Hessian) beyond which two L-BFGS optima count as
distinct modes in the MAP search's multimodality count.
"""
const MAP_MODE_SEP = 3.0

"""
Floor on the eigenvalues of the MAP Hessian (prior-standardized z-space) before whitening.
z-space is scaled to unit prior spread. A direction whose curvature is below 1 (wider than
the prior, or negative: a ridge or saddle) keeps the prior scaling that NUTS would have used
without whitening.
"""
const MAP_HESS_EIG_FLOOR = 1.0

"""
An optimum carries mass when its Laplace share (its mass over the total of the optima
found) is at least this much.
"""
const OPTIMUM_MIN_SHARE = 0.01

"""
Two chains are in the same mode when the larger of their rank-normalized split R̂ over the
parameters and log π is at most this. Chains of one mode agree (R̂ near 1, a few hundredths
above it for slow ones). Chains of two separate modes disagree, and R̂ saturates near 1.7,
so any value between is a clean cut. 1.25 is the middle of the gap.
"""
const MODE_RHAT = 1.25

"""
A mode whose mass share is below this fraction keeps no draws in the pooled posterior. Its
chains are still reported, with their weight.
"""
const MODE_NEGLIGIBLE = 1e-4

"""
Largest `q²·|k(c1) − k(cⱼ)|` for which the anchored envelope's Taylor polynomial is used.
Its truncation error there is below 6e-18 relative. Beyond that (a very large q or mean
radius), the passes use the library exponential.
"""
const ENVELOPE_TAYLOR_LIMIT = 0.05

"""
Central-difference step, in prior-standardized z-space, of the first Hessian pass at the
MAP. The second pass rescales it per coordinate to `MAP_HESS_REL_STEP` times that
coordinate's Laplace standard deviation from the first pass.
"""
const MAP_HESS_STEP = 1e-4

"Second-pass Hessian step as a fraction of each coordinate's first-pass Laplace σ."
const MAP_HESS_REL_STEP = 0.1

"""
A jittered start whose log π (or gradient) is not finite is pulled halfway back toward the
MAP, at most this many times. If it never becomes usable, the chain starts at the MAP and is
marked as such.
"""
const CHAIN_JITTER_MAX_HALVINGS = 8

"""
A chain is not pooled when more than this fraction of its post-warm-up transitions diverged.
"""
const CHAIN_MAX_DIVERGENT = 0.5

"""
A run fails when this fraction or more of its pooled post-warm-up transitions diverged,
whatever its R̂ and ESS. A step that cannot follow the curvature may leave regions of the
posterior unsampled. [`runModel`](@ref BAYSOL.Pipeline.runModel) checks this with the
convergence gate. A run at or above it throws [`NotConvergedError`](@ref).
"""
const MAX_DIVERGENT_RATE = 0.001

"""
Offset that derives the rerun's `rngSeed` from the original one: add the offset, then
multiply (wrapping) by a 64-bit odd constant. A retry is then a deterministic function of
the seeds and the data.
"""
const RETRY_SEED_OFFSET = UInt64(0x72657472795f7264)   # "retry_rd"

"Iteration cap of the bridge-sampling fixed point."
const BRIDGE_MAX_ITER = 1000

"Convergence tolerance of the bridge-sampling fixed point, on log Z."
const BRIDGE_TOL = 1e-10

"""
The largest bridge-sampling error (in nats) of a mode's log mass at which the mode weights
are still applied. A larger error means the estimate does not fix the mode's share (an error
of 6 nats is a factor of 400). Thinning the draws to it could then discard a whole mode on
the strength of noise. See [`weightsUncertain`](@ref).
"""
const BRIDGE_MAX_ERR = 1.0

"Largest exponent (in nats) allowed in the bridge-sampling weights: `exp(230) ≈ 1e100`."
const BRIDGE_CLAMP = 230.0

"A Beta prior stretched onto a bounded interval, as [`δρ_prior`](@ref) returns."
const BoundedBeta = LocationScale{Float64,Continuous,Beta{Float64}}

"""
Physical prior distributions over ξ = (ρₑ, δρ₁, δρ₂, δρ₃). δρ₃'s bounds are fixed at the
mean of `ρₑ_prior` (see [`_δρ₃_prior`](@ref)). The field `c1Prior` is the prior of the
excluded-volume correction c1: any bounded continuous distribution, built by the function
`c1Prior`. It is used only when c1 is sampled as a fifth parameter, the fallback for a
kinked c1 profile (see `runModel`).
"""
struct ξ_priors
    ρₑ_prior::LogNormal{Float64}
    δρ₁_prior::BoundedBeta
    δρ₂_prior::BoundedBeta
    δρ₃_prior::BoundedBeta
    c1Prior::ContinuousUnivariateDistribution
end
ξ_priors(ρₑ, δρ₁, δρ₂, δρ₃) =
    ξ_priors(ρₑ, δρ₁, δρ₂, δρ₃, c1Prior())

#----------------
# Profiled c1
#----------------

# The weighted-least-squares data and fit that the profiled likelihood is built from, and
# the static c1 tables

"""
    WLSData{T,V}

Precomputed data for repeated weighted least-squares fits to one measured SAXS curve.

It keeps the measured intensity and uncertainty, together with the weighted sums that do not
depend on the forward model.
"""
struct WLSData{T,V<:AbstractVector}
    iObs::V
    weights::V
    sw::T
    swy::T
    swyy::T
    sumLogVar::T
end

"""
    WLSFit{T}

Result of [`wlsFit`](@ref): the fitted `I_calc(q)` = scale·`yModel(q)` + `bkgrndCorr`, plus
what is needed to use the fit as a profiled Gaussian log-likelihood term.
"""
struct WLSFit{T}
    scale::T
    bkgrndCorr::T
    chi2::T
    dof::Int
    sumLogVar::T
end

"Raised by [`wlsFit`](@ref) on invalid input or a degenerate (flat-model) fit."
struct WLSError <: Exception
    msg::String
end

"""
    _C1Counts

Tallies of the c1 search for the run statistics: `solves` (one per `_c1Search`),
`brentIters` (iterations of the `Brent()` polishes), `scanEdge` (solves whose scan optimum
is at the first or last scan point), and `wlsErrors` (the `WLSError`s the MAP search
caught).
The counters are atomic and incremented once per solve. The statistics read the difference
over an attempt.
"""
struct _C1Counts
    solves::Threads.Atomic{Int}
    brentIters::Threads.Atomic{Int}
    scanEdge::Threads.Atomic{Int}
    wlsErrors::Threads.Atomic{Int}
end

_C1Counts() = _C1Counts(
    Threads.Atomic{Int}(0), Threads.Atomic{Int}(0), Threads.Atomic{Int}(0),
    Threads.Atomic{Int}(0),
)

"The four tallies of `counts` as a `NamedTuple` of integers."
c1Counts(counts::_C1Counts) = (
    solves = counts.solves[], brentIters = counts.brentIters[],
    scanEdge = counts.scanEdge[], wlsErrors = counts.wlsErrors[],
)

"""
    _C1Tables

Static per-run tables for the c1 search in [`profiledCorrs`](@ref). They depend only on the
structure's [`ForwardCache`](@ref BAYSOL.Scattering.ForwardCache) and the scan settings, not
on ξ. They are built once (by [`seedSampler`](@ref), or on the fly) and only read after
that. No field changes after construction, so one instance can be shared by any number of
threads. Per-evaluation scratch is never stored here.

# Fields
- `cs::Vector{Float64}`: the scan points (cmin − eps):eps:(cmax + eps).
- `g1::Matrix{Float64}`, (Q, length(cs)): g(q; cᵢ) at every scan point.
- `qvals::Vector{Float64}`, `rM::Float64`: the grid and mean atomic radius g is built on.
- `cmin`, `cmax`, `eps::Float64`: the scan settings the tables were built for.
- `q2max::Float64`: the largest q², which bounds the argument of the anchored envelope
    (see [`_anchor`](@ref)).
- `counts::_C1Counts`: the tallies of the run statistics. These are the only fields written
    after construction, by atomic increments.
"""
struct _C1Tables
    cs::Vector{Float64}
    g1::Matrix{Float64}
    qvals::Vector{Float64}
    rM::Float64
    cmin::Float64
    cmax::Float64
    eps::Float64
    q2max::Float64
    counts::_C1Counts
end

_C1Tables(cs, g1, qvals, rM, cmin, cmax, eps, q2max) =
    _C1Tables(cs, g1, qvals, rM, cmin, cmax, eps, q2max, _C1Counts())

# The anchored envelope of the c1 search

# 1/0!, 1/1!, …, 1/8!: the Taylor polynomial of eˣ, of degree 8
const _EXP_TAYLOR = ntuple(n -> 1 / factorial(n - 1), 9)

#----------------
# Sampler
#----------------

# Purpose tags of the random streams

"""
Purpose tags of [`stream`](@ref BAYSOL.Runtime.stream). Each says what use of randomness a
stream is for.
"""
const _RNG_MAP_STARTS = 1
const _RNG_NUTS = 2
const _RNG_JITTER = 3
const _RNG_BRIDGE = 4
const _RNG_MAP_JITTER = 5
const _RNG_INITIAL_POINT = 6

# Fixed internals of the c1 kink check (`_c1Kinked`, profiled-corrs/). They are not
# settings, since changing them could break a run.

"""
Largest gap, in nats of log-likelihood, between the two highest prominent maxima of a c1
scan, for the profile to count as kinked. At this gap the lower branch holds about 5 %
of the conditional mass (`exp(-3)` against 1). A farther branch is a low-mass mode that the
sampler does not pick up.
"""
const C1_KINK_GAP = 3.0

"""
Number of post-warm-up draws a chain makes before the kink of the c1 profile is first looked
for. It is also the most draws a single check examines, spread evenly over the draws so far.
This bounds the cost.
"""
const C1_KINK_DRAWS = 200

"""
Post-warm-up draws between two kink checks of a chain. A kink that shows only after the
chain has moved on is still found. A check costs one c1 scan per examined draw (at most
`C1_KINK_DRAWS`), a small fraction of the NUTS work for that many draws.
"""
const C1_KINK_EVERY = 250

"""
Largest |t| the c1 centre ([`_c1Centre`](@ref)) may take. t is the logit of c1's position in
its bounds. A c1 at a bound has no finite t, so the root find stays within ±this.
"""
const C1_CENTRE_T_MAX = 14.0

"Newton iterations of the c1 centre's root find ([`_c1Centre`](@ref)) before it stops."
const C1_CENTRE_MAX_ITER = 50

"Step size (in t) at which the root find has converged ([`_c1Centre`](@ref))."
const C1_CENTRE_TOL = 1.0e-10

"Relative step of the central differences in the c1 centre's derivatives."
const C1_CENTRE_FD_STEP = 1.0e-5

"Smallest prominence (nats of log-likelihood) of a scan maximum that counts as a basin."
const C1_KINK_PROMINENCE = 3.0

"""
Share of the examined draws with two or more basins at which the profile counts as kinked.
"""
const C1_KINK_SHARE = 0.02

# The data a run starts from

"""
    Seed{T<:Real,N}

Everything [`infer`](@ref) needs to start a NUTS chain.

# Fields
-   `pr::ξ_priors`: the physical priors over ξ, from [`_calc_ξ_priors`](@ref).
-   `θ₀::SVector{N,T}`: one draw from `pr` ([`_ξ₀`](@ref)), taken from a stream of
    [`RNG_SEED`](@ref), so it is the same in every run. It is mapped to unconstrained
    θ-space via [`Θ`](@ref) and is the first start of the MAP search.
-   `fw::ForwardCache`: the structure's geometry-only cache (the Gram matrix G(q), the
    q-grid, and the mean atomic radius), from `forwardCache`.
-   `wls::WLSData`: the measured intensity curve and its per-point standard errors, built
    once as a [`WLSData`](@ref). The NUTS hot path (`_ll`/`_logπ`) then never rebuilds the
    data-only weighted sums.
-   `timing::Union{Nothing,StageLog}`: the run's stage log, if timing is on. [`infer`](@ref)
    appends its stages and passes the log on in the [`Inferred`](@ref).
-   `c1tab::_C1Tables`: the static c1-search tables for `fw` ([`_C1Tables`](@ref)). They are
    built once here and passed to every [`profiledCorrs`](@ref) call. They are read-only, so
    they are safe to share across threads.
-   `shannon::Union{Nothing,ShannonInfo}`: how the measured curve was reduced to the data in
    `wls` (diameter, band limit, binning, raw data), when it came through
    [`DataGrid.shannonData`](@ref BAYSOL.DataGrid.shannonData). `nothing` otherwise.
"""
struct Seed{T<:Real,N}
    pr::ξ_priors
    θ₀::SVector{N,T}
    fw::ForwardCache
    wls::WLSData
    timing::Union{Nothing,StageLog}
    c1tab::_C1Tables
    shannon::Union{Nothing,ShannonInfo}
end

#----------------
# SamplerOptions
#----------------

# ---------------------------------------------------------------------------

"""
    SamplerOptions(; retryNAdapt, retryNDraws, chainStartRadii, ...)

The tunable settings of [`infer`](@ref) that are not its own arguments. They sit in one
immutable value, each field typed as its setting, so the code stays type-stable. Each
keyword defaults to its constant, so `SamplerOptions()` is the default sampler.
[`runModel`](@ref BAYSOL.Pipeline.runModel) builds one after the checks of `loadSettings`.
The constructor checks nothing itself.

# Fields
- `retryNAdapt::Int`, `retryNDraws::Int`: warm-up and post-warm-up iterations per chain
    of the rerun ([`RETRY_N_ADAPT`](@ref), [`RETRY_N_DRAWS`](@ref)).
- `chainStartRadii::Vector{Float64}`: [`CHAIN_START_RADII`](@ref).
- `optimumChainCap::Int`, `optimumMinChains::Int`, `optimumChainRadius::Float64`,
    `optimumChainFraction::Float64`: [`OPTIMUM_CHAIN_CAP`](@ref),
    [`OPTIMUM_MIN_CHAINS`](@ref), [`OPTIMUM_CHAIN_RADIUS`](@ref),
    [`OPTIMUM_CHAIN_FRACTION`](@ref).
- `mapMaxIter::Int`, `mapNStarts::Int`, `mapStopIters::Int`,
    `mapOptimaKept::Int`: [`MAP_MAX_ITER`](@ref), [`MAP_N_STARTS`](@ref),
    [`MAP_STOP_ITERS`](@ref), [`MAP_OPTIMA_KEPT`](@ref).
- `mapJitterRadii::Vector{Float64}`, `mapJitterDirections::Int`,
    `mapJitterMaxOptima::Int`, `mapJitterWithinNats::Float64`:
    [`MAP_JITTER_RADII`](@ref), [`MAP_JITTER_DIRECTIONS`](@ref),
    [`MAP_JITTER_MAX_OPTIMA`](@ref), [`MAP_JITTER_WITHIN_NATS`](@ref).
- `basinRestartNats::Float64`: [`BASIN_RESTART_NATS`](@ref).
- `harvestCover::Int`, `harvestDivergent::Int`: [`HARVEST_COVER`](@ref),
    [`HARVEST_DIVERGENT`](@ref).
- `watchKink::Bool`: whether a profiled run watches for a kinked c1 profile
    ([`KinkDetected`](@ref)). [`runModel`](@ref BAYSOL.Pipeline.runModel) sets `false` as
    the fallback after a sampled-c1 run misses its gates. It is not a setting, and is always
    `true` otherwise.

# Returns
- A `SamplerOptions` (the constructor converts each value to its field's type).

# Exceptions
- `MethodError`/`InexactError` if a value cannot be converted to its field's type.
"""
struct SamplerOptions
    retryNAdapt::Int
    retryNDraws::Int
    chainStartRadii::Vector{Float64}
    optimumChainCap::Int
    optimumMinChains::Int
    optimumChainRadius::Float64
    optimumChainFraction::Float64
    mapMaxIter::Int
    mapNStarts::Int
    mapStopIters::Int
    mapOptimaKept::Int
    mapJitterRadii::Vector{Float64}
    mapJitterDirections::Int
    mapJitterMaxOptima::Int
    mapJitterWithinNats::Float64
    basinRestartNats::Float64
    harvestCover::Int
    harvestDivergent::Int
    watchKink::Bool
end

function SamplerOptions(;
    retryNAdapt::Integer = RETRY_N_ADAPT,
    retryNDraws::Integer = RETRY_N_DRAWS,
    chainStartRadii = CHAIN_START_RADII,
    optimumChainCap::Integer = OPTIMUM_CHAIN_CAP,
    optimumMinChains::Integer = OPTIMUM_MIN_CHAINS,
    optimumChainRadius::Real = OPTIMUM_CHAIN_RADIUS,
    optimumChainFraction::Real = OPTIMUM_CHAIN_FRACTION,
    mapMaxIter::Integer = MAP_MAX_ITER,
    mapNStarts::Integer = MAP_N_STARTS,
    mapStopIters::Integer = MAP_STOP_ITERS,
    mapOptimaKept::Integer = MAP_OPTIMA_KEPT,
    mapJitterRadii = MAP_JITTER_RADII,
    mapJitterDirections::Integer = MAP_JITTER_DIRECTIONS,
    mapJitterMaxOptima::Integer = MAP_JITTER_MAX_OPTIMA,
    mapJitterWithinNats::Real = MAP_JITTER_WITHIN_NATS,
    basinRestartNats::Real = BASIN_RESTART_NATS,
    harvestCover::Integer = HARVEST_COVER,
    harvestDivergent::Integer = HARVEST_DIVERGENT,
    watchKink::Bool = true,
)
    return SamplerOptions(
        retryNAdapt, retryNDraws, collect(Float64, chainStartRadii),
        optimumChainCap, optimumMinChains, optimumChainRadius,
        optimumChainFraction, mapMaxIter, mapNStarts, mapStopIters,
        mapOptimaKept, collect(Float64, mapJitterRadii), mapJitterDirections,
        mapJitterMaxOptima, mapJitterWithinNats, basinRestartNats,
        harvestCover, harvestDivergent, watchKink,
    )
end

# Include order: a file needs only the types, constants and supertypes it uses at load time.
# Function bodies resolve at call time.
#   priors.jl            the priors and the θ/ξ transform (needs the types above)
#   profiled-corrs/      the profiled likelihood and the c1 search (priors)
#   posterior.jl         log π and its gradient, `seedSampler`, the NUTS chain runner
#                        and the re-profile of draws (needs `Seed`, `_C1Tables`)
#   convergence.jl       the convergence gates, which chains are pooled, and the
#                        `ChainDiagnostics`/`OptimumReport` types (needs nothing later)
#   errors.jl            the exceptions a run ends with
#   bridge.jl            bridge sampling: the log mass of one mode
#   modes.jl             grouping chains into modes, the mode weights, the thinning
#   map.jl               the MAP search, chain starts, optima (needs `SamplerOptions`,
#                        `OptimumReport`)
#   infer.jl             `Inferred`, the chain-run records and `infer` (needs
#                        `ChainDiagnostics` for `Inferred`'s field)
#   diagnostics-format.jl, statistics/   the run statistics (need the types of all of
#                        the above in signatures: `ChainDiagnostics`, `SamplerOptions`)
include("priors.jl")
include("profiled-corrs/profiled-corrs.jl")
include("posterior.jl")
include("convergence.jl")
include("errors.jl")
include("bridge.jl")
include("modes.jl")
include("map.jl")
include("infer.jl")
include("diagnostics-format.jl")
include("statistics/statistics.jl")

export Seed, Inferred, SamplerOptions,
    seedSampler, infer, ChainDiagnostics, OptimumReport, NotConvergedError,
    C1SaturatedError, KinkDetected,
    sampleC1,
    StatBuffer, statBuffer, statReset!, statLabel!, statAttempt!, statKeep!, statLines,
    statRow!, statText!, statProblem, statTable!, statPhase!, statStopped!, statNext!,
    statStages!, statSection!, statKink!, statDivergences, statUnavailable!, statParse,
    StatSection, STAT_SECTIONS, c1Counts, statAttempts, statisticsCap,
    STATISTICS_MEMORY_SHARE, STATISTICS_BUFFER_MIN, STATISTICS_BUFFER_MAX,
    N_CHAINS,
    ρₑ_prior, δρ_prior, priorZScores,
    ξ_priors, θ_prior_moments, profiledCorrs, exclVolSaturation, exclVolPiling,
    WLSData, wlsFit

end # module
