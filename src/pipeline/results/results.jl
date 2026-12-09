# SPDX-License-Identifier: LGPL-3.0-or-later

# results: the figures of a fit. This is the entry file of the folder: the parts are
# in `results/` and are included here in order. The data of every figure is prepared
# once, without a plotting library (`_curveData`, `_residualData`, `_histogramData`,
# `_comparisonData`). Three outputs are drawn from it: a terminal preview (UnicodePlots),
# a pgfplots `.tex` file per figure (PGFPlotsX; a LaTeX run turns it into a PDF, PNG or
# SVG, only on request), and the figures' tables, which tables.jl writes (a workbook).

using PGFPlotsX: PGFPlotsX, @pgf
using UnicodePlots: UnicodePlots
using Colors: Colors

const PGF = PGFPlotsX

include("style-and-data.jl")
include("tex-and-axes.jl")
include("terminal-and-results.jl")
