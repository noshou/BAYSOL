# SPDX-License-Identifier: LGPL-3.0-or-later

# Compiles one small figure with a real LaTeX run to a PNG at two DPI values and reads the
# pixel sizes from the IHDR chunk of each PNG. The size must grow in proportion to the DPI.
# It needs pdflatex and pdftocairo or pdftoppm. TeX is an optional dependency, so a missing
# tool prints a `skipped:` line (as for AmberTools) and the test does not fail.
include(joinpath(@__DIR__, "..", "testsetup.jl"))

using BAYSOL: Platform
using BAYSOL.Pipeline: PlotStyle, _texDocument, _compileTex

const PGF = BAYSOL.Pipeline.PGF
const PNG_SIGNATURE = UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]

"""
The width and height in pixels of the PNG file `path`, from its first chunk (IHDR). An
error when the file is not a PNG.
"""
function pngSize(path::AbstractString)
    head = open(io -> read(io, 24), path)
    head[1:8] == PNG_SIGNATURE || error("$path is not a PNG file")
    head[13:16] == Vector{UInt8}("IHDR") || error("$path has no IHDR chunk")
    bigEndian(bytes) = foldl((a, b) -> a << 8 | b, bytes; init = 0)
    return (bigEndian(head[17:20]), bigEndian(head[21:24]))
end

@testset "FIGURES_DPI with a real LaTeX run" begin
    latex = Platform.find_tool("pdflatex")
    if latex === nothing
        println("skipped: the LaTeX run of FIGURES_DPI (no pdflatex; `bysl deps`)")
    elseif Platform.find_tool("pdftocairo", "pdftoppm") === nothing
        println("skipped: the LaTeX run of FIGURES_DPI (no pdftocairo or pdftoppm)")
    else

        # a plain line figure with the default look, in the LaTeX default font
        x = collect(0.0:0.5:4.0)
        style = PlotStyle(; font = nothing)
        td = _texDocument(PGF.Axis(PGF.Plot(PGF.Coordinates(x, x .^ 2))), style)
        dir = mktempdir()

        small = _compileTex(td, joinpath(dir, "figure-72"), [:png], nothing, latex, 72)
        large = _compileTex(td, joinpath(dir, "figure-144"), [:png], nothing, latex, 144)
        @test length(small) == 1
        @test length(large) == 1
        if length(small) == 1 && length(large) == 1
            w72, h72 = pngSize(small[1])
            w144, h144 = pngSize(large[1])
            @test w72 > 0 && h72 > 0
            @test w144 > w72
            @test h144 > h72
            # the page has a fixed size in points, so the pixels grow with the DPI
            # (a difference of 2 pixels is rounding)
            @test abs(w144 - 2 * w72) <= 2
            @test abs(h144 - 2 * h72) <= 2
        end
    end
end
