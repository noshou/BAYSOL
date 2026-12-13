# SPDX-License-Identifier: LGPL-3.0-or-later

"""
Main entrypoint for BAYSOL.
"""
module Pipeline

using JSON3: JSON3
using Statistics: quantile, mean, median, var
using Printf: @sprintf
using StaticArrays: SVector
using ..Platform: Platform
using ..PhysicalConstants: NS_PER_S, UNIT_OF_δρ, KELVIN_OFFSET, LN10
using ..Runtime:
    StageLog, tick, tock!, timed!, stageSeconds, withGcPaused, gcBudgetFor,
    tmapBlocks
using ..MolecularStructure: MolecularStructure
using ..Hydrogenator: Hydrogenator, Propka
using ..Geometry: Geometry, sasa, PROBE_RADIUS
using ..DataGrid: DataGrid, SHANNON_REBIN
using ..Scattering: Scattering, B_LM_CHUNK, SHELL_THICKNESS
using ..BulkElectronDensity: Solute, DEFAULT_TEMPERATURE_C
using ..Inference: Inference, κ_δρ₁₂, κ_δρ₃, PMV_FALLBACK_UNCERT, TARGET_ACCEPT
using Distributions: Normal, cdf

include("params.jl")

"""
The subfolder of the [`results`](@ref) output folder for the `.tex` figures and the files
compiled from them. The workbook and the run log stay in the output folder. Not a
setting: `bysl plots render` and the TUI look for the figures here.
"""
const PLOT_SUBDIR = "plots"

"""
The smallest and the largest `(width, height)` that [`PLOT_TUI_SIZES`](@ref) may have.
Below the smallest a text plot has no room for its axes; above the largest it is an
unreadable wall of text. A guardrail, not a setting.
"""
const PLOT_TUI_SIZE_LIMITS = (min = (24, 3), max = (400, 100))

"""
Throw an `ArgumentError` with `message` unless `condition` holds. Backs the positive and
range checks on the entry points' inputs.
"""
_need(condition::Bool, message::AbstractString) = condition || throw(ArgumentError(message))

# The release name is the `release_name` key of Project.toml, beside `version`. `version`
# stays plain semver (`0.3.0-name` would be a pre-release); the name may use non-ASCII
# letters. It is read at precompile time, so a change to Project.toml precompiles again.
const _PROJECT_TOML = normpath(joinpath(@__DIR__, "..", "..", "Project.toml"))
include_dependency(_PROJECT_TOML)

"""
The name of the release the version in `Project.toml` belongs to (the message of its git
tag, `wʋsg_n_yɩɩda` for v0.3.0): the `release_name` key of `Project.toml`, `""` if it has
none. Change it together with `version`: the run log prints both, as `v0.3.0-wʋsg_n_yɩɩda`.
"""
const RELEASE_NAME = String(get(Base.parsed_toml(_PROJECT_TOML), "release_name", ""))

"""
(label, TeX label, key, file name) of each posterior histogram, one figure each
(`<name>_hist_<file name>.tex`). The first four are the sampled
`ξ = (ρₑ, δρ₁, δρ₂, δρ₃)` in sample order; the histogram code indexes the draws by
position. Scale, background and c1 are per-draw quantities. c1 is profiled, or, if its
profile has a kink, sampled as a fifth coordinate of ξ and still read from `fit.c1`.
The key names the MAP value in the `MAPParams`.
"""
const PLOT_HIST_PARAMS = [
    ("ρₑ", raw"$\rho_e$", "slvntEDns", "rhoE"),
    ("δρ₁", raw"$\delta\rho_1$", "deltaRho1", "deltaRho1"),
    ("δρ₂", raw"$\delta\rho_2$", "deltaRho2", "deltaRho2"),
    ("δρ₃", raw"$\delta\rho_3$", "deltaRho3", "deltaRho3"),
    ("scale", "scale", "scale", "scale"),
    ("bkgrndCorr", "bkgrnd corr", "bkgrndCorr", "bkgrndCorr"),
    ("c1", "c1", "exclVolCorr", "c1"),
]

"""
    MAPParams = Dict{String, Float64}

Parameter values at the MAP draw (maximum a posteriori: the non-divergent draw with the
highest log density) found by [`runModel`](@ref), keyed by name:

-   `logDensity`: the MAP draw's log-posterior density.
-   `slvntEDns`, `deltaRho1`, `deltaRho2`, `deltaRho3`: the shell parameters at that
    draw (ξ ordering: see [`Inference.Seed`](@ref)).
-   `cavityShellFrac`: fraction of the hydration-shell volume carried by cavity beads
    (from the Gram matrix at the lowest q). When it is ~0, δρ₃ has no likelihood and
    its posterior is just its prior.
-   `scale`, `bkgrndcorr`: the WLS-fit detector scale and background at that draw.
-   `chisqred`: the WLS fit's reduced χ² at that draw.
-   `zSlvntEDns`, `zDeltaRho1`, `zDeltaRho2`, `zDeltaRho3`: how many prior standard
    deviations (θ-space) the MAP value sits from the prior mean.
"""
const MAPParams = Dict{String,Float64}

"""
    MAPResult = Tuple{MAPParams, Matrix{Float64}}

(params, curve) at the MAP draw.
"""
const MAPResult = Tuple{MAPParams,Matrix{Float64}}

"""
    QuantileBounds = Dict{String, Tuple{Float64, Float64}}

One parameter's quantiles, bounds and z, each a `(lo, hi)` tuple. `quantiles` is the raw
empirical (q1, q2) pair. `bounds` is the extrema of the draws that fall within
`[lo, hi]`, so it can differ slightly from `quantiles`: it is the tightest interval that
holds data at both ends.
"""
const QuantileBounds = Dict{String,Tuple{Float64,Float64}}

"""
    QuantileParams = Dict{String, QuantileBounds}

One [`QuantileBounds`](@ref) per parameter, over the same names as
[`MAPParams`](@ref) (plus "logdensity", minus none).
"""
const QuantileParams = Dict{String,QuantileBounds}

"""
    QuantileCurves = Dict{String, Matrix{Float64}}

"quantiles"/"bounds" predicted-curve envelopes, each a (Q, 3) matrix
whose columns are (q, Ilo(q), Ihi(q)).
"""
const QuantileCurves = Dict{String,Matrix{Float64}}

"""
    QuantileResult = Tuple{QuantileParams, QuantileCurves}

(params, curve), the quantile-filtered counterpart of [`MAPResult`](@ref).
"""
const QuantileResult = Tuple{QuantileParams,QuantileCurves}

# Summary constants (used by summary.jl).

"""
Order the physical/derived parameters are listed
in the workbook's `map` and `quantiles` sheets.
"""
const _REPORT_KEYS = [
    "logDensity", "slvntEDns", "deltaRho1", "deltaRho2",
    "deltaRho3", "scale", "bkgrndCorr", "exclVolCorr", "chisqRed",
]

"The 4 physical parameters that carry a prior."
const _PRIOR_KEYS = [
    "slvntEDns", "deltaRho1", "deltaRho2", "deltaRho3",
]

"The names of the parameters in the workbook's sheets (plain ASCII)."
const _REPORT_LABELS = Dict{String,String}(
    "logDensity"  => "logDensity",
    "slvntEDns"   => "rhoE",
    "deltaRho1"   => "deltaRho1",
    "deltaRho2"   => "deltaRho2",
    "deltaRho3"   => "deltaRho3",
    "scale"       => "scale",
    "bkgrndCorr"  => "bkgrndCorr",
    "exclVolCorr" => "exclVolCorr",
    "chisqRed"    => "chi2",
)

include("colour-notation.jl")
include("settings.jl")
include("seed-model.jl")
include("run-model.jl")
include("tables.jl")
include("log.jl")
include("results/results.jl")
include("compare.jl")
include("summary.jl")

export seedModel,
    runModel, printSummary, writeLog, writeStatistics,
    results, compareResults, PlotStyle, Reference, fontAvailable, InvalidSettingsError,
    seedKeywords, runKeywords, runArguments, resultsKeywords
public MAPParams, MAPResult, QuantileBounds, QuantileParams, QuantileCurves, QuantileResult

end # module
