# SPDX-License-Identifier: GPL-3.0-or-later

# results, part 3: the terminal preview of each figure (UnicodePlots), the text files
# of the TUI, and `results`, the entry point that makes every figure of a fit.

# ---------------------------------------------------------------------------
#                        The terminal preview (UnicodePlots)
# ---------------------------------------------------------------------------

"The `UnicodePlots` keywords every terminal plot shares."
_termKw(style::PlotStyle) = (
    width = style.previewSize.width, height = style.previewSize.height,
    border = :corners, grid = false,
)

"""
The I(q) plot in the terminal: the MAP curve alone. The data points would fill a plot of a
few dozen terminal cells with dots over the curve and make it unreadable. So the data are in
the residuals plot, the `.tex` and the workbook. A fit without a MAP curve shows the data
instead. Both axes are log10 of the values and are labelled that way: the terminal axes
print plain numbers, where a log axis would print exponents such as `10³⸱⁸⁷⁹¹³`. The bounds
band and the reference curves are in the `.tex`, not here.
"""
function _previewFit(c, style::PlotStyle)
    lg = log10
    kw = (xlabel = "log₁₀ q   (q in $(style.qUnit))", ylabel = "log₁₀ I(q)",
        title = _titled("fit", c.chi2), _termKw(style)...)
    if c.map === nothing
        return UnicodePlots.scatterplot(lg.(c.q), lg.(c.I); name = "data",
            color = _rgb(style.colorPosterior), kw...)
    end
    ok = .!isnan.(c.map.I)
    return UnicodePlots.lineplot(lg.(c.map.q[ok]), lg.(c.map.I[ok]); name = "MAP",
        color = _rgb(style.colorMap), kw...)
end

"""
The residuals plot in the terminal. The y-range is that of the 2 %–98 % quantiles of the
residuals, padded, so a few wild points (the lowest q of a curve) do not flatten the rest.
"""
function _previewResiduals(r, style::PlotStyle)
    lo, hi = quantile(r.resid, (0.02, 0.98))
    pad = 0.25 * max(hi - lo, eps())
    lo, hi = lo - pad, hi + pad
    p = UnicodePlots.scatterplot(r.q, r.resid; name = "data - MAP",
        color = _rgb(style.colorPosterior), xlabel = "q ($(style.qUnit))",
        ylabel = "I(q) - I_MAP(q)",
        title = _titled("residuals", r.chi2),
        ylim = (lo, hi), _termKw(style)...)
    UnicodePlots.hline!(p, 0.0; color = _rgb(style.colorMap))
    return p
end

"The words a histogram's title prints for its label (the label itself stays the key)."
_shownLabel(label::AbstractString) = label == "bkgrndCorr" ? "bkgrnd corr" : String(label)

"One posterior histogram in the terminal (orange); the MAP value is in the title."
function _previewHistogram(h, style::PlotStyle)
    title =
        h.mapValue === nothing ? _shownLabel(h.label) :
        string(_shownLabel(h.label), "   (MAP ", @sprintf("%.6g", h.mapValue), ")")
    return UnicodePlots.histogram(h.draws; nbins = style.histBins, title = title,
        xlabel = h.label, color = _rgb(style.colorHist), width = style.previewSize.width,
        border = :corners)
end

# ---------------------------------------------------------------------------
#               the terminal plots at several sizes (`PLOT_TUI_SIZES`)
# ---------------------------------------------------------------------------

"""
`style` for a terminal plot with the plot area `w` wide and `h` rows tall, and `bins` bins
when it is a histogram. A histogram has no height of its own: its height is its bin count.

# Returns
- A [`PlotStyle`](@ref) like `style` with the preview size and the bin count changed.

# Exceptions
- None.
"""
function _terminalStyle(style::PlotStyle, w::Integer, h::Integer, bins::Integer = h)
    fields = (k => getfield(style, k) for k in fieldnames(PlotStyle))
    return PlotStyle(;
        fields..., previewSize = (width = w, height = h),
        histBins = min(style.histBins, bins),
    )
end

"The width, in terminal cells, of the widest line of `text` (U+2800 and boxes are 1)."
_textWidth(text::AbstractString) = maximum(textwidth, split(text, '\n'); init = 0)

# The rows a terminal plot has above and below its plot area (the title, the two borders,
# the tick labels and the label of the x axis). A size's plots are at most `height` plus
# this many rows tall.
const _TERMINAL_EXTRA_ROWS = 5

"A string with the terminal's colour codes removed (the plain text of `plots.txt`)."
_plainText(s::AbstractString) = replace(s, r"\e\[[0-9;?]*[ -/]*[@-~]" => "")

"""
The text of a terminal plot that is `width` columns wide as a whole (labels, ticks and
legend included) and has a plot area of `height` rows. `render(w, h, bins)` draws the plot
with the area `w` wide, `h` rows tall and, for a histogram, `bins` bins. The labels and the
legend add a width of their own, so the area's width is corrected until the widest line is
`width`. A title or legend wider than that cannot be cut: then the narrowest drawing found
is the result, which a caller can read off the text. A histogram's bin count is only a
suggestion. The edges are rounded to nice numbers, so a bimodal sample gets more bins, and
the count is lowered until the plot is at most `height` plus the rows round the area. The
colour codes are taken out.

# Returns
- The plain text of the plot, lines joined by a newline.

# Exceptions
- None.
"""
function _textOfSize(render, width::Integer, height::Integer)
    text = ""
    for bins in height:-1:2
        w = width
        best, bestWidth = "", typemax(Int)
        for _ in 1:4
            text = _plainText(render(max(w, 10), height, bins))
            m = _textWidth(text)
            if (m <= width && (bestWidth > width || m > bestWidth)) ||
               (bestWidth > width && m < bestWidth)
                best, bestWidth = text, m
            end
            m == width && break
            w = max(w + width - m, 10)
        end
        text = best
        count('\n', strip(text)) + 1 <= height + _TERMINAL_EXTRA_ROWS && break
    end
    return text
end

"""
Writes the texts `texts` (one `IOBuffer` per size of `sizes`) as `plots_<W>x<H>.txt` into
`dir` (made if missing), and returns the paths. A size whose text is empty (no terminal
plot was drawn) is not written.

# Returns
- The paths of the files written.

# Exceptions
- `SystemError` if a file cannot be written.
"""
function _writeTuiTexts(dir::AbstractString, sizes, texts)
    mkpath(dir)
    paths = String[]
    for ((W, H), buf) in zip(sizes, texts)
        text = String(take!(buf))
        isempty(text) && continue
        path = joinpath(dir, "plots_$(W)x$(H).txt")
        write(path, text)
        push!(paths, path)
    end
    return paths
end

# ---------------------------------------------------------------------------
#                                 results
# ---------------------------------------------------------------------------

"""

The figures of a fit run by [`runModel`](@ref), and the numbers behind them. Three figures
are made, each from the same prepared data:

- the **fit**: the measured points with their error bars, the posterior bounds band and
    quantile curves, and the MAP curve, on log axes (`<name>`);
- the **residuals**: data minus MAP with the band and quantile curves minus MAP
    (`<name>_residuals`);
- the **histograms** of the non-divergent draws of ρₑ, δρ₁, δρ₂, δρ₃, scale, background and
    c1, each its own figure with the MAP value marked (`<name>_hist_rhoE`,
    `<name>_hist_deltaRho1`, …, `<name>_hist_c1`);

and one **comparison** figure per entry of `references` (data, reference curve, MAP curve;
`<name>_comparison`, or `<name>_comparison_<reference name>` when there are several). The
models of one run, with all the references, on ONE figure are [`compareResults`](@ref).

The files are laid out under `dir`. The `.tex` figures, and what is compiled from
them, go in `dir/plots/`. The numbers go in one workbook, `dir/<name>.xlsx`. The
run's log (timings and what is worth tracking), which [`writeLog`](@ref) writes
last, is the section of `name` in `dir/<folder name>.LOG`. The sampler's own
statistics, attempt by attempt ([`writeStatistics`](@ref)), are the section in
`dir/statistics-<folder name>.LOG`. `name` is the first part of every file name,
so several runs can share a folder. Each figure gives three kinds of output:

- a **terminal preview** printed to `io` (`preview = true`), made with UnicodePlots, which
    needs nothing installed;
- a **pgfplots `.tex`** file (`tex = true`), a standalone document that needs no LaTeX to
    write. The default does *not* run LaTeX (it takes about a second per figure); with
    `compile = true` each document is also compiled to the `formats` (`:pdf`, `:png`,
    `:svg`; this needs a LaTeX engine, and poppler's `pdftocairo`/`pdftoppm` for
    `:png`/`:svg`). A failed run is a warning and the `.tex` stays;
- the **numbers**, always written, as one workbook. Sheet and
    column names are plain ASCII, and every value is a number (a statistic that could not be
    computed is an empty cell) except the labels in the first column and the text of
    `formFactorLog`. The sheets:
    - `run`: `section | name | value | unit | meaning`, the run's settings and statistics:
        model sizes, sampler settings, the Shannon binning, the
        sampler's diagnostics and the chains' convergence;
    - `map`: `parameter | value`, the MAP value of each parameter;
    - `quantiles_<interval>`: `parameter | quantileLo | quantileHi | boundLo | boundHi`,
        the posterior quantile pair of each parameter and the extreme draws inside it;
    - `stdevFromPrior`: `parameter | zMap | zQuantileLo | zQuantileHi`, how far the
        MAP value and the quantile pair of the four prior-carrying parameters lie from the
        prior mean, in prior standard deviations (θ-space);
    - `modes` and `optima`: only when the posterior has more than one mode or optimum;
    - `formFactorLog`: only when `formFactorLog` is given or the seed has one;
    - `data` (`q | I | sigma`, the fitted curve), `model`
        (`q | I_map | quantileLo | quantileHi | boundLo | boundHi`), `residuals`
        (`q | I | sigma | I_map | residual`), one `hist_<parameter>`
        (`binLo | binHi | count`) for each histogram, `divergences` (one row for each
        divergent transition of every attempt, header only if none), `draws` (one tidy
        table, a row for each draw, header frozen and units in the header text: `chain`,
        `draw` within the chain, the four sampled parameters, `scale`, `bkgrndCorr`,
        `exclVolCorr`, `chi2FitGrid`, and the sampler's flags `logDensity`, `divergent`,
        `treeDepth`, `nSteps`, `stepSize` and `acceptanceRate`, each only if the
        statistics carry it) and one `ref_<name>` (`q | I`) for each reference curve.
        The README of `src/pipeline/` explains every row of `run`.

The time of each figure (its data, preview, `.tex` and LaTeX run), of the summary
tables and of writing the workbook is recorded in the run's timing log, as stages
of the `plot` group. So the log's timings list them. The statistics' own
computation and write are listed too, as `statistics`. The call always ends with
[`writeStatistics`](@ref) and [`writeLog`](@ref), in that order. A failure of the
statistics never fails the call: it is the `statisticsError` row of the file.

# Arguments
- `result`: what `runModel` returned.
- `data`: the curve the fit saw, `(q, I, σ)`, which is `seed.shannon.q`, `.I`, `.σ`; or the
    `seed` itself.
- `dir`, `name`: the output folder (created if missing, with its `plots/`
    subfolder as it is needed) and the first part of the file names.
- `references`: [`Reference`](@ref)s, a vector or a single one.
- `style`: a [`PlotStyle`](@ref).
- `font`: the font of the LaTeX figures, `style.font` unless given: the name of any font
    LuaLaTeX can find (the text font), a `(text font, math font)` pair, or `nothing` for the
    LaTeX default (which `pdflatex` also compiles). The default is TeX Gyre PagellaX with
    TeX Gyre Pagella Math. [`fontAvailable`](@ref) checks a name. A font needs `lualatex` or
    `xelatex` to compile; the terminal plots and the data do not depend on it.
- `preview`, `io`: whether to print the terminal plots, and where.
- `tex`, `compile`, `formats`: as above.
- `dpi::Integer = FIGURES_DPI`: the resolution of the `:png` figures, in dots per inch
    (`FIGURES_DPI_RANGE`, 36 to 1200); a PDF and an SVG are vector graphics and ignore it.
- `refChi2`: the reference χ², the depositor's with its method (`"CRYSOL 1.37"`), which
    the log prints in the run's section as the `refChi2` row, and
    the legend of each comparison figure prints beside the reference curve.
- `formFactorLog`, `nAtoms`: the seed's `seed.fw.formFactorLog` and `seed.fw.nAtoms`
    for the `formFactorLog` and `run` sheets; given by themselves when `data` is a
    `Seed`.
- `tableSigfigs::Integer = TABLE_SIGFIGS`: significant figures of each number in the
    workbook (17 keeps every bit of a `Float64`; at least 1).
- `plotTuiSizes = PLOT_TUI_SIZES`, `tuiDir = nothing`: with a `tuiDir` the terminal
    plots are also drawn at each of the sizes `plotTuiSizes` (the setting
    `PLOT_TUI_SIZES`: `(width, height)` pairs, the width of the whole plot in columns and
    the height of its area in rows) and written into that folder as
    `plots_<width>x<height>.txt`, in the layout of `io` (so a viewer can pick the largest
    that fits its window); `runProject` does it in `:tui` mode. Without `tuiDir` the
    sizes are checked and nothing is written.
- `plotDir::AbstractString = FIGURES_DIR`: with a path (not `""`), the `.tex` figures are
    also copied into that folder (made if missing; a file of the same name is
    replaced). `runProject` gives each model its own
    `<plot folder>/<project>/<run>/<model>`.
- `latexCompiler::AbstractString = FIGURES_COMPILER`: the path of the compiler `compile`
    runs, `lualatex`, `xelatex` or `pdflatex`, named by its file; `""` looks for
    `lualatex`, then `xelatex`, on the `PATH`. A compiler that is set is the only one tried.

# Returns
- The paths of the files written (the copies in `plotDir` are not listed).

# Exceptions
- `ArgumentError` if the `style` holds a value that cannot be drawn (a non-positive size
    or bin count, a negative width), `formats` holds anything but `:pdf`, `:png` and `:svg`,
    or `data` has no positive intensity, its three vectors differ in length,
    or `font` is not `nothing`, a font name or a pair of names.
- [`InvalidSettingsError`](@ref) if `tableSigfigs` is not a whole number of at least 1
    (the check of `loadSettings` for `TABLE_SIGFIGS`), `dpi` is not a whole number inside
    `FIGURES_DPI_RANGE`, `plotTuiSizes` is not
    a valid `PLOT_TUI_SIZES`, or `plotDir` or `latexCompiler` is not a path (text
    without control characters).
- `SystemError` if the plot folder cannot be made or written.
"""
function results(
    result, data::Tuple;
    dir::AbstractString = pwd(),
    name::AbstractString = "res",
    references::Union{Reference,AbstractVector{Reference}} = Reference[],
    style::PlotStyle = PlotStyle(),
    font = style.font,
    preview::Bool = true,
    io::IO = stdout,
    tex::Bool = FIGURES_WRITE_TEX,
    compile::Bool = FIGURES_COMPILE,
    formats = FIGURES_FORMATS,
    dpi::Integer = FIGURES_DPI,
    refChi2::Union{Nothing,AbstractString} = nothing,
    formFactorLog = nothing,
    nAtoms = nothing,
    tableSigfigs::Integer = TABLE_SIGFIGS,
    plotTuiSizes = PLOT_TUI_SIZES,
    tuiDir::Union{Nothing,AbstractString} = nothing,
    plotDir::AbstractString = FIGURES_DIR,
    latexCompiler::AbstractString = FIGURES_COMPILER,
)::Vector{String}
    q, I, σ = data
    _checkStyle(style)
    checked = _checkedKeywords(
        :results, (; tableSigfigs, dpi, plotTuiSizes, plotDir, latexCompiler),
    )
    tableSigfigs, dpi, plotTuiSizes =
        checked.tableSigfigs, checked.dpi, checked.plotTuiSizes
    plotDir, latexCompiler = checked.plotDir, checked.latexCompiler
    _need(
        all(f -> f in (:pdf, :png, :svg), formats),
        "formats may hold :pdf, :png and :svg",
    )
    length(q) == length(I) == length(σ) ||
        throw(ArgumentError("data: q, I and σ must have the same length"))
    refs = references isa Reference ? [references] : collect(references)
    _fontNames(font)                               # a bad font fails before any work
    style = font == style.font ? style : _withFont(style, font)
    mkpath(dir)
    texBase = joinpath(dir, PLOT_SUBDIR, name)     # .tex and what is compiled from it
    log = result[1].timing
    written = String[]
    sheets = Any[]                                  # the tables, as the workbook's sheets
    # the terminal plots at the other sizes, one text for each (`tuiDir` only)
    tuiTexts = [IOBuffer() for _ in plotTuiSizes]

    # a figure's stage: its data, then each output as a child stage. `axisOf(d)` is the
    # figure's pgfplots axis, which the `.tex` and the LaTeX run share; `previewOf(d)` is
    # what is printed and `sheetsOf(d)` returns the figure's tables (`_sheet`s)
    function figure(label, build, suffix, axisOf, previewOf, sheetsOf)
        timed!(log, :plot, 1, label) do
            d = timed!(build, log, :plot, 2, "data")
            if preview && previewOf !== nothing
                timed!(log, :plot, 2, "preview") do
                    println(io, previewOf(d, style))
                    println(io)
                end
            end
            if tuiDir !== nothing && previewOf !== nothing
                timed!(log, :plot, 2, "terminal sizes") do
                    for (buf, (W, H)) in zip(tuiTexts, plotTuiSizes)
                        text = _textOfSize(W, H) do w, h, bins
                            sprint(
                                print,
                                previewOf(d, _terminalStyle(style, w, h, bins)),
                            )
                        end
                        println(buf, text)
                        println(buf)
                    end
                end
            end
            td = nothing
            if tex || compile
                timed!(log, :plot, 2, "tex") do
                    td = _texDocument(axisOf(d), style)
                    tex && push!(written, _writeTex(td, texBase * suffix))
                end
            end
            if compile
                timed!(log, :plot, 2, "latex") do
                    append!(
                        written,
                        _compileTex(
                            td, texBase * suffix, formats, style.font, latexCompiler, dpi,
                        ),
                    )
                end
            end
            sheetsOf === nothing || append!(sheets, sheetsOf(d))
        end
    end

    # the tables that are not a figure's: the run, the MAP, the quantiles, ...
    timed!(log, :plot, 1, "summary data") do
        append!(
            sheets,
            _summarySheets(
                result;
                formFactorLog,
                nAtoms,
            ),
        )
    end
    figure(
        "fit",
        () -> _curveData(result, data, style),
        "",
        c -> _fitAxis(c, style),
        (c, st) -> _previewFit(c, st),
        c -> begin
            out = [_sheet(
                    "data", [_qHeader(style), "I", "sigma"], _qFactor(style) .* q, I, σ,
                )]
            # The curve as measured, which the run's χ² is computed on (`data` is the
            # fitted, Shannon-binned curve). An export of the run needs it to rerun the fit.
            raw = get(log.info, "rawCurve", nothing)
            raw === nothing || push!(
                out,
                _sheet(
                    "dataRaw", [_qHeader(style), "I", "sigma"],
                    _qFactor(style) .* raw[1], raw[2], raw[3],
                ),
            )
            c.map === nothing || push!(
                out,
                _sheet(
                    "model",
                    [
                        _qHeader(style), "I_map", "quantileLo", "quantileHi",
                        "boundLo",
                        "boundHi",
                    ],
                    c.map.q, c.map.I,
                    c.quant === nothing ? Float64[] : c.quant.lo,
                    c.quant === nothing ? Float64[] : c.quant.hi,
                    c.band === nothing ? Float64[] : c.band.lo,
                    c.band === nothing ? Float64[] : c.band.hi,
                ),
            )
            out
        end,
    )

    if (r = _residualData(result, data, style)) !== nothing
        figure(
            "residuals",
            () -> r,
            "_residuals",
            r -> _residualAxis(r, style),
            (r, st) -> _previewResiduals(r, st),
            r -> [
                _sheet(
                    "residuals",
                    [_qHeader(style), "I", "sigma", "I_map", "residual"],
                    r.q,
                    r.I,
                    r.σ,
                    r.iMap,
                    r.resid,
                ),
            ],
        )
    end

    # The bin counts of every histogram, and all the draws. Then one figure per histogram.
    hists = timed!(log, :plot, 1, "histogram data") do
        hs = _histogramData(result, style)
        for h in hs
            push!(
                sheets,
                _sheet(
                    "hist_" * h.file,
                    ["binLo", "binHi", "count"],
                    h.edges[1:(end-1)],
                    h.edges[2:end],
                    h.counts,
                ),
            )
        end
        push!(sheets, _drawsSheet(result[1]))
        # Every divergent transition of the run. Empty if none: header only.
        push!(
            sheets,
            _divergencesSheet(
                Inference.statDivergences(Inference.statBuffer(result[1].timing)),
            ),
        )
        hs
    end
    for h in hists
        figure(
            "histogram " * h.file,
            () -> h,
            "_hist_" * h.file,
            h -> _histogramAxis(h, style),
            (h, st) -> _previewHistogram(h, st),
            nothing,
        )
    end

    for ref in refs
        suffix = length(refs) == 1 ? "_comparison" : "_comparison_" * _slug(ref.name)
        figure(
            "comparison " * ref.name,
            () -> _comparisonData(result, data, ref, style; refChi2),
            suffix,
            c -> _comparisonAxis(c, style),
            nothing,
            c -> [
                _sheet(
                    "ref_" * _slug(ref.name),
                    [_qHeader(style), "I"],
                    _qFactor(style) .* ref.q, ref.I,
                ),
            ],
        )
    end

    timed!(log, :plot, 1, "data files") do
        append!(written, _writeTables(dir, name, sheets, log; sigfigs = tableSigfigs))
        tuiDir === nothing || append!(
            written, _writeTuiTexts(tuiDir, plotTuiSizes, tuiTexts),
        )
    end

    if !isempty(plotDir)       # the `.tex` figures are also put in the plot folder
        mkpath(plotDir)
        for f in written
            endswith(f, ".tex") && cp(f, joinpath(plotDir, basename(f)); force = true)
        end
    end

    any(endswith(".tex"), written) &&
        (log.info["plots"] = abspath(joinpath(dir, PLOT_SUBDIR))) # printSummary names it

    # the statistics the run recorded as it ran (written before the log, so that their time
    # is a row of the log's timing table); an error here is a row, never a failed fit
    statfile = timed!(log, :plot, 1, "statistics") do
        try
            writeStatistics(result)
        catch err
            @warn "could not write the statistics" exception = err
            nothing
        end
    end
    statfile === nothing || push!(written, statfile)
    logfile = writeLog(result; refChi2)
    logfile === nothing || push!(written, logfile)

    return written
end

results(result, seed::Inference.Seed; kwargs...) = results(
    result,
    (seed.shannon.q, seed.shannon.I, seed.shannon.σ);
    formFactorLog = seed.fw.formFactorLog,
    nAtoms = seed.fw.nAtoms,
    kwargs...,
)
