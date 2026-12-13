# SPDX-License-Identifier: LGPL-3.0-or-later

# `bysl pkg`: builds the packaged app, one bundle of three executables, for THIS system
# (juliac and Nuitka do not cross-compile). The scratch folder (`--work`) lives in the
# system cache home. The archive goes to the folder the tool runs from (`--out`). The
# scratch folder is removed afterwards unless `--keep-work` is given:
#
#   baysol          the Julia program (`tui/julia/app/baysol.jl`, built by juliac with the
#                   fits of the workload folder run at build time, so the code of a real
#                   fit is compiled in and the first fit has the JIT share of a warm one)
#   baysol-tui      the terminal interface: an esbuild bundle in a Node single executable
#   lib/pytools/baysol-pytools   propka3 and pdb2pqr frozen by Nuitka (one program)
#
# plus `julia/` (the runtime libraries), the system's icon and the launcher script, at the
# root. The data tables and the revision are inside `baysol`. The assets and the version
# are inside `baysol-tui`.
module PkgTool

using ..Common
using ..Platform: Platform
using Dates
using JSON3

include("constants.jl")
include("memory.jl")
include("report.jl")
include("handover.jl")
include("system.jl")
include("nsis.jl")
include("stages/stages.jl")
include("installers/installers.jl")
include("smoke.jl")
include("cold-caches.jl")
include("preflight.jl")
include("memcheck.jl")
include("run.jl")
include("size.jl")
include("log.jl")
include("machine/machine.jl")

end
