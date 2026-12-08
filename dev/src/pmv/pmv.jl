# SPDX-License-Identifier: LGPL-3.0-or-later

"""
3D-RISM partial molar volumes (PMV) with a Bayesian group correction. One module per part
(paths, tables, the model, the polymer rows, the 3D-RISM driver, the diagnostics, the
self-test), with one command line on top (`bysl extract pmv SUBCOMMAND`). RDKit comes from
RDKitMinimalLib.jl (group counts and ETKDG embedding). AmberTools (antechamber, parmchk2,
tleap, rism3d.snglpnt) is an external install, used by `run` and `batch` only. Details in
dev/README.md ("pmv").
"""
module Pmv

using ..Common
using Base.ScopedValues: ScopedValue, with

include("layout.jl")
include("config.jl")
include("tables.jl")
include("model.jl")
include("rows.jl")
include("rism.jl")
include("diagnostics.jl")
include("selftest.jl")
include("command.jl")

end
