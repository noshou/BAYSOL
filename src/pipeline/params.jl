# SPDX-License-Identifier: GPL-3.0-or-later

# The tunable constants of `Pipeline`: the posterior interval and the default run length of
# `runModel`, and the look of the figures of `results` (one size for all of them).
# Included by `pipeline.jl`, so they live in the module.

"""
Half-width, in σ, of the default posterior interval of [`runModel`](@ref). The
"quantiles" and "bounds" entries come from the empirical quantiles that bound the central
interval a Normal distribution would have at ±`INTERVAL_SIGMA` σ (2σ: the 2.28th and 97.72nd
percentiles). The quantiles are those of the draws, so the interval assumes no Normal
posterior; σ only sets the percentiles. The run sheet records them.
"""
const INTERVAL_SIGMA = 2.0

"""
Default warm-up of [`runModel`](@ref): NUTS iterations of step-size and mass-matrix
adaptation, discarded from the posterior.
"""
const N_ADAPT = 300

"""
Default number of posterior draws of [`runModel`](@ref), after the `N_ADAPT`
warm-up iterations.
"""
const N_DRAWS = 700

"""
Significant figures of every number in the tables of [`results`](@ref). The default, 17,
reads back every bit of a `Float64`; 15 is the most a `Float64` is guaranteed to carry.
"""
const TABLE_SIGFIGS = 17

"""
Default `tex` of [`results`](@ref): write each figure as a standalone pgfplots `.tex`
file in the output folder's `plots/`. LaTeX is not needed for this.
"""
const FIGURES_WRITE_TEX = true

"""
Default `compile` of [`results`](@ref): run a LaTeX engine on the `.tex` figures (about a
second per figure). Needs `lualatex`, `xelatex` or `pdflatex`, and poppler for PNG and SVG.
Off by default; a failed run is a warning.
"""
const FIGURES_COMPILE = false

"""
Default `formats` of [`results`](@ref) when `compile` is on: the file types made from
each `.tex`, any of `:pdf`, `:png`, `:svg`.
"""
const FIGURES_FORMATS = (:pdf,)

"""
Default `dpi` of [`results`](@ref): the resolution, in dots per inch, of the `:png`
figures that `compile` makes (a PDF and an SVG are vector graphics and have none). 600 is
sharp enough to print; the terminal interface rasterises the PDF itself.
"""
const FIGURES_DPI = 600

"""
Default `plotDir` of [`results`](@ref): the folder the `.tex`
figures are also copied to; `""` (the default) copies nothing.
"""
const FIGURES_DIR = ""

"""
Default `tableDir` of `runProject`: the folder the workbooks and the comparison
table of a run are also copied to; `""` (the default) copies nothing. A file
whose name is taken there gets `-2`, `-3`, ... and never replaces another.
"""
const TABLE_DIR = ""

"""
The lowest and highest `FIGURES_DPI`: below 36 a figure is unreadable, above 1200 a PNG
of a figure takes hundreds of megabytes.
"""
const FIGURES_DPI_RANGE = (min = 36, max = 1200)

"""
Default `latexCompiler` of [`results`](@ref): the path of the
LaTeX compiler that `compile = true` runs; `""` (the default)
looks for `lualatex`, then `xelatex`, on the `PATH`.
"""
const FIGURES_COMPILER = ""

# ---------------------------------------------------------------------------
#                       Plot defaults (used by results/)
# ---------------------------------------------------------------------------
#
# Each value below is the default of the [`PlotStyle`](@ref) field of the same name, without
# the `PLOT_`. A colour is a Colors.jl name (CSS and X11, any case), or a code (`#rgb`,
# `#rrggbb`, `rgb(r, g, b)`, `hsl(h, s%, l%)`, `cmyk(c%, m%, y%, k%)`; see
# `colour-notation.jl`), or a `(colour, opacity)` tuple.

"Colour of the MAP curve and of the MAP marker of the histograms."
const PLOT_COLOUR_MAP = :crimson

"Colour of the posterior quantile curves."
const PLOT_COLOUR_POSTERIOR = :darkorange

"Colour of the measured points."
const PLOT_COLOUR_DATA = :gray20

"Colour of the measured points' error bars."
const PLOT_COLOUR_ERRORBAR = (:gray40, 0.6)

"Colour of the posterior bounds band of the I(q) plot."
const PLOT_COLOUR_BAND = (:darkorange, 0.15)

"Colour of the posterior bounds band of the residuals plot."
const PLOT_COLOUR_BAND_RESID = (:darkorange, 0.35)

"Colour of the histogram bars."
const PLOT_COLOUR_HIST = (:darkorange, 0.6)

# CRYSOL: Svergun et al. (1995), doi:10.1107/s0021889895007047.
# FoXS: Schneidman-Duhovny et al. (2010), doi:10.1093/nar/gkq461.
"Colour of the reference curves (CRYSOL, FoXS, …) on a comparison plot."
const PLOT_COLOUR_REFERENCE = :mediumturquoise

"Line width (pt) of the MAP curve and of the histograms' MAP marker."
const PLOT_LW_MAP = 1.2

"Line width (pt) of the reference curve."
const PLOT_LW_REFERENCE = 1.2

"""
Whether `runProject` also makes the combined comparison figure of a run
([`compareResults`](@ref)), after the last model, when at least one model was fitted.
"""
const PLOT_COMPARE = true

"""
The colours of the fitted curves of the comparison figure, in order, cycling when there are
more models. The default is the Okabe-Ito set, which stays distinguishable under the common
forms of colour blindness. At least one colour.
"""
const PLOT_COMPARE_COLOURS = (
    Symbol("#D55E00"), Symbol("#0072B2"), Symbol("#E69F00"), Symbol("#CC79A7"),
    Symbol("#009E73"), Symbol("#56B4E9"), Symbol("#F0E442"), Symbol("#999999"),
)

"""
The markers of the reference curves of the comparison figure, in order, cycling when there
are more references. All references share one colour, so the marker tells them apart.
Each is one of [`PLOT_MARKER_NAMES`](@ref). At least one marker.
"""
const PLOT_COMPARE_MARKERS =
    (:o, :square, :triangle, :diamond, :x, Symbol("+"), :star, :pentagon)

"Line width (pt) of the fitted curves of the comparison figure."
const PLOT_LW_COMPARE = 1.2

"""
The marker names that [`PLOT_COMPARE_MARKERS`](@ref) may hold: the pgfplots mark names (a
name ending in `*` is the filled mark). The terminal plot draws the closest mark
UnicodePlots has.
"""
const PLOT_MARKER_NAMES = (
    :o, Symbol("*"), :square, Symbol("square*"), :triangle, Symbol("triangle*"),
    :diamond, Symbol("diamond*"), :pentagon, Symbol("pentagon*"), :star, :x,
    Symbol("+"),
    :asterisk, :oplus, :otimes,
)

"Line width (pt) of the quantile curves of the I(q) plot."
const PLOT_LW_QUANTILE = 0.9

"Line width (pt) of the quantile curves of the residuals plot."
const PLOT_LW_QUANTILE_RESID = 1.4

"Line width (pt) of the zero line of the residuals plot."
const PLOT_LW_ZERO_LINE = 0.8

"Radius (pt) of the data markers."
const PLOT_MARKER_SIZE = 0.55

"Line width (pt) of the error bars."
const PLOT_LW_ERRORBAR = 0.3

"Length (pt) of an error bar's whisker."
const PLOT_WHISKER_WIDTH = 1.5

"Bins of each posterior histogram."
const PLOT_HIST_BINS = 40

"""
`(width, height)` in cm of every figure. 16 cm is the text width of an A4 page with 25 mm
margins, so a figure fits at full width.
"""
const PLOT_WIDTH_HEIGHT_CM = (16.0, 11.0)

"""
The I(q) plots' y-range is the data's range scaled by these factors. The plot is centred on
the data, not on how far the error bars or the band extend.
"""
const PLOT_YLIM_LOG = (0.7, 1.3)

"The residuals plot's y-padding, as a fraction of the residuals' range."
const PLOT_YLIM_LIN_PAD_FRAC = 0.3

"Width (characters) and height (rows) of a terminal plot."
const PLOT_PREVIEW_SIZE = (width = 70, height = 18)

"""
The sizes of the terminal plots a `:tui` run writes besides `plots.txt`: an ordered list of
`(width, height)` pairs. The width is in terminal columns for the whole plot, the height in
rows of the plot area. Each size is written as `plots_<width>x<height>.txt`. Each must be
at least `(24, 3)` and at most `(400, 100)`, and each must be larger than the one before in
both dimensions.
"""
const PLOT_TUI_SIZES = ((76, 5), (100, 9), (130, 13), (170, 18))

"""
The text font of the figures: a `fontspec` name, TeX Gyre PagellaX (the TeX Live package
`newpx`). Any font LuaLaTeX can find works. [`fontAvailable`](@ref) says whether it finds
one, and `bysl plots fonts` does the same from the shell.
"""
const PLOT_TEXT_FONT = "TeX Gyre PagellaX"

"""
The math font of the figures: a `fontspec` name, TeX Gyre Pagella Math (TeX Live package
`tex-gyre-math`), the companion of [`PLOT_TEXT_FONT`](@ref).
"""
const PLOT_MATH_FONT = "TeX Gyre Pagella Math"

"""
The default `font` of [`PlotStyle`](@ref): the `(text font, math font)` pair.
"""
const PLOT_FONT = (PLOT_TEXT_FONT, PLOT_MATH_FONT)

"""
The angle (degrees, counter-clockwise) of the x tick labels of every figure. Long labels
(`0.3405`, `6×10⁻⁶`) would run into each other, so they are slanted: each ends at its tick
and slopes up to the left. `0` leaves them horizontal.
"""
const PLOT_XTICK_ANGLE = 45.0

"""
The unit of q in the plots and the workbook: `"Å⁻¹"` (the default) or `"nm⁻¹"`
(`1 Å⁻¹ = 10 nm⁻¹`). The terminal plots, the `.tex` figures and the q columns of the
workbook use it. The fit and the run log stay in Å⁻¹. The choices are `SETTING_CHOICES`.
"""
const PLOT_Q_UNIT = "Å⁻¹"

"The factor that turns q in Å⁻¹ into each unit of [`PLOT_Q_UNIT`](@ref)."
const Q_UNIT_FACTORS = Dict("Å⁻¹" => 1.0, "nm⁻¹" => 10.0)

"The line width (pt) of the major axis ticks."
const PLOT_LW_MAJOR_TICK = 0.8

"The line width (pt) of the minor axis ticks."
const PLOT_LW_MINOR_TICK = 0.8

"""
The colour of the axis ticks, major and minor, and of the stubs that carry the x tick
labels. A [`ColorSpec`](@ref BAYSOL.Pipeline.ColorSpec), like the other colours.
"""
const PLOT_COLOUR_TICK = :black

"""
The background colour of every figure: the page of the standalone document and the plot
area. A [`ColorSpec`](@ref BAYSOL.Pipeline.ColorSpec), like the other colours.
"""
const PLOT_COLOUR_BG = :white

"""
The colour of all the text in every figure (tick labels, axis labels, legends, titles). A
[`ColorSpec`](@ref BAYSOL.Pipeline.ColorSpec), like the other colours.
"""
const PLOT_COLOUR_TEXT = :black

"The line width (pt) of the axis lines (the box round each figure)."
const PLOT_LW_AXIS = 1.2

"The colour of the axis lines (the box round each figure)."
const PLOT_COLOUR_AXIS = :black

"""
The length (cm) of a major tick; a minor tick is half as long. The ticks point inward and
are drawn on all four sides of the axis.
"""
const PLOT_TICK_LENGTH_CM = 0.22

"""
The number of minor ticks between two major ones on a linear axis (a log axis has its own).
"""
const PLOT_MINOR_TICKS_LINEAR = 4

"The gap (pt) between the y axis and its tick labels."
const PLOT_YTICK_LABEL_PAD_PT = 4.0

"""
The gap (pt) between the end of an x tick (its bent leader) and its label: the label's
`inner sep`.
"""
const PLOT_XTICK_LABEL_PAD_PT = 2.0

"""
The length (pt) of the straight stub that carries an x tick out of the axis, and of the
elbow (pt) that then bends towards the slanted label. See `PLOT_XTICK_ANGLE`.
"""
const PLOT_XTICK_STUB_PT = 4.0

const PLOT_XTICK_ELBOW_PT = 6.0

"""
The padding (pt) the PDF page keeps round a figure. Without it the page is cropped to the
figure's bounding box, and the edge of a label or tick at the right or top is cut off.
"""
const PLOT_BORDER_PT = 8.0

# ---------------------------------------------------------------------------
#         The data and the structure of a fit (the keywords of `seedModel`)
# ---------------------------------------------------------------------------
#
# A value that is "not given" is `nothing` (no limit, automatic) or an empty tuple (none).
# The kind of such a setting cannot be read off its default, so `SETTING_KINDS` says it.

"""
The lowest q, in Å⁻¹, of the curve that [`seedModel`](@ref) fits. Points below it are left
out, before the Shannon binning, so the channels and `lMax` follow the range that is
fitted. `nothing`, the default, is no lower limit: every point is used. Points at `Q_MIN`
are kept.
"""
const Q_MIN = nothing

"""
The highest q, in Å⁻¹, of the curve that [`seedModel`](@ref) fits (see [`Q_MIN`](@ref)).
`nothing`, the default, is no upper limit. Must lie above `Q_MIN` when both are given.
Points at `Q_MAX` are kept.
"""
const Q_MAX = nothing

"""
The factor [`seedModel`](@ref) multiplies the measured standard errors by, before anything
else is done with the curve (binning included). 1, the default, leaves them as they are.
Above 1 says the errors were under-estimated; below 1, over-estimated. Must be above 0. A
run records it.
"""
const SIGMA_SCALE = 1.0

"""
Ranges of q, in Å⁻¹, `((q_lo, q_hi), ...)`, whose points [`seedModel`](@ref) leaves
out, both ends included: for instance, a few points spoiled by a detector artefact. The
default, `()`, leaves none out. Each range needs `0 ≤ q_lo < q_hi`. Ranges may overlap.
"""
const EXCLUDE_Q = ()

"""
The spherical-harmonic band limit of the forward model that [`seedModel`](@ref) pins
(`lMax`). `nothing`, the default, is automatic: `⌈qMax·D⌉` for the largest fitted q and the
diameter `D` of the scatterer cloud. A value of at least 1 is used as it is. A low one gives
a coarser, faster model; a high one costs time.
"""
const LMAX = nothing

"""
The chains of the structure that [`seedModel`](@ref) keeps, e.g. `("A", "B")`: one character
each, as written in the file (case counts). Every other chain is removed before the
hydrogens are added. The default, `()`, keeps every chain.
"""
const STRUCTURE_CHAINS = ()

"""
Which model of a multi-model structure (an NMR ensemble) [`seedModel`](@ref)
uses: the `STRUCTURE_MODEL`-th in the file, counting from 1. The default, 1,
is the first model whatever its number, which is what was always read.
"""
const STRUCTURE_MODEL = 1

"""
Whether [`seedModel`](@ref) adds hydrogens (PROPKA and pdb2pqr). `false` fits the structure
as it is, with the hydrogens it carries. The tool and force field are not a setting.
"""
const ADD_HYDROGENS = true

"""
How the frames of an ensemble (an oxDNA trajectory) are fitted: `average` fits one curve,
the mean of the intensities of the frames; `individual` fits each frame on its own.
"""
const SCAFFOLD_FRAMES = "average"

"""
The lattice of a cadnano scaffold, `sq` (square) or `he` (honeycomb). `auto` reads it from
the length of the virtual helices.
"""
const CADNANO_LATTICE = "auto"

"""
The OpenMM platform of the ox2cif minimization of a scaffold. `auto` tries `OpenCL` first
(a GPU of any maker, with an OpenCL driver) and uses `CPU` when no context opens on it; it
prints which one it took. `OpenCL` alone stops when it is not usable. `CPU` always works.
`CUDA` needs the OpenMM CUDA plugin, which the packaged program does not hold.
"""
const OPENMM_PLATFORM = "auto"

"""
The CPU threads of the ox2cif step of a scaffold. 0 is automatic: the number of CPU
threads minus one (at least 1), so one core stays free; two runs then differ a little.
With 1 the same input gives the same structure on every run (the CPU platform of OpenMM
adds its forces in a fixed order), but it is several times slower. A GPU platform is not
repeatable, whatever this is, and it ignores this.
"""
const OPENMM_CPU_THREADS = 0

"""
The failure classes of the ladder: the keys of `LADDER`, in the order the classifier tries
them after the c1 kink (which `runModel` handles in the attempt itself):
`stepCollapse` (R̂ far above the gate with a collapsed step size), `splitChains` (R̂ far
above the gate, several modes, low ESS, a healthy step), `divergent` (a divergent share at
or above the gate with R̂ below the far limit), `structural` (a divergent share of 1 % or
more that a raised `TARGET_ACCEPT` did not remove), `marginal` (R̂ or ESS just outside
their gates, nothing else wrong) and `generic` (anything the others do not name). The
thresholds are the documented constants of `run-model.jl` (`LADDER_RHAT_FAR` and the
rest); they are not settings.
"""
const LADDER_CLASSES =
    (:stepCollapse, :splitChains, :divergent, :structural, :marginal, :generic)

"""
The convergence ladder of [`runModel`](@ref): for each failure class (`LADDER_CLASSES`),
an ordered list of rungs, each `(name, overrides)`. When a run still fails its gates
after its own retry and the c1 kink fallback, `runModel` classifies the failure from the
failed attempt's diagnostics and reruns with the next unused rung of that class. A class
can change from one attempt to the next. The reruns stop when one passes or the class has
no unused rung left. A rung reruns the fit with the settings it names in `overrides`, and
nothing else: catalog names, the values of `LADDER_OVERRIDABLE`, and the ladder-only keys
`RNG_SEED_STEP` (a whole number added to the run's `RNG_SEED`) and `SAMPLE_C1` (`true` to
sample c1 as a fifth parameter). A rung that would change nothing for the caller's
settings is skipped. `CHAIN_START_RADII`, `RETRY_N_ADAPT` and `RETRY_N_DRAWS` apply only
when the caller left them at their default. The defaults: `stepCollapse`: `TARGET_ACCEPT`
70, then 35 (a lower target is a larger step), then 35 with `RNG_SEED_STEP` 1 (a
collapsed step size is often a poor start, which only another seed changes);
`splitChains`: `CHAIN_START_RADII` (2, 4, 6), then (1, 2, 3) with a 4000 + 4000 rerun,
then that with `RNG_SEED_STEP` 1; `divergent`: `TARGET_ACCEPT` 99, then 99 with radii (1,
2, 3) and 4000 + 4000, then that with `RNG_SEED_STEP` 1 (the validated rungs of the
2026-11-18 report); `structural`: sample c1; `marginal`: retry lengths 6000 + 8000, then
those with the next seed; `generic`: 4000 + 4000 with the next seed. A user value is a
map from class to rung list and replaces only the classes it names (`[]` switches a class
off; the whole ladder is off with `false`, `"off"` or a map with every class empty); the
same in `settings.json`, `model-settings.json` (against the project's ladder) and the
keyword `ladder` of `runModel` and `runProject`. The override keys are written sorted by
name, the one order every source (a `Dict` has none) gives.
"""
const LADDER = (
    stepCollapse = (
        (name = "delta 70", overrides = (TARGET_ACCEPT = 70,)),
        (name = "delta 35", overrides = (TARGET_ACCEPT = 35,)),
        (name = "delta 35 + seed", overrides = (RNG_SEED_STEP = 1, TARGET_ACCEPT = 35)),
    ),
    splitChains = (
        (name = "starts (2,4,6)", overrides = (CHAIN_START_RADII = (2.0, 4.0, 6.0),)),
        (
            name = "close starts + longer",
            overrides = (
                CHAIN_START_RADII = (1.0, 2.0, 3.0), RETRY_N_ADAPT = 4000,
                RETRY_N_DRAWS = 4000,
            ),
        ),
        (
            name = "close starts + longer + seed",
            overrides = (
                CHAIN_START_RADII = (1.0, 2.0, 3.0), RETRY_N_ADAPT = 4000,
                RETRY_N_DRAWS = 4000, RNG_SEED_STEP = 1,
            ),
        ),
    ),
    divergent = (
        (name = "delta 99", overrides = (TARGET_ACCEPT = 99,)),
        (
            name = "delta 99 + close starts",
            overrides = (
                CHAIN_START_RADII = (1.0, 2.0, 3.0), RETRY_N_ADAPT = 4000,
                RETRY_N_DRAWS = 4000, TARGET_ACCEPT = 99,
            ),
        ),
        (
            name = "delta 99 + close starts + seed",
            overrides = (
                CHAIN_START_RADII = (1.0, 2.0, 3.0), RETRY_N_ADAPT = 4000,
                RETRY_N_DRAWS = 4000, RNG_SEED_STEP = 1, TARGET_ACCEPT = 99,
            ),
        ),
    ),
    structural = ((name = "sample c1", overrides = (SAMPLE_C1 = true,)),),
    marginal = (
        (
            name = "longer chains",
            overrides = (RETRY_N_ADAPT = 6000, RETRY_N_DRAWS = 8000),
        ),
        (
            name = "longer chains + seed",
            overrides = (
                RETRY_N_ADAPT = 6000, RETRY_N_DRAWS = 8000, RNG_SEED_STEP = 1,
            ),
        ),
    ),
    generic = (
        (
        name = "longer + seed",
        overrides = (RETRY_N_ADAPT = 4000, RETRY_N_DRAWS = 4000, RNG_SEED_STEP = 1),
    ),
    ),
)

"""
The settings a ladder rung may override: only those that steer the sampler, the starts and
the seed of one fit (the `runModel` keywords). Never a plot, file, structure or buffer
setting, and no `seedModel` setting either: a rung reruns `runModel` on the same seed, so a
prior bound would have no effect. `LADDER` itself and `RETRY` are refused. VALIDATED:
`TARGET_ACCEPT` upward (99), `CHAIN_START_RADII`, `RETRY_N_ADAPT`, `RETRY_N_DRAWS` and the
ladder-only `RNG_SEED_STEP` (see `LADDER_VALIDATED`). Every other name here, and a
`TARGET_ACCEPT` below the default, is allowed but has not been checked against a benchmark.
"""
const LADDER_OVERRIDABLE = (
    :TARGET_ACCEPT, :CHAIN_START_RADII, :RETRY_N_ADAPT, :RETRY_N_DRAWS, :N_ADAPT,
    :N_DRAWS, :N_CHAINS, :OPTIMUM_CHAIN_CAP, :OPTIMUM_MIN_CHAINS,
    :OPTIMUM_CHAIN_RADIUS, :OPTIMUM_CHAIN_FRACTION, :MAP_MAX_ITER, :MAP_N_STARTS,
    :MAP_STOP_ITERS, :MAP_OPTIMA_KEPT, :MAP_JITTER_RADII, :MAP_JITTER_DIRECTIONS,
    :MAP_JITTER_MAX_OPTIMA, :MAP_JITTER_WITHIN_NATS, :BASIN_RESTART_NATS,
    :HARVEST_COVER,
    :HARVEST_DIVERGENT, :RNG_SEED_STEP, :SAMPLE_C1,
)

"The ladder override keys that a benchmark report validated (the others are unvalidated)."
const LADDER_VALIDATED = (
    :TARGET_ACCEPT, :CHAIN_START_RADII, :RETRY_N_ADAPT, :RETRY_N_DRAWS, :RNG_SEED_STEP,
)

# Sanity limits: positive, inside their range, and never a zero where the code divides.
@assert(
    isfinite(INTERVAL_SIGMA) && INTERVAL_SIGMA > 0,
    "INTERVAL_SIGMA must be a finite number above 0"
)
@assert(N_ADAPT ≥ 1 && N_DRAWS ≥ 1, "N_ADAPT and N_DRAWS must be at least 1")
@assert(1 ≤ TABLE_SIGFIGS ≤ 17, "TABLE_SIGFIGS must be between 1 and 17")
@assert(
    FIGURES_DPI_RANGE.min ≤ FIGURES_DPI ≤ FIGURES_DPI_RANGE.max,
    "FIGURES_DPI must be inside FIGURES_DPI_RANGE"
)
@assert(
    all(f -> f in (:pdf, :png, :svg), FIGURES_FORMATS),
    "FIGURES_FORMATS may hold :pdf, :png and :svg"
)
@assert(
    !isempty(PLOT_COMPARE_COLOURS) && !isempty(PLOT_COMPARE_MARKERS) &&
    all(in(PLOT_MARKER_NAMES), PLOT_COMPARE_MARKERS),
    "PLOT_COMPARE_COLOURS and PLOT_COMPARE_MARKERS need at least one entry, and the " *
    "markers must be in PLOT_MARKER_NAMES"
)
@assert(
    all(>(0), PLOT_WIDTH_HEIGHT_CM) && PLOT_HIST_BINS ≥ 1 && PLOT_MINOR_TICKS_LINEAR ≥ 1 &&
    PLOT_PREVIEW_SIZE.width > 0 && PLOT_PREVIEW_SIZE.height > 0,
    "the figure size, preview size, histogram bins and tick count must be positive"
)

"""
The limits of each setting above that has one. The terminal interface reads them when a
user edits a value (`dev/scripts/harvest-defaults.jl` copies them to
`default_settings.json`). Each limit is `above` or `below` (strict), or `atLeast` or
`atMost` (inclusive). They follow `results`' check of a `PlotStyle`: widths, sizes and
paddings are not negative. Tuple settings are left out.
"""
const SETTING_LIMITS = (
    N_ADAPT = (atLeast = 1,),
    N_DRAWS = (atLeast = 1,),
    TABLE_SIGFIGS = (atLeast = 1, atMost = 17),
    FIGURES_DPI = (atLeast = FIGURES_DPI_RANGE.min, atMost = FIGURES_DPI_RANGE.max),
    INTERVAL_SIGMA = (above = 0,),
    Q_MIN = (above = 0,),
    Q_MAX = (above = 0,),
    SIGMA_SCALE = (above = 0,),
    LMAX = (atLeast = 1,),
    STRUCTURE_MODEL = (atLeast = 1,),
    OPENMM_CPU_THREADS = (atLeast = 0,),
    PLOT_HIST_BINS = (atLeast = 1,),
    PLOT_MINOR_TICKS_LINEAR = (atLeast = 0,),
    PLOT_YLIM_LIN_PAD_FRAC = (atLeast = 0,),
    PLOT_LW_MAP = (atLeast = 0,),
    PLOT_LW_REFERENCE = (atLeast = 0,),
    PLOT_LW_COMPARE = (atLeast = 0,),
    PLOT_LW_QUANTILE = (atLeast = 0,),
    PLOT_LW_QUANTILE_RESID = (atLeast = 0,),
    PLOT_LW_ZERO_LINE = (atLeast = 0,),
    PLOT_MARKER_SIZE = (atLeast = 0,),
    PLOT_LW_ERRORBAR = (atLeast = 0,),
    PLOT_WHISKER_WIDTH = (atLeast = 0,),
    PLOT_LW_AXIS = (atLeast = 0,),
    PLOT_BORDER_PT = (atLeast = 0,),
    PLOT_TICK_LENGTH_CM = (atLeast = 0,),
    PLOT_LW_MAJOR_TICK = (atLeast = 0,),
    PLOT_LW_MINOR_TICK = (atLeast = 0,),
    PLOT_XTICK_STUB_PT = (atLeast = 0,),
    PLOT_XTICK_ELBOW_PT = (atLeast = 0,),
    PLOT_XTICK_LABEL_PAD_PT = (atLeast = 0,),
    PLOT_YTICK_LABEL_PAD_PT = (atLeast = 0,),
)

"""
The settings above that hold some of a few fixed choices (any subset, in this order).
The terminal interface shows them as tabs to switch on and off
(`dev/scripts/harvest-defaults.jl` copies them to `default_settings.json`). A setting
of kind `:markers` (`PLOT_COMPARE_MARKERS`) is the exception: its choices are the names
a marker may have, and it is an ordered list, not a subset (see `SETTING_KINDS`).
"""
const SETTING_CHOICES = (
    FIGURES_FORMATS = (:pdf, :png, :svg), PLOT_COMPARE_MARKERS = PLOT_MARKER_NAMES,
    PLOT_Q_UNIT = (Symbol("Å⁻¹"), Symbol("nm⁻¹")),
    SCAFFOLD_FRAMES = (:average, :individual), CADNANO_LATTICE = (:auto, :sq, :he),
    OPENMM_PLATFORM = (:auto, :OpenCL, :CPU, :CUDA),
)

"""
The rules that tie settings together, or that a tuple setting, or a set of values, must obey
as a whole. Each is a `(rule, setting, ...)` and is read by the terminal interface and by
`loadSettings`.
`:belowSetting`: `setting` is below the setting `of` (skipped when either is `nothing`);
`:allAbove`: every number of `setting` is above `bound`; `:ordered`: the pair `setting`
has its first number below its second, and above `above` if there is one; `:opacity`:
`setting` is a `(colour, opacity)` pair whose opacity is in 0 to 1.
"""
const SETTING_RELATIONS = (
    (rule = :allAbove, setting = :PLOT_WIDTH_HEIGHT_CM, bound = 0),
    (rule = :allAbove, setting = :PLOT_PREVIEW_SIZE, bound = 0),
    (rule = :ordered, setting = :PLOT_YLIM_LOG, above = 0),
    (rule = :belowSetting, setting = :Q_MIN, of = :Q_MAX),
    (rule = :opacity, setting = :PLOT_COLOUR_ERRORBAR),
    (rule = :opacity, setting = :PLOT_COLOUR_BAND),
    (rule = :opacity, setting = :PLOT_COLOUR_BAND_RESID),
    (rule = :opacity, setting = :PLOT_COLOUR_HIST),
)

"""
The constants above that are settings, the ones a user may change. The terminal interface
shows each on a page of its own, and `loadSettings` accepts a saved value for these and no
other name.
"""
const SETTING_NAMES = (
    :N_ADAPT, :N_DRAWS, :TABLE_SIGFIGS, :INTERVAL_SIGMA, :FIGURES_WRITE_TEX,
    :FIGURES_COMPILE,
    :FIGURES_FORMATS, :FIGURES_DPI, :FIGURES_DIR, :FIGURES_COMPILER, :TABLE_DIR,
    :PLOT_COLOUR_MAP,
    :PLOT_COLOUR_POSTERIOR, :PLOT_COLOUR_DATA,
    :PLOT_COLOUR_ERRORBAR, :PLOT_COLOUR_REFERENCE, :PLOT_COLOUR_BAND,
    :PLOT_COLOUR_BAND_RESID, :PLOT_COLOUR_HIST, :PLOT_COLOUR_AXIS, :PLOT_LW_MAP,
    :PLOT_LW_REFERENCE, :PLOT_LW_QUANTILE, :PLOT_LW_QUANTILE_RESID,
    :PLOT_LW_ZERO_LINE, :PLOT_MARKER_SIZE, :PLOT_LW_ERRORBAR, :PLOT_WHISKER_WIDTH,
    :PLOT_LW_AXIS, :PLOT_WIDTH_HEIGHT_CM, :PLOT_PREVIEW_SIZE, :PLOT_TEXT_FONT,
    :PLOT_MATH_FONT, :PLOT_HIST_BINS, :PLOT_YLIM_LOG, :PLOT_YLIM_LIN_PAD_FRAC,
    :PLOT_BORDER_PT, :PLOT_TICK_LENGTH_CM, :PLOT_MINOR_TICKS_LINEAR,
    :PLOT_LW_MAJOR_TICK,
    :PLOT_LW_MINOR_TICK, :PLOT_COLOUR_TICK, :PLOT_COLOUR_BG,
    :PLOT_COLOUR_TEXT, :PLOT_XTICK_ANGLE, :PLOT_Q_UNIT, :PLOT_XTICK_STUB_PT,
    :PLOT_XTICK_ELBOW_PT, :PLOT_XTICK_LABEL_PAD_PT, :PLOT_YTICK_LABEL_PAD_PT,
    :Q_MIN, :Q_MAX, :SIGMA_SCALE, :EXCLUDE_Q, :LMAX, :STRUCTURE_CHAINS,
    :STRUCTURE_MODEL, :ADD_HYDROGENS,
    :PLOT_COMPARE, :PLOT_COMPARE_COLOURS, :PLOT_COMPARE_MARKERS, :PLOT_LW_COMPARE,
    :PLOT_TUI_SIZES, :LADDER, :SCAFFOLD_FRAMES, :CADNANO_LATTICE, :OPENMM_PLATFORM,
    :OPENMM_CPU_THREADS,
)

"""
The kind of each setting whose kind cannot be read off its default: `:optionalFloat` and
`:optionalInt` (a number, or `nothing` for "not given"; `nothing` has no type of its own),
`:ranges` (a list of `(low, high)` pairs of q), `:strings` (a list of texts), `:colours` (an
ordered, non-empty list of colours: a colour name or `#rrggbb` each; a colour may repeat),
`:markers` (an ordered, non-empty list of marker names from the setting's `SETTING_CHOICES`;
a name may repeat), `:sizes` (an ordered, non-empty list of `[width, height]` pairs of whole
numbers, each larger than the one before in both), `:ladder` (a list of `(name, overrides)`
rungs, see `LADDER`), and `:path` (a text for a file or folder path, which may be empty for
"not set"; no control characters, at most 4096 characters). Every other setting has the
kind of its default (`settingKind`).
"""
const SETTING_KINDS = (
    Q_MIN = :optionalFloat, Q_MAX = :optionalFloat, LMAX = :optionalInt,
    EXCLUDE_Q = :ranges, STRUCTURE_CHAINS = :strings, PLOT_COMPARE_COLOURS = :colours,
    PLOT_COMPARE_MARKERS = :markers, PLOT_TUI_SIZES = :sizes, FIGURES_DIR = :path,
    FIGURES_COMPILER = :path, TABLE_DIR = :path, PLOT_Q_UNIT = :choice,
    LADDER = :ladder,
    SCAFFOLD_FRAMES = :choice, CADNANO_LATTICE = :choice, OPENMM_PLATFORM = :choice,
)

"""
The name of each part of the tuple settings above, in order. The terminal interface shows
it beside the part when a user edits it. A tuple setting has exactly one name for each part
(a named tuple's parts are named by its keys, in their order).
"""
const SETTING_PARTS = (
    PLOT_WIDTH_HEIGHT_CM = ("width", "height"),
    PLOT_PREVIEW_SIZE = ("width", "height"),
    PLOT_YLIM_LOG = ("lower", "upper"),
    PLOT_COLOUR_ERRORBAR = ("colour", "opacity"),
    PLOT_COLOUR_BAND = ("colour", "opacity"),
    PLOT_COLOUR_BAND_RESID = ("colour", "opacity"),
    PLOT_COLOUR_HIST = ("colour", "opacity"),
)
