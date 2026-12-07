# SPDX-License-Identifier: LGPL-3.0-or-later

# The end-to-end fitting tests (test/fitting_tests/<ID>/) and their subcommands: `run`,
# `list`, `diagnose` (sampler diagnostics), `profile` (the static build) and `radius` (the
# excluded-volume radius table).
module Fits

using ..Common
using ..Fixtures

include("commands.jl")
include("export.jl")
include("units.jl")
include("radius.jl")
include("dispatch.jl")

end
