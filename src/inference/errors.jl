# SPDX-License-Identifier: LGPL-3.0-or-later

# The exceptions a run ends with: a kinked c1, no convergence, a saturated c1.

"""
Thrown by [`infer`](@ref) when the profiled c1 of a four-parameter run is kinked
([`_c1Kinked`](@ref), checked after warm-up). The profile switches between basins, which
NUTS cannot sample, so the run stops at once. [`runModel`](@ref BAYSOL.Pipeline.runModel)
catches it and samples c1 as a fifth parameter instead.
"""
struct KinkDetected <: Exception end

Base.showerror(io::IO, ::KinkDetected) =
    print(io, "KinkDetected: the profiled c1 has a kink, c1 has to be sampled")

"""
Thrown by [`runModel`](@ref BAYSOL.Pipeline.runModel) when a run is still not converged
after its retry. A fit that did not converge has nothing worth reporting, so no result is
returned and no report is written.

# Fields
- `problems::Vector{String}`: why the run does not count as converged.
- `summary::Union{Nothing,NamedTuple}`: the failed attempt's own diagnostics (what
  `runModel` classifies the failure from: worst R̂, smallest ESS, divergent share, tree
  depth, step size, modes), `nothing` when it has none. `NotConvergedError(problems)`
  leaves it out.
"""
struct NotConvergedError <: Exception
    problems::Vector{String}
    summary::Union{Nothing,NamedTuple}
end

NotConvergedError(problems::Vector{String}) = NotConvergedError(problems, nothing)

function Base.showerror(io::IO, e::NotConvergedError)
    print(io, "NotConvergedError: the run did not converge: ", join(e.problems, "; "), ".")
end

"""
    C1SaturatedError(side, c1, sampled, bounds)

Thrown by `runModel` when the excluded-volume correction c1 is past a bound of its range
([`EXCL_VOL_CORR_BOUNDS`](@ref)) by more than [`EXCL_VOL_SAT_TOL`](@ref), or a share of
its sampled draws is. The model cannot describe the data inside its physical
range and compensates through c1, so the result cannot be trusted, whatever its χ². It is
not a convergence failure. No seed or retry rung changes it, so the retry ladder does not
catch it, and the run ends at once.

# Fields
- `side::Symbol`: `:lower` or `:upper`.
- `c1::Float64`: the best-fit c1.
- `sampled::Bool`: c1 was sampled (the best fit is past a bound, or a share of the draws
  is), else profiled.
- `bounds::NTuple{2,Float64}`: the range of c1.
"""
struct C1SaturatedError <: Exception
    side::Symbol
    c1::Float64
    sampled::Bool
    bounds::NTuple{2,Float64}
end

function Base.showerror(io::IO, e::C1SaturatedError)
    print(
        io, "C1SaturatedError: the excluded-volume correction c1 is saturated at the ",
        e.side, " ", e.sampled ? "sampling" : "profiling", " bound (c1 = ",
        round(e.c1; digits = 3), ", range ", e.bounds[1], " to ", e.bounds[2],
        "): the model does not describe the data within its physical range, so the ",
        "result cannot be trusted. Check the structure, the buffer and the data.",
    )
end
