# SPDX-License-Identifier: LGPL-3.0-or-later

# The profiled likelihood, part 1: the weighted least squares (WLS) fit of the scale and
# the background (`WLSData`, `wlsFit`, `wlsPredict`, `wlsProfLl`).

# ---------------------------------------------------------------------------
#   Weighted least squares for scale and background
# ---------------------------------------------------------------------------


# Fits `I_calc(q) = scale · I(q) + bkgrndCorr`. The data-only sums are precomputed in
# `WLSData`, so the hot path `wlsFit(yModel, data)` needs only three model sums:
#
#     SwI  = Σ wᵢ y_modelᵢ,   SwII = Σ wᵢ y_modelᵢ²,   SwIy = Σ wᵢ y_modelᵢ I_obsᵢ

Base.showerror(io::IO, e::WLSError) = print(io, "WLSError: ", e.msg)

"""
Construct the precomputed weighted data used by [`wlsFit`](@ref).

`iObs` and σ are assumed to stay unchanged for later fits.
"""
function WLSData(
    iObs::AbstractVector,
    σ::AbstractVector,
)
    n = length(iObs)

    length(σ) == n || throw(WLSError(
        "I_obs and σ must have equal length; got $n and $(length(σ))"))

    n ≥ 3 || throw(
        WLSError(
            "need n ≥ 3 points for a 2-parameter fit with a residual; got n = $n"),
    )

    T = promote_type(eltype(iObs), eltype(σ))

    weights = similar(iObs, T)

    sw = zero(T)
    swy = zero(T)
    swyy = zero(T)
    sumLogVar = zero(T)

    @inbounds for i in 1:n
        σi = σ[i]
        σi > 0 || throw(WLSError(
            "σ[$i] = $σi is not positive"))

        yi = iObs[i]
        wi = inv(σi * σi)

        weights[i] = wi

        sw += wi
        swy += wi * yi
        swyy += wi * yi * yi
        sumLogVar += 2 * log(σi)
    end

    return WLSData(
        iObs,
        weights,
        sw,
        swy,
        swyy,
        sumLogVar,
    )
end


"""
Fit scale and `bkgrndCorr` in

    I_calc(q) = scale·yModel(q) + bkgrndCorr

using precomputed [`WLSData`](@ref). Only the three model-dependent sums are computed here.
"""
function wlsFit(
    yModel::AbstractVector,
    data::WLSData,
)::WLSFit

    n = length(yModel)
    n == length(data.iObs) || throw(
        WLSError(
            "yModel and WLSData must have equal length; " *
            "got $n and $(length(data.iObs))",
        ),
    )

    T = promote_type(eltype(yModel), typeof(data.sw))

    swI  = zero(T)
    swII = zero(T)
    swIy = zero(T)

    iObs = data.iObs
    weights = data.weights

    @inbounds @fastmath @simd for i in 1:n
        wi = weights[i]
        xi = yModel[i]
        yi = iObs[i]

        swI += wi * xi
        swII += wi * xi * xi
        swIy += wi * xi * yi
    end

    return _wlsFromSums(swI, swII, swIy, n, data)
end

"""
The closed-form weighted least-squares fit behind [`wlsFit`](@ref). It takes the three
model-dependent sums Σwᵢyᵢ, Σwᵢyᵢ², Σwᵢyᵢ·Iᵢ (y = `yModel`, I = `iObs`) and the data-only
sums in `data`. The c1 search in [`profiledCorrs`](@ref) shares it, and gets those sums
without forming `yModel`.

# Arguments
- `SwI`, `swII`, `swIy`: the three model-dependent weighted sums.
- `n::Int`: number of data points.
- `data::WLSData`: the data-only sums.

# Returns
- `WLSFit{T}`, T the promoted type of the sums and the data.

# Exceptions
- `WLSError`: det(XᵀWX) ≤ 0 (the model is flat across the q-window).
"""
function _wlsFromSums(swI, swII, swIy, n::Int, data::WLSData)::WLSFit
    T = promote_type(typeof(swI), typeof(swII), typeof(swIy), typeof(data.sw))

    sw = data.sw
    swy = data.swy
    swyy = data.swyy

    detXtwx = swII * sw - swI * swI

    detXtwx > 0 || throw(
        WLSError(
            "det(XᵀWX) ≤ 0: yModel is flat across the q-window, " *
            "so scale is not determined",
        ),
    )

    scale = (sw * swIy - swI * swy) / detXtwx
    bkgrndCorr = (swII * swy - swI * swIy) / detXtwx

    chi2 = max(
        zero(T),
        swyy - scale * swIy - bkgrndCorr * swy,
    )

    return WLSFit{T}(
        scale,
        bkgrndCorr,
        chi2,
        n - 2,
        data.sumLogVar,
    )
end


"""
Convenience interface for a one-off weighted least-squares fit.

For repeated fits to the same data, build `WLSData(I_obs, σ)` once and use
`wlsFit(yModel, data)` instead.
"""
function wlsFit(
    yModel::AbstractVector,
    iObs::AbstractVector,
    σ::AbstractVector,
)::WLSFit
    return wlsFit(yModel, WLSData(iObs, σ))
end


"""
The fitted `I_calc` = f.scale .* `yModel` .+ `f.bkgrndCorr`.
"""
wlsPredict(f::WLSFit, yModel::AbstractVector) =
    f.scale .* yModel .+ f.bkgrndCorr


"""
χ²/dof.
"""
reducedChi2(f::WLSFit) = f.chi2 / f.dof


"""
Profile log-likelihood with scale and background fitted at their WLS optimum.
"""
wlsProfLl(f::WLSFit) = -(f.chi2 + f.sumLogVar) / 2 - (f.dof + 2) * LOG_TWO_PI / 2
