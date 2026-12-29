# SPDX-License-Identifier: GPL-3.0-or-later

# Exercises src/pipeline/results/ (`results`, `PlotStyle`, `Reference`
# and the data every figure is drawn from) and the plot stages in the timing
# table. The result of a fit is a synthetic stand-in with the fields the
# plots read, so no sampling runs; LaTeX is never run (`compile = false`).
include(joinpath(@__DIR__, "..", "testsetup.jl"))

using Random
using StaticArrays: SVector
using BAYSOL.Runtime: StageLog, tick, stageSeconds
using BAYSOL.Pipeline: results, PlotStyle, Reference, _curveData, _residualData,
    _histogramData, _rgba, _logTicks, _linearTicks, _tickLabels,
    _fittingTicks, _sheetNames,
    PLOT_COLOUR_MAP,
    PLOT_HIST_BINS,
    PLOT_HIST_PARAMS

# a result with the shape `runModel` returns: (fit, divergence rate, (MAP params, MAP
# curve), (quantile params, curves)); `withMap = false` is the all-draws-diverged case
function syntheticResult(; nDraws = 300, withMap = true, seed = 1)
    rng = Xoshiro(seed)
    q = collect(range(0.02, 0.4; length = 30))
    iTrue = 1000 .* exp.(-(q .* 25) .^ 2 ./ 3) .+ 5
    σ = 0.03 .* iTrue
    I = iTrue .+ σ .* randn(rng, length(q))
    samples = [
        SVector(0.335 + 0.003randn(rng), 1.0 + 0.3randn(rng), 0.5 + 0.2randn(rng),
            -1 + 0.5randn(rng)) for _ in 1:nDraws
    ]
    stats = [
        (; numerical_error = i % 50 == 0, acceptance_rate = 0.9, tree_depth = 3,
            step_size = 0.5,
            n_steps = 7, hamiltonian_energy = randn(rng)) for i in 1:nDraws
    ]
    diagnostics = BAYSOL.Inference.ChainDiagnostics(3, zeros(3), fill(true, 3),
        fill("ok", 3), [1.001], [1000.0], [800.0], 0.0, ones(Int, 3), [1.0], [850.0],
        [0.02], false, 300, NaN, false, 0, BAYSOL.Inference.OptimumReport[])
    log = StageLog()
    fit = (; samples, stats, scale = 1 .+ 0.01randn(rng, nDraws),
        bkgrndCorr = 0.1 .+ 0.01randn(rng, nDraws), c1 = 1 .+ 0.02randn(rng, nDraws),
        chisqRed = 1 .+ 0.1rand(rng, nDraws),
        chain = repeat(1:3, inner = nDraws ÷ 3),
        iteration = repeat(1:(nDraws÷3), 3), timing = log, diagnostics)
    mapp = Dict("logDensity" => 1.0, "slvntEDns" => 0.335, "deltaRho1" => 1.0,
        "deltaRho2" => 0.5, "deltaRho3" => -1.0, "scale" => 1.0,
        "bkgrndCorr" => 0.1,
        "exclVolCorr" => 1.0, "chisqRed" => 1.1,
        "zSlvntEDns" => 0.1, "zDeltaRho1" => 0.2, "zDeltaRho2" => -0.3,
        "zDeltaRho3" => 0.4)
    qparams = Dict{String,Any}(
        k => Dict("quantiles" => (v - 0.1, v + 0.1),
            "z" => (-1.0, 1.0)) for (k, v) in mapp if !startswith(k, "z_"))
    curves = Dict("quantiles" => hcat(q, iTrue .* 0.99, iTrue .* 1.03))
    result = (fit, 0.0, withMap ? (mapp, hcat(q, iTrue .* 1.01)) : nothing,
        withMap ? (qparams, curves) : nothing)
    return result, (q, I, σ), iTrue
end

# a real, tiny fit (16 atoms, 40 iterations) for what needs the whole report; built once
const _REAL = Ref{Any}(nothing)
function realResult()
    _REAL[] === nothing || return _REAL[]
    dir = mktempdir()
    path = joinpath(dir, "helix.pdb")
    open(path, "w") do io
        names, elems = ("N", "CA", "C", "O"), ("N", "C", "C", "O")
        for i in 0:15
            res, k = divrem(i, 4)
            x, y, z = 1.6 * cos(0.85 * i), 1.6 * sin(0.85 * i), 0.55 * i
            println(
                io,
                rpad(
                    string("ATOM  ", lpad(i + 1, 5), " ", rpad(names[k+1], 4),
                        " ALA A", lpad(res + 1, 4), "    ",
                        lpad(string(round(x; digits = 3)), 8),
                        lpad(string(round(y; digits = 3)), 8),
                        lpad(string(round(z; digits = 3)), 8),
                        "  1.00  0.00          ", lpad(elems[k+1], 2)), 80),
            )
        end
        println(io, "END")
    end
    q = collect(range(0.02, 0.30; length = 60))
    I = 100 .* exp.(-(q .* 6) .^ 2 ./ 3) .+ 0.5
    solutes = BAYSOL.BulkElectronDensity.Solute[BAYSOL.BulkElectronDensity.NonBiological(
        0.15, 0.001, "sodium chloride")]
    seed = BAYSOL.seedModel(BAYSOL.MolecularStructure.LocalPathSource(path), 9000.0, q, I,
        0.02 .* I, 7.0, 0.1, solutes; addHydrogens = false)
    result = redirect_stdout(devnull) do
        BAYSOL.runModel(seed, 40, 20; retry = false)
    end
    rm(dir; recursive = true, force = true)
    _REAL[] = (result, seed)
    return _REAL[]
end

@testset "Plot" begin
    @testset "PlotStyle: defaults are the module constants, every one overridable" begin
        @test PlotStyle().colorMap == PLOT_COLOUR_MAP
        @test PlotStyle().histBins == PLOT_HIST_BINS
        s = PlotStyle(; colorMap = "blue", histBins = 10, lwMap = 3)
        @test s.colorMap == "blue" && s.histBins == 10 && s.lwMap == 3.0
        @test PlotStyle().font == BAYSOL.Pipeline.PLOT_FONT
        @test PlotStyle().font == ("TeX Gyre PagellaX", "TeX Gyre Pagella Math")
        @test PlotStyle().font == (BAYSOL.Pipeline.PLOT_TEXT_FONT,
            BAYSOL.Pipeline.PLOT_MATH_FONT)
    end

    @testset "colours: names, hex strings and (colour, opacity) tuples" begin
        @test _rgba(:crimson) == (220, 20, 60, 1.0)
        @test _rgba("#0000ff") == (0, 0, 255, 1.0)
        @test _rgba((:darkorange, 0.15)) == (255, 140, 0, 0.15)
        @test_throws Exception _rgba("not a colour")
    end

    @testset "Reference: unusable points are dropped" begin
        r = Reference("CRYSOL", [0.0, 0.1, 0.2, 0.5, NaN], [1.0, 2.0, -1.0, 3.0, 4.0];
            qMax = 0.4)
        @test r.q == [0.1] && r.I == [2.0]
        @test r.name == "CRYSOL"
        @test_throws ArgumentError Reference("x", [0.1, 0.2], [1.0])
        @test_throws ArgumentError Reference("x", [0.1], [-1.0])
    end

    @testset "_curveData: positive points, log-symmetric error bars, floored band" begin
        result, (q, I, σ), iTrue = syntheticResult()
        I[3] = -1.0                                  # not drawable on a log axis
        c = _curveData(result, (q, I, σ), PlotStyle())
        @test length(c.q) == length(q) - 1 && all(c.I .> 0)
        @test all(c.errLo .< c.I .< c.errHi) && all(c.errLo .> 0)
        @test all(@. abs(sqrt(c.errLo * c.errHi) / c.I - 1) < 1e-12)  # centred in log
        @test c.ylim == (minimum(c.I) * 0.7, maximum(c.I) * 1.3)
        @test all(c.quant.lo .≥ minimum(c.I) / 2)
        @test !hasproperty(c, :band)                  # the I(q) figure has no band
        @test c.map !== nothing && all(c.map.I .> 0)
        # a non-positive model value is a gap, not an error
        result2, data2, _ = syntheticResult()
        result2[3][2][5, 2] = -3.0
        @test isnan(_curveData(result2, data2, PlotStyle()).map.I[5])
        # no MAP, no quantiles
        none, d, _ = syntheticResult(withMap = false)
        cn = _curveData(none, d, PlotStyle())
        @test cn.map === nothing && cn.quant === nothing
        @test _residualData(none, d, PlotStyle()) === nothing
        @test_throws ArgumentError _curveData(result, (q, -abs.(I), σ), PlotStyle())
    end

    @testset "_residualData: data minus MAP, quantiles minus MAP" begin
        result, (q, I, σ), iTrue = syntheticResult()
        r = _residualData(result, (q, I, σ), PlotStyle())
        @test r.resid ≈ I .- 1.01 .* iTrue
        @test r.quant.lo ≈ 0.99 .* iTrue .- 1.01 .* iTrue
        @test r.quant.hi ≈ 1.03 .* iTrue .- 1.01 .* iTrue
        @test !hasproperty(r, :band)
        lo, hi = extrema(r.resid)
        @test r.ylim[1] ≈ lo - 0.3 * (hi - lo) && r.ylim[2] ≈ hi + 0.3 * (hi - lo)
    end

    @testset "_histogramData: every non-divergent draw is counted once" begin
        result, data, _ = syntheticResult(nDraws = 300)
        hs = _histogramData(result, PlotStyle())
        @test length(hs) == length(PLOT_HIST_PARAMS)
        nOk = count(s -> !s.numerical_error, result[1].stats)
        for h in hs
            @test sum(h.counts) == nOk
            @test length(h.edges) == PLOT_HIST_BINS + 1 && issorted(h.edges)
        end
        @test hs[1].label == "ρₑ" && hs[1].mapValue == 0.335
        @test _histogramData(result, PlotStyle(; histBins = 7))[1].counts |> length == 7
        # a parameter with a single value still gets bins
        constFit = merge(result[1], (; c1 = fill(1.0, 300)))
        hc = _histogramData((constFit, result[2:end]...), PlotStyle())
        @test sum(hc[end].counts) == nOk && issorted(hc[end].edges)
    end

    @testset "_logTicks: round values inside the range" begin
        t = _logTicks(0.0185, 0.432)
        @test t ≈ [0.02, 0.03, 0.05, 0.1, 0.2, 0.3]
        @test all(0.0185 .≤ t .≤ 0.432)
        @test length(_logTicks(1.0, 1.9)) ≥ 2           # a narrow range falls back
    end

    @testset "_linearTicks: round values whose labels tell them apart" begin
        # a narrow range far from zero needs more digits than three
        ticks, labels = _linearTicks(0.3399, 0.3424, 5)
        @test length(ticks) ≥ 3 && allunique(labels)
        @test all(startswith("\$0.34"), labels)
        # a parameter of the size of 1e-6 is not a column of zeros
        ticks, labels = _linearTicks(1.17e-6, 1.49e-6, 5)
        @test length(ticks) ≥ 3 && allunique(labels)
        @test all(l -> occursin("\\times10^{-6}", l), labels)
        # negative values, whole steps, zero and a constant
        @test _tickLabels([-11.2], 0.2) == ["\$-11.2\$"]
        @test _tickLabels([0.3, 0.32, 0.34], 0.02) == ["\$0.30\$", "\$0.32\$", "\$0.34\$"]
        @test _tickLabels([0.0, 2.0, 12.0], 2.0) == ["\$0\$", "\$2\$", "\$12\$"]
        # far from 1: one exponent for the whole axis, one number of decimals
        @test _tickLabels([6e-6, 8e-6, 1e-5], 2e-6) ==
              ["\$0.6\\times10^{-5}\$", "\$0.8\\times10^{-5}\$", "\$1.0\\times10^{-5}\$"]
        @test _linearTicks(1.0, 1.0, 5) == (Float64[], String[])
        # the ticks lie inside the range and are evenly spaced
        ticks, _ = _linearTicks(-11.4, -9.7, 5)
        @test all(-11.4 .≤ ticks .≤ -9.7) &&
              length(unique(round.(diff(ticks); digits = 9))) == 1
    end

    @testset "_fittingTicks: long labels get fewer ticks" begin
        short, _ = _fittingTicks(0.30, 0.40, 10.0)
        long_, labels = _fittingTicks(5.9e-6, 1.15e-5, 10.0)
        @test length(short) ≥ length(long_) ≥ 3
        @test allunique(labels)
        # a narrow axis gets no more ticks than a wide one
        @test length(first(_fittingTicks(5.9e-6, 1.15e-5, 4.0))) ≤ length(long_)
    end

    @testset "results: files, names and the workbook" begin
        result, data, iTrue = syntheticResult()
        q = data[1]
        XLSX = BAYSOL.Pipeline.XLSX
        mktempdir() do dir
            files = results(result, data; dir, name = "res_x", preview = false,
                io = IOBuffer(), refChi2 = "CRYSOL 1.37",
                references = Reference("CRYSOL fit1", q, iTrue .* 1.02))
            names = basename.(files)
            # the layout: .tex in plots/, the numbers in one workbook; the two logs
            logs = [basename(dir) * ".LOG", "statistics-" * basename(dir) * ".LOG"]
            @test sort(readdir(dir)) == sort(["plots", "res_x.xlsx", logs...])
            texFiles = ["res_x.tex", "res_x_residuals.tex", "res_x_comparison.tex",
                ["res_x_hist_$(h[4]).tex" for h in PLOT_HIST_PARAMS]...]
            for f in texFiles
                @test f in names && isfile(joinpath(dir, "plots", f))
            end
            @test "res_x.xlsx" in names
            @test sort(readdir(joinpath(dir, "plots"))) == sort(texFiles)
            @test !any(endswith(".pdf"), names)             # LaTeX is not run by default
            @test !any(endswith(".tsv"), names)             # the numbers: the workbook only
            tex = read(joinpath(dir, "plots", "res_x.tex"), String)
            @test occursin("\\begin{axis}", tex) &&
                  occursin("\\definecolor{bsmap}{RGB}{220,20,60}", tex)
            # the I(q) figure: data and the MAP curve only, no band, no quantile curves
            @test !occursin("fill between", tex) && !occursin("densely dotted", tex)
            @test !occursin("bounds", tex) && !occursin("quantiles", tex)
            # the residuals figure: one shade between the quantile curves, no dotted curves
            rtex = read(joinpath(dir, "plots", "res_x_residuals.tex"), String)
            @test occursin("name path={bslo}", rtex) && occursin("fill between", rtex)
            @test occursin("posterior quantiles", rtex) && !occursin("bounds", rtex)
            @test !occursin("densely dotted", rtex)
            # the error bars ride on an invisible plot: `only marks` would leave a pale
            # default-sized marker on every point
            @test occursin("draw={none}", tex) && !occursin("only marks, mark={none}", tex)
            @test occursin("error bars/error bar style={color=bserrorbar", tex)
            comparison = read(joinpath(dir, "plots", "res_x_comparison.tex"), String)
            @test occursin("CRYSOL fit1", comparison)
            # the legend carries the reference's chi2 text and the MAP curve's own chi2
            @test occursin("(CRYSOL 1.37)", comparison)
            @test occursin(r"BAYSOL MAP\s+χ² = ", comparison)
            # the workbook's sheets
            xf = XLSX.readxlsx(joinpath(dir, "res_x.xlsx"))
            sheets = XLSX.sheetnames(xf)
            for s in ("run", "map", "quantiles2sigma", "stdevFromPrior",
                "ref_CRYSOL_fit1", "data", "model", "residuals", "draws",
                ["hist_$(h[4])" for h in PLOT_HIST_PARAMS]...)
                @test s in sheets
            end
            @test !("hist" in sheets)                       # one sheet for each histogram
            d = xf["data"][:]
            @test string.(d[1, :]) == ["q", "I", "sigma"] && size(d, 1) == length(q) + 1
            @test string.(xf["model"][:][1, :]) ==
                  ["q", "I_map", "quantileLo", "quantileHi"]
            # a histogram's sheet: its bins and counts, which add up to the non-divergent
            # draws
            h = xf["hist_rhoE"][:]
            @test string.(h[1, :]) == ["binLo", "binHi", "count"] &&
                  size(h, 1) == 1 + PLOT_HIST_BINS
            nOk = count(s -> !s.numerical_error, result[1].stats)
            @test sum(h[2:end, 3]) == nOk
            dr = xf["draws"][:]
            # one tidy table: chain, draw, the parameters, the derived quantities, the
            # sampler's flags (those this stand-in's statistics carry), units in the header
            hdr = string.(dr[1, :])
            @test size(dr, 1) == 301
            @test hdr == ["chain", "draw", "rhoE (e-/A^3)", "deltaRho1 (0.03 e-/A^3)",
                "deltaRho2 (0.03 e-/A^3)", "deltaRho3 (0.03 e-/A^3)", "scale",
                "bkgrndCorr (a.u.)", "exclVolCorr (c1)", "chi2FitGrid", "divergent",
                "treeDepth", "nSteps", "stepSize", "acceptanceRate"]
            # three chains of 100: `draw` counts from 1 within each
            @test dr[2:end, 1] == repeat(1:3, inner = 100) &&
                  dr[2:end, 2] == repeat(1:100, 3)
            # every 50th diverged
            @test count(==(1), dr[2:end, findfirst(==("divergent"), hdr)]) == 6
            # nothing is recomputed: the columns are the fit's own, to the table's digits
            fit = result[1]
            @test dr[2:end, 3] == getindex.(fit.samples, 1) &&
                  dr[2:end, 7] == fit.scale && dr[2:end, 10] == fit.chisqRed
            @test dr[2:end, findfirst(==("treeDepth"), hdr)] == fill(3, 300)
        end
    end

    @testset "results: a file per reference; the style reaches the .tex" begin
        result, data, iTrue = syntheticResult()
        q = data[1]
        mktempdir() do dir
            files = results(result, data; dir, preview = false,
                style = PlotStyle(;
                    colorMap = "#0000ff",
                    font = ("Some Text Font", "Some Math Font"),
                ),
                references = [
                    Reference("CRYSOL fit1", q, iTrue),
                    Reference("Fo/XS", q, iTrue),
                ],
            )
            names = basename.(files)
            @test "res_comparison_CRYSOL_fit1.tex" in names &&
                  "res_comparison_Fo_XS.tex" in names
            @test !("res_comparison.tex" in names)
            @test count(endswith(".xlsx"), names) == 1
            tex = read(joinpath(dir, "plots", "res.tex"), String)
            @test occursin("\\definecolor{bsmap}{RGB}{0,0,255}", tex)
            @test occursin("\\setmainfont{Some Text Font}", tex)
            @test occursin("\\setmathfont{Some Math Font}", tex)
        end
        mktempdir() do dir                                # tex = false: the workbook only
            files =
                results(
                    result,
                    data;
                    dir,
                    preview = false,
                    tex = false,
                )
            @test basename.(files)[1] == "res.xlsx" && length(files) == 3
            @test sort(readdir(dir)) ==
                  sort(["res.xlsx", basename(dir) * ".LOG",
                "statistics-" * basename(dir) * ".LOG"])
        end
    end

    @testset "results: the terminal preview" begin
        result, data, iTrue = syntheticResult()
        mktempdir() do dir
            io = IOBuffer()
            results(result, data; dir, io, tex = false,
                references = Reference("CRYSOL", data[1], iTrue))
            out = String(take!(io))
            for s in ("fit", "residuals", "ρₑ", "δρ₃", "bkgrndCorr", "MAP", "log₁₀ q")
                @test occursin(s, out)
            end
            @test occursin("fit   χ² = 1.1", out) && occursin("residuals   χ² = 1.1", out)
            # the residual shade and the reference curves are for the .tex only
            @test !occursin("bounds", out) && !occursin("comparison", out)
            @test !occursin("CRYSOL", out)
            io = IOBuffer()
            results(
                result,
                data;
                dir,
                io,
                preview = false,
                tex = false,
            )
            @test isempty(take!(io))
        end
    end

    @testset "each histogram is a figure of its own and a sheet of its own" begin
        result, data, _ = syntheticResult()
        mktempdir() do dir
            files =
                basename.(results(result, data; dir, preview = false))
            tex = filter(f -> startswith(f, "res_hist_") && endswith(f, ".tex"), files)
            @test length(tex) == length(PLOT_HIST_PARAMS) == 7
            @test "res_hist_rhoE.tex" in tex && "res_hist_c1.tex" in tex
            @test !("res_hist.tex" in files)                     # the group plot is gone
            src = read(joinpath(dir, "plots", "res_hist_deltaRho2.tex"), String)
            @test count("\\begin{axis}", src) == 1 && !occursin("\\begin{groupplot}", src)
            @test occursin("\\delta\\rho_2", src)
            # one sheet each
            xf = BAYSOL.Pipeline.XLSX.readxlsx(joinpath(dir, "res.xlsx"))
            @test count(startswith("hist_"), BAYSOL.Pipeline.XLSX.sheetnames(xf)) == 7
        end
    end

    @testset "_sheetNames: Excel's limits" begin
        long = "ref_" * "x"^40
        names = _sheetNames([long, long, "data", "data"])
        @test all(≤(31) ∘ length, names) && allunique(names)
        @test names[3] == "data" && names[4] == "data_2"
        @test names[2] ≠ names[1] && startswith(names[2], "ref_xxx") &&
              endswith(names[2], "_2")
    end

    @testset "results: the workbook" begin
        result, seed = realResult()
        XLSX = BAYSOL.Pipeline.XLSX
        mktempdir() do dir
            files = results(result, seed; dir, name = "res_w", preview = false,
                tex = false,
                references = Reference("CRYSOL", seed.shannon.q, seed.shannon.I))
            stat = "statistics-" * basename(dir) * ".LOG"
            @test basename.(files) == ["res_w.xlsx", stat, basename(dir) * ".LOG"]
            # the workbook, the statistics and the log, no data/ folder, no .part left over
            @test sort(readdir(dir)) ==
                  sort(["res_w.xlsx", stat, basename(dir) * ".LOG"])
            xf = XLSX.readxlsx(joinpath(dir, "res_w.xlsx"))
            sheets = XLSX.sheetnames(xf)
            @test sheets[1:4] == ["run", "map", "quantiles2sigma", "stdevFromPrior"]
            @test all(in(sheets), ["data", "model", "residuals", "draws", "ref_CRYSOL"])
            @test all(in(sheets), ["hist_" * h[4] for h in PLOT_HIST_PARAMS])
            # `dataRaw` is the curve as measured (what an export reruns the fit on and
            # what the run's chi2 is computed on); `data` is the fitted, binned one
            @test "dataRaw" in sheets
            raw = xf["dataRaw"][:]
            @test string.(raw[1, :]) == ["q", "I", "sigma"]
            @test size(raw, 1) == length(seed.shannon.qRaw) + 1
            @test Float64.(raw[2:end, 1]) ≈ seed.shannon.qRaw
            @test Float64.(raw[2:end, 3]) ≈ seed.shannon.σ_raw
            @test size(xf["data"][:], 1) == length(seed.shannon.q) + 1
            # sheet and column names are plain ASCII
            @test all(isascii, sheets)
            @test all(isascii, string.(xf["draws"][:][1, :]))
            # the real sampler's statistics carry the rest of the flags
            hdr = string.(xf["draws"][:][1, :])
            @test all(
                in(hdr),
                ["logDensity", "divergent", "treeDepth", "nSteps",
                    "stepSize", "acceptanceRate"],
            )
            # run: section | name | value | unit (no explanatory text: that lives
            # in the TUI's column_descriptions.json); a number on every row, the
            # binning and the chains among them, the rows grouped by section
            run = xf["run"][:]
            @test string.(run[1, :]) == ["section", "name", "value", "unit"]
            keys_ = string.(run[2:end, 2])
            for k in ("nAtoms", "lmax", "dmax", "rebinChannels", "rebinMeasured",
                "rebinFitted", "rebinNonPositiveDropped", "treeDepthAvg", "stepSize",
                "stepSizeMin", "treeDepthMax", "ebfmi", "exclVolSat", "chainsPooled",
                "chainsRun",
                "rhatMax", "essMin", "essTailMin", "pmvFallbackUncert", "drawsRows")
                @test k in keys_
            end
            # numbers all, the seed too (a fresh one has 53 bits, exact as a number); a
            # statistic that could not be computed (E-BFMI of a very short chain can be NaN)
            # is an empty cell, never text
            @test all(x -> x isa Real || ismissing(x), run[2:end, 3])
            @test run[findfirst(==("rngSeed"), string.(run[:, 2])), 3] isa Real
            sections = string.(run[2:end, 1])
            P = BAYSOL.Pipeline
            @test all(in(P._RUN_SECTIONS), sections)
            idx = [findfirst(==(x), P._RUN_SECTIONS) for x in sections]
            @test issorted(idx)                                # grouped, in the set order
            @test all(k -> P._runMeta(k) !== nothing, keys_)    # every row is explained
            @test size(run, 2) == 4                            # no meaning column
            # map and quantiles: one row for each reported quantity
            nk = length(BAYSOL.Pipeline._REPORT_KEYS)
            m = xf["map"][:]
            @test string.(m[1, :]) == ["parameter", "value"] && size(m, 1) == 1 + nk
            @test m[2, 1] == "logDensity" && m[end, 1] == "chi2"
            q = xf["quantiles2sigma"][:]
            @test string.(q[1, :]) ==
                  ["parameter", "quantileLo", "quantileHi"]
            @test size(q, 1) == 1 + nk
            # the four parameters with a prior have z-scores
            z = xf["stdevFromPrior"][:]
            @test string.(z[1, :]) ==
                  ["parameter", "zMap", "zQuantileLo", "zQuantileHi"]
            @test string.(z[2:end, 1]) ==
                  ["rhoE", "deltaRho1", "deltaRho2", "deltaRho3"]
            @test all(x -> x isa Real, z[2:end, 2:end])
            # every draw is a row of `draws`
            @test size(xf["draws"][:], 1) == 1 + length(result[1].samples)
            # the timings are in the run's log, not in the workbook
            @test !("timings" in XLSX.sheetnames(xf))
            logfile = joinpath(dir, basename(dir) * ".LOG")
            @test isfile(logfile) && contains(read(logfile, String), "\n=== w ===\n")
            @test endswith(
                only(filter(contains("Log:"), BAYSOL.Pipeline._summaryLines(result))),
                basename(dir) * ".LOG")
        end
        # something that is not a font is refused before anything is written
        mktempdir() do dir
            @test_throws ArgumentError results(result, seed; dir, font = 3)
            @test isempty(readdir(dir))
        end
    end

    @testset "a statistic that cannot be computed: empty cell, no log row" begin
        # a constant energy makes E-BFMI 0/0: NaN, whatever the random state of the run
        result, data, _ = syntheticResult()
        flat = [merge(s, (; hamiltonian_energy = 1.0)) for s in result[1].stats]
        result = (merge(result[1], (; stats = flat)), result[2:end]...)
        XLSX = BAYSOL.Pipeline.XLSX
        mktempdir() do dir
            results(result, data; dir, preview = false, tex = false)
            run = XLSX.readxlsx(joinpath(dir, "res.xlsx"))["run"][:]
            @test ismissing(run[findfirst(==("ebfmi"), string.(run[:, 2])), 3])
            @test !any(x -> isequal(x, "NaN"), run[:, 3])
            log = read(joinpath(dir, basename(dir) * ".LOG"), String)
            @test !occursin("ebfmi", log) && occursin("rhatMax", log)
        end
    end

    @testset "writeLog: one file for a folder, a section for each run, aligned" begin
        P = BAYSOL.Pipeline
        # a cell with another after it is padded with spaces to a width that is a multiple
        # of 8 and followed by one tab; the last cell is not padded
        lines = P._tabLines([["a", "1"], ["longer_name", "2", "3"], ["abcdefgh", "4"]])
        @test lines == [
            "a" * " "^15 * "\t1",
            "longer_name" * " "^5 * "\t2" * " "^7 * "\t3",
            "abcdefgh" * " "^8 * "\t4",
        ]
        # a section is replaced where it stands, a new one goes last, the blank lines
        # inside a section stay
        mktempdir() do dir
            path = joinpath(dir, "x.LOG")
            P._updateLog(path, "m1", ["k\t1", "", "--- block ---", "z"])
            P._updateLog(path, "m2", ["k\t2"])
            P._updateLog(path, "m2", ["k\t3"])
            text = read(path, String)
            # the stamp of the write is the first line, once; then the sections
            @test occursin(r"^datetime\t\d\d-\d\d-\d{4} \d\d:\d\d:\d\d [+-]\d{4}\n", text)
            @test count("datetime", text) == 1
            @test endswith(
                text,
                "\n=== m1 ===\nk\t1\n\n--- block ---\nz\n\n=== m2 ===\nk\t3\n",
            )
            @test readdir(dir) == ["x.LOG"]                    # no .part left over
        end
        result, data, _ = syntheticResult()
        mktempdir() do dir
            results(result, data; dir, name = "res_fit1", preview = false, tex = false,
                refChi2 = "CRYSOL 1.5")
            results(result, data; dir, name = "res_fit2", preview = false, tex = false)
            logfile = joinpath(dir, basename(dir) * ".LOG")
            text = read(logfile, String)
            # a section for each run, named after it
            @test [m.captures[1] for m in eachmatch(r"^=== (.*) ===$"m, text)] ==
                  ["fit1", "fit2"]
            body = split(split(text, "=== fit1 ===\n")[2], "\n=== fit2 ===")[1]
            lines = split(chomp(body), '\n')
            iTime = findfirst(==("--- timing ---"), lines)
            iMach = findfirst(==("--- machine ---"), lines)
            # the run first, then the timings, the machine last
            @test 1 < iTime < iMach < length(lines)
            stats, timing, machine =
                lines[1:(iTime-2)], lines[(iTime+1):(iMach-2)], lines[(iMach+1):end]
            kv(ls) = Dict(
                strip(first(split(l, '\t'))) => strip.(split(l, '\t')[2:end])
                for l in ls
            )
            one = kv(stats)
            @test first(stats) |> l -> startswith(l, "revision")
            @test one["refChi2"] == ["CRYSOL 1.5"]
            for k in ("revision", "julia", "chi2", "rhoE", "c1", "deltaRho3",
                "zDeltaRho3", "divergenceRate", "nDivergent", "rhatMax", "essMin",
                "ebfmi", "chainsPooled", "modes")
                @test haskey(one, k)
            end
            @test one["chi2"] == ["1.1"] && one["nDivergent"] == ["6"]
            @test all(l -> startswith(l, "machine."), machine)
            @test all(
                k -> haskey(kv(machine), k),
                ("machine.os", "machine.arch", "machine.cpu", "machine.cpu_target",
                    "machine.cpus", "machine.threads",
                    "machine.memory_gib", "machine.loadStart", "machine.free_gib_end",
                    "machine.peak_rss_gib"))
            @test startswith(machine[end], "machine.peak_rss_gib")
            # the timing table, as a person reads it: a header, the wall clock, the startup
            # (with its note in a column of its own), the groups, then GC and the two halves
            @test startswith(timing[1], "stage") && endswith(timing[1], "notes")
            row(prefix) = only(filter(l -> startswith(l, prefix), timing))
            nums(l) = parse.(
                Float64,
                match(
                    r"(-?[\d.e-]+)\s+(-?[\d.]+)\s+\(([\d.e-]+)\)\s+\(([\d.e-]+)\)",
                    l).captures,
            )
            wall = nums(row("wall clock"))
            @test wall[2] == 100.0 && length(wall) == 4
            @test all(p -> length(nums(row(p))) == 4,
                ("  startup", "  plotting", "  report write", "  unaccounted"))
            @test endswith(row("  startup"), "process start to seedModel")   # its note
            @test startswith(timing[end-2], "GC: ")
            fit = parse(Float64, match(r"= (\S+) s", timing[end-1]).captures[1])
            plot = parse(Float64, match(r"= (\S+) s", timing[end]).captures[1])
            @test startswith(timing[end-1], "fit timing  = ")
            @test startswith(timing[end], "plot timing = ")
            @test fit + plot ≈ wall[1] atol = 0.02
            # the value column starts at the same character of every row of the run and of
            # the machine, at any tab width
            for tabw in (2, 4, 8)
                col(l) = (n = length(first(split(l, '\t'))); tabw * (n ÷ tabw + 1))
                @test length(unique(col.(filter(l -> contains(l, '\t'), stats)))) == 1
                @test length(unique(col.(filter(l -> contains(l, '\t'), machine)))) == 1
            end
            # a second call replaces the run's section instead of adding another
            BAYSOL.writeLog(result)
            text2 = read(logfile, String)
            @test count("=== fit2 ===", text2) == 1 && count("=== fit1 ===", text2) == 1
            @test count("--- timing ---", text2) == 2
        end
    end

    @testset "results always writes the statistics and the run log; runLog is gone" begin
        result, data, _ = syntheticResult()
        mktempdir() do dir
            files = results(result, data; dir, name = "res_fit1", preview = false,
                tex = false)
            stat = joinpath(dir, "statistics-" * basename(dir) * ".LOG")
            @test stat in files && joinpath(dir, basename(dir) * ".LOG") in files
            # the statistics are written before the run log, whose timing table lists them
            @test findfirst(==(stat), files) < findlast(endswith(".LOG"), files)
            text = read(stat, String)
            @test occursin("=== fit1 ===", text) && occursin("-- result --", text)
            # no attempt was recorded for a synthetic result: said so, no invented values
            @test occursin("attempts", text) && occursin("unavailable", text)
            @test occursin(
                "statistics",
                read(joinpath(dir, basename(dir) * ".LOG"), String),
            )
            @test_throws MethodError results(result, data; dir, preview = false,
                tex = false, runLog = true)
        end
    end

    @testset "a failed run still gets a log section (synthetic error, no fit)" begin
        P = BAYSOL.Pipeline
        mktempdir() do dir
            sub = joinpath(dir, "SASDXXX")
            mkpath(sub)
            script = joinpath(sub, "SASDXXX_fit1.jl")
            write(script, "error(\"boom\\nsecond line\")\n")
            P._LAST_LOG[] = nothing
            @test_throws Exception P._runLogged(script)
            text = read(joinpath(sub, "SASDXXX.LOG"), String)
            @test occursin("=== fit1 ===", text)
            @test occursin(r"\nstatus\s+\tfailed\n", text)
            @test occursin(r"\nerror\s+\tboom \| second line\n", text)
            @test occursin("--- machine ---", text) && !occursin("--- timing ---", text)
            # with a stage log the timing block follows; the parser of the dev tools
            # reads the rows as any other
            lines = P._failureLines(ErrorException("x"), StageLog())
            @test "--- timing ---" in lines && "--- machine ---" in lines
        end
    end


    @testset "tables: numbers carry TABLE_SIGFIGS significant figures" begin
        P = BAYSOL.Pipeline
        @test P.TABLE_SIGFIGS == 17
        x = 0.1 + 0.2
        @test P._cell(x) === x && P._cell(7) === 7
        # a number that is not finite is an empty cell, not the text "NaN"
        @test ismissing(P._cell(NaN)) && ismissing(P._cell(Inf)) && ismissing(P._cell(-Inf))
    end

    @testset "printSummary: the verdict, the checks, the files and the wall clock" begin
        result, data, _ = syntheticResult()
        lines = BAYSOL.Pipeline._summaryLines(result)
        @test lines[1] == "Fit finished: reduced χ² = 1.10 on the measured points"
        # one parameter per row
        @test lines[2] == "  ρₑ   0.335  (0.235–0.435)"
        @test startswith(lines[3], "  δρ₁  1  (0.9–1.1)")
        @test lines[5] == "  δρ₃  −1  (−1.1 – −0.9)"
        @test lines[6] == "  Checks:  converged (R̂ 1.001)"
        @test lines[7] == "           no divergent transitions"
        @test lines[8] == "           3 of 3 chains used"
        @test startswith(lines[end], "Wall clock: ") && endswith(lines[end], " s")
        @test length(lines) == 9                      # no file written yet, no notes
        # the terminal summary fits the smallest terminal (80 columns) without files
        @test all(l -> textwidth(l) <= 76, lines)
        # a failed check adds a note in words
        bad = (result[1], 0.05, result[3], result[4])
        blines = BAYSOL.Pipeline._summaryLines(bad)
        @test any(contains("5.0 % divergent transitions"), blines)
        @test any(startswith("  Note: over 1 % of transitions diverged"), blines)
        # no MAP: the verdict says so
        nomap = BAYSOL.Pipeline._summaryLines(syntheticResult(; withMap = false)[1])
        @test occursin("every draw diverged", nomap[1])
        # the files results wrote are named, the wall clock is last
        mktempdir() do dir
            results(result, data; dir, preview = false)
            lines = BAYSOL.Pipeline._summaryLines(result)
            @test occursin("res.xlsx", only(filter(contains("Results:"), lines)))
            @test occursin("plots/", only(filter(contains("Figures:"), lines)))
            @test occursin(".LOG", only(filter(contains("Log:"), lines)))
            @test startswith(lines[end], "Wall clock: ")
            io = IOBuffer()
            BAYSOL.printSummary(io, result)
            # the same lines, but for the wall clock, which has moved on
            printed = split(chomp(String(take!(io))), '\n')
            @test printed[1:(end-1)] == lines[1:(end-1)]
            @test startswith(printed[end], "Wall clock: ")
        end
    end

    @testset "ticks: black, inward, four sides, major and minor; slanted, padded" begin
        P = BAYSOL.Pipeline
        @test PlotStyle().xtickAngle == P.PLOT_XTICK_ANGLE == 45.0
        @test PlotStyle().lwTick == P.PLOT_LW_MAJOR_TICK
        @test PlotStyle().minorTicks == P.PLOT_MINOR_TICKS_LINEAR
        @test PlotStyle().lwMinorTick == P.PLOT_LW_MINOR_TICK
        @test PlotStyle().colorTick == P.PLOT_COLOUR_TICK
        @test PlotStyle().colorAxis == P.PLOT_COLOUR_AXIS
        @test PlotStyle().colorBg == P.PLOT_COLOUR_BG
        @test PlotStyle().colorText == P.PLOT_COLOUR_TEXT
        @test PlotStyle().xtickLabelPadPt == P.PLOT_XTICK_LABEL_PAD_PT
        @test PlotStyle().sizeCm == P.PLOT_WIDTH_HEIGHT_CM == (16.0, 11.0)
        result, data, iTrue = syntheticResult()
        mktempdir() do dir
            files = results(result, data; dir, preview = false,
                references = Reference("CRYSOL", data[1], iTrue))
            tex = filter(endswith(".tex"), files)
            # fit, residuals, 7 histograms, comparison
            @test length(tex) == 10
            for f in tex
                src = read(f, String)
                @test occursin("xtick pos={both}", src) && occursin("ytick pos={both}", src)
                @test occursin("tick style={{bstick, line width=0.8pt}}", src)
                @test occursin("minor tick style={{bstick, line width=0.8pt}}", src)
                @test occursin("axis line style={{bsaxis, line width=1.2pt}}", src)
                @test occursin("\\definecolor{bsaxis}{RGB}{0,0,0}", src)
                @test occursin("\\definecolor{bstick}{RGB}{0,0,0}", src)
                @test occursin("yticklabel style={xshift=-4.0pt}", src)
                # the x labels are drawn: a stub (4 pt) and an elbow (6 pt at 45°) to a
                # label slanted by 45°; pgfplots prints none, and clips each plot only
                @test occursin("xticklabels={{}}", src) &&
                      occursin("clip mode={individual}", src)
                @test occursin("++(0pt,-4.0pt) -- ++(-4.24", src)
                @test occursin("node[anchor=east, rotate=45.0, inner sep=2.0pt", src)
            end
            # minor ticks: a linear axis (a histogram, the residuals) counts them,
            # a log axis (the fit) has its own
            hist = read(joinpath(dir, "plots", "res_hist_rhoE.tex"), String)
            @test occursin("minor x tick num={4}", hist) &&
                  occursin("minor y tick num={4}", hist)
            @test !occursin("minor x tick num", read(first(tex), String))
            # the log axis labels are rounded: 0.3, not 0.30000000000000004
            @test !occursin(r"\{\$0\.30+\d+\$\}", read(first(tex), String))
            @test occursin("{\$0.3\$};", read(first(tex), String))
            # an angle of 0: the tick stays straight and the label sits level below it
            files = results(result, data; dir, preview = false,
                style = PlotStyle(; xtickAngle = 0))
            src = read(first(filter(endswith(".tex"), files)), String)
            @test !occursin("rotate=0", src) && occursin("node[anchor=north, inner", src)
            @test !occursin("rotate=45", src) && !occursin("-- ++(-", src)
        end
    end

    @testset "a log axis starts and ends where the data do, with a small legend" begin
        result, data, iTrue = syntheticResult()
        q = data[1]
        mktempdir() do dir
            results(result, data; dir, preview = false,
                references = Reference("CRYSOL", q, iTrue))
            for f in ("res.tex", "res_comparison.tex")
                src = read(joinpath(dir, "plots", f), String)
                @test occursin("xmin={$(minimum(q))}", src)
                @test occursin("xmax={$(maximum(q))}", src)
                @test occursin("font=\\footnotesize", src)
            end
        end
    end

    @testset "a histogram's legend: MAP, mode (dotted) and mean (dashed), with values" begin
        P = BAYSOL.Pipeline
        @test P._texNumber(-5.4871) == "-5.487" && P._texNumber(0.0) == "0"
        @test P._texNumber(6.2e-6) == "6.2\\times10^{-6}"
        # the mode is the middle of the tallest bin; the skewness says where the tail is
        h = (; edges = [0.0, 1.0, 2.0, 3.0, 4.0], counts = [1, 5, 2, 1])
        @test P._histMode(h) == 1.5 && P._histSkew(h) > 0
        @test P._histSkew((; edges = h.edges, counts = reverse(h.counts))) < 0
        # a narrow posterior prints more digits, so that MAP, mode and mean differ
        @test P._texNumber(0.336153; sigfigs = 6) == "0.336153"
        result, data, _ = syntheticResult()
        mktempdir() do dir
            results(result, data; dir, preview = false)
            src = read(joinpath(dir, "plots", "res_hist_deltaRho3.tex"), String)
            hs = _histogramData(result, PlotStyle())
            # the two lines, the MAP value in its own colour, the
            # mode dotted, the mean dashed, all in the legend
            @test occursin("\\addlegendentry {\$\\mathrm{MAP} = -1.0\$}", src)
            @test occursin("\\addlegendentry {\$\\mathrm{mode} = ", src)
            @test !occursin("\\mu = ", src)
            # the mean line is the mean of the draws, which the legend value shows
            avg = sum(hs[4].draws) / length(hs[4].draws)
            m = match(r"mathrm\{mean\} = ([-0-9.]+)", src)
            @test m !== nothing && isapprox(parse(Float64, m[1]), avg; rtol = 1e-3)
            @test occursin("dashed", src)
            @test occursin("dotted", src) && occursin("draw=bstext, fill=bsbg", src)
            @test occursin("legend pos={north", src)
            # only the histograms carry them
            fit = read(joinpath(dir, "plots", "res.tex"), String)
            @test !occursin("mathrm{mode} = ", fit) && !occursin("mathrm{MAP} =", fit)
        end
    end

    @testset "the page keeps a border round every figure" begin
        result, data, _ = syntheticResult()
        mktempdir() do dir
            results(result, data; dir, preview = false)
            @test occursin("\\documentclass[tikz,border=8.0pt]{standalone}",
                read(joinpath(dir, "plots", "res.tex"), String))
            results(result, data; dir, preview = false,
                style = PlotStyle(; borderPt = 3))
            @test occursin("border=3.0pt]", read(joinpath(dir, "plots", "res.tex"), String))
            @test !occursin("border=8.0pt", read(joinpath(dir, "plots", "res.tex"), String))
        end
    end

    @testset "results: the font option" begin
        result, data, _ = syntheticResult()
        texOf(; kw...) = mktempdir() do dir
            results(result, data; dir, preview = false, kw...)
            read(joinpath(dir, "plots", "res.tex"), String)
        end
        # the default is TeX Gyre PagellaX with the Pagella math font
        tex = texOf()
        @test occursin("\\usepackage{unicode-math}", tex)
        @test occursin("\\setmainfont{TeX Gyre PagellaX}", tex)
        @test occursin("\\setmathfont{TeX Gyre Pagella Math}", tex)
        # any font name: a single name is the text font and leaves the math font alone
        tex = texOf(font = "Any Installed Font")
        @test occursin("\\setmainfont{Any Installed Font}", tex)
        @test !occursin("setmathfont", tex)
        # a pair gives both, and the keyword beats the style's font
        @test occursin("\\setmathfont{M}", texOf(font = ("T", "M")))
        @test occursin("\\setmainfont{Z}",
            texOf(style = PlotStyle(; font = nothing), font = "Z"))
        # nothing leaves the LaTeX default, which every engine compiles
        @test !occursin("unicode-math", texOf(font = nothing))
        @test !occursin("setmainfont", texOf(style = PlotStyle(; font = nothing)))
        # something that is not a font name is refused before anything is written
        mktempdir() do dir
            @test_throws ArgumentError results(result, data; dir, font = 3)
            @test_throws ArgumentError results(
                result,
                data;
                dir,
                font = ("a", "b", "c"),
            )
            @test isempty(readdir(dir))
        end
    end

    @testset "fontAvailable asks the TeX Live installation" begin
        if BAYSOL.Platform.which("luaotfload-tool") === nothing
            @test_throws ErrorException BAYSOL.fontAvailable("Latin Modern Roman")
        else
            @test BAYSOL.fontAvailable("Latin Modern Roman") === true
            @test BAYSOL.fontAvailable("latin modern roman") === true     # case and spaces
            @test BAYSOL.fontAvailable("No Such Font Zzz") === false
        end
    end

    @testset "results: no MAP (all diverged) skips the residuals, not the run" begin
        result, data, _ = syntheticResult(withMap = false)
        mktempdir() do dir
            files = results(result, data; dir, preview = false)
            names = basename.(files)
            @test "res.tex" in names && "res_hist_c1.tex" in names
            @test !("res_residuals.tex" in names)
            sheets = BAYSOL.Pipeline.XLSX.sheetnames(
                BAYSOL.Pipeline.XLSX.readxlsx(joinpath(dir, "res.xlsx")))
            @test "data" in sheets && !("model" in sheets) && !("residuals" in sheets)
        end
    end

    @testset "results: bad input" begin
        result, (q, I, σ), _ = syntheticResult()
        @test_throws ArgumentError results(
            result,
            (q, I[1:(end-1)], σ);
            preview = false,
        )
    end

    @testset "timing: the stages of the plot group and the plotting row" begin
        result, data, iTrue = syntheticResult()
        log = result[1].timing
        mktempdir() do dir
            results(result, data; dir, preview = false,
                references = Reference("CRYSOL", data[1], iTrue))
        end
        top = [s.name for s in log.stages if s.group === :plot && s.depth == 1]
        @test top == [
            "summary data", "fit", "residuals", "histogram data",
            ["histogram " * h[4] for h in PLOT_HIST_PARAMS]..., "comparison CRYSOL",
            "data files", "statistics",
        ]
        child = [s.name for s in log.stages if s.group === :plot && s.depth == 2]
        @test all(in(("data", "tex")), child)             # no preview, no LaTeX
        pl = first(stageSeconds(log, :plot))
        @test pl > 0
        t = BAYSOL.Pipeline._timingTable(log, tick())
        plotting = only(filter(r -> r.name == "plotting", t.rows))
        @test plotting.depth == 1 && plotting.secs ≈ pl
        @test t.plot ≈ pl atol = 0.01
        @test t.fit + t.plot ≈ t.rows[1].secs
        # without any plot stage there is no plotting group, and the plot timing is 0
        t2 = BAYSOL.Pipeline._timingTable(StageLog(), tick())
        @test !any(r -> r.name == "plotting", t2.rows) && t2.plot == 0
    end
end

# ---------------------------------------------------------------------------
# compareResults: the combined figure of a run (src/pipeline/compare.jl)
# ---------------------------------------------------------------------------

# a result like `syntheticResult`'s with its MAP curve (and bands) rescaled by `k` and,
# with `q2`, on a grid of its own (what models of different Shannon binning have)
function scaledResult(; k = 1.0, q2 = nothing, seed = 1)
    result, data, iTrue = syntheticResult(; seed)
    fit, rate, (mapp, mc), (qp, curves) = result
    if q2 !== nothing
        i2 = 1000 .* exp.(-(q2 .* 25) .^ 2 ./ 3) .+ 5
        mc = hcat(q2, i2 .* k)
    else
        mc = hcat(mc[:, 1], mc[:, 2] .* k)
    end
    return (fit, rate, (mapp, mc), (qp, curves)), data, iTrue
end

@testset "compareResults" begin
    P = BAYSOL.Pipeline
    XLSX = P.XLSX
    # a comparison table (`.tsv`) as a matrix: the header row as text, the numbers as
    # `Float64` and an empty cell as `missing`
    function tsvTable(path)
        lines = readlines(path)
        rows = [split(l, '\t'; keepempty = true) for l in lines]
        out = Matrix{Any}(missing, length(rows), length(rows[1]))
        out[1, :] = rows[1]
        for (i, r) in enumerate(rows[2:end]), (j, c) in enumerate(r)
            out[i+1, j] = isempty(c) ? missing : parse(Float64, c)
        end
        return out
    end
    result1, data, iTrue = scaledResult()
    q = data[1]

    @testset "one model, one reference: the three outputs" begin
        ref = Reference("CRYSOL fit1", q[1:2:end], iTrue[1:2:end])
        mktempdir() do dir
            io = IOBuffer()
            files = BAYSOL.compareResults([result1], data; names = ["m1"],
                references = ref, dir, name = "run", io)
            @test basename.(files) == ["run_compare.tex", "run_compare.tsv"]
            @test files[1] == joinpath(dir, "plots", "run_compare.tex")
            @test files[2] == joinpath(dir, "run_compare.tsv")
            @test sort(readdir(dir)) == ["plots", "run_compare.tsv"]    # no .part left
            tex = read(files[1], String)
            # the model's colour is defined, no band is drawn, the
            # reference is dashed in the reference colour with its marker, in the legend
            @test occursin("\\definecolor{bscompare1}{RGB}{213,94,0}", tex)
            @test !occursin("fill between", tex) && !occursin("bounds", tex)
            @test occursin("m1 (MAP)", tex) && occursin("CRYSOL fit1", tex)
            @test occursin("mark={o}", tex) && occursin("dashed", tex)
            @test occursin("mark repeat={", tex) && occursin("error bars/y dir", tex)
            # the terminal plot: the data, the reference and the model with its chi2
            text = String(take!(io))
            @test occursin("comparison", text) && occursin("data", text)
            @test occursin("CRYSOL fit1", text) && occursin("m1   χ² = 1.1", text)
            # the table: the measured curve and one column per curve
            cmp = tsvTable(files[2])
            @test string.(cmp[1, :]) == ["q (A^-1)", "I_measured (a.u.)", "sigma (a.u.)",
                "fit_m1 (a.u.)", "ref_CRYSOL fit1 (a.u.)"]
            @test size(cmp, 1) == length(q) + 1
            @test cmp[2:end, 1] == q && cmp[2:end, 2] == data[2] && cmp[2:end, 3] == data[3]
            @test cmp[2:end, 4] == result1[3][2][:, 2]
            # the reference is on every second q: a point on the grid is exact, the others
            # lie between their neighbours (linear), and nothing lies beyond its range
            @test cmp[2, 5] == iTrue[1] && cmp[4, 5] == iTrue[3]
            @test cmp[3, 5] ≈ (iTrue[1] + iTrue[3]) / 2 atol = DEFAULT_ATOL
            @test ismissing(cmp[end, 5]) == (q[end] > q[end-1] && length(q) % 2 == 0)
        end
    end

    @testset "several models: colours and markers are assigned in order and cycle" begin
        results3 = [scaledResult(; k)[1] for k in (0.9, 1.0, 1.1)]
        refs = [Reference("r$k", q, iTrue .* (1 + k / 10)) for k in 1:3]
        style = PlotStyle(; colorsCompare = (:red, Symbol("#00ff00")),
            markersCompare = (:o, :x),
            lwCompare = 2.5)
        mktempdir() do dir
            files = BAYSOL.compareResults(results3, data; names = ["a", "b", "c"],
                references = refs, dir, style, preview = false)
            tex = read(files[1], String)
            # the third model has the first colour again, the third reference the first
            # marker; no model has a band
            @test occursin("\\definecolor{bscompare1}{RGB}{255,0,0}", tex)
            @test occursin("\\definecolor{bscompare2}{RGB}{0,255,0}", tex)
            @test occursin("\\definecolor{bscompare3}{RGB}{255,0,0}", tex)
            @test !occursin("fill between", tex) && !occursin("bounds", tex)
            @test occursin("line width={2.5pt}", tex)
            @test count("mark={o}", tex) == 2 && count("mark={x}", tex) == 1
            @test P._assigned((:a, :b), 1) == :a && P._assigned((:a, :b), 5) == :a
            @test P._assigned((:a, :b), 4) == :b
        end
    end

    @testset "models of different q grids go onto the measured q of the sheet" begin
        q2 = collect(range(0.05, 0.3; length = 11))                  # inside the data's
        r2, _, _ = scaledResult(; q2)
        mktempdir() do dir
            files = BAYSOL.compareResults([result1, r2], data; dir, preview = false)
            cmp = tsvTable(files[2])
            @test string.(cmp[1, 4:5]) == ["fit_model1 (a.u.)", "fit_model2 (a.u.)"]
            col = cmp[2:end, 5]
            inside = (q .>= q2[1]) .& (q .<= q2[end])
            @test all(ismissing, col[.!inside]) && !any(ismissing, col[inside])
            @test all(≥(0), col[inside])
        end
    end

    @testset "no MAP: the model is left out with a warning, none left is an error" begin
        none, d, _ = syntheticResult(withMap = false)
        mktempdir() do dir
            files =
                @test_logs (:warn, r"model dead has no MAP curve") BAYSOL.compareResults(
                    [result1, none], data; names = ["live", "dead"], dir, preview = false)
            cmp = tsvTable(files[2])
            @test size(cmp, 2) == 4 && string(cmp[1, 4]) == "fit_live (a.u.)"
            @test_throws ArgumentError BAYSOL.compareResults(
                [none], data; dir, preview = false)
        end
    end

    @testset "switches and bad input" begin
        mktempdir() do dir
            files = BAYSOL.compareResults([result1], data; dir, preview = false,
                tex = false)
            @test basename.(files) == ["res_compare.tsv"] && !isdir(joinpath(dir, "plots"))
        end
        mktempdir() do dir
            io = IOBuffer()
            BAYSOL.compareResults([result1], data; dir, io, preview = false)
            @test isempty(take!(io))
        end
        @test_throws ArgumentError BAYSOL.compareResults([], data; preview = false)
        @test_throws ArgumentError BAYSOL.compareResults(
            [result1], data; names = ["a", "b"], preview = false)
        @test_throws ArgumentError BAYSOL.compareResults(
            [result1, result1], data; names = ["a", "a"], preview = false)
        @test_throws ArgumentError BAYSOL.compareResults(
            [result1], (q, data[2][1:3], data[3]); preview = false)
        @test_throws ArgumentError BAYSOL.compareResults(
            [result1], data; formats = (:gif,), preview = false)
        @test_throws ArgumentError BAYSOL.compareResults(
            [result1], data; font = 3, preview = false)
        @test_throws BAYSOL.InvalidSettingsError BAYSOL.compareResults(
            [result1], data; tableSigfigs = 0, preview = false)
        @test_throws ArgumentError BAYSOL.compareResults(
            [result1], data; style = PlotStyle(; markersCompare = (:circle,)),
            preview = false)
    end

    @testset "every marker name has a terminal marker and draws in the figure" begin
        for m in P.PLOT_MARKER_NAMES
            @test haskey(P._TERMINAL_MARKERS, m)
            @test P._TERMINAL_MARKERS[m] in keys(P.UnicodePlots.MARKERS)
        end
        @test sort(collect(keys(P._TERMINAL_MARKERS))) == sort(collect(P.PLOT_MARKER_NAMES))
        mktempdir() do dir
            # every marker draws in the terminal and the .tex
            refs = [Reference("r$i", q, iTrue) for i in eachindex(P.PLOT_MARKER_NAMES)]
            style = PlotStyle(; markersCompare = P.PLOT_MARKER_NAMES)
            io = IOBuffer()
            files = BAYSOL.compareResults([result1], data; references = refs, dir, style,
                io)
            tex = read(files[1], String)
            for m in P.PLOT_MARKER_NAMES
                @test occursin("mark={$m}", tex)
            end
            @test occursin("r16", String(take!(io)))
        end
    end

    @testset "interpolation onto the measured q" begin
        f = P._interpOnto
        @test isequal(f([1.0, 2.0, 3.5], [1.0, 3.0], [10.0, 30.0]), [10.0, 20.0, missing])
        @test all(ismissing, f([0.5, 4.0], [1.0, 3.0], [10.0, 30.0]))
        @test f([3.0], [1.0, 3.0], [10.0, 30.0]) == [30.0]
        @test all(ismissing, f([1.0], [1.0], [10.0]))                   # one point: none
        # unsorted, NaN skipped
        @test f([2.0], [3.0, 1.0, NaN], [30.0, 10.0, 5.0]) == [20.0]
    end

    @testset "the new settings change only the comparison, never the single figures" begin
        r, d, _ = syntheticResult()
        mktempdir() do a
            mktempdir() do b
                results(r, d; dir = a, preview = false)
                results(r, d; dir = b, preview = false,
                    style = PlotStyle(; colorsCompare = (:red,), markersCompare = (:x,),
                        lwCompare = 9.0))
                for f in readdir(joinpath(a, "plots"))
                    @test read(joinpath(a, "plots", f), String) ==
                          read(joinpath(b, "plots", f), String)
                end
                @test isfile(joinpath(a, "res.xlsx"))
                @test !any(contains("compare"), readdir(a)) &&
                      !any(contains("compare"), readdir(joinpath(a, "plots")))
            end
        end
    end
end

@testset "reference curves: the reader of a project's reference-fit/ folder" begin
    P = BAYSOL.Pipeline
    mktempdir() do dir
        write(joinpath(dir, "good.tsv"),
            "# CRYSOL fit\nq\tI\tsigma\n\n0.1\t10\t0.5  # a point\n" *
            "0.2\t8\t0.4\n0.3\t6\t0.3\n",
        )
        r = P._readReference(joinpath(dir, "good.tsv"))
        @test r isa Reference && r.name == "good"
        @test r.q == [0.1, 0.2, 0.3] && r.I == [10.0, 8.0, 6.0]
        # two columns, comma and semicolon separators, and q in nm⁻¹ turned into Å⁻¹
        write(joinpath(dir, "two.dat"), "1,10\n2;8\n3 6\n")
        r2 = P._readReference(joinpath(dir, "two.dat"); qScale = 0.1)
        @test r2.q ≈ [0.1, 0.2, 0.3] && r2.I == [10.0, 8.0, 6.0]
        # errors name the file and the line
        write(joinpath(dir, "text.txt"), "0.1 10\n0.2 abc\n")
        e = try
            P._readReference(joinpath(dir, "text.txt"))
        catch err
            err
        end
        @test e isa ArgumentError && occursin("text.txt line 2", e.msg)
        write(joinpath(dir, "four.txt"), "0.1 10 1 5\n")
        e = try
            P._readReference(joinpath(dir, "four.txt"))
        catch err
            err
        end
        @test e isa ArgumentError && occursin("four.txt line 1: expected 2 or 3", e.msg)
        write(joinpath(dir, "empty.txt"), "# nothing\n\n")
        @test_throws ArgumentError P._readReference(joinpath(dir, "empty.txt"))
        write(joinpath(dir, "neg.txt"), "0.1 -5\n0.2 -6\n")
        e = try
            P._readReference(joinpath(dir, "neg.txt"))
        catch err
            err
        end
        @test e isa ArgumentError && occursin("neg.txt", e.msg)
        @test_throws SystemError P._readReference(joinpath(dir, "absent.txt"))

        # the folder: good files in name order, the bad ones skipped with a line each,
        # other extensions ignored, a name that is taken gets a number
        refs = joinpath(dir, "reference-fit")
        mkpath(refs)
        for (f, src) in
            (("a.tsv", "good.tsv"), ("a.dat", "two.dat"), ("bad.txt", "text.txt"),
            ("B.TXT", "two.dat"), ("note.md", "two.dat"), ("empty.tsv", "empty.txt"))
            cp(joinpath(dir, src), joinpath(refs, f))
        end
        mkpath(joinpath(refs, "sub.tsv"))                       # a folder is not a curve
        got, problems = P._readReferences(refs)
        @test [x.name for x in got] == ["B", "a", "a-2"]
        @test length(problems) == 2 &&
              any(p -> occursin("bad.txt was skipped", p) && occursin("line 2", p),
                  problems) && any(contains("empty.tsv was skipped"), problems)
        @test P._readReferences(joinpath(dir, "nowhere")) == (Reference[], String[])
    end
end
