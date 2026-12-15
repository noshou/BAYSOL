# SPDX-License-Identifier: GPL-3.0-or-later

# Formats the code: Julia with JuliaFormatter.jl, SCSS with its own indentation rules, the
# prose of all languages re-wrapped, the license headers, the line-length rule, and the
# checks of the setting names and the release name.
module Fmt

using ..Common
using ..Platform: Platform
using ..Common: LINE_LIMIT

include("languages.jl")
include("names.jl")
include("license.jl")
include("reflow.jl")
include("lines.jl")
include("run.jl")

end
