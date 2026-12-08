# SPDX-License-Identifier: LGPL-3.0-or-later

# The tests of `bysl pkg`, in the order they run.

include("monitor-and-log.jl")
include("build-stages.jl")
include("runtime-layout.jl")
include("smoke-and-macos.jl")
include("windows-and-linux-run.jl")
include("bundle-and-clean-room.jl")
