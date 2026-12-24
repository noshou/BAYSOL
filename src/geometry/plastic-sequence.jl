# SPDX-License-Identifier: GPL-3.0-or-later

# Even point sets drawn from the plastic (`R_d`) family of additive
# low-discrepancy sequences (Roberts, M. (2018). The Unreasonable Effectiveness
# of Quasirandom Sequences,
# https://extremelearning.com.au/unreasonable-effectiveness-of-quasirandom-sequences/).
# dim selects the *output* space:
#
# - `dim = 2`: the raw 2-D R₂ generator, unlifted, in the plane.
# - `dim = 3`: the 2-D R₂ generator lifted onto a sphere: its **surface**
#   (shape = :surface, the default; a sphere's surface needs only 2 coordinates), or its
#   **volume** (shape = :volume). A ball needs a third, radial, coordinate, so the volume
#   uses the 3-D R₃ generator.

export Vec2, Vec3, plasticPoints

"Fractional part of x, i.e. x - floor(x), in [0, 1)."
_frac(x) = x - floor(x)

"""
1-based term i of the 2-D R₂ additive recurrence: (frac(i/ρ), frac(i/ρ²)).
Shared by the plane and surface layouts below so a dim = 3 (:surface)
cloud and its dim = 2 pre-image agree term for term.

Division by ρ and ρ² (not multiplication by reciprocals) keeps the fractional part
accurate. It degrades only once i nears the mantissa limit (~1e15), far above any
realistic point count.
"""
@inline function _plasticTerm(i::Int)::Tuple{Float64,Float64}
    return (_frac(i / PLASTIC_RATIO_2), _frac(i / PLASTIC_RATIO_2_SQR))
end

"""
1-based term i of the 3-D R₃ additive recurrence:
(frac(i/ρ₃), frac(i/ρ₃²), frac(i/ρ₃³)), ρ₃ = `PLASTIC_RATIO_3`.
A genuinely 3-D generator, distinct from `_plasticTerm`
(which only ever has 2 degrees of freedom).
"""
@inline function _plasticTerm3(i::Int)::Tuple{Float64,Float64,Float64}
    return (
        _frac(i / PLASTIC_RATIO_3),
        _frac(i / PLASTIC_RATIO_3_SQR),
        _frac(i / PLASTIC_RATIO_3_CUBE),
    )
end

"""
Raw 2-D term i, in [0, 1)².
"""
@inline function _plasticPoint2d(i::Int)::Vec2
    return _plasticTerm(i)
end

"""
Unit sphere **surface** point for 1-based plastic-sequence term i. The 2-D term is read as
(azimuth, height) and lifted to the sphere by the equal-area cylindrical projection. The
points are uniform in area, not clustered at the poles. |p| == 1 for every point.
"""
@inline function _plasticPointSurface(i::Int)::Vec3
    u, v = _plasticTerm(i)
    φ = 2.0 * π * u
    z = 2.0 * v - 1.0
    r = sqrt(max(0.0, 1.0 - z * z))
    sinφ, cosφ = sincos(φ)
    return (r * cosφ, r * sinφ, z)
end

"""
Unit-sphere **volume** point for 1-based plastic-sequence term i, from the 3-D R₃ generator
([`_plasticTerm3`](@ref)). The first two terms are read as in
[`_plasticPointSurface`](@ref) (azimuth φ, cosθ). The third is a radius r = cbrt(w), the
inverse-CDF correction for the sphere's r²dr volume element (r = w would over-cluster mass
at the centre). 0 ≤ |p| < 1, uniform in volume.
"""
@inline function _plasticPointVolume(i::Int)::Vec3
    u, v, w = _plasticTerm3(i)
    φ = 2.0 * π * u
    ct = 2.0 * v - 1.0                     # cosθ
    r = cbrt(w)
    s = r * sqrt(max(0.0, 1.0 - ct * ct)) # r * sinθ
    sinφ, cosφ = sincos(φ)
    return (s * cosφ, s * sinφ, r * ct)
end

"""
Also has overloaded forms `plasticPoints(n, ::Val{3}, ::Val{:surface})`,
`plasticPoints(n, ::Val{3}, ::Val{:volume})`, and a keyword form
`plasticPoints(n; dim=3, shape=:surface)`; see below.

The first n terms of the plastic low-discrepancy sequence:

    - `Val(2)`: the raw 2-D R₂ terms (frac(i/ρ), frac(i/ρ²)), uniform on
    [0, 1)².
    - `Val(3)`, **or** `Val(3), Val(:surface)` (default via the keyword form):
    those same 2-D R₂ terms read as (azimuth, height) and lifted onto the
    **surface** of the unit sphere via Lambert's cylindrical equal-area
    projection, |p| == 1 always.
    - `Val(3)`, `Val(:volume)`: the 3-D R₃ terms lifted to **fill** the unit
    sphere. Points are uniform in volume, 0 ≤ |p| < 1.

Every layout is deterministic and prefix-stable: term i never changes as
n grows, so `plasticPoints`(k, args...) == `plasticPoints`(n, args...)[1:k]
for any k ≤ n and any fixed args.

# Arguments
- `n`: number of points to generate; n ≥ 0.

# Keywords
- `dim`: 2 or 3; selects the output space via Val(dim). Default 3.
- `shape`: :surface or :volume; only consulted when dim == 3, selects
    which 3-D layout via Val(shape). Default :surface.
"""
function plasticPoints(n::Int, ::Val{2})::Vector{Vec2}
    n < 0 && throw(DomainError(n, "n must be ≥ 0"))
    return [_plasticPoint2d(i) for i in 1:n]
end

function plasticPoints(n::Int, ::Val{3}, ::Val{:surface})::Vector{Vec3}
    n < 0 && throw(DomainError(n, "n must be ≥ 0"))
    return [_plasticPointSurface(i) for i in 1:n]
end

function plasticPoints(n::Int, ::Val{3}, ::Val{:volume})::Vector{Vec3}
    n < 0 && throw(DomainError(n, "n must be ≥ 0"))
    return [_plasticPointVolume(i) for i in 1:n]
end

function plasticPoints(n::Int, ::Val{3}, ::Val{s}) where {s}
    throw(DomainError(s, "shape must be :surface or :volume"))
end

# Un-suffixed Val(3) means the surface, so existing call sites are unaffected.
plasticPoints(n::Int, ::Val{3}) = plasticPoints(n, Val(3), Val(:surface))

function plasticPoints(n::Int, ::Val{d}) where {d}
    throw(DomainError(d, "dim must be 2 or 3"))
end

Base.@constprop :aggressive function plasticPoints(
    n::Int;
    dim::Int = 3,
    shape::Symbol = :surface,
)
    return dim == 3 ? plasticPoints(
        n,
        Val(3),
        Val(shape),
    ) : plasticPoints(n, Val(dim))
end
