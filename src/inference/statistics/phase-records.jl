# SPDX-License-Identifier: GPL-3.0-or-later

# The run statistics, part 2: what each phase records. The settings of an attempt, the
# MAP search, the kink watch, the divergent draws, the chain tables and the stage
# timings.

"""
Records the settings an attempt actually used, as `_infer` received them, as rows of the
attempt's `settings` section.

# Returns
- `nothing`.

# Exceptions
- None.
"""
statSettings!(::Nothing, ::Any...) = nothing
statSettings!(b::StatBuffer, args...) = _safely(() -> _statSettings!(b, args...), b)
function _statSettings!(
    b::StatBuffer, seed::Seed{<:Real,N}, nSamples, nAdapt, δ, base, nChains,
    options::SamplerOptions,
) where {N}
    statRow!(b, "targetAccept", δ)
    statRow!(b, "nChains", nChains)
    statRow!(b, "nSamples", nSamples)
    statRow!(b, "nAdapt", nAdapt)
    statRow!(b, "nDraws", nSamples - nAdapt)
    statRow!(b, "rngSeed", base)
    statAttemptInfo!(b; seed = base, delta = δ, nAdapt = nAdapt, nDraws = nSamples - nAdapt)
    statRow!(b, "chainStartRadii", options.chainStartRadii)
    statRow!(b, "c1Mode", N == 4 ? "profiled" : "sampled (fifth parameter)")
    statRow!(b, "kinkWatch", options.watchKink)
    statRow!(b, "mapNStarts", options.mapNStarts)
    statRow!(b, "mapMaxIter", options.mapMaxIter)
    return nothing
end

"""
Records what a MAP search found. The first search of an attempt writes the `problem` and
`map search` sections. A re-whitening writes `map search again`, with `heading` as its first
line.

# Arguments
- `prob`: `(; pr, nQ, nAtoms, lMax)`, the priors and the size of the problem
    ([`statProblem`](@ref) of a seed).
- `sp`: the [`_SamplingSpace`](@ref) the search returned.
- `seconds`: how long the search took. The run measures it, not this function.

# Returns
- `nothing`.

# Exceptions
- None.
"""
statMapSearch!(::Nothing, ::Any...) = nothing
statMapSearch!(b::StatBuffer, args...) = _safely(() -> _statMapSearch!(b, args...), b)
function _statMapSearch!(b::StatBuffer, prob, sp::_SamplingSpace, seconds::Real,
    heading::AbstractString = "")
    pr = prob.pr
    text(l) = statText!(b, l)
    if isempty(heading)
        label = lock(() -> isempty(b.attempts) ? "" : last(b.attempts), b.lock)
        statSection!(b, "problem")
        foreach(text,
            fmtDiagHeader(label, prob.nQ, prob.nAtoms, prob.lMax, EXCL_VOL_CORR_TOL))
        text(
            fmtDiagSupport(pr.δρ₃_prior.μ, pr.δρ₃_prior.μ + pr.δρ₃_prior.σ,
                pr.δρ₁_prior.μ, pr.δρ₁_prior.μ + pr.δρ₁_prior.σ),
        )
        statSection!(b, "map search")
    else
        n = lock(() -> b.again += 1, b.lock)
        statSection!(b, n == 1 ? "map search again" : "map search again $n")
        text(heading)
    end
    text(fmtDiagMap(seconds, sp.nOk, sp.nStarts, sp.nModes, sp.whitened))
    text("L-BFGS starts (z space):")
    for r in sp.starts
        text(
            fmtDiagStart(r.start, r.feasible, r.f, r.iters, r.gConverged, r.iterLimit,
                r.evals, r.gNorm),
        )
    end
    isempty(sp.optima) ? text("MAP Hessian eigenvalues: unavailable (no optimum)") :
    text(fmtDiagHessian(MAP_HESS_EIG_FLOOR, collect(first(sp.optima).λ)))
    modes = [
        (; o.f, ξ = Ξ(SVector{4}((sp.μ .+ sp.σ .* o.z)[1:4]), pr), λ = collect(o.λ),
            logMass = o.logmass) for o in sp.optima
    ]
    foreach(text, fmtDiagModes(modes))
    statPhase!(b)
    return nothing
end

"The priors and size of a seed, as [`statMapSearch!`](@ref) takes them."
statProblem(seed::Seed) = (; pr = seed.pr, nQ = length(seed.fw.qvals),
    nAtoms = seed.fw.nAtoms, lMax = seed.fw.lMax)

"""
Records what the kink watch of chain `k` did: the checks made, the draws examined, how many
had two basins, and the draw count at which it fired (`0` if it did not fire).

# Returns
- `nothing`.

# Exceptions
- None.
"""
statKink!(::Nothing, ::Integer, ::Integer, ::Integer, ::Integer, ::Integer) = nothing
function statKink!(b::StatBuffer, k::Integer, checks::Integer, looked::Integer,
    two::Integer, at::Integer)
    checks == 0 && return nothing
    lock(() -> push!(b.kink, (k, checks, looked, two, at)), b.lock)
    return nothing
end

# The `kink check` section from what the chains recorded (nothing if none watched).
function _statKinkSection!(b::StatBuffer)
    rows = lock(b.lock) do
        r = sort(b.kink)
        empty!(b.kink)
        r
    end
    isempty(rows) && return nothing
    statSection!(b, "kink check")
    statTable!(b, ["chain", "checks", "drawsExamined", "drawsTwoBasins", "firedAtDraw"],
        [[k, c, l, t, a == 0 ? "none" : string(a)] for (k, c, l, t, a) in rows])
    return nothing
end

"""
The divergent draws of the run, one row each, in the order the attempts recorded them. Each
row is a `NamedTuple` `(; attempt, chain, draw, phase, xi, logπ, d_logπ, steps, depth)`:
the draw's iteration within its chain, its `phase` (`warm-up` or `sampling`), the first four
coordinates of ξ, log π, and log π minus the median log π of the chain's sampling draws (of
all its draws if it has none). It also gives the leapfrog steps and the tree depth of the
transition. The rows are the sampler's own per-draw records. They are not in the log; the
workbook's `divergences` sheet holds them.

# Returns
- `Vector{NamedTuple}`.

# Exceptions
- None.
"""
statDivergences(::Nothing) = NamedTuple[]
statDivergences(b::StatBuffer) = lock(() -> NamedTuple[r for r in b.divergences], b.lock)

# The divergent draws of every chain of the attempt, into the buffer's list.
function _statDivergences!(b::StatBuffer, runs, nAdapt::Integer)
    k = lock(() -> length(b.attempts), b.lock)
    rows = NamedTuple[]
    for r in runs
        (r.error === nothing && r.stats !== nothing) || continue
        st = r.stats
        ld = [s.log_density for s in st]
        post = ld[min(nAdapt+1, length(ld)):end]
        med = median(isempty(post) ? ld : post)
        for i in eachindex(st)
            st[i].numerical_error || continue
            push!(
                rows,
                (; attempt = k, chain = r.k, draw = i,
                    phase = i ≤ nAdapt ? "warm-up" : "sampling",
                    xi = Float64[r.ξ[i][j] for j in 1:min(4, length(r.ξ[i]))],
                    logπ = ld[i], d_logπ = ld[i] - med, steps = st[i].n_steps,
                    depth = st[i].tree_depth),
            )
        end
    end
    lock(() -> append!(b.divergences, rows), b.lock)
    return nothing
end

_skew(x) = (m = mean(x); s = std(x); mean(((x .- m) ./ s) .^ 3))

# Shape of the posterior along whitened axis `a`, from the draws. It gives the
# binned excess of −log π over ½ w_a² (1 for a Gaussian), and the second
# divided difference f''. A bin with fewer than `STAT_BIN_MIN` draws is `NaN`.
function _axisShape(W::AbstractMatrix, dℓ::AbstractVector, a::Integer)
    n = size(W, 2)
    wa = W[a, :]
    rest = [0.5 * (sum(abs2, @view W[:, i]) - wa[i]^2) for i in 1:n]
    g = dℓ .- rest                                   # ½ w_a² for a Gaussian target
    binMed(f, c, h) = (
        sel = findall(i -> abs(wa[i] - c) ≤ h, 1:n);
        length(sel) < STAT_BIN_MIN ? NaN : median(f.(sel))
    )
    ratio = [
        binMed(i -> g[i] / (0.5 * wa[i]^2), s, max(0.25, 0.1 * abs(s))) for
        s in DIAG_AXIS_S
    ]
    centres = -3.0:0.5:3.0
    xs = [
        (
            sel = findall(i -> abs(wa[i] - c) ≤ 0.25, 1:n);
            length(sel) < STAT_BIN_MIN ? NaN : median(wa[sel])
        ) for c in centres
    ]
    gs = [binMed(i -> g[i], c, 0.25) for c in centres]
    f2 = Float64[]
    at = Float64[]
    for j in 2:(length(centres)-1)
        x1, x2, x3 = xs[j-1], xs[j], xs[j+1]
        g1, g2, g3 = gs[j-1], gs[j], gs[j+1]
        all(isfinite, (x1, x2, x3, g1, g2, g3)) || continue
        push!(f2, 2 * ((g3 - g2) / (x3 - x2) - (g2 - g1) / (x2 - x1)) / (x3 - x1))
        push!(at, x2)
    end
    return (; ratio, f2, at)
end

# The c1 draws of chain `c` after warm-up, from the re-profiled c1, with their row indices.
function _c1AtBounds(ex, c, nAdapt)
    keep = findall(>(nAdapt), ex.rows[c])
    c1 = ex.c1[c][keep]
    return (; keep, c1)
end

# Wald-Wolfowitz runs test on the signs of `r`. Returns (runs, expected, z, two-sided p).
function _runsTest(r::AbstractVector)
    s = r .> 0
    np = count(s)
    nm = length(s) - np
    (np == 0 || nm == 0) && return (; runs = 1, expected = NaN, z = NaN, p = NaN)
    runs = 1 + count(i -> s[i] != s[i-1], 2:length(s))
    μ = 2np * nm / (np + nm) + 1
    v = (μ - 1) * (μ - 2) / (np + nm - 1)
    z = v > 0 ? (runs - μ) / sqrt(v) : NaN
    return (; runs, expected = μ, z, p = 2 * ccdf(Normal(), abs(z)))
end

"""
Records the chains of one sampling pass as sections of the attempt's block. The names and
columns are in [`STAT_SECTIONS`](@ref): `nuts`, `chains` (a row per chain), `chain totals`,
`posterior`, `bounds`, `axes`, `correlation`, `residuals`, `convergence`, `gate`, `modes`,
`health`, `c1 search`, `kink check`, and `stage timings`.

Everything is read from what the run holds, and nothing is replayed. The
curvature line is a lower bound of λ_max. The averages are over the draws of the
pooled chains. Divergent draws are listed by [`statDivergences`](@ref), not here.

# Arguments
- `pr`, `sp`: the priors of the seed, and the sampling space of the pass.
- `runs`: the chains (`_ChainRun`, all of them). `d` is the run's
    [`ChainDiagnostics`](@ref). `names` are the parameter names. `nSamples` and `nAdapt`
    are the sizes of the pass. `δ` is the target acceptance in percent, and `base` is the
    run's seed. `timing` is the run's stage log.
- `ex`: what the run holds besides the chains, `(; pk, rows, c1, curves, c1base, c1now,
    iObs, weights, cmin, cmax)`. These are the pooled chains' indices and kept rows, the c1
    and curves of the re-profile of those rows, the c1 search counters at the start and now,
    the observed intensities and weights, and the c1 bounds. If `ex` is `nothing`, the
    sections that need it say `unavailable`.

# Returns
- `nothing`.

# Exceptions
- None.
"""
statChains!(::Nothing, ::Any...) = nothing
statChains!(b::StatBuffer, args...) = _safely(() -> _statChains!(b, args...), b)
function _statChains!(b::StatBuffer, pr, sp::_SamplingSpace{N}, runs,
    d::ChainDiagnostics, names, nSamples::Integer, nAdapt::Integer, δ, base,
    timing, ex = nothing) where {N}
    part(f) = _safely(f, b)
    text(l) = statText!(b, l)
    usable(r) = r.error === nothing && r.stats !== nothing && length(r.stats) > nAdapt
    kept = [r for r in runs if usable(r) && d.pooled[r.k]]
    post(r) = (nAdapt+1):length(r.stats)
    ps = [s for r in kept for s in r.stats[post(r)]]
    pn = collect(String, names)
    length(pn) == N || (pn = ["p$i" for i in 1:N])
    nan(::Missing) = NaN
    nan(x) = x
    # the draws the posterior sections use: ξ, whitened w, and log π of the kept chains
    ξ = [x for r in kept for x in r.ξ[post(r)]]
    ld = [s.log_density for s in ps]
    tallies = [r.tally for r in kept]
    haveW = !isempty(kept) && all(!isnothing, tallies)
    W =
        haveW ? reduce(hcat, [t.ws[i] for (r, t) in zip(kept, tallies) for i in post(r)]) :
        zeros(N, 0)
    ε_reached = isempty(kept) ? NaN : mean(last(r.stats).step_size for r in kept)
    ε0s = filter(isfinite, [r.ε0 for r in kept])
    ε0 = isempty(ε0s) ? NaN : mean(ε0s)
    # the index into `ex.pk` of chain k, if it is pooled
    cIndex(k) = ex === nothing ? nothing : findfirst(==(k), ex.pk)

    part(() -> _statDivergences!(b, runs, nAdapt))

    part() do
        statSection!(b, "nuts")
        if isempty(ps)
            text("unavailable: no pooled draws after the warm-up")
            return nothing
        end
        steps = getproperty.(ps, :n_steps)
        depth = getproperty.(ps, :tree_depth)
        text(
            fmtDiagNuts(maximum(r.seconds for r in runs), ε0, ε_reached, mean(steps),
                mean(depth), mean(depth .>= 10), count(s -> s.numerical_error, ps)),
        )
        if all(r -> length(r.stats) == nSamples, kept)
            ns = [mean(r.stats[i].n_steps for r in kept) for i in 1:nSamples]
            text(fmtDiagWindows(ns, nSamples, nAdapt))
        else
            text("mean nSteps by window: unavailable (a chain has fewer iterations)")
        end
        text(
            fmtDiagAccept(mean(getproperty.(ps, :acceptance_rate)),
                mean(abs.(getproperty.(ps, :hamiltonian_energy_error)))),
        )
    end

    nPooled = 0
    nDivAll = 0
    nWarmDiv = 0
    part() do
        statSection!(b, "chains")
        rows = Vector{String}[]
        for r in runs
            k = r.k
            c = cIndex(k)
            tl = r.tally
            grads = tl === nothing ? missing : tl.nGrad
            bad = tl === nothing ? missing : tl.nNonFinite
            blank = (; k, start = d.startScale[k], mode = d.mode[k], pooled = d.pooled[k],
                nPost = 0, div = missing, warmDiv = missing, warmN = 0, ε = NaN,
                steps = NaN, accept = NaN, logπ = NaN, eSd = NaN, deep = NaN,
                bfmi = NaN, pin = NaN, grads, bad, note = "")
            if r.error !== nothing || r.stats === nothing
                push!(
                    rows,
                    fmtChainRow((; blank..., note = "chain stopped: " * d.reason[k])),
                )
                continue
            end
            st = r.stats
            nW = min(nAdapt, length(st))
            warmDiv = count(i -> st[i].numerical_error, 1:nW)
            if length(st) ≤ nAdapt || !d.pooled[k]
                push!(
                    rows,
                    fmtChainRow((; blank..., warmDiv, warmN = nW,
                        note = d.pooled[k] ? "no post-warm-up draws kept" :
                               "not pooled: " * d.reason[k])),
                )
                continue
            end
            pi = post(r)
            nd = count(i -> st[i].numerical_error, pi)
            nPooled += length(pi)
            nDivAll += nd
            nWarmDiv += warmDiv
            e = [st[i].hamiltonian_energy for i in pi]
            de = diff(e)
            bfmi =
                length(e) > 1 && sum(abs2, e .- mean(e)) > 0 ?
                sum(abs2, de) / sum(abs2, e .- mean(e)) : NaN
            pin = NaN
            if c !== nothing
                cc = _c1AtBounds(ex, c, nAdapt).c1
                isempty(cc) || (
                    pin = mean(
                        x ->
                            x ≤ ex.cmin + STAT_C1_PIN_TOL ||
                            x ≥ ex.cmax - STAT_C1_PIN_TOL,
                        cc,
                    )
                )
            end
            push!(
                rows,
                fmtChainRow((; k, start = d.startScale[k], mode = d.mode[k],
                    pooled = true, nPost = length(pi), div = nd, warmDiv, warmN = nW,
                    ε = mean(st[i].step_size for i in pi),
                    steps = mean(st[i].n_steps for i in pi),
                    accept = mean(st[i].acceptance_rate for i in pi),
                    logπ = mean(st[i].log_density for i in pi),
                    eSd = std(getproperty.(st[pi], :hamiltonian_energy_error)),
                    deep = mean(st[i].tree_depth ≥ 10 for i in pi), bfmi, pin, grads, bad,
                    note = "")),
            )
        end
        statTable!(b, CHAIN_COLUMNS, rows)
    end
    part() do
        statSection!(b, "chain totals")
        statRow!(b, "chainsRun", length(runs))
        statRow!(b, "chainsPooled", count(d.pooled))
        statRow!(b, "pooledDraws", nPooled)
        statRow!(b, "divergentDraws", nDivAll)
        statRow!(b, "warmupDivergentDraws", nWarmDiv)
    end
    part(() -> _statKinkSection!(b))

    # the draws in w: sd, covariance, skewness and ESS;
    # log π at the mode, the best draw, and the median
    part() do
        statSection!(b, "posterior")
        if !haveW || size(W, 2) < 2
            text("unavailable: no whitened draws of the pooled chains")
            return nothing
        end
        n = size(W, 2)
        text(fmtDiagPostW([std(W[i, :]) for i in 1:N]))
        cube = zeros(max(minimum(length.(post.(kept))), 0), length(kept), N)
        for (c, r) in enumerate(kept), (j, i) in enumerate(post(r))
            j ≤ size(cube, 1) || break
            for a in 1:N
                cube[j, c, a] = tallies[c].ws[i][a]
            end
        end
        essW = convergence(cube).ess
        text(fmtDiagCov(eigvals(Symmetric(cov(W'))), [_skew(W[i, :]) for i in 1:N], essW))
        text(fmtDiagEll(sp.logπ, maximum(ld), median(ld), N,
            quantile(Chisq(N), 0.5) / 2))
        Z = sp.ẑ .+ sp.S * W
        text(fmtDiagSdZ([std(Z[i, :]) for i in 1:N] ./ sqrt.(diag(sp.S * sp.S'))))
        return nothing
    end

    # distance to the prior bounds: the first four coordinates, and c1 if it is sampled
    part() do
        statSection!(b, "bounds")
        bnd = Any[(0.0, Inf), (pr.δρ₁_prior.μ, pr.δρ₁_prior.μ + pr.δρ₁_prior.σ),
            (pr.δρ₂_prior.μ, pr.δρ₂_prior.μ + pr.δρ₂_prior.σ),
            (pr.δρ₃_prior.μ, pr.δρ₃_prior.μ + pr.δρ₃_prior.σ)]
        N > 4 && ex !== nothing && push!(bnd, (ex.cmin, ex.cmax))
        rows = Vector{Any}[]
        for j in 1:min(N, length(bnd))
            xs = isempty(ξ) ? Float64[] : [x[j] for x in ξ]
            if length(xs) < 2
                push!(rows, [pn[j], missing, missing, missing, missing])
                continue
            end
            lo, hi = bnd[j]
            sdj = std(xs)
            md = median(xs)
            push!(
                rows,
                [pn[j], md, sdj, sdj > 0 ? min(md - lo, hi - md) / sdj : NaN,
                    sdj > 0 ? mean(x -> min(x - lo, hi - x) ≤ 0.1sdj, xs) : NaN],
            )
        end
        statTable!(b, ["coordinate", "median", "sd", "distanceSd", "shareNearBound"], rows)
    end

    # the shape along the whitened axes, from the draws
    part() do
        statSection!(b, "axes")
        if !haveW || size(W, 2) < 2STAT_BIN_MIN
            text("unavailable: too few whitened draws of the pooled chains")
            return nothing
        end
        dℓ = sp.logπ .- ld
        text(fmtDiagAxesHeading())
        shapes = [_axisShape(W, dℓ, a) for a in 1:N]
        foreach(a -> text(fmtDiagAxis(a, shapes[a].ratio)), 1:N)
        # c1 along the axis: the re-profiled c1 of the draws that lie along it
        w1 = Dict{Int,Vector{Tuple{Float64,Float64}}}(a => [] for a in 1:N)
        if ex !== nothing && haveW
            for (c, r) in enumerate(kept)
                ci = cIndex(r.k)
                ci === nothing && continue
                for (j, i) in enumerate(ex.rows[ci])
                    i > nAdapt || continue
                    w = tallies[c].ws[i]
                    nw = sum(abs2, w)
                    for a in 1:N
                        abs2(w[a]) ≥ 0.5nw && push!(w1[a], (w[a], ex.c1[ci][j]))
                    end
                end
            end
        end
        for a in 1:N
            f2 = shapes[a].f2
            cs = sort(w1[a]; by = first)
            c1 = last.(cs)
            jumps =
                length(c1) < 2 ? -1 :
                count(j -> abs(c1[j] - c1[j-1]) > STAT_C1_JUMP, 2:length(c1))
            im = isempty(f2) ? 0 : argmax(f2)
            text(
                fmtDiagScan(a, NaN, isempty(f2) ? NaN : median(f2),
                    isempty(f2) ? NaN : f2[im], isempty(f2) ? NaN : shapes[a].at[im],
                    isempty(c1) ? NaN : minimum(c1), isempty(c1) ? NaN : maximum(c1), jumps,
                ),
            )
        end
        text(
            fmtDiagCurvature(
                isempty(kept) || !haveW ? [NaN, NaN, NaN] :
                (
                    λ = reduce(vcat, [t.curvature[t.fromPost:end] for t in tallies]);
                    isempty(λ) ? [NaN, NaN, NaN] : [minimum(λ), median(λ), maximum(λ)]
                ),
                (
                    λ = haveW ?
                        reduce(vcat, [t.curvature[t.fromPost:end] for t in tallies]) :
                        Float64[];
                    isempty(λ) ? [NaN, NaN] : 2 ./ sqrt.([maximum(λ), median(λ)])
                ),
                ε_reached),
        )
        return nothing
    end

    part() do
        statSection!(b, "correlation")
        if length(ξ) < 3
            statTable!(b, ["parameter"], [["unavailable: no pooled draws"]])
            return nothing
        end
        X = reduce(hcat, [collect(Float64, x) for x in ξ])'
        C = cor(X)
        statTable!(b, vcat("parameter", pn), [vcat(pn[i], C[i, :]) for i in 1:N])
    end

    part() do
        statSection!(b, "residuals")
        if ex === nothing || isempty(kept)
            statUnavailable!(b, "residualSource", "no re-profiled draws")
            return nothing
        end
        best = (ld = -Inf, c = 0, j = 0)
        for r in kept
            ci = cIndex(r.k)
            ci === nothing && continue
            for (j, i) in enumerate(ex.rows[ci])
                i > nAdapt || continue
                l = r.stats[i].log_density
                (!r.stats[i].numerical_error && l > best.ld) &&
                    (best = (ld = l, c = ci, j = j))
            end
        end
        if best.c == 0 || length(ex.iObs) != size(ex.curves[best.c], 1)
            statUnavailable!(b, "residualSource", "no re-profiled curve of a draw")
            return nothing
        end
        res = (ex.iObs .- ex.curves[best.c][:, best.j]) .* sqrt.(ex.weights)
        dw = sum(abs2, diff(res)) / sum(abs2, res)
        rt = _runsTest(res)
        statRow!(
            b,
            "residualSource",
            "the best sampled draw (log π " *
            _pf("%.4f", best.ld) * ")",
        )
        statRow!(b, "residualCount", length(res))
        statRow!(b, "durbinWatson", dw)
        statRow!(b, "runsCount", rt.runs)
        statRow!(b, "runsExpected", rt.expected)
        statRow!(b, "runsZ", rt.z)
        statRow!(b, "runsP", rt.p)
    end

    problems = String[]
    nDiv = count(s -> s.numerical_error, ps)
    part() do
        statSection!(b, "convergence")
        pnames = vcat(pn, "logDensity")
        length(pnames) == length(d.rhat) || (pnames = ["p$i" for i in eachindex(d.rhat)])
        sds = [
            isempty(ξ) ? NaN :
            (
                i ≤ N ? std([x[i] for x in ξ]) : (length(ld) > 1 ? std(ld) : NaN)
            ) for i in eachindex(d.rhat)
        ]
        statTable!(
            b, ["parameter", "rhat", "essBulk", "essTail", "sd", "mcse"],
            [
                [pnames[i], d.rhat[i], d.ess[i], d.essTail[i], sds[i],
                    sds[i] / sqrt(d.ess[i])] for i in eachindex(d.rhat)
            ],
        )
    end
    part() do
        share = isempty(ps) ? NaN : nDiv / length(ps)
        append!(problems, _convergenceProblems(d))
        isnan(share) || share < MAX_DIVERGENT_RATE ||
            push!(
                problems,
                "the divergent share, $(round(100share; digits = 3)) %, is " *
                "not below $(100MAX_DIVERGENT_RATE) %",
            )
        statSection!(b, "gate")
        statRow!(b, "rhatMax", _worstRhat(d))
        statRow!(b, "essMin", _worstEss(d.ess))
        statRow!(b, "essTailMin", _worstEss(d.essTail))
        statRow!(b, "nDivergent", nDiv)
        isnan(share) ?
        statUnavailable!(b, "divergentShare", "no pooled draws after warm-up") :
        statRow!(b, "divergentShare", share)
        statRow!(
            b,
            "gate",
            isempty(problems) ? "passed" : "failed: " * join(problems, "; "),
        )
    end
    part() do
        statSection!(b, "modes")
        statRow!(b, "modes", length(d.modeWeight))
        statRow!(b, "modeWeights", d.modeWeight)
        statRow!(b, "modeLogMass", d.modeLogmass)
        statRow!(b, "modeLogMassErr", d.modeErr)
        statRow!(b, "weightsUncertain", d.weightsUncertain)
        statRow!(b, "rewhitenedNats", d.rewhitened)
    end
    part() do
        statSection!(b, "health")
        nLfAll = sum(r -> r.stats === nothing ? 0 : sum(getproperty.(r.stats, :n_steps)),
            runs)
        nLfPost = isempty(ps) ? 0 : sum(getproperty.(ps, :n_steps))
        essMin = _worstEss(d.ess)
        statRow!(b, "stepSizeInitial", ε0)
        statRow!(b, "stepSizeReached", ε_reached)
        statRow!(b, "leapfrogTotal", nLfAll)
        statRow!(b, "leapfrogSampling", nLfPost)
        statRow!(
            b,
            "leapfrogPerEss",
            isfinite(essMin) && essMin > 0 ? nLfAll / essMin : NaN,
        )
        withT = [r.tally for r in runs if r.tally !== nothing]
        if isempty(withT)
            statUnavailable!(b, "gradientEvals", "the chains kept no tally")
            statUnavailable!(b, "nonFiniteEvals", "the chains kept no tally")
        else
            statRow!(b, "gradientEvals", sum(t -> t.nGrad, withT))
            statRow!(b, "nonFiniteEvals", sum(t -> t.nNonFinite, withT))
        end
        statRow!(b, "curvatureSamples",
            haveW ? sum(t -> length(t.curvature) - t.fromPost + 1, tallies) : missing)
        if ex === nothing
            statUnavailable!(b, "c1AtLowerBound", "no re-profiled draws")
            statUnavailable!(b, "c1AtUpperBound", "no re-profiled draws")
        else
            cs = reduce(vcat, [_c1AtBounds(ex, c, nAdapt).c1 for c in eachindex(ex.pk)];
                init = Float64[])
            statRow!(b, "c1AtLowerBound",
                isempty(cs) ? NaN : mean(x -> x ≤ ex.cmin + STAT_C1_PIN_TOL, cs))
            statRow!(b, "c1AtUpperBound",
                isempty(cs) ? NaN : mean(x -> x ≥ ex.cmax - STAT_C1_PIN_TOL, cs))
        end
    end
    part() do
        statSection!(b, "c1 search")
        if ex === nothing
            statUnavailable!(b, "c1Solves", "no counters")
            return nothing
        end
        c = (;
            (
                k => getproperty(ex.c1now, k) - getproperty(ex.c1base, k) for
                k in keys(ex.c1now)
            )...
        )
        statRow!(b, "c1Solves", c.solves)
        statRow!(b, "c1BrentIterations", c.brentIters)
        statRow!(b, "c1BrentPerSolve", c.solves > 0 ? c.brentIters / c.solves : NaN)
        statRow!(b, "c1ScanAtEdge", c.scanEdge)
        statRow!(b, "c1WlsErrors", c.wlsErrors)
    end
    part(() -> statStages!(b, timing))
    statPhase!(b)
    return nothing
end

"""
Records the stage timings of the attempt, as the `stage timings` section. These are the
stages the run's timing log gained since [`statAttempt!`](@ref): name, seconds, JIT and GC
seconds, and notes.

# Returns
- `nothing`.

# Exceptions
- None.
"""
statStages!(::Nothing, ::Any) = nothing
statStages!(::StatBuffer, ::Nothing) = nothing
function statStages!(b::StatBuffer, timing::StageLog)
    stages = lock(timing.lock) do
        timing.stages[(b.stage0+1):end]
    end
    statSection!(b, "stage timings")
    statTable!(
        b, ["stage", "seconds", "jit", "gc", "notes"],
        [["  "^s.depth * s.name, s.seconds, s.compile, s.gc, s.note] for s in stages],
    )
    return nothing
end
