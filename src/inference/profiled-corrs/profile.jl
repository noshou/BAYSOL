# SPDX-License-Identifier: GPL-3.0-or-later

# The profiled likelihood, part 2: the c1 search. The c1 tables and the envelope g(q; c1),
# the sums and the scan, the Brent polish (`_c1Search`; Brent (1973), "Algorithms for
# Minimization without Derivatives", Prentice-Hall), the gradient of the profile
# (`_profileLlGrad`) and the report at a fixed c1 (`fixedC1Corrs`).

# ---------------------------------------------------------------------------
# c1 enters only through the envelope g(q; c1). For fixed ξ, ŷ(q; c1) = A + g·B + g²·C, with
# A, B, C from `Scattering.intensityTerms`, built once per ξ.
# ---------------------------------------------------------------------------


"""
Build the static c1-search tables for `fw` (see [`_C1Tables`](@ref)). g is evaluated with
`Scattering.excludedVolumeFactor`, the same function the forward model uses.

# Keywords
- `cmin, cmax = EXCL_VOL_CORR_BOUNDS`
- `eps = EXCL_VOL_CORR_PAD`

# Returns
- `_C1Tables`.
"""
function _C1Tables(
    fw::ForwardCache;
    cmin::Float64 = EXCL_VOL_CORR_BOUNDS[1],
    cmax::Float64 = EXCL_VOL_CORR_BOUNDS[2],
    eps::Float64 = EXCL_VOL_CORR_PAD,
)::_C1Tables
    Q = length(fw.qvals)
    cs = collect(Float64, (cmin-eps):eps:(cmax+eps))
    g1 = Matrix{Float64}(undef, Q, length(cs))
    for (i, c) in enumerate(cs)
        g1[:, i] = excludedVolumeFactor(fw.qvals, fw.rM, c)
    end
    return _C1Tables(
        cs,
        g1,
        copy(fw.qvals),
        fw.rM,
        cmin,
        cmax,
        eps,
        maximum(abs2, fw.qvals),
    )
end

# ---------------------------------------------------------------------------
# Every c1 the search visits lies within half a grid step of a scan point cⱼ, so
#
#     g(q; c1) = g(q; cⱼ) · (c1/cⱼ)³ · exp(−q²·(k(c1) − k(cⱼ)))
#
# The exponential is needed only for a tiny argument (|q²·Δk| ≲ 0.02). A short Taylor
# polynomial gives that to full precision, which avoids a library call per q and vectorizes.
# ---------------------------------------------------------------------------


"""
The anchor of the envelope at `c1`, whose exponent coefficient is `k = k(c1)`. It gives the
index `j` of the grid point of `tab` nearest to `c1`, the factor `(c1/cⱼ)³`, and
`Δk = k(c1) − k(cⱼ)`. Then g(q; c1) = g1[q, j]·(c1/cⱼ)³·exp(−q²Δk).
"""
@inline function _anchor(tab::_C1Tables, c1::Float64, k::Float64)
    cs = tab.cs
    j = clamp(round(Int, (c1 - cs[1]) / tab.eps) + 1, 1, length(cs))
    cj = cs[j]
    kj = (cj^2 - 1) * EV_EXP_COEFF * tab.rM^2
    return j, (c1 / cj)^3, k - kj
end

"""
g(q; c1) for every q, written into `g`. It uses the anchored table column with a Taylor
polynomial where the argument is small enough ([`ENVELOPE_TAYLOR_LIMIT`](@ref)), and the
library exponential otherwise.
"""
function _envelope!(g::AbstractVector{Float64}, tab::_C1Tables, c1::Float64)
    k = (c1^2 - 1) * EV_EXP_COEFF * tab.rM^2
    q = tab.qvals
    j, ratio, Δk = _anchor(tab, c1, k)
    if tab.q2max * abs(Δk) ≤ ENVELOPE_TAYLOR_LIMIT
        g1col = view(tab.g1, :, j)
        @inbounds @fastmath @simd for i in eachindex(q)
            g[i] = g1col[i] * ratio * evalpoly(-(q[i]^2) * Δk, _EXP_TAYLOR)
        end
    else
        c3 = c1^3
        @inbounds @fastmath @simd for i in eachindex(q)
            g[i] = c3 * exp(-(q[i]^2) * k)
        end
    end
    return g
end

"""
The three model-dependent weighted sums Σwŷ, Σwŷ², Σwŷ·I, for ŷ = A + g·B + g²·C at one
arbitrary c1. They come from a single fused pass, with g computed from the anchored table
column (the Brent step). It is the same g as `Scattering.excludedVolumeFactor` (see the note
above [`_anchor`](@ref)).

# Returns
- `(SwI, SwII, SwIy)::NTuple{3,Float64}`.
"""
function _sumsAt(
    A::AbstractVector{Float64},
    B::AbstractVector{Float64},
    C::AbstractVector{Float64},
    tab::_C1Tables,
    wls::WLSData,
    c1::Float64,
)
    k = (c1^2 - 1) * EV_EXP_COEFF * tab.rM^2
    j, ratio, Δk = _anchor(tab, c1, k)
    q = tab.qvals
    w = wls.weights
    y = wls.iObs

    swI  = 0.0
    swII = 0.0
    swIy = 0.0

    if tab.q2max * abs(Δk) ≤ ENVELOPE_TAYLOR_LIMIT
        g1col = view(tab.g1, :, j)
        @inbounds @fastmath @simd for i in eachindex(q)
            g = g1col[i] * ratio * evalpoly(-(q[i]^2) * Δk, _EXP_TAYLOR)
            ŷ = A[i] + g * (B[i] + g * C[i])
            wŷ = w[i] * ŷ
            swI += wŷ
            swII += wŷ * ŷ
            swIy += wŷ * y[i]
        end
    else
        c3 = c1^3
        @inbounds @fastmath @simd for i in eachindex(q)
            g = c3 * exp(-(q[i]^2) * k)
            ŷ = A[i] + g * (B[i] + g * C[i])
            wŷ = w[i] * ŷ
            swI += wŷ
            swII += wŷ * ŷ
            swIy += wŷ * y[i]
        end
    end
    return swI, swII, swIy
end

"""
Reduced χ² at every scan point of `tab` for ŷ = A + g·B + g²·C, without forming ŷ.
Expanding the sums in powers of g,

    Σwŷ   = ⟨w, A⟩  + Σ g·(wB + g·wC)
    Σwŷ·I = ⟨wI, A⟩ + Σ g·(wIB + g·wIC)
    Σwŷ²  = ⟨w, A²⟩ + Σ g·(2wAB + g·(w(B² + 2AC) + g·(2wBC + g·wC²))),

The seven coefficient vectors are built once in a fused pass. Each scan point then takes one
fused `@simd` pass over q in Horner form, with three accumulators and g read from `tab.g1`.

Writes into `chis` (length `length(tab.cs)`). The eight length-Q work vectors come from the
task's Bumper buffer, so the call allocates nothing on the heap. `A`, `B`, `C` may be Bumper
arrays.

# Arguments
- `chis::AbstractVector{Float64}`: output, one entry per scan point.

# Returns
- `chis`: the reduced χ² per scan point.

# Exceptions
- `WLSError`: as [`wlsFit`](@ref), if the model is flat at a scan point.
"""
function _scanChi2!(
    chis::AbstractVector{Float64},
    A::AbstractVector{Float64},
    B::AbstractVector{Float64},
    C::AbstractVector{Float64},
    tab::_C1Tables,
    wls::WLSData,
)
    Q = length(A)
    w = wls.weights
    y = wls.iObs
    g1 = tab.g1
    @no_escape begin
        r11 = @alloc(Float64, Q)   # Σwŷ: wB
        r21 = @alloc(Float64, Q)   # Σwŷ: wC
        r12 = @alloc(Float64, Q)   # Σwŷ·I: wIB
        r22 = @alloc(Float64, Q)   # Σwŷ·I: wIC
        r13 = @alloc(Float64, Q)   # Σwŷ²: 2wAB
        r23 = @alloc(Float64, Q)   # Σwŷ²: w(B² + 2AC)
        r33 = @alloc(Float64, Q)   # Σwŷ²: 2wBC
        r43 = @alloc(Float64, Q)   # Σwŷ²: wC²

        sa = 0.0
        sAy = 0.0
        sa2 = 0.0      # ⟨w, A⟩, ⟨wI, A⟩, ⟨w, A²⟩
        @inbounds @fastmath @simd for i in 1:Q
            wi = w[i]
            a = A[i]
            b = B[i]
            c = C[i]
            wy = wi * y[i]
            sa += wi * a
            sAy += wy * a
            sa2 += wi * a * a
            r11[i] = wi * b
            r21[i] = wi * c
            r12[i] = wy * b
            r22[i] = wy * c
            r13[i] = 2wi * a * b
            r23[i] = wi * (b * b + 2a * c)
            r33[i] = 2wi * b * c
            r43[i] = wi * c * c
        end
        @inbounds for j in eachindex(chis)
            swI = 0.0
            swIy = 0.0
            swII = 0.0
            @fastmath @simd for i in 1:Q
                g    = g1[i, j]
                swI  += g * (r11[i] + g * r21[i])
                swIy += g * (r12[i] + g * r22[i])
                swII += g * (r13[i] + g * (r23[i] + g * (r33[i] + g * r43[i])))
            end
            chis[j] = reducedChi2(
                _wlsFromSums(
                    sa + swI, sa2 + swII,
                    sAy + swIy,
                    Q,
                    wls,
                ),
            )
        end
    end
    return chis
end

"""
The profiled c1 for given A, B, C: a coarse scan over the g table, then `Brent()` in the
bracket of the best scan point, to absolute tolerance `tol` on c1.

# Returns
-   `Float64`: the c1 minimising the reduced χ² within `cmin - eps .. cmax + eps`.
"""
function _c1Search(
    A::AbstractVector{Float64},
    B::AbstractVector{Float64},
    C::AbstractVector{Float64},
    tab::_C1Tables,
    wls::WLSData,
    tol::Float64,
)::Float64
    n = length(A)
    cs = tab.cs
    lo, hi = tab.cmin - tab.eps, tab.cmax + tab.eps
    loB = lo
    hiB = hi
    @no_escape begin
        chis = @alloc(Float64, length(cs))
        _scanChi2!(chis, A, B, C, tab, wls)
        iBest = argmin(chis)
        (iBest == 1 || iBest == length(cs)) && Threads.atomic_add!(tab.counts.scanEdge, 1)
        loB = iBest == 1 ? lo : cs[iBest-1]
        hiB = iBest == length(cs) ? hi : cs[iBest+1]
    end

    # Brent polish. The closure has no assignments
    # inside it, since they would box the variables.
    χ²_at_c1 = @closure c1 -> reducedChi2(
        _wlsFromSums(_sumsAt(A, B, C, tab, wls, c1)..., n, wls),
    )
    res = optimize(
        χ²_at_c1,
        loB,
        hiB,
        Brent();
        abs_tol = tol,
        rel_tol = 0.0,
    )
    Threads.atomic_add!(tab.counts.solves, 1)
    Threads.atomic_add!(tab.counts.brentIters, iterations(res))
    return minimizer(res)
end

"""
Column of the packed Gram matrix for the pair (i, j), i ≤ j, among the
`M` species that carry a contrast (vac and the shells). It is the
row-major upper triangle, the envelope-free ("A") block of `_GRAM_PAIRS`.
"""
@inline _pairCol(i::Int, j::Int, M::Int) =
    (i - 1) * M - ((i - 1) * (i - 2)) ÷ 2 + (j - i + 1)

"""
The contrast weights of the species that carry one,
`a = (1, UNIT_OF_δρ·δρ₁, …)`, from ξ = (ρₑ, δρ₁, …).
"""
@inline _contrasts(ξ::SVector{N}) where {N} =
    ntuple(k -> k == 1 ? 1.0 : UNIT_OF_δρ * ξ[k], Val(N))

"""
[`intensityTerms`](@ref) for Float64 arguments. It writes A, B, C in place, column by
column over the packed Gram matrix `Gc`, and takes `ρ` and the contrast weights
`a = (1, s₁, …)` of [`_contrasts`](@ref). It does no heap allocation. The columns are the
`M(M+1)/2` envelope-free pairs, then the `M` pairs with the excluded-volume species, then
its self term. Here `M = length(a)`, which gives 15 columns for the five-species model.
"""
function _intensityTerms!(
    A::AbstractVector{Float64},
    B::AbstractVector{Float64},
    C::AbstractVector{Float64},
    gc::Matrix{Float64}, ρ::Float64, a::NTuple{M,Float64},
) where {M}
    Q = size(gc, 1)
    nA = M * (M + 1) ÷ 2
    ρ2 = ρ * ρ
    kB1 = -2ρ * a[1]
    @inbounds @fastmath @simd for q in 1:Q
        A[q] = a[1] * a[1] * gc[q, 1]
        B[q] = kB1 * gc[q, nA+1]
        C[q] = ρ2 * gc[q, nA+M+1]
    end
    @inbounds for i in 1:M, j in i:M
        (i == 1 && j == 1) && continue
        k = (i == j ? 1.0 : 2.0) * a[i] * a[j]
        c = _pairCol(i, j, M)
        @fastmath @simd for q in 1:Q
            A[q] += k * gc[q, c]
        end
    end
    @inbounds for i in 2:M
        k = -2ρ * a[i]
        @fastmath @simd for q in 1:Q
            B[q] += k * gc[q, nA+i]
        end
    end
    return nothing
end

"Σᵢ Gc[i, c]·v[i] over one column of the packed Gram matrix."
function _dotcol(gc::Matrix{Float64}, c::Int, v::AbstractVector{Float64})
    s = 0.0
    @inbounds @fastmath @simd for i in eachindex(v)
        s += gc[i, c] * v[i]
    end
    return s
end

"""
The profile log-likelihood of [`wlsProfLl`](@ref) at ξ, and its gradient, without automatic
differentiation. By the envelope theorem, the gradient of the profiled χ² is the partial
gradient at the fitted scale m, background b, and c1:

    ∂ℓ/∂ξₖ = m · Σᵢ pᵢ ∂ŷᵢ/∂ξₖ,    pᵢ = wᵢ(Iᵢ − m·ŷᵢ − b).

It needs only the contractions Σᵢ pᵢ·gⁿ·Gc[i, c] over the 15 Gram columns.

# Keywords
-   `c1::Union{Nothing,Float64} = nothing`: evaluate at this c1 instead of searching for
    it (the tests compare with ForwardDiff at one c1, since the gradient depends on c1).

# Returns
- `(ll::Float64, ∇ξℓ::SVector{N,Float64})`.

# Exceptions
- `WLSError`: as [`wlsFit`](@ref), if the model is flat.
"""
function _profileLlGrad(
    wls::WLSData,
    ξ::SVector{N,Float64},
    fw::ForwardCache,
    tab::_C1Tables, tol::Float64;
    c1::Union{Nothing,Float64} = nothing,
) where {N}
    c1Fixed = c1
    gc = fw.gc
    Q = size(gc, 1)
    nA = N * (N + 1) ÷ 2
    size(gc, 2) == nA + N + 1 || throw(
        ArgumentError(
            "_profileLlGrad: ξ has $N parameters, which need $(nA + N + 1) " *
            "Gram columns, got $(size(gc, 2))",
        ),
    )
    ρ = ξ[1]
    a = _contrasts(ξ)
    q = tab.qvals
    w = wls.weights
    y = wls.iObs
    ll = 0.0
    grad = zero(SVector{N,Float64})
    @no_escape begin
        A = @alloc(Float64, Q)
        B = @alloc(Float64, Q)
        C = @alloc(Float64, Q)
        _intensityTerms!(A, B, C, gc, ρ, a)
        c1 = c1Fixed === nothing ? _c1Search(A, B, C, tab, wls, tol) : c1Fixed
        fit = _wlsFromSums(_sumsAt(A, B, C, tab, wls, c1)..., Q, wls)
        m = fit.scale
        b = fit.bkgrndCorr

        p = @alloc(Float64, Q)
        pg = @alloc(Float64, Q)
        pgg = @alloc(Float64, Q)
        gv = _envelope!(@alloc(Float64, Q), tab, c1)
        @inbounds @fastmath @simd for i in 1:Q
            g = gv[i]
            ŷ = A[i] + g * (B[i] + g * C[i])
            pi_ = w[i] * (y[i] - m * ŷ - b)
            p[i] = pi_
            pg[i] = pi_ * g
            pgg[i] = pi_ * g * g
        end
        ta = ntuple(c -> _dotcol(gc, c, p), Val(nA))
        tb = ntuple(i -> _dotcol(gc, nA + i, pg), Val(N))
        tc = _dotcol(gc, nA + N + 1, pgg)

        # ∂/∂ρ: B = −2ρ Σᵢ aᵢ G_i,ex and C = ρ² G_ex,ex
        acc_ρ = 0.0
        for i in 1:N
            acc_ρ += a[i] * tb[i]
        end
        d_ρ = -2 * acc_ρ + 2ρ * tc
        # ∂/∂sᵢ (i ≥ 2): A = Σ_{j≤k} wⱼₖ aⱼ aₖ Gⱼₖ gives 2 Σⱼ aⱼ Gᵢⱼ, B gives −2ρ G_i,ex
        grad = SVector{N,Float64}(
            ntuple(Val(N)) do i
                if i == 1
                    m * d_ρ
                else
                    acc = 0.0
                    for j in 1:N
                        acc += 2a[j] * ta[_pairCol(min(i, j), max(i, j), N)]
                    end
                    m * UNIT_OF_δρ * (acc - 2ρ * tb[i])
                end
            end,
        )
        ll = wlsProfLl(fit)
    end
    return ll, grad
end

"""
The model curve and its WLS fit at the given c1, with no search. This is the per-draw report
of a run that samples c1.

# Returns
- `(ŷ::Vector{Float64}, fit::WLSFit)`.

# Exceptions
- `WLSError`: as [`wlsFit`](@ref).
"""
function fixedC1Corrs(
    wls::WLSData, ξ::SVector{4,Float64}, fw::ForwardCache, tab::_C1Tables, c1::Float64,
)
    Q = length(tab.qvals)
    ŷ = Vector{Float64}(undef, Q)
    @no_escape begin
        A, B, C = @alloc(Float64, Q), @alloc(Float64, Q), @alloc(Float64, Q)
        _intensityTerms!(A, B, C, fw.gc, ξ[1], _contrasts(ξ))
        gv = _envelope!(@alloc(Float64, Q), tab, c1)
        @inbounds @fastmath @simd for i in 1:Q
            g = gv[i]
            ŷ[i] = A[i] + g * (B[i] + g * C[i])
        end
    end
    return ŷ, wlsFit(ŷ, wls)
end
