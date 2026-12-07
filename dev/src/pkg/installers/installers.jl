# SPDX-License-Identifier: LGPL-3.0-or-later

# The package of each system: macOS, Linux (`.run` and SquashFS), Windows.

include("macos.jl")
include("linux-run.jl")
include("squashfs.jl")
include("windows.jl")
