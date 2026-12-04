# SPDX-License-Identifier: LGPL-3.0-or-later

# The tunable constants of `Inference`: the prior shapes and bounds, the c1 search, the
# MAP search, the NUTS sampler, the chains and their pooling. Guardrails and numerical
# internals are not settings and stay in `inference.jl`. Included by `inference.jl`,
# so they live in the module.

"""
CRYSOL3's fitting limits `(lo, hi)` on the convex/concave shell contrasts δρ₁, δρ₂, in
units of [`UNIT_OF_δρ`](@ref). The support of the δρ₁/δρ₂ priors and of the scaled-logit
maps [`Inference.Θ`](@ref BAYSOL.Inference.Θ)/[`Inference.Ξ`](@ref BAYSOL.Inference.Ξ).
"""
const BOUNDS_δρ₁₂ = (-10.0, 2.0)

"""
CRYSOL3's default convex/concave shell contrast δρ₁ = δρ₂, in units of
[`UNIT_OF_δρ`](@ref). The mode of the δρ₁/δρ₂ priors; must lie inside
[`BOUNDS_δρ₁₂`](@ref).
"""
const MODE_δρ₁₂ = 1.0

"""
Concentration κ = α + β − 2 of the δρ₁/δρ₂ Beta priors. κ = 14 gives Beta(83/6, 13/6) on
[`BOUNDS_δρ₁₂`](@ref), with its mode at δρ = 1 and SD(δρ) ≈ 1.00.
"""
const κ_δρ₁₂ = 14.0

"""
Concentration κ = α + β − 2 of the cavity-contrast (δρ₃) Beta prior, stretched onto
[−ρ̄ₑ/`UNIT_OF_δρ`, (`φ_max` − 1)·ρ̄ₑ/`UNIT_OF_δρ`]. κ = 1.25 gives Beta(2, 1.25) on
u = (δρ₃ − X)/W, with its mode at δρ₃ = 0 (bulk-density cavity water).
"""
const κ_δρ₃ = 1.25

"""
Uncertainty, cm³ mol⁻¹, of a non-biological buffer solute with no stated uncertainty in the
partial-molar-volume table: the mean of the table's stated uncertainties
(`NONBIO_MEAN_UNCERTAINTY` of `BulkElectronDensity`). It widens the prior on ρₑ for such a
solute only. A smaller value claims a precision the table does not have. Must be above 0.
"""
const PMV_FALLBACK_UNCERT = BulkElectronDensity.NONBIO_MEAN_UNCERTAINTY

"""
Upper bound on the cavity occupancy φ = `ρ_cavity/ρ₀`. The densest well-attested hydration
water (Merzel & Smith's first layer) is 1.15·ρ₀; `φ_max` = 1.25 keeps a margin above it
and excludes unphysical over-dense water.
"""
const φ_max = 1.25

"""
Hard bounds `(cmin, cmax)` on CRYSOL's excluded-volume correction c1 (`r₀/rM`), see
[`Inference.profiledCorrs`](@ref BAYSOL.Inference.profiledCorrs). They stop c1 from
absorbing model misspecification that belongs on the physical parameters.
"""
const EXCL_VOL_CORR_BOUNDS = (0.8, 1.3)

"""
The share of the width of [`EXCL_VOL_CORR_BOUNDS`](@ref) that counts as "on the bound" for a
c1 that is SAMPLED (`Uniform` prior on the bounds, so a draw cannot leave them): a MAP c1 in
the outer 2 % of the range on either side is saturated. A profiled c1 has room beyond the
bounds and is saturated only outside them.
"""
const EXCL_VOL_SAT_MARGIN = 0.02

"""
The outer share of the width of [`EXCL_VOL_CORR_BOUNDS`](@ref) in which the draws of a
sampled c1 are counted for piling up (10 %: wider than [`EXCL_VOL_SAT_MARGIN`](@ref),
because a broad posterior cut off by a bound has most of its mass within a few percent
of the range, not within 2 %), and the share of the draws in it, on one side, from
which c1 piles up on that bound (30 %; a flat posterior puts 10 % there).
"""
const EXCL_VOL_PILE_MARGIN = 0.10
const EXCL_VOL_PILE_SHARE = 0.30

"""
Padding and scan step of the c1 search of [`Inference.profiledCorrs`](@ref
BAYSOL.Inference.profiledCorrs). The search runs on `(cmin - EXCL_VOL_CORR_EPS, cmax +
EXCL_VOL_CORR_EPS)`, so a best point on `cmin`/`cmax` can be told apart from real
saturation.
"""
const EXCL_VOL_CORR_EPS = 0.02

"""
NUTS target acceptance rate in percent, for [`runModel`](@ref BAYSOL.Pipeline.runModel) and
[`Inference.infer`](@ref BAYSOL.Inference.infer): 95, above Stan's usual 80. The posteriors
are strongly curved; 95 removed the divergences for 1.3× the leapfrog steps.
"""
const TARGET_ACCEPT = 95

"""
Number of L-BFGS starts of the pre-NUTS MAP search: the seed's initial point plus
`MAP_N_STARTS - 1` prior draws. A basin with hit rate `p` = 7.4 % is missed by 64 starts
with probability `(1 − p)^64` (0.7 %).
"""
const MAP_N_STARTS = 64

"""
How many optima the MAP search keeps: the lowest −log π ones, compared by Laplace mass
(`−f − ½ log det H`) to choose the basin the sampler is whitened at.
"""
const MAP_OPTIMA_KEPT = 8

"Iteration cap of each L-BFGS start of the MAP search."
const MAP_MAX_ITER = 500

"""
Successive iterations w/ a decrease below [`MAP_F_ABSTOL`](@ref) that end an L-BFGS start.
"""
const MAP_F_SUCCESSIVE = 3

# More optima: jitter, harvest, chains started at optima without chains

"""
Radii, in posterior standard deviations under an optimum's own Hessian, of the jittered
L-BFGS starts around the optima ([`MAP_JITTER_DIRECTIONS`](@ref) directions per radius).
"""
const MAP_JITTER_RADII = (3.0, 6.0, 12.0)

"Random directions per radius of the jittered starts ([`MAP_JITTER_RADII`](@ref))."
const MAP_JITTER_DIRECTIONS = 2

"""
The jittered starts go around at most this many distinct optima, the lowest first, and
only those within [`MAP_JITTER_WITHIN_NATS`](@ref) of the lowest.
"""
const MAP_JITTER_MAX_OPTIMA = 4

"Nats above the lowest optimum within which an optimum is jittered around."
const MAP_JITTER_WITHIN_NATS = 15.0

"""
After the first round of chains, [`infer`](@ref) runs L-BFGS from this many draws chosen by
farthest-point cover (in whitened coordinates), to find optima the chains visit but the
random starts missed.
"""
const HARVEST_COVER = 16

"As [`HARVEST_COVER`](@ref), for the divergent draws: at most this many, also by cover."
const HARVEST_DIVERGENT = 8

"""
Mahalanobis radius, under an optimum's own Hessian, within which a draw counts as at that
optimum (4 contains 99 % of a Gaussian in four dimensions).
"""
const OPTIMUM_CHAIN_RADIUS = 4.0

"The share of a chain's draws that must lie at an optimum for the chain to be at it."
const OPTIMUM_CHAIN_FRACTION = 0.5

"""
An optimum that carries mass ([`OPTIMUM_MIN_SHARE`](@ref)) should have at least this many
chains at it; [`infer`](@ref) starts the missing ones there.
"""
const OPTIMUM_MIN_CHAINS = 2

"The most chains [`infer`](@ref) starts at optima in all."
const OPTIMUM_CHAIN_CAP = 6

# Chains: starts, pooling

"""
Number of NUTS chains [`infer`](@ref) runs: 8. Fixed, not the number of Julia threads, so
the posterior never depends on the machine. Where the chains start:
[`CHAIN_START_RADII`](@ref).
"""
const N_CHAINS = 8

"""
Distances from the MAP, in whitened posterior standard deviations, of the mirrored chain
pairs: pair `p` starts at `±r_p·u_p` for a random unit direction `u_p`, so both sides of the
MAP are started from (the posteriors are skewed against hard bounds). A typical draw is at
distance 2 in four dimensions; the far starts find second modes. Pairs beyond
`length(CHAIN_START_RADII)` reuse the last radius.
"""
const CHAIN_START_RADII = (4.0, 10.0, 20.0)

"""
Default `rngSeed` of [`infer`](@ref) and [`runModel`](@ref BAYSOL.Pipeline.runModel): the
same inputs and seed give the same draws at any thread count. `nothing` draws a fresh
53-bit seed from the default RNG instead.
"""
const RNG_SEED = 0

"""
If the best post-warm-up draw of the first round beats log π at the whitening MAP by more
than this many nats, the MAP search missed a better basin: the sampler re-whitens there and
runs the chains once more.
"""
const BASIN_RESTART_NATS = 2.0

"""
Warm-up iterations per chain of the rerun that [`infer`](@ref) makes when R̂ is above
[`RHAT_OK`](@ref), followed by [`RETRY_N_DRAWS`](@ref) post-warm-up iterations.
"""
const RETRY_N_ADAPT = 2000

"""
Post-warm-up iterations per chain of the rerun, see [`RETRY_N_ADAPT`](@ref).
"""
const RETRY_N_DRAWS = 2000

# Several modes: grouping and bridge sampling

@assert(
    BOUNDS_δρ₁₂[1] < MODE_δρ₁₂ < BOUNDS_δρ₁₂[2],
    "MODE_δρ₁₂ must lie inside BOUNDS_δρ₁₂"
)

@assert(
    0 < EXCL_VOL_CORR_EPS <= (EXCL_VOL_CORR_BOUNDS[2] - EXCL_VOL_CORR_BOUNDS[1]),
    "EXCL_VOL_CORR_EPS must be in (0, cmax-cmin]"
)

# Sanity limits: positive, inside their range, and never a zero where the code divides.
# (A user may still choose a poor value inside them; these only keep a setting meaningful.)
@assert(BOUNDS_δρ₁₂[1] < BOUNDS_δρ₁₂[2], "BOUNDS_δρ₁₂ must be (lo, hi) with lo < hi")
@assert(κ_δρ₁₂ > 0 && κ_δρ₃ > 0, "the prior concentrations κ must be positive")
@assert(φ_max > 0, "φ_max must be positive")
@assert(
    0 < EXCL_VOL_CORR_BOUNDS[1] < EXCL_VOL_CORR_BOUNDS[2],
    "EXCL_VOL_CORR_BOUNDS must be (lo, hi) with 0 < lo < hi"
)
@assert(0 < TARGET_ACCEPT < 100, "TARGET_ACCEPT must be a percentage in (0, 100)")
@assert(N_CHAINS ≥ 1, "N_CHAINS must be at least 1")
@assert(RNG_SEED isa Integer, "RNG_SEED must be an integer")
@assert(
    MAP_N_STARTS ≥ 1 && MAP_OPTIMA_KEPT ≥ 1 && MAP_MAX_ITER ≥ 1 && MAP_F_SUCCESSIVE ≥ 1,
    "MAP_N_STARTS, MAP_OPTIMA_KEPT, MAP_MAX_ITER and MAP_F_SUCCESSIVE must be at least 1"
)
@assert(
    all(>(0), MAP_JITTER_RADII) && MAP_JITTER_DIRECTIONS ≥ 1 && MAP_JITTER_MAX_OPTIMA ≥ 1 &&
    MAP_JITTER_WITHIN_NATS > 0,
    "the MAP_JITTER_* settings must be positive (counts at least 1)"
)
@assert(
    HARVEST_COVER ≥ 0 && HARVEST_DIVERGENT ≥ 0,
    "the HARVEST_* counts must not be negative"
)
@assert(
    OPTIMUM_CHAIN_RADIUS > 0 && 0 < OPTIMUM_CHAIN_FRACTION ≤ 1 && OPTIMUM_MIN_CHAINS ≥ 1 &&
    OPTIMUM_CHAIN_CAP ≥ 0,
    "OPTIMUM_CHAIN_RADIUS > 0, OPTIMUM_CHAIN_FRACTION in (0, 1], OPTIMUM_MIN_CHAINS ≥ 1, " *
    "OPTIMUM_CHAIN_CAP ≥ 0"
)
@assert(all(>(0), CHAIN_START_RADII), "CHAIN_START_RADII must all be positive")
@assert(BASIN_RESTART_NATS > 0, "BASIN_RESTART_NATS must be positive")
@assert(
    RETRY_N_ADAPT ≥ 1 && RETRY_N_DRAWS ≥ 1,
    "RETRY_N_ADAPT and RETRY_N_DRAWS must be at least 1"
)

"""
Settings with hard bounds.
"""
const SETTING_LIMITS = (
    N_CHAINS = (atLeast = 1,),
    TARGET_ACCEPT = (above = 0, below = 100),
    MAP_N_STARTS = (atLeast = 1,),
    MAP_OPTIMA_KEPT = (atLeast = 1,),
    MAP_MAX_ITER = (atLeast = 1,),
    MAP_F_SUCCESSIVE = (atLeast = 1,),
    MAP_JITTER_DIRECTIONS = (atLeast = 1,),
    MAP_JITTER_MAX_OPTIMA = (atLeast = 1,),
    MAP_JITTER_WITHIN_NATS = (above = 0,),
    BASIN_RESTART_NATS = (above = 0,),
    HARVEST_COVER = (atLeast = 0,),
    HARVEST_DIVERGENT = (atLeast = 0,),
    OPTIMUM_CHAIN_RADIUS = (above = 0,),
    OPTIMUM_CHAIN_FRACTION = (above = 0, atMost = 1),
    OPTIMUM_MIN_CHAINS = (atLeast = 1,),
    OPTIMUM_CHAIN_CAP = (atLeast = 0,),
    RETRY_N_ADAPT = (atLeast = 1,),
    RETRY_N_DRAWS = (atLeast = 1,),
    κ_δρ₁₂ = (above = 0,),
    κ_δρ₃ = (above = 0,),
    φ_max = (above = 0,),
    PMV_FALLBACK_UNCERT = (above = 0,),
    EXCL_VOL_CORR_EPS = (above = 0,),
)

"""
Rules that tie settings together, read by the terminal interface and by `loadSettings`:
`:inside` (`setting` strictly between the two numbers of `of`), `:withinWidth` (`setting`
is above 0 and at most the width of the pair `of`), `:ordered` (the pair's first number is
below its second, and above `above` if given), `:allAbove` (every number is above `bound`).
"""
const SETTING_RELATIONS = (
    (rule = :ordered, setting = :BOUNDS_δρ₁₂, above = nothing),
    (rule = :inside, setting = :MODE_δρ₁₂, of = :BOUNDS_δρ₁₂),
    (rule = :ordered, setting = :EXCL_VOL_CORR_BOUNDS, above = 0),
    (rule = :withinWidth, setting = :EXCL_VOL_CORR_EPS, of = :EXCL_VOL_CORR_BOUNDS),
    (rule = :allAbove, setting = :CHAIN_START_RADII, bound = 0),
    (rule = :allAbove, setting = :MAP_JITTER_RADII, bound = 0),
)

"""
The constants above that a user may change. `loadSettings` accepts a saved value for these
names and no others.
"""
const SETTING_NAMES = (
    :RETRY_N_ADAPT, :RETRY_N_DRAWS, :N_CHAINS, :CHAIN_START_RADII,
    :OPTIMUM_CHAIN_CAP, :RNG_SEED, :TARGET_ACCEPT, :MAP_MAX_ITER, :MAP_N_STARTS,
    :MAP_F_SUCCESSIVE, :MAP_OPTIMA_KEPT, :OPTIMUM_MIN_CHAINS, :MAP_JITTER_RADII,
    :MAP_JITTER_DIRECTIONS, :MAP_JITTER_MAX_OPTIMA, :MAP_JITTER_WITHIN_NATS,
    :BASIN_RESTART_NATS, :HARVEST_COVER, :HARVEST_DIVERGENT, :OPTIMUM_CHAIN_RADIUS,
    :OPTIMUM_CHAIN_FRACTION, :BOUNDS_δρ₁₂, :MODE_δρ₁₂, :κ_δρ₁₂, :κ_δρ₃, :φ_max,
    :EXCL_VOL_CORR_BOUNDS, :EXCL_VOL_CORR_EPS, :PMV_FALLBACK_UNCERT,
)

"""
The name of each part of the tuple settings above, shown by the terminal interface.
"""
const SETTING_PARTS = (
    BOUNDS_δρ₁₂ = ("low", "high"),
    EXCL_VOL_CORR_BOUNDS = ("low", "high"),
    CHAIN_START_RADII = ("first", "second", "third"),
    MAP_JITTER_RADII = ("first", "second", "third"),
)
