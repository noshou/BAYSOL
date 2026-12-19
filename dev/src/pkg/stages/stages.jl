# SPDX-License-Identifier: GPL-3.0-or-later

# The build stages: the Python tools, the interface, the Julia program, strip.

include("pytools.jl")
include("design.jl")
include("tui.jl")
include("trace.jl")
include("julia.jl")
include("strip.jl")
