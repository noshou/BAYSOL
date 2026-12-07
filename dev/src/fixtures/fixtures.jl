# SPDX-License-Identifier: LGPL-3.0-or-later

# Fixture archives of an "archive set": a root folder with one <name>.7z per item. The
# registered sets are `experiments` and `synthetic`. Any other folder is given with
# `--root`. Subcommands: `bysl fixtures list`, `pack`, `unpack` and `clean`. The work is in
# `fixtures/store.jl` (shared with `fit-seed.jl`). `fits run` unpacks before a fit and
# removes the copy after it.
module Fixtures

using ..Common

include("store.jl")
include("commands.jl")

end
