# SPDX-License-Identifier: GPL-3.0-or-later

# results, part 2: the LaTeX side of the figures. The TeX helpers and the fonts, the
# ticks and axis options, the posterior histograms and the comparison axis, and the
# writing and compiling of the `.tex` files.

# ---------------------------------------------------------------------------
#                                  Small helpers
# ---------------------------------------------------------------------------

"A file-name-safe version of `s` (letters, digits, `-` and `.` kept)."
_slug(s::AbstractString) = replace(String(s), r"[^A-Za-z0-9.\-]+" => "_")

"`s` with the characters LaTeX treats specially escaped, for a legend entry or label."
function _texEscape(s::AbstractString)
    out = String(s)
    for (a, b) in ("_" => "\\_", "%" => "\\%", "&" => "\\&", "#" => "\\#", "\$" => "\\\$")
        out = replace(out, a => b)
    end
    return out
end

"`(r, g, b, opacity)`, with the channels in 0:255, of a [`ColorSpec`](@ref)."
function _rgba(spec::ColorSpec)
    col, α = spec isa Tuple ? (spec[1], Float64(spec[2])) : (spec, 1.0)
    c = colourRgb(col)
    return (round(Int, 255 * Float64(Colors.red(c))),
        round(Int, 255 * Float64(Colors.green(c))),
        round(Int, 255 * Float64(Colors.blue(c))), α)
end

"The channels (0:255) of a [`ColorSpec`](@ref), for the terminal."
_rgb(spec::ColorSpec) = _rgba(spec)[1:3]

# ---------------------------------------------------------------------------
#                       The pgfplots/LaTeX figures (PGFPlotsX)
# ---------------------------------------------------------------------------

# The names of the colours defined in the preamble of every document.
const _TEX_COLOURS = (
    map = "bsmap", posterior = "bsposterior", data = "bsdata", errorbar = "bserrorbar",
    bandResid = "bsbandresid", hist = "bshist",
    reference = "bsreference", axis = "bsaxis", tick = "bstick", bg = "bsbg",
    text = "bstext",
)

"""
`style` with its `font` replaced by `font`.
"""
_withFont(style::PlotStyle, font) = PlotStyle(;
    (k => getfield(style, k) for k in fieldnames(PlotStyle) if k !== :font)..., font)

"""
The `(text font, math font)` of a [`PlotStyle`](@ref)'s `font` (the math font is `nothing`
when only a text font is given), or `nothing` for the LaTeX default.

# Exceptions
- `ArgumentError` if `font` is none of `nothing`, a font name or a pair of font names.
"""
function _fontNames(font)
    font === nothing && return nothing
    font isa AbstractString && return (String(font), nothing)
    font isa Tuple{<:AbstractString,<:AbstractString} && return String.(font)
    throw(
        ArgumentError(
            "font must be nothing, a font name or a (text font, math font) " *
            "pair of names, not $(repr(font))",
        ),
    )
end

"""
    fontAvailable(name) -> Bool

Whether LuaLaTeX can use the font `name`, a `fontspec` name such as `"TeX Gyre Pagella"`
(case and spaces do not matter). It asks `luaotfload-tool`, which comes with TeX Live,
without rebuilding the font database. A font installed since the database was last built
needs `luaotfload-tool --update` first.

# Returns
- `true` if the font is found, `false` if not.

# Exceptions
- `ErrorException` if `luaotfload-tool` is not on the `PATH` (no TeX Live), where nothing
    can be said about the font.
"""
function fontAvailable(name::AbstractString)::Bool
    tool = Platform.which("luaotfload-tool")
    tool === nothing && error(
        "fontAvailable needs luaotfload-tool, which comes with TeX Live; " *
        "none is on the PATH",
    )
    out = IOBuffer()
    run(
        pipeline(
            ignorestatus(`$tool --no-reload --find=$name`);
            stdout = out,
            stderr = out,
        ),
    )
    return occursin("found!", String(take!(out)))
end

"""
A standalone LaTeX document holding `axis`, with a border of `style.borderPt`
round it. It loads the `fillbetween` library, defines the style's colours as
`\\definecolor`s (the opacity of a colour is applied where it is used,
`_opacity`), and, if the style has a `font`, sets that text and math font
(`unicode-math`, so the document needs `lualatex` or `xelatex`).
"""
function _texDocument(axis, style::PlotStyle)
    td = PGF.TikzDocument(PGF.TikzPicture(axis))
    # the page is the figure plus a border; PGFPlotsX keeps its class options in a global
    filter!(o -> !startswith(o, "border="), PGF.CLASS_OPTIONS)
    push!(PGF.CLASS_OPTIONS, "border=$(style.borderPt)pt")
    PGF.push_preamble!(td, raw"\usepgfplotslibrary{fillbetween}")
    for (k, name) in pairs(_TEX_COLOURS)
        r, g, b, _ = _rgba(getfield(style, Symbol(:color, uppercasefirst(string(k)))))
        PGF.push_preamble!(td, "\\definecolor{$name}{RGB}{$r,$g,$b}")
    end
    # the page background and the colour of all text (labels, legends, titles)
    PGF.push_preamble!(
        td,
        "\\AtBeginDocument{\\pagecolor{$(_TEX_COLOURS.bg)}" *
        "\\color{$(_TEX_COLOURS.text)}}",
    )
    if (f = _fontNames(style.font)) !== nothing
        PGF.push_preamble!(td, "\\usepackage{unicode-math}", "\\setmainfont{$(f[1])}")
        f[2] === nothing || PGF.push_preamble!(td, "\\setmathfont{$(f[2])}")
    end
    return td
end

"The opacity of a style colour, for `fill opacity` / `draw opacity`."
_opacity(spec::ColorSpec) = _rgba(spec)[4]

"Coordinates of `x`, `y`; a non-finite point breaks the line."
_coords(x, y; kw...) = PGF.Coordinates(x, y; kw...)

"The factor that turns q in Å⁻¹ into the unit of `style` (`qUnit`)."
_qFactor(style::PlotStyle) = Q_UNIT_FACTORS[style.qUnit]

"The header of the q columns of the workbook: `q` in Å⁻¹, `qNm` in nm⁻¹."
_qHeader(style::PlotStyle) = style.qUnit == "nm⁻¹" ? "qNm" : "q"

"The TeX x label of the figures: `q` and the unit of `style`."
_texX(style::PlotStyle) =
    style.qUnit == "nm⁻¹" ? raw"$q$ (nm$^{-1}$)" : raw"$q$ (\AA$^{-1}$)"

"""
Round tick values (1, 2, 3, 5 × 10ᵏ; every integer multiple if that gives fewer than six)
in `[lo, hi]`, for a log axis whose range is less than a decade or two. There, pgfplots'
own powers of ten would be one or two odd exponents.
"""
function _logTicks(lo::Real, hi::Real)
    for ms in ((1, 2, 3, 5), 1:9)
        ticks = [
            m * 10.0^k for k in floor(Int, log10(lo)):ceil(Int, log10(hi)) for m in ms
            if lo ≤ m * 10.0^k ≤ hi
        ]
        length(ticks) ≥ 6 && return ticks
    end
    return [lo, hi]
end

"""
Round ticks and labels (see `_linearTicks`) for an axis `widthCm` wide: as many as fit
without the labels running into each other, up to eight. A long label (`6.0×10⁻⁶`) gets
fewer ticks than a short one (`0.34`).
"""
function _fittingTicks(lo::Real, hi::Real, widthCm::Real)
    ticks, labels = _linearTicks(lo, hi, 8)
    for n in (8, 6, 5, 4, 3)
        ticks, labels = _linearTicks(lo, hi, n)
        # a label takes about 0.18 cm a printed character (TeX markup does not print) and
        # needs a gap of about 0.3 cm
        sum(0.18 * _printedLength(l) + 0.3 for l in labels) ≤ 0.9 * widthCm && break
    end
    return ticks, labels
end

"""
About `n` round tick values (steps of 1, 2 or 5 × 10ᵏ) between `lo` and `hi`, and their
labels. The labels are as long as the step needs: `0.3405` for a step of 0.0005, `12` for a
step of 2, and `6×10⁻⁶` (as TeX) for values far from 1. So a parameter near zero, or in a
narrow range, is never printed as a column of identical numbers.

# Returns
- `(ticks, labels)`; both empty if the range is a single value.
"""
function _linearTicks(lo::Real, hi::Real, n::Integer)
    hi > lo || return Float64[], String[]
    raw = (hi - lo) / n
    mag = 10.0^floor(Int, log10(raw))
    step = mag * (raw / mag ≤ 1.5 ? 1 : raw / mag ≤ 3.5 ? 2 : raw / mag ≤ 7.5 ? 5 : 10)
    ticks = [k * step for k in ceil(Int, lo/step):floor(Int, hi/step)]
    return ticks, _tickLabels(ticks, step)
end

"""
The TeX labels of `ticks`, whose spacing is `step` (see `_linearTicks`). All have the same
number of decimals. When the values are far from 1 (below 10⁻³ or above 10⁵), all share the
exponent of the largest, as in `0.6×10⁻⁵, 0.8×10⁻⁵, 1.0×10⁻⁵`, so the labels of one axis
compare at a glance.
"""
function _tickLabels(ticks, step::Real)
    isempty(ticks) && return String[]
    nonzero = filter(!iszero, ticks)
    emax = isempty(nonzero) ? 0 : floor(Int, log10(maximum(abs, nonzero)))
    estep = floor(Int, log10(step))
    # `d` decimals, zeros included, so that the labels of an axis line up (`0.30, 0.32`)
    function plain(v, d)
        d ≤ 0 && return string(round(Int, v))
        str = string(round(v; digits = d))
        i = findfirst('.', str)
        return i === nothing ? str * "." * "0"^d : str * "0"^(d - (length(str) - i))
    end
    if -3 ≤ emax ≤ 5
        return ["\$" * plain(t, -estep) * "\$" for t in ticks]
    end
    return [
        t == 0 ? "\$0\$" :
        "\$" * plain(t / 10.0^emax, emax - estep) * "\\times10^{" * string(emax) * "}\$"
        for t in ticks
    ]
end

"""
The look of the axis lines and ticks, in its options `opts`: a box in `style.colorAxis`,
and ticks in `style.colorTick` (`style.lwTick` wide, the minor ones `style.lwMinorTick`) on
all four sides, pointing inward. Major and minor ticks: `style.minorTicks` minor ticks
between two major ones on a linear axis; a log axis keeps its own. The y tick labels sit
`style.tickLabelPadPt` away from the axis. The x tick labels are drawn by `_xtickLeaders!`.
"""
function _styleTicks!(opts, style::PlotStyle; log::Bool = false)
    opts["axis line style"] = "{$(_TEX_COLOURS.axis), line width=$(style.lwAxis)pt}"
    opts["tick align"] = "inside"
    opts["xtick pos"] = "both"
    opts["ytick pos"] = "both"
    opts["tick style"] = "{$(_TEX_COLOURS.tick), line width=$(style.lwTick)pt}"
    opts["minor tick style"] = "{$(_TEX_COLOURS.tick), line width=$(style.lwMinorTick)pt}"
    opts["major tick length"] = "$(style.tickLengthCm)cm"
    opts["minor tick length"] = "$(style.tickLengthCm / 2)cm"
    if !log
        opts["minor x tick num"] = style.minorTicks
        opts["minor y tick num"] = style.minorTicks
    end
    opts["yticklabel style"] = "xshift=-$(style.tickLabelPadPt)pt"
    # the plot area in the background colour, all text in the text colour
    opts["axis background/.style"] = "{fill=$(_TEX_COLOURS.bg)}"
    opts["tick label style"] = "{text=$(_TEX_COLOURS.text)}"
    opts["label style"] = "{text=$(_TEX_COLOURS.text)}"
    opts["title style"] = "{text=$(_TEX_COLOURS.text)}"
    return opts
end

"""
How many characters a tick label prints: the TeX markup (`\\times`, `^`, `{}`, `\$`) does
not print.
"""
_printedLength(l) = count(c -> !(c in "\$\\{}^"), replace(l, "\\times" => "×"))

"""
The labels of the ticks of a log axis (`0.02`, `0.5`, `1`), rounded so that `3 * 0.1` does
not print as `0.30000000000000004`.
"""
function _logLabels(ticks)
    return [
        "\$" * replace(string(round(t; sigdigits = 3)), r"\.0$" => "") * "\$" for
        t in ticks
    ]
end

"""
The x tick labels of an axis whose options are `opts`, drawn as TikZ so that each can hang
on a bent tick. The tick leaves the axis straight (`style.tickStubPt`), bends for
`style.tickElbowPt` towards the slanted label (`style.xtickAngle`), and ends in the label,
which reads up to the right. pgfplots' own labels are switched off, and the axis title moves
down below the longest label. With an angle of 0 the tick stays straight, and the label
sits level below it.

# Returns
- The TikZ commands to put in the axis, as strings; none if the axis has no x ticks or no
    `ymin` to start them from.
"""
function _xtickLeaders!(opts, style::PlotStyle)
    (haskey(opts, "xtick") && haskey(opts, "ymin")) || return String[]
    ticks = split(string(opts["xtick"]), ',')
    labels = if haskey(opts, "xticklabels")
        split(string(opts["xticklabels"]), ',')
    else
        _logLabels(parse.(Float64, ticks))
    end
    opts["xticklabels"] = "{}"
    # the commands lie outside the axis box: clip each plot on its own, not everything
    opts["clip mode"] = "individual"
    a, ymin = style.xtickAngle, opts["ymin"]
    stub, elbow = style.tickStubPt, style.tickElbowPt
    leg = iszero(a) ? "" : " -- ++(-$(elbow * cosd(a))pt,-$(elbow * sind(a))pt)"
    node = iszero(a) ? "anchor=north" : "anchor=east, rotate=$a"
    cmds = [
        "\\draw[$(_TEX_COLOURS.tick), line width=$(style.lwTick)pt] " *
        "(axis cs:$x,$ymin) -- ++(0pt,-$(stub)pt)$leg " *
        "node[$node, inner sep=$(style.xtickLabelPadPt)pt, " *
        "text=$(_TEX_COLOURS.text)] {$l};" for
        (x, l) in zip(ticks, labels)
    ]
    # the title goes below the longest label: its stub, elbow and slope, and its height
    widthCm = 0.18 * maximum(_printedLength, labels)
    dropCm = (stub + elbow * sind(a)) / 28.45 + widthCm * sind(a) + 0.45
    opts["xlabel style"] = "yshift=-$(round(dropCm; digits = 2))cm"
    return cmds
end

"""
A pgfplots axis with `opts` and `plots`, and the x tick labels drawn by
`_xtickLeaders!` after them.
"""
function _axis(opts, plots, style::PlotStyle)
    leaders = _xtickLeaders!(opts, style)
    return PGF.Axis(opts, plots..., leaders...)
end

"Puts `ticks` and their `labels` into the options of an axis, on its `ax` (\"x\") axis."
function _setTicks!(opts, ax::AbstractString, ticks, labels)
    length(ticks) < 2 && return opts
    opts[ax*"tick"] = join(ticks, ",")
    opts[ax*"ticklabels"] = join(labels, ",")
    opts["scaled ticks"] = "false"
    return opts
end

"The common options of an I(q) axis (log-log) or a linear axis."
function _axisOptions(style::PlotStyle; ylabel, height, log::Bool, ylim = nothing,
    xlim = nothing, legendPos = "south west")
    opts = @pgf {
        xlabel = _texX(style),
        ylabel = ylabel,
        width = "$(style.sizeCm[1])cm",
        height = "$(height)cm",
        legend_pos = legendPos,
        legend_style =
            "draw=none, fill=none, text=$(_TEX_COLOURS.text), " *
            "font=\\footnotesize",
        legend_cell_align = "left",
    }
    if log
        opts["xmode"] = "log"
        opts["ymode"] = "log"
        opts["log ticks with fixed point"] = nothing
        if xlim !== nothing
            opts["xmin"] = xlim[1]
            opts["xmax"] = xlim[2]
            opts["xtick"] = join(_logTicks(xlim...), ",")
        end
    elseif xlim !== nothing
        _setTicks!(opts, "x", _linearTicks(xlim..., 8)...)
    end
    if ylim !== nothing
        opts["ymin"] = ylim[1]
        opts["ymax"] = ylim[2]
    end
    return _styleTicks!(opts, style; log)
end

"The x-range of a log axis: exactly the data's, with no margin either side."
_xlim(q) = (minimum(q), maximum(q))

"A `\\addlegendentry` for the plot just before it."
_legend(text) = PGF.LegendEntry(_texEscape(text))

"""
The shade of the quantile interval in the residuals figure: the region between the low and
the high quantile curve, both minus the MAP curve. The two curves are invisible. The legend
names the shade as the posterior quantiles (given the model; each draw has its own c1), not
a guarantee.
"""
function _shadePlots(quant, style::PlotStyle)
    quant === nothing && return Any[]
    return Any[
        @pgf(
            PGF.Plot({name_path = "bslo", draw = "none", forget_plot},
                _coords(quant.q, quant.lo))
        ),
        @pgf(
            PGF.Plot({name_path = "bshi", draw = "none", forget_plot},
                _coords(quant.q, quant.hi))
        ),
        @pgf(
            PGF.Plot(
                {fill = _TEX_COLOURS.bandResid,
                    fill_opacity = _opacity(style.colorBandResid), draw = "none"},
                raw"fill between [of=bslo and bshi]")
        ),
        _legend("posterior quantiles"),
    ]
end

"The `error mark options` of an error bar: the whisker, a short bar across it."
_whisker(style::PlotStyle) = "rotate=90, mark size=$(style.whiskerwidth)pt"

"""
The options of the plot that carries the error bars. The plot itself is invisible
(`draw = none, mark = none`, not `only marks`, which would leave a pale default-sized marker
on every point: hundreds of them fuse into a band). The bars are drawn by their own style,
thin and translucent.
"""
function _errorbarOptions(style::PlotStyle)
    return @pgf {
        forget_plot, draw = "none", mark = "none",
        "error bars/y dir" => "both", "error bars/y explicit",
        "error bars/error mark" => "-",
        "error bars/error bar style" => string(
            "color=", _TEX_COLOURS.errorbar, ", draw opacity=",
            _opacity(style.colorErrorbar),
            ", line width=", style.lwErrorbar, "pt"),
        "error bars/error mark options" => _whisker(style),
    }
end

"The measured points with their error bars (log-symmetric ends)."
function _dataPlots(c, style::PlotStyle)
    return Any[
        PGF.Plot(
            _errorbarOptions(style),
            _coords(c.q, c.I; yerrorplus = c.errHi .- c.I, yerrorminus = c.I .- c.errLo)),
        @pgf(
            PGF.Plot(
                {only_marks, mark = "*", mark_size = "$(style.markersize)pt",
                    color = _TEX_COLOURS.data}, _coords(c.q, c.I))
        ),
        _legend("data"),
    ]
end

"The MAP curve."
function _mapPlot(c, style::PlotStyle, label)
    c.map === nothing && return Any[]
    return Any[
        @pgf(
            PGF.Plot(
                {color = _TEX_COLOURS.map, line_width = "$(style.lwMap)pt",
                    mark = "none"}, _coords(c.map.q, c.map.I))
        ),
        _legend(label),
    ]
end

"The fit figure: the data with their error bars and the MAP curve."
function _fitAxis(c, style::PlotStyle)
    plots = vcat(
        _dataPlots(c, style),
        _mapPlot(c, style, "MAP"),
    )
    return _axis(
        _axisOptions(style; ylabel = raw"$I(q)$", height = style.sizeCm[2],
            log = true, ylim = c.ylim, xlim = _xlim(c.q)),
        plots, style)
end

"The residuals figure: the shade of the quantile interval, then the data minus the MAP."
function _residualAxis(r, style::PlotStyle)
    plots = vcat(
        _shadePlots(r.quant, style),
        Any[
            PGF.Plot(_errorbarOptions(style), _coords(r.q, r.resid; yerror = r.σ)),
            @pgf(
                PGF.Plot(
                    {only_marks, mark = "*", mark_size = "$(style.markersize)pt",
                        color = _TEX_COLOURS.data}, _coords(r.q, r.resid))
            ),
            _legend("data - MAP"),
            @pgf(
                PGF.Plot(
                    {color = _TEX_COLOURS.map, line_width = "$(style.lwZeroLine)pt",
                        mark = "none", forget_plot},
                    _coords([minimum(r.q), maximum(r.q)], [0.0, 0.0]))
            ),
        ],
    )
    opts = _axisOptions(style; ylabel = raw"$I(q) - I_{\mathrm{MAP}}(q)$",
        height = style.sizeCm[2], log = false, ylim = r.ylim,
        xlim = extrema(r.q), legendPos = "north east")
    return _axis(opts, plots, style)
end

"""
`v` as TeX math to `sigfigs` significant figures: `-5.49`, and
`6.2\\times10^{-6}` for a value far from 1 (below 10⁻³ or from 10⁵).
"""
function _texNumber(v::Real; sigfigs::Integer = 4)
    v == 0 && return "0"
    e = floor(Int, log10(abs(v)))
    -3 ≤ e ≤ 4 && return string(round(v; sigdigits = sigfigs))
    return string(round(v / 10.0^e; sigdigits = sigfigs)) * "\\times10^{" * string(e) * "}"
end

"""
The middle of the tallest bin of the histogram `h`: where the draws are most often found,
the mode of the sampled values to within a bin.
"""
function _histMode(h)
    k = argmax(h.counts)
    return (h.edges[k] + h.edges[k+1]) / 2
end

"""
The skewness of the histogram `h` (the third standardized moment of its bin middles,
weighted by the counts): positive for a long right tail, negative for a long left one.
"""
function _histSkew(h)
    mid = (h.edges[1:(end-1)] .+ h.edges[2:end]) ./ 2
    w = h.counts ./ sum(h.counts)
    m = sum(w .* mid)
    s2 = sum(w .* (mid .- m) .^ 2)
    return s2 > 0 ? sum(w .* (mid .- m) .^ 3) / s2^1.5 : 0.0
end

"""
One posterior histogram, as a figure of its own, with its MAP value (solid line), its mode
(dotted line: the middle of the tallest bin, not a mean) and the mean of its draws (dashed
line) marked, each with its value in a legend.
"""
function _histogramAxis(h, style::PlotStyle)
    pw, ph = style.sizeCm
    ymax = 1.08 * maximum(h.counts)
    # The legend (MAP, mode and mean) goes in the top corner over the long tail,
    # where the bars are low: right for a right tail (or none), left for a left tail.
    corner = _histSkew(h) ≥ 0 ? "north east" : "north west"
    opts = @pgf {
        xlabel = h.tex, ylabel = "count", ymin = 0, ymax = ymax,
        width = "$(pw)cm", height = "$(ph)cm",
        legend_pos = corner,
        legend_style =
            "draw=$(_TEX_COLOURS.text), fill=$(_TEX_COLOURS.bg), " *
            "text=$(_TEX_COLOURS.text), font=\\footnotesize, inner sep=3pt",
        legend_cell_align = "left",
    }
    _setTicks!(opts, "x", _fittingTicks(first(h.edges), last(h.edges), pw)...)
    _styleTicks!(opts, style)
    plots = Any[
        @pgf(
        PGF.Plot(
            {ybar_interval, fill = _TEX_COLOURS.hist,
                fill_opacity = _opacity(style.colorHist), draw = _TEX_COLOURS.hist,
                draw_opacity = 1, forget_plot},
            _coords(h.edges, vcat(h.counts, h.counts[end])))
    ),
    ]
    mode = _histMode(h)
    avg = sum(h.draws) / length(h.draws)        # the mean of the draws, not of the bins
    # Digits enough to tell a bin from its neighbour. A narrow posterior (ρₑ) needs more
    # than 4 significant figures to tell MAP, mode and mean apart.
    bw = h.edges[2] - h.edges[1]
    top = max(abs(mode), abs(avg), abs(something(h.mapValue, 0.0)))
    sig = max(4, ceil(Int, log10(top / bw)) + 1)
    # The legend: the MAP value (solid line), the mode (the middle of the tallest bin;
    # dotted line) and the mean of the draws (dashed line), each with its value.
    if h.mapValue !== nothing
        push!(plots,
            @pgf(
                PGF.Plot(
                    {
                        color = _TEX_COLOURS.map,
                        line_width = "$(style.lwMap)pt",
                        mark = "none",
                    },
                    _coords([h.mapValue, h.mapValue], [0, ymax]))
            ),
            PGF.LegendEntry(
                "\$\\mathrm{MAP} = " * _texNumber(h.mapValue; sigfigs = sig) * "\$",
            ))
    end
    push!(plots,
        @pgf(
            PGF.Plot(
                {
                    color = _TEX_COLOURS.data,
                    line_width = "$(style.lwMap)pt",
                    dotted,
                    mark = "none",
                },
                _coords([mode, mode], [0, ymax]))
        ),
        PGF.LegendEntry("\$\\mathrm{mode} = " * _texNumber(mode; sigfigs = sig) * "\$"),
        @pgf(
            PGF.Plot(
                {
                    color = _TEX_COLOURS.posterior,
                    line_width = "$(style.lwMap)pt",
                    dashed,
                    mark = "none",
                },
                _coords([avg, avg], [0, ymax]))
        ),
        PGF.LegendEntry("\$\\mathrm{mean} = " * _texNumber(avg; sigfigs = sig) * "\$"))
    return _axis(opts, plots, style)
end

"The comparison figure: data, reference curve, MAP curve."
function _comparisonAxis(c, style::PlotStyle)
    ref = c.ref
    plots = vcat(
        _dataPlots(c, style),
        Any[
            @pgf(
                PGF.Plot(
                    {color = _TEX_COLOURS.reference, dashed,
                        line_width = "$(style.lwReference)pt", mark = "none"},
                    _coords(_qFactor(style) .* ref.q, ref.I))
            ),
            _legend(
                c.refChi2 === nothing ? ref.name :
                string(ref.name, "  (", c.refChi2, ")"),
            ),
        ],
        _mapPlot(
            c, style,
            c.chi2 === nothing ? "BAYSOL MAP" :
            string("BAYSOL MAP  χ² = ", @sprintf("%.4g", c.chi2)),
        ),
    )
    return _axis(
        _axisOptions(style; ylabel = raw"$I(q)$", height = style.sizeCm[2],
            log = true, ylim = c.ylim, xlim = _xlim(c.q)),
        plots, style)
end

"""
Write `td`, the LaTeX document of a figure, as `<stem>.tex`. It needs no LaTeX engine: only
compiling does, and a failed compile is a warning.

# Returns
- The path.
"""
function _writeTex(td, stem::AbstractString)
    mkpath(dirname(stem))
    # `latex_engine` is given although a `.tex` file needs no LaTeX. Its default,
    # `PGFPlotsX.latexengine()`, is evaluated on every call and throws when no LaTeX is
    # installed, which would make writing a figure's source fail without TeX.
    PGF.save(stem * ".tex", td; latex_engine = PGF.PDFLATEX)
    return stem * ".tex"
end

"""
The `PGFPlotsX` engine of each LaTeX compiler that a `latexCompiler` path may name (by its
file name without the extension).
"""
const _LATEX_ENGINES = (
    lualatex = PGF.LUALATEX, xelatex = PGF.XELATEX, pdflatex = PGF.PDFLATEX,
)

"""
The `PGFPlotsX.save` keywords that pick the LaTeX engine. With a `compiler` (the path of
`lualatex`, `xelatex` or `pdflatex`), that one and nothing else: a path that is set is never
replaced by another compiler. Without one, as for a font: with a font, `lualatex` or else
`xelatex` (the fonts are `fontspec` fonts, which `pdflatex` cannot load). Without a font,
nothing, and PGFPlotsX uses the first engine it finds.

# Exceptions
- `ErrorException` if `compiler` is not a file or not named for one of the three engines,
    or a font is given and the compiler is `pdflatex`; if there is a font and no compiler
    and neither `lualatex` nor `xelatex` is installed, or LuaLaTeX cannot find the font.
"""
function _engineKwargs(font, compiler::AbstractString = "")
    names = _fontNames(font)
    if !isempty(compiler)
        isfile(compiler) || error("the LaTeX compiler $compiler is not a file")
        key = Symbol(lowercase(first(splitext(basename(compiler)))))
        haskey(_LATEX_ENGINES, key) ||
            error("the LaTeX compiler must be lualatex, xelatex or pdflatex, got $compiler")
        names !== nothing && key === :pdflatex &&
            error("a font needs lualatex or xelatex, not $compiler")
        return (; latex_engine = _LATEX_ENGINES[key])
    end
    names === nothing && return (;)
    if Platform.which("lualatex") !== nothing
        if Platform.which("luaotfload-tool") !== nothing
            for n in names
                n === nothing || fontAvailable(n) ||
                    error(
                        "the font \"$n\" is not available to LuaLaTeX " *
                        "(`bysl plots fonts \"$n\"` checks a name, " *
                        "`bysl plots fonts --list` lists them; " *
                        "font = nothing uses the LaTeX default)",
                    )
            end
        end
        return (; latex_engine = PGF.LUALATEX)
    end
    Platform.which("xelatex") !== nothing && return (; latex_engine = PGF.XELATEX)
    error(
        "a font needs lualatex or xelatex, and neither is installed " *
        "(use font = nothing for the LaTeX default font)",
    )
end

"""
The keywords of `PGFPlotsX.save` for one output `fmt`: the engine of
[`_engineKwargs`](@ref), and for `:png` the `dpi` (a PDF and an SVG have none).
"""
_saveKwargs(fmt::Symbol, font, compiler, dpi) =
    fmt === :png ? (; _engineKwargs(font, compiler)..., dpi = Int(dpi)) :
    _engineKwargs(font, compiler)

"""
Run LaTeX on `td` for each of `formats` (`:pdf`, `:png`, `:svg`), writing
`<stem>.<format>`, with `font` and `compiler` picking the engine ([`_engineKwargs`](@ref))
that can load it; the `:png` is made at `dpi`. A failed run (no engine installed, a LaTeX
error) is a warning, not an error: the other outputs stay and the run goes on.

# Returns
- The paths written.
"""
function _compileTex(
    td, stem::AbstractString, formats, font = nothing, compiler = "", dpi = FIGURES_DPI,
)
    mkpath(dirname(stem))
    written = String[]
    # the compiler's own folder first on the PATH, so PGFPlotsX runs that one
    pathEnv =
        isempty(compiler) ? ENV["PATH"] :
        string(dirname(abspath(compiler)), Platform.PATH_SEP, ENV["PATH"])
    for fmt in formats
        path = string(stem, ".", fmt)
        try
            withenv("PATH" => pathEnv) do
                PGF.save(path, td; _saveKwargs(fmt, font, compiler, dpi)...)
            end
            push!(written, path)
        catch e
            @warn "LaTeX did not produce $path" exception = e
        end
    end
    return written
end
