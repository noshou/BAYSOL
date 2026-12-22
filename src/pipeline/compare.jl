# SPDX-License-Identifier: GPL-3.0-or-later

# compareResults: ONE figure for a whole run. It shows the measured curve with its error
# bars, the fitted (MAP) curve of every model and the reference curves, plus a table of the
# same curves. As in `results`, the figure's data is prepared once without a plotting
# library (`_compareData`) and drawn three ways: a terminal plot (UnicodePlots), a pgfplots
# `.tex` (compiled only on request), and the `_compare.tsv` table. The reader for the
# reference curves a project keeps in its `reference-fit/` folder is here too.

# ---------------------------------------------------------------------------
#                    reading the reference curves of a project
# ---------------------------------------------------------------------------

"""
The extensions a file in a project's `reference-fit/` folder may have (any case). A
reference curve is a text file of two or three numeric columns.
"""
const REFERENCE_EXTENSIONS = (".tsv", ".dat", ".txt")

"""
The reference curve in the text file `path`: two or three numeric columns (q, I, and an
optional σ, read but not used), separated by white space, tabs, commas or semicolons.
Blank lines and everything from a `#` to the end of a line are skipped, as are text lines
before the first row of numbers (a header). The curve is named by the file's stem.
`qScale` multiplies q (0.1 turns nm⁻¹ into Å⁻¹).

# Returns
- The [`Reference`](@ref). Points that cannot be drawn on log axes are dropped, as
    `Reference` does.

# Exceptions
- `ArgumentError` naming the file (and the line) for a line that is not text of two or
    three numbers once the data has begun, a file without a numeric row, or one with no
    usable point.
- `SystemError` if the file cannot be read.
"""
function _readReference(path::AbstractString; qScale::Real = 1.0)
    file = basename(path)
    q, I = Float64[], Float64[]
    for (n, raw) in enumerate(eachline(path))
        line = strip(first(split(raw, '#'; limit = 2)))
        isempty(line) && continue
        cells = split(line, r"[\s,;]+"; keepempty = false)
        vals = tryparse.(Float64, cells)
        if any(isnothing, vals)
            isempty(q) && continue                  # a header before the first numbers
            throw(ArgumentError("$file line $n: a cell is not a number"))
        end
        length(vals) in (2, 3) ||
            throw(
                ArgumentError(
                    "$file line $n: expected 2 or 3 columns, found $(length(vals))",
                ),
            )
        push!(q, qScale * vals[1])
        push!(I, vals[2])
    end
    isempty(q) && throw(ArgumentError("$file: no row of numbers"))
    try
        return Reference(splitext(file)[1], q, I)
    catch e
        e isa ArgumentError || rethrow()
        throw(ArgumentError("$file: " * e.msg))
    end
end

"""
The reference curves in the folder `folder` (a project's `reference-fit/`, or a run folder
with `prefix = "reference-fit-"`, which is then left off the names): every file whose name
starts with `prefix` and has one of the [`REFERENCE_EXTENSIONS`](@ref), in name order,
read by `_readReference`. A taken stem (`a.tsv` and `a.dat`) gets `-2`, `-3`, … so every
curve has its own name. A file that cannot be read is skipped and described in the returned
problems. It never stops the others.

# Returns
- `(references, problems)`: the curves, and one line of text for each file that was
    skipped, naming the file. A missing folder holds no curves and no problems.

# Exceptions
- None.
"""
function _readReferences(
    folder::AbstractString; qScale::Real = 1.0, prefix::AbstractString = "",
)
    refs = Reference[]
    problems = String[]
    isdir(folder) || return refs, problems
    used = Set{String}()
    for f in sort(readdir(folder))
        startswith(f, prefix) && lowercase(splitext(f)[2]) in REFERENCE_EXTENSIONS ||
            continue
        path = joinpath(folder, f)
        isfile(path) || continue
        try
            ref = _readReference(path; qScale)
            base = ref.name
            startswith(base, prefix) && (base = base[(length(prefix)+1):end])
            name, k = base, 1
            while name in used
                k += 1
                name = string(base, "-", k)
            end
            push!(used, name)
            push!(refs, Reference(name, ref.q, ref.I))
        catch e
            e isa InterruptException && rethrow()
            push!(
                problems,
                "reference $f was skipped: " *
                (e isa ArgumentError ? e.msg : sprint(showerror, e)),
            )
        end
    end
    return refs, problems
end

# ---------------------------------------------------------------------------
#                       the data of the comparison figure
# ---------------------------------------------------------------------------

"""
The UnicodePlots marker standing in for each marker name of `PLOT_MARKER_NAMES` in the
terminal plot: the closest mark UnicodePlots has. The `.tex` uses the pgfplots mark of the
same name.
"""
const _TERMINAL_MARKERS = Dict{Symbol,Symbol}(
    :o => :circle, Symbol("*") => :circle, :square => :rect, Symbol("square*") => :rect,
    :triangle => :utriangle, Symbol("triangle*") => :utriangle, :diamond => :diamond,
    Symbol("diamond*") => :diamond, :pentagon => :pentagon,
    Symbol("pentagon*") => :pentagon, :star => :star5, :x => :x, Symbol("+") => :+,
    :asterisk => :star6, :oplus => :cross, :otimes => :xcross,
)

"""
About how many marks a reference curve carries in the `.tex` figure (`mark repeat` thins a
dense curve to about this many), and the terminal plot thins it the same way. Not a
setting: it keeps a curve of hundreds of points from fusing into a band.
"""
const _COMPARE_MARKS = 14

"The size (pt) of the marks of the reference curves of the `.tex` figure."
const _COMPARE_MARK_SIZE_PT = 1.6

"The entry `k` of `list`, counting from 1 and wrapping around after the last."
_assigned(list, k::Integer) = list[mod1(k, length(list))]

"""
The values `y` at `x`, interpolated linearly onto the points `q`. `missing` for a `q`
outside the range of `x`, and when fewer than two finite points are given. Puts the curves
of the models and references onto the measured q of the comparison table.
"""
function _interpOnto(q::AbstractVector, x::AbstractVector, y::AbstractVector)
    out = Vector{Union{Missing,Float64}}(missing, length(q))
    ok = [isfinite(a) && isfinite(b) for (a, b) in zip(x, y)]
    count(ok) < 2 && return out
    order = sortperm(x[ok])
    xs, ys = x[ok][order], y[ok][order]
    for (i, v) in enumerate(q)
        xs[1] ≤ v ≤ xs[end] || continue
        j = searchsortedlast(xs, v)
        out[i] =
            j == length(xs) ? ys[end] :
            ys[j] + (ys[j+1] - ys[j]) * (v - xs[j]) / (xs[j+1] - xs[j])
    end
    return out
end

"""
The data of the comparison figure, prepared once for all three outputs. `fits` are the
results of [`runModel`](@ref) (each with a MAP curve), `names` their names, `data` the
measured curve `(q, I, σ)`, and `refs` the [`Reference`](@ref)s.

The measured points are as `_curveData` makes them (positive intensities, log-symmetric
error bars, the y-range centred on them). Each model gets its name, its colour (the `k`-th
of `style.colorsCompare`, cycling), the TeX name of that colour, its MAP curve on its own q
grid (`map`, with non-positive values NaN for the log axes; `mapRaw` as it is, for the
table), its reduced χ², and, for a single model only, its bounds band (several bands over
each other are not readable). Each reference gets its marker (the `k`-th of
`style.markersCompare`, cycling).
"""
function _compareData(fits, names, data, refs, style::PlotStyle)
    base = _curveData((nothing, nothing, nothing, nothing), data, style)
    floor_ = minimum(base.I) / 2
    f = _qFactor(style)
    models = map(enumerate(fits)) do (k, r)
        mc = r[3][2]
        band = nothing
        if length(fits) == 1 && r[4] !== nothing
            b = r[4][2]["bounds"]
            band = (
                q = f .* b[:, 1], lo = max.(b[:, 2], floor_),
                hi = max.(b[:, 3], floor_),
            )
        end
        return (;
            name = String(names[k]), color = _assigned(style.colorsCompare, k),
            tex = "bscompare$k", chi2 = _chi2(r),
            map = (q = f .* mc[:, 1], I = map(v -> v > 0 ? v : NaN, mc[:, 2])),
            mapRaw = (q = f .* mc[:, 1], I = mc[:, 2]), band,
        )
    end
    references = [
        (;
            ref = Reference(ref.name, f .* ref.q, ref.I),
            marker = _assigned(style.markersCompare, k),
        ) for (k, ref) in enumerate(refs)
    ]
    return (;
        base.q, base.I, base.σ, base.errLo, base.errHi, base.ylim,
        raw = (f .* data[1], data[2], data[3]), models,
        qUnit = style.qUnit,
        refs = references,
    )
end

# ---------------------------------------------------------------------------
#                                the .tex figure
# ---------------------------------------------------------------------------

"The bounds band of a single model: two invisible curves and the fill between them."
function _compareBand(m, style::PlotStyle)
    m.band === nothing && return Any[]
    lo, hi = "bscmplo", "bscmphi"
    return Any[
        @pgf(
            PGF.Plot({name_path = lo, draw = "none", forget_plot},
                _coords(m.band.q, m.band.lo))
        ),
        @pgf(
            PGF.Plot({name_path = hi, draw = "none", forget_plot},
                _coords(m.band.q, m.band.hi))
        ),
        @pgf(
            PGF.Plot(
                {fill = m.tex, fill_opacity = _opacity(style.colorBand), draw = "none"},
                "fill between [of=$lo and $hi]")
        ),
        _legend("bounds"),
    ]
end

"""
The pgfplots axis of the comparison figure: the bounds band (one model only), the measured
points with their error bars, each reference as a dashed line in the reference colour with
its marker, and the MAP curve of each model in its own colour, on top.
"""
function _compareAxis(c, style::PlotStyle)
    plots = Any[]
    for m in c.models
        append!(plots, _compareBand(m, style))
    end
    append!(plots, _dataPlots(c, style))
    for (k, r) in enumerate(c.refs)
        rep = max(1, length(r.ref.q) ÷ _COMPARE_MARKS)
        phase = clamp(1 + round(Int, (k - 1) * rep / length(c.refs)), 1, rep)
        push!(
            plots,
            @pgf(
                PGF.Plot(
                    {color = _TEX_COLOURS.reference, dashed,
                        line_width = "$(style.lwReference)pt", mark = String(r.marker),
                        mark_size = "$(_COMPARE_MARK_SIZE_PT)pt", mark_repeat = rep,
                        mark_phase = phase, mark_options = "solid"},
                    _coords(r.ref.q, r.ref.I))
            ),
            _legend(r.ref.name),
        )
    end
    for m in c.models
        push!(
            plots,
            @pgf(
                PGF.Plot(
                    {color = m.tex, line_width = "$(style.lwCompare)pt", mark = "none"},
                    _coords(m.map.q, m.map.I))
            ),
            _legend(m.name * " (MAP)"),
        )
    end
    return _axis(
        _axisOptions(style; ylabel = raw"$I(q)$", height = style.sizeCm[2],
            log = true, ylim = c.ylim, xlim = _xlim(c.q)),
        plots, style)
end

"""
The standalone document of the comparison figure: the figure's document
([`_texDocument`](@ref)), with each model's colour defined in the preamble.
"""
function _compareDocument(c, style::PlotStyle)
    td = _texDocument(_compareAxis(c, style), style)
    for m in c.models
        r, g, b, _ = _rgba(m.color)
        PGF.push_preamble!(td, "\\definecolor{$(m.tex)}{RGB}{$r,$g,$b}")
    end
    return td
end

# ---------------------------------------------------------------------------
#                              the terminal plot
# ---------------------------------------------------------------------------

"""
The comparison plot in the terminal: the data, each reference (a thin line with its
marker), and each model's MAP curve in its colour, as log₁₀ q against log₁₀ I(q). The
bounds band is in the `.tex` only. References share one colour, so the terminal tells them
apart by marker.
"""
function _previewCompare(c, style::PlotStyle)
    lg = log10
    p = UnicodePlots.scatterplot(lg.(c.q), lg.(c.I); name = "data",
        color = _rgb(style.colorPosterior), xlabel = "log₁₀ q   (q in $(style.qUnit))",
        ylabel = "log₁₀ I(q)", title = "comparison", _termKw(style)...)
    for r in c.refs
        idx = unique(round.(Int, range(1, length(r.ref.q); length = _COMPARE_MARKS)))
        UnicodePlots.scatterplot!(p, lg.(r.ref.q[idx]), lg.(r.ref.I[idx]);
            name = r.ref.name, color = _rgb(style.colorReference),
            marker = _TERMINAL_MARKERS[r.marker])
    end
    for m in c.models
        ok = .!isnan.(m.map.I)
        label =
            m.chi2 === nothing ? m.name :
            string(m.name, "   χ² = ",
                @sprintf("%.4g", m.chi2))
        UnicodePlots.lineplot!(p, lg.(m.map.q[ok]), lg.(m.map.I[ok]); name = label,
            color = _rgb(m.color))
    end
    return p
end

# ---------------------------------------------------------------------------
#                                 the workbook
# ---------------------------------------------------------------------------

"""
The table of `<name>_compare.tsv`, as `(header, columns)`: `q (A^-1)` (`q (nm^-1)` for
`qUnit` `nm⁻¹`), `I_measured (a.u.)` and `sigma (a.u.)` of the measured curve as given,
then a column `fit_<model> (a.u.)` for each model (its MAP curve) and `ref_<name> (a.u.)`
for each reference. The curves are interpolated linearly onto the measured q: empty
outside the curve's own range, and exact where the curve is on the measured q.
"""
function _compareTable(c)
    q, I, σ = c.raw
    qHeader = c.qUnit == "nm⁻¹" ? "q (nm^-1)" : "q (A^-1)"
    header = [qHeader, "I_measured (a.u.)", "sigma (a.u.)"]
    cols = Any[q, I, σ]
    for m in c.models
        push!(header, "fit_$(m.name) (a.u.)")
        push!(cols, _interpOnto(q, m.mapRaw.q, m.mapRaw.I))
    end
    for r in c.refs
        push!(header, "ref_$(r.ref.name) (a.u.)")
        push!(cols, _interpOnto(q, r.ref.q, r.ref.I))
    end
    return header, cols
end

"""
Writes the comparison table `(header, cols)` as a tab-separated text file: a header line,
then a row per point of the measured curve. An empty cell where a curve does not reach.
Numbers are rounded to `sigfigs` significant figures, as in the workbooks. The file is
written beside its final name, then renamed.

# Returns
- `path`.
"""
function _writeTsv(path::AbstractString, header, cols; sigfigs::Integer = TABLE_SIGFIGS)
    mkpath(dirname(path))
    tmp = path * ".part"
    n = maximum(length, cols; init = 0)
    open(tmp, "w") do io
        println(io, join(header, '\t'))
        for i in 1:n
            cells = map(cols) do c
                x = i <= length(c) ? _cell(c[i], sigfigs) : missing
                ismissing(x) ? "" : string(x)
            end
            println(io, join(cells, '\t'))
        end
    end
    mv(tmp, path; force = true)
    return String(path)
end

# ---------------------------------------------------------------------------
#                              compareResults
# ---------------------------------------------------------------------------

"""
    compareResults(fits, data; names, references, dir, name, style, font, preview, io,
        tex, compile, formats, dpi, tableSigfigs, plotTuiSizes, tuiDir) -> Vector{String}

The combined comparison of a run: ONE figure for the results of several models of the
same measured curve. It shows the measured points with their error bars, the fitted (MAP)
curve of every model in the colours of `style.colorsCompare` (the first model takes the
first colour, and so on, cycling), and every [`Reference`](@ref) (the depositor's fit,
CRYSOL, FoXS, …) as a dashed line in the reference colour, with the marker of
`style.markersCompare` given by its place in `references` (cycling). With a single model
the posterior bounds band of the single-model figure is drawn too. With several, the bands
would hide each other, so they are left out. Log axes, as in the other I(q) figures.
`runProject` calls it after the last model of a run when the setting `PLOT_COMPARE` is on,
into the run's `compare/` folder.

Three outputs, as from [`results`](@ref): the figure in the terminal (printed to `io`,
`preview = true`), the pgfplots `<name>_compare.tex` in `dir/plots/` (`tex = true`; LaTeX
runs only with `compile = true`, to the `formats`, and a failed run is a warning), and the
table `dir/<name>_compare.tsv` of the same curves. The table is always written,
tab-separated (it compresses, unlike a workbook): `q`, the measured `I` and `sigma`, then a
column for each model's fit and one for each reference, each interpolated onto the measured
q. A cell is empty where a curve does not reach, and exact where the curve is on that grid.
The figure's colours, markers and line styles come from the settings (`PLOT_COMPARE_*`).

# Arguments
- `fits`: the results of [`runModel`](@ref), one per model, all of the SAME measured curve.
    A result without a MAP curve (every draw diverged) has nothing to draw: it is skipped
    with a warning.
- `data`: the measured curve `(q, I, σ)` (q in Å⁻¹) that every fit was made from; the
    figure shows these points, not each model's own binned curve.
- `names`: the model names (`model1`, `model2`, … by default). They label the legend and
    the columns, and must differ.
- `references`: [`Reference`](@ref)s, a vector or a single one.
- `dir`, `name`: the output folder (created if missing) and the first part of the file
    names (`<name>_compare`).
- `style`, `font`: a [`PlotStyle`](@ref) and the font, as for [`results`](@ref).
- `preview`, `io`, `tex`, `compile`, `formats`, `dpi`: as for [`results`](@ref).
- `tableSigfigs`: significant figures of each number in the table (17 keeps every bit of
    a `Float64`; at least 1).
- `plotTuiSizes`, `tuiDir`: as for [`results`](@ref). With a `tuiDir`, the terminal plot
    is also drawn at each size of `plotTuiSizes` and written there as
    `plots_<width>x<height>.txt`.

# Returns
- The paths of the files written: the `.tex`, what was compiled from it, the workbook and
    the terminal plots of `tuiDir`.

# Exceptions
- `ArgumentError` if `fits` is empty or none has a MAP curve, `names` has another length
    than `fits` or repeats a name, `data` has no positive intensity or its three vectors
    differ in length, the `style` holds a value that cannot be drawn, `formats` holds
    anything but `:pdf`, `:png` and `:svg`, or `font` is not `nothing`, a font name or a
    pair of names.
- [`InvalidSettingsError`](@ref) if `tableSigfigs` is not a whole number
    of at least 1, `dpi` is not a whole number inside `FIGURES_DPI_RANGE`
    or `plotTuiSizes` is not a valid `PLOT_TUI_SIZES`.
"""
function compareResults(
    fits::AbstractVector, data::Tuple;
    names::AbstractVector{<:AbstractString} = ["model$k" for k in eachindex(fits)],
    references::Union{Reference,AbstractVector{Reference}} = Reference[],
    dir::AbstractString = pwd(),
    name::AbstractString = "res",
    style::PlotStyle = PlotStyle(),
    font = style.font,
    preview::Bool = true,
    io::IO = stdout,
    tex::Bool = FIGURES_WRITE_TEX,
    compile::Bool = FIGURES_COMPILE,
    formats = FIGURES_FORMATS,
    dpi::Integer = FIGURES_DPI,
    tableSigfigs::Integer = TABLE_SIGFIGS,
    plotTuiSizes = PLOT_TUI_SIZES,
    tuiDir::Union{Nothing,AbstractString} = nothing,
)::Vector{String}
    q, I, σ = data
    _checkStyle(style)
    checked = _checkedKeywords(:results, (; tableSigfigs, dpi, plotTuiSizes))
    tableSigfigs, dpi, plotTuiSizes =
        checked.tableSigfigs, checked.dpi, checked.plotTuiSizes
    _need(
        all(f -> f in (:pdf, :png, :svg), formats),
        "formats may hold :pdf, :png and :svg",
    )
    length(q) == length(I) == length(σ) ||
        throw(ArgumentError("data: q, I and σ must have the same length"))
    _need(!isempty(fits), "compareResults needs at least one fit")
    _need(length(names) == length(fits), "names must have one name for each fit")
    _need(allunique(names), "the model names must differ")
    refs = references isa Reference ? [references] : collect(references)
    _fontNames(font)                               # a bad font fails before any work
    style = font == style.font ? style : _withFont(style, font)
    hasMap = [r[3] !== nothing for r in fits]
    for k in findall(!, hasMap)
        @warn "compareResults: model $(names[k]) has no MAP curve and is left out"
    end
    _need(any(hasMap), "no fit has a MAP curve to draw")
    c = _compareData(fits[hasMap], names[hasMap], data, refs, style)
    mkpath(dir)
    written = String[]
    stem = joinpath(dir, PLOT_SUBDIR, name * "_compare")
    preview && (println(io, _previewCompare(c, style)); println(io))
    td = nothing
    if tex || compile
        td = _compareDocument(c, style)
        tex && push!(written, _writeTex(td, stem))
    end
    compile && append!(written, _compileTex(td, stem, formats, style.font, "", dpi))
    table = joinpath(dir, name * "_compare.tsv")
    push!(written, _writeTsv(table, _compareTable(c)...; sigfigs = tableSigfigs))
    if tuiDir !== nothing
        texts = map(plotTuiSizes) do (W, H)
            buf = IOBuffer()
            text = _textOfSize(W, H) do w, h, bins
                sprint(print, _previewCompare(c, _terminalStyle(style, w, h, bins)))
            end
            println(buf, text)
            println(buf)
            buf
        end
        append!(written, _writeTuiTexts(tuiDir, plotTuiSizes, texts))
    end
    return written
end
