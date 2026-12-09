# SPDX-License-Identifier: LGPL-3.0-or-later

# The run statistics: what the sampler and its phases did, recorded as it happens.
#
# Each phase appends its values to a `StatBuffer`. The buffer is flushed to a scratch file
# at phase boundaries, and when it passes its size cap. `BAYSOL.results` (or `_runLogged`
# after a failure) moves the scratch file into the run's section of `statistics-<ID>.LOG`
# (`Pipeline.writeStatistics`). Every value is the sampler's own. Nothing is re-estimated,
# and an unavailable value is written as such. The grammar is listed in `STAT_SECTIONS`.
# This is the entry file of the folder: the parts are in `statistics/`, included here in
# order.

using Statistics: mean, median, std, cor, cov
using LinearAlgebra: Symmetric, eigvals, diag
using ..Scattering: MEMORY_HEADROOM, _systemMemory
using ..Platform

include("sections-and-buffer.jl")
include("phase-records.jl")
include("outcome-and-log.jl")
