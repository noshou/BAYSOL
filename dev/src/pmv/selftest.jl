# SPDX-License-Identifier: LGPL-3.0-or-later

# regression checks on a synthetic table, no RISM or results.tsv (module SelfTest)

"the checks of the regression on a synthetic table (no RISM, no results.tsv)"
module SelfTest

using ...Common
using ..Config
using ..Tables
using ..Model
using LinearAlgebra
using Random: MersenneTwister
using Statistics: std
using Base.ScopedValues: with

export run_checks, main

const TOL = 1e-8

# Random group counts, a known beta, y = X beta + noise.
function synthetic(rng; n = 60, noise = 2.5)
    X = Float64.(rand(rng, 0:3, n, length(NAMES)))
    beta = 3 .* randn(rng, length(NAMES))
    return X, X * beta + noise .* randn(rng, n), beta
end

"""
    run_checks(; say = println) -> Vector{String}

Runs the checks (the posterior against a normal-equation solution, the hat-matrix LOO
against refits, recovery of a known beta, the alkanol prior slope, the results.tsv reader,
the electron count, the settings and the group counts of a molecule), reporting each with
`say`; the list of failed checks (empty when all pass).
"""
function run_checks(; say = println)
    rng = MersenneTwister(1)
    X, y, beta = synthetic(rng)
    m0 = zeros(length(NAMES))
    sd = fill(1e3, length(NAMES))   # flat prior: posterior mean ~ least squares
    bad = String[]
    function check(ok, what)
        say((ok ? "ok    " : "FAIL  ") * what)
        ok || push!(bad, what)
    end
    f = fit_arrays(X, y, m0, sd)
    check(isapprox(f.mn, X \ y; atol = 1e-4), "flat-prior posterior mean = least squares")
    check(isapprox(f.mn, beta; atol = 1.0), "known beta recovered (noise 2.5)")
    # informative prior: posterior mean = (P0 + X'X)^-1 (P0 m0 + X'y), checked directly
    m1, s1 = ones(length(m0)), fill(2.0, length(m0))
    P0 = Diagonal(1 ./ (s1 ./ S0) .^ 2)
    direct = (P0 + X' * X) \ (P0 * m1 + X' * y)
    check(isapprox(posterior(X, y, m1, s1)[1], direct; atol = TOL), "posterior mean")
    # hat-matrix LOO of ridge against explicit refits
    _, loo = ridge(X, y)
    ref = Float64[]
    for i in eachindex(y)
        k = setdiff(1:length(y), i)
        b, _ = ridge(X[k, :], y[k])
        push!(ref, y[i] - X[i, :]' * b)
    end
    check(isapprox(loo, ref; atol = 1e-6), "ridge LOO shortcut = explicit refits")
    zsd = std(f.z; corrected = false)
    check(0.6 < zsd < 1.5, "LOO z scores are standardised (sd $(round(zsd; digits = 2)))")
    kf = kfold_bayes(X, y, m0, sd, 5, MersenneTwister(2))
    check(rms(kf) < 4.0 && all(isfinite, kf), "k-fold residuals finite and small")
    psd = coefficient_sd(f.Vn, f.an, f.bn)
    check(all(>(0), psd), "coefficient sds positive")
    # prior slope: alkanols with R = 10 + 14 n give slope 14, CH2 centre CH2 - 14
    names = ["ethanol", "1-propanol", "1-butanol", "1-pentanol"]
    m, _, slope = prior(names, [10 + 14 * ALKANOLS[n] for n in names])
    check(abs(slope - 14) < 1e-6 && abs(m[1] - (CH2 - 14)) < 1e-6, "alkanol prior slope")
    check(total_sd(1.0, 1, NaN) == MIN_SD, "sd floor and single conformer")
    check(electrons("C22H42O11") == 262 && electrons("Na", 1) == 10, "electron count")
    mktempdir() do d
        p = joinpath(d, "results.tsv")
        write(p, "A\t2\t1.5\t0.1\t25\t0.5\t1e-6\nA\t3\t2.5\tnan\t25\t0.5\t1e-6\n")
        r = read_results(p)
        check(
            r["A"][1] == 3 && r["A"][2] == 2.5,
            "results.tsv: the last line of a name wins",
        )
        with(OUT => d) do
            check(
                results_path() == joinpath(d, "results.tsv"),
                "the results are written to results.tsv under --out")
        end
    end
    got = features("OCC(O)CC")   # 1,2-butanediol
    want = Dict("CH3_CH2" => 3, "CH_C" => 1, "OH" => 2, "rings" => 0)
    check(all(got[findfirst(==(k), NAMES)] == v for (k, v) in want), "group counts")
    return bad
end

"Prints one line per check; exit status 1 on any failure."
function main(_argv)::Int
    bad = run_checks()
    println(isempty(bad) ? "\nall checks passed" : "\n$(length(bad)) failed")
    return isempty(bad) ? 0 : 1
end

end
