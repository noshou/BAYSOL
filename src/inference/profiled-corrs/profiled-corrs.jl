# SPDX-License-Identifier: LGPL-3.0-or-later

# The profiled likelihood: weighted least squares (WLS) for the scale and background,
# and the excluded-volume correction c1, profiled out at each evaluation.
# This is the entry file of the folder: the parts are in `profiled-corrs/`, included here
# in order.

using StaticArrays
using Optim: minimizer, optimize, Brent, iterations
using ForwardDiff
using ..Scattering:
    ForwardCache, excludedVolumeFactor, intensityTerms,
    modelIntensity
using ..PhysicalConstants: UNIT_OF_δρ, EV_EXP_COEFF, LOG_TWO_PI
using Bumper: @no_escape, @alloc
using FastClosures

include("wls.jl")
include("profile.jl")
include("sampled-c1-and-checks.jl")
