# SPDX-License-Identifier: LGPL-3.0-or-later

# The developer toolchain check: what working on BAYSOL needs, what this machine has, and
# how to get the rest. Each item gives where it applies (`oses`, or `unavailable` with the
# reason), how to detect it, and the install command or route per system. The report
# prints the commands. `--install NAME` and `--yes` run them through a runner that a test
# can replace. Nothing prompts (the daemon forwards no input). A command that needs an
# administrator is shown, never run.
module Deps

using ..Common
using ..Platform: Platform
using ..PkgTool: PkgTool
using ..Pmv: Pmv
using ..Plots: Plots

include("detect.jl")
include("tex.jl")
include("plans.jl")
include("install.jl")

end
