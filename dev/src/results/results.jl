# SPDX-License-Identifier: LGPL-3.0-or-later

# What the fitting tests found, read from the run logs: the Results table of the
# fitting-test README (`bysl results table`) and the comparison of two or more revisions
# (`bysl results compare`).
module Results

using ..Common

include("table.jl")
include("compare.jl")
include("dispatch.jl")

end
