# SPDX-License-Identifier: GPL-3.0-or-later

# results, part 1: the figure options (`ColorSpec`, `PlotStyle`, the checks of a
# style, `Reference`) and the data each figure is drawn from (`_curveData`,
# `_residualData`, `_histogramData`, `_comparisonData`), prepared once without a
# plotting library.

"""
A colour: a Colors.jl name or a code (`:crimson`, `"crimson"`, `"#dc143c"`,
`"rgb(220, 20, 60)"`; see `colourRgb`), or a `(colour, opacity)` tuple such as
`(:darkorange, 0.15)`.
"""
const ColorSpec = Union{AbstractString,Symbol,Tuple{Union{AbstractString,Symbol},Real}}

"""
    PlotStyle(; colorMap, colorPosterior, …)

The look of the figures of [`results`](@ref). Every field is a keyword argument. Each
defaults to the `PLOT_`-prefixed constant of [`Pipeline`](@ref BAYSOL.Pipeline) of the same
name (`PlotStyle().colorMap` is `PLOT_COLOUR_MAP`).

# Fields
- `colorMap`, `colorPosterior`, `colorData`, `colorErrorbar`,
    `colorBand`, `colorBandResid`, `colorHist`, `colorReference`, `colorAxis`,
    `colorTick`, `colorBg` (the background of the page and the plot area), `colorText`
    (all text: tick labels, axis labels, legends, titles):
    [`ColorSpec`](@ref BAYSOL.Pipeline.ColorSpec)s.
- `lwMap`, `lwReference`, `lwQuantile`,
    `lwQuantileResid`, `lwZeroLine`, `lwErrorbar`, `lwCompare`: line widths (pt).
- `colorsCompare`, `markersCompare`: for [`compareResults`](@ref), the colours of the
    fitted curves of the models and the markers of the reference curves, each a tuple of
    `Symbol`s (a colour name or `Symbol("#rrggbb")`; a marker of `PLOT_MARKER_NAMES`),
    assigned in order and cycled when there are more curves than entries.
- `markersize`, `whiskerwidth`: the data markers' radius and the error bars' whisker (pt).
- `histBins`: bins of each posterior histogram.
- `sizeCm`: `(width, height)` of every figure (cm), the same for all of them.
- `ylimLog`, `ylimLinPadFrac`: the y-ranges of the I(q) and the residuals plots.
- `previewSize`: `(width, height)` of a terminal plot (characters, rows).
- `borderPt`: the padding the PDF page keeps round a figure (pt).
- `lwAxis`: the line width of the axis box (pt); its colour is `colorAxis`.
- `lwTick`, `lwMinorTick`, `tickLengthCm`, `minorTicks`, `tickLabelPadPt`: the
    axis ticks, in `colorTick` (line widths of the major and the minor ticks in pt, major
    length in cm, the minor ticks between two major ones of a linear axis) and the gap
    between the y axis and its tick labels (pt).
- `xtickAngle`: the angle the x tick labels are turned by (degrees; 0 leaves them level).
- `qUnit`: the unit of q in the plots and the workbook, `"Å⁻¹"` or `"nm⁻¹"`; the fit
    stays in Å⁻¹.
- `xtickLabelPadPt`: the gap between the end of an x tick and its label (pt).
- `tickStubPt`, `tickElbowPt`: each x tick leaves the axis straight for `tickStubPt`
    and then bends for `tickElbowPt` towards its slanted label (pt).
- `font`: the font of the LaTeX output: the name of any font LuaLaTeX can find (the text
    font; the math font stays Latin Modern Math), a `(text font, math font)` pair of
    `fontspec` names (the default is `PLOT_FONT`, that is `PLOT_TEXT_FONT`, TeX Gyre
    PagellaX, with `PLOT_MATH_FONT`, TeX Gyre Pagella Math), or `nothing` for the LaTeX
    default. [`fontAvailable`](@ref) says whether a name is usable. A font needs
    `lualatex` or `xelatex`.
"""
Base.@kwdef struct PlotStyle
    colorMap::ColorSpec = PLOT_COLOUR_MAP
    colorPosterior::ColorSpec = PLOT_COLOUR_POSTERIOR
    colorData::ColorSpec = PLOT_COLOUR_DATA
    colorErrorbar::ColorSpec = PLOT_COLOUR_ERRORBAR
    colorBand::ColorSpec = PLOT_COLOUR_BAND
    colorBandResid::ColorSpec = PLOT_COLOUR_BAND_RESID
    colorHist::ColorSpec = PLOT_COLOUR_HIST
    colorReference::ColorSpec = PLOT_COLOUR_REFERENCE
    colorAxis::ColorSpec = PLOT_COLOUR_AXIS
    colorTick::ColorSpec = PLOT_COLOUR_TICK
    colorBg::ColorSpec = PLOT_COLOUR_BG
    colorText::ColorSpec = PLOT_COLOUR_TEXT
    lwMap::Float64 = PLOT_LW_MAP
    lwReference::Float64 = PLOT_LW_REFERENCE
    lwQuantile::Float64 = PLOT_LW_QUANTILE
    lwQuantileResid::Float64 = PLOT_LW_QUANTILE_RESID
    lwZeroLine::Float64 = PLOT_LW_ZERO_LINE
    lwErrorbar::Float64 = PLOT_LW_ERRORBAR
    lwCompare::Float64 = PLOT_LW_COMPARE
    colorsCompare::Tuple{Vararg{Symbol}} = PLOT_COMPARE_COLOURS
    markersCompare::Tuple{Vararg{Symbol}} = PLOT_COMPARE_MARKERS
    markersize::Float64 = PLOT_MARKER_SIZE
    whiskerwidth::Float64 = PLOT_WHISKER_WIDTH
    histBins::Int = PLOT_HIST_BINS
    sizeCm::Tuple{Float64,Float64} = PLOT_WIDTH_HEIGHT_CM
    ylimLog::Tuple{Float64,Float64} = PLOT_YLIM_LOG
    ylimLinPadFrac::Float64 = PLOT_YLIM_LIN_PAD_FRAC
    previewSize::NamedTuple = PLOT_PREVIEW_SIZE
    borderPt::Float64 = PLOT_BORDER_PT
    xtickAngle::Float64 = PLOT_XTICK_ANGLE
    qUnit::String = PLOT_Q_UNIT
    lwAxis::Float64 = PLOT_LW_AXIS
    lwTick::Float64 = PLOT_LW_MAJOR_TICK
    lwMinorTick::Float64 = PLOT_LW_MINOR_TICK
    tickLengthCm::Float64 = PLOT_TICK_LENGTH_CM
    minorTicks::Int = PLOT_MINOR_TICKS_LINEAR
    tickLabelPadPt::Float64 = PLOT_YTICK_LABEL_PAD_PT
    xtickLabelPadPt::Float64 = PLOT_XTICK_LABEL_PAD_PT
    tickStubPt::Float64 = PLOT_XTICK_STUB_PT
    tickElbowPt::Float64 = PLOT_XTICK_ELBOW_PT
    font::Union{Nothing,String,Tuple{String,String}} = PLOT_FONT
end

"""
Throws an `ArgumentError` for a [`PlotStyle`](@ref) value that cannot be drawn: a
non-positive size, bin count or preview size, or a negative width, length or padding. A
poor but drawable choice is left to the user.
"""
function _checkStyle(s::PlotStyle)
    _need(all(>(0), s.sizeCm), "style.sizeCm must be positive")
    _need(s.histBins ≥ 1, "style.histBins must be at least 1")
    _need(s.minorTicks ≥ 0, "style.minorTicks must not be negative")
    _need(0 < s.ylimLog[1] < s.ylimLog[2], "style.ylimLog must be (lo, hi), 0 < lo < hi")
    _need(s.ylimLinPadFrac ≥ 0, "style.ylimLinPadFrac must not be negative")
    _need(
        get(s.previewSize, :width, 0) > 0 && get(s.previewSize, :height, 0) > 0,
        "style.previewSize must have a positive width and height",
    )
    _need(isfinite(s.xtickAngle), "style.xtickAngle must be finite")
    _need(haskey(Q_UNIT_FACTORS, s.qUnit), "style.qUnit must be Å⁻¹ or nm⁻¹")
    _need(
        !isempty(s.colorsCompare) && all(_isColour, s.colorsCompare),
        "style.colorsCompare must be a non-empty tuple of colours",
    )
    _need(
        !isempty(s.markersCompare) && all(in(PLOT_MARKER_NAMES), s.markersCompare),
        "style.markersCompare must be a non-empty tuple of markers of PLOT_MARKER_NAMES",
    )
    widths = (
        s.lwMap, s.lwReference, s.lwQuantile, s.lwQuantileResid, s.lwZeroLine,
        s.lwErrorbar, s.lwCompare, s.markersize, s.whiskerwidth, s.borderPt,
        s.lwAxis,
        s.lwTick, s.lwMinorTick, s.tickLengthCm, s.tickLabelPadPt,
        s.xtickLabelPadPt,
        s.tickStubPt, s.tickElbowPt,
    )
    _need(
        all(w -> isfinite(w) && w ≥ 0, widths),
        "style: widths, sizes and paddings must be finite and not negative",
    )
    return nothing
end

"""
    Reference(name, q, I; qMax = Inf)

A curve to compare the fit with (the depositor's CRYSOL, FoXS, … fit). It is drawn with the
measured points and the MAP curve, on a figure of its own. `name` labels it in the legend
and in the file name. Points with a non-finite or non-positive `q` or `I` (not drawable on
log axes), or with `q > qMax`, are dropped.

# Returns
- The `Reference`.

# Exceptions
- `ArgumentError` if `q` and `I` differ in length or no point is left.
"""
struct Reference
    name::String
    q::Vector{Float64}
    I::Vector{Float64}
    function Reference(name::AbstractString, q::AbstractVector, I::AbstractVector;
        qMax::Real = Inf)
        length(q) == length(I) ||
            throw(ArgumentError("Reference $name: q and I differ in length"))
        keep = [
            isfinite(x) && isfinite(y) && x > 0 && y > 0 && x ≤ qMax
            for (x, y) in zip(q, I)
        ]
        any(keep) || throw(ArgumentError("Reference $name: no usable point"))
        return new(String(name), Float64.(q[keep]), Float64.(I[keep]))
    end
end

# ---------------------------------------------------------------------------
#                    The data of the figures (no plotting library)
# ---------------------------------------------------------------------------

"""
The MAP's reduced χ² on the measured points (the report's `χ²` line), or `nothing` without
a MAP.
"""
_chi2(result) = result[3] === nothing ? nothing : get(result[3][1], "chisqRed", nothing)

"""
A plot title with the reduced χ² after it: `fit   χ² = 1.234`. Nothing is added without one.
"""
_titled(title::AbstractString, chi2) =
    chi2 === nothing ? String(title) : string(title, "   χ² = ", @sprintf("%.4g", chi2))

"The non-divergent draws of `fit`, as a mask."
_okDraws(fit) = .!getproperty.(fit.stats, :numerical_error)

"""
The I(q) figure's data: the measured points with positive intensity (the log axes cannot
show the others; the fit itself used every point), and their error-bar ends (`errLo`,
`errHi`). A plain additive I ± σ interval is not symmetric on a log axis, so σ is
propagated into log space by the delta method. The interval is then log-symmetric and
always positive. The quantile and bounds curves are floored at half the smallest intensity,
since a model can graze 0 at the noise floor, which a log axis cannot show. The MAP curve
has its non-positive values as NaN. The y-range is centred on the data.

`band`, `quant` and `map` are `nothing` when the run has no MAP/quantiles (all draws
diverged).
"""
function _curveData(result, data, style::PlotStyle)
    _, _, mapResult, quantileResult = result
    q, I, σ = data
    f = _qFactor(style)
    pos = I .> 0
    q, I, σ = f .* q[pos], I[pos], σ[pos]
    isempty(I) && throw(ArgumentError("no positive intensity to plot"))
    floor_ = minimum(I) / 2
    logI = log10.(I)
    # Capped: a σ far above I overflows exp10 to Inf, which PGFPlotsX rejects. Such a bar
    # runs off any axis anyway.
    log_σ = min.(σ ./ (I .* LN10), 20.0)
    band = quant = mapc = nothing
    if quantileResult !== nothing
        _, curves = quantileResult
        b, qn = curves["bounds"], curves["quantiles"]
        band = (q = f .* b[:, 1], lo = max.(b[:, 2], floor_), hi = max.(b[:, 3], floor_))
        quant = (
            q = f .* qn[:, 1], lo = max.(qn[:, 2], floor_), hi = max.(qn[:, 3], floor_),
        )
    end
    if mapResult !== nothing
        mc = mapResult[2]
        mapc = (q = f .* mc[:, 1], I = map(v -> v > 0 ? v : NaN, mc[:, 2]))
    end
    lo, hi = extrema(I)
    return (;
        q, I, σ,
        errLo = exp10.(logI .- log_σ), errHi = exp10.(logI .+ log_σ),
        band, quant, map = mapc, chi2 = _chi2(result),
        ylim = (lo * style.ylimLog[1], hi * style.ylimLog[2]),
    )
end

"""
The residuals figure's data: data minus the MAP curve, with its σ, and the bounds and
quantile curves minus the MAP curve. `nothing` when the run has no MAP curve.
"""
function _residualData(result, data, style::PlotStyle)
    _, _, mapResult, quantileResult = result
    mapResult === nothing && return nothing
    q, I, σ = data
    f = _qFactor(style)
    q = f .* q
    iMap = mapResult[2][:, 2]
    resid = I .- iMap
    band = quant = nothing
    if quantileResult !== nothing
        _, curves = quantileResult
        b, qn = curves["bounds"], curves["quantiles"]
        band = (q = f .* b[:, 1], lo = b[:, 2] .- iMap, hi = b[:, 3] .- iMap)
        quant = (q = f .* qn[:, 1], lo = qn[:, 2] .- iMap, hi = qn[:, 3] .- iMap)
    end
    lo, hi = extrema(resid)
    pad = style.ylimLinPadFrac * (hi - lo)
    return (; q, I, σ, iMap, resid, band, quant, chi2 = _chi2(result),
        ylim = (lo - pad, hi + pad))
end

"""
The posterior histograms' data, one entry per parameter of `PLOT_HIST_PARAMS`: the label,
the TeX label, the non-divergent draws, the MAP value (`nothing` without a MAP) and the bin
`edges` and `counts` (`style.histBins` equal-width bins over the draws' range).
"""
function _histogramData(result, style::PlotStyle)
    fit, _, mapResult, _ = result
    ok = _okDraws(fit)
    samples = fit.samples[ok]
    mapParams = mapResult === nothing ? nothing : mapResult[1]
    out = NamedTuple[]
    for (i, (label, tex, key, file)) in enumerate(PLOT_HIST_PARAMS)
        draws = if label == "c1"
            fit.c1[ok]
        elseif label == "scale"
            fit.scale[ok]
        elseif label == "bkgrndCorr"
            fit.bkgrndCorr[ok]
        else
            getindex.(samples, i)
        end
        isempty(draws) && continue
        lo, hi = extrema(draws)
        hi > lo || (hi = lo + max(abs(lo), 1.0) * 1e-9)    # a constant parameter
        edges = collect(range(lo, hi; length = style.histBins + 1))
        counts = zeros(Int, style.histBins)
        for x in draws
            counts[clamp(searchsortedlast(edges, x), 1, style.histBins)] += 1
        end
        push!(
            out,
            (;
                label, tex, file, draws, edges, counts,
                mapValue = mapParams === nothing ? nothing : mapParams[key],
            ),
        )
    end
    return out
end

"""
A comparison figure's data: the positive measured points with their log-symmetric error
bars, the MAP curve with its χ², and the `reference`'s curve with its own χ²
(`refChi2`, text, or `nothing`).
"""
function _comparisonData(
    result, data, reference::Reference, style::PlotStyle; refChi2 = nothing,
)
    c = _curveData(result, data, style)
    return (; c.q, c.I, c.σ, c.errLo, c.errHi, c.map, c.ylim, c.chi2,
        ref = reference, refChi2)
end
