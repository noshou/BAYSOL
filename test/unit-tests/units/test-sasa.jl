# SPDX-License-Identifier: GPL-3.0-or-later

include(joinpath(@__DIR__, "..", "testsetup.jl"))

using BAYSOL: Geometry
using BAYSOL.Geometry: sasa
using BAYSOL.Geometry:
    SHELL_MIN_POINTS, SHELL_SURFACE_DIRS, PROBE_RADIUS, SASA_EARLY_EXIT_DIRS
using BAYSOL.Geometry: blocked
using BAYSOL.MolecularStructure: MolecularStructure

# ---------------------------------------------------------------------------
# Hand-picked radii.
#
# Every molecule below is built with a fixed element -> radius table instead of
# the bundled SQLite radii DB, so the geometry under test is exactly what the
# test says it is and nothing here depends on `data/atomic_radii.sqlite3`.
# `MolecularStructure._build` takes the radii thunk directly.
# ---------------------------------------------------------------------------

# element letter -> radius (Å): `SASA_RADII`, in test/unit-tests/geometry.jl.
# SASA_RADII, sph, lattices
include(joinpath(@__DIR__, "..", "geometry.jl"))

function sasaMol(elms, crds)
    es = String[lowercase(e) for e in elms]
    return MolecularStructure._build(
        "sasa-test",
        es,
        crds,
        () -> Float64[SASA_RADII[e] for e in es],
    )
end

"Total solvent-accessible surface area of `mol`: the sum of the cloud's point areas."
sasaTotal(mol; kwargs...) = sum(Geometry.sasa(mol; kwargs...)[2])

"""
Relative tolerance on the analytic two-sphere-cap area. The cloud samples
`SHELL_SURFACE_DIRS` = 256 quasi-random directions per atom; the measured worst error
over the eight separations below is 0.92 %, so 3 % leaves ~3x headroom.
"""
const SASA_CAP_RTOL = 0.03

"Analytic area of a lone expanded sphere: 4π(r + probe)²."
sasaFull(r, probe) = 4π * (r + probe)^2

"""
Exposed area of one of two equal spheres of expanded radius ρ whose centres are
`d` apart (0 < d < 2ρ): the occluded part is a spherical cap of area
`2πρ(ρ - d/2)`, so the exposed part is `4πρ² - 2πρ(ρ - d/2)`.
"""
sasaCapExposed(ρ, d) = 4π * ρ^2 - 2π * ρ * (ρ - d / 2)

"""
Most accessible area the witness pass (`SASA_EARLY_EXIT_DIRS`) may lose: the shell
sampling's own measured worst error on the analytic two-sphere cap below (0.92 %), the
budget `SASA_EARLY_EXIT_DIRS` was chosen against.
"""
const SASA_WITNESS_LOSS_MAX = 0.0092


@testset "SASA" begin

    @testset "argument contract" begin
        m = sasaMol(["q"], [(0.0, 0.0, 0.0)])
        @test_throws DomainError Geometry.sasa(m; nTarget = 0)
        @test_throws DomainError Geometry.sasa(m; nTarget = -3)
        @test_throws DomainError Geometry.sasa(m; probe = -1e-9)
    end

    @testset "single isolated atom is analytically exact" begin
        # A lone atom has no other candidate, so EVERY sample direction is
        # exposed and the area is 4π(r+probe)² (to rounding), for any probe.
        for (el, r) in (("c", 0.5), ("a", 1.0), ("q", 1.5), ("d", 5.0))
            m = sasaMol([el], [(3.0, -2.0, 7.0)])   # centring puts it at the origin
            for probe in (0.0, 1.4, 2.5)
                @test sasaTotal(m; probe = probe) ≈ sasaFull(r, probe) rtol = 1e-12
            end
        end
    end

    @testset "two well-separated atoms: exact sum of two spheres" begin
        probe = 1.4
        m = sasaMol(["a", "b"], [(0.0, 0.0, 0.0), (50.0, 0.0, 0.0)])
        want = sasaFull(1.0, probe) + sasaFull(2.0, probe)
        @test sasaTotal(m; probe = probe) ≈ want rtol = 1e-12

        # exactly touching-but-not-overlapping expanded spheres:
        # ρ₁ + ρ₂ = 2.4 + 3.4 = 5.8, centres 6.0 apart -> still fully exposed.
        m2 = sasaMol(["a", "b"], [(0.0, 0.0, 0.0), (6.0, 0.0, 0.0)])
        want = sasaFull(1.0, probe) + sasaFull(2.0, probe)
        @test sasaTotal(m2; probe = probe) ≈ want rtol = 1e-12
    end

    @testset "complete engulfment: the inner atom contributes nothing" begin
        # r_small = 0.5, r_large = 5.0, probe = 1.0, centres 1.0 apart: the small
        # atom's whole expanded sphere is strictly inside the large one, so the
        # total is the host's full analytic area.
        probe = 1.0
        m = sasaMol(["d", "c"], [(0.0, 0.0, 0.0), (1.0, 0.0, 0.0)])
        @test sasaTotal(m; probe = probe) ≈ sasaFull(5.0, probe) rtol = 1e-12

        # concentric variant (d = 0) with strictly different radii is the same
        # clean case: ρ_small = 2.4 < ρ_large = 3.4.
        mc = sasaMol(["a", "b"], [(0.0, 0.0, 0.0), (0.0, 0.0, 0.0)])
        @test sasaTotal(mc; probe = 1.4) ≈ sasaFull(2.0, 1.4) rtol = 1e-12
    end

    @testset "coincident identical atoms are exactly zero" begin
        # `classify` decides it before any point is generated: d = 0 and
        # ρᵢ = ρⱼ means each atom is engulfed by the other, so neither has a surface.
        m = sasaMol(["q", "q"], [(0.0, 0.0, 0.0), (0.0, 0.0, 0.0)])
        pts, areas, _ = Geometry.sasa(m; probe = 1.4)
        @test isempty(areas) && size(pts) == (3, 0)
    end

    @testset "analytic spherical cap (strongest correctness check)" begin
        # Two equal spheres, expanded radius ρ = 2.9, centres d apart with
        # 0 < d < 2ρ. The total exposed area is 2·(4πρ² - 2πρ(ρ - d/2)) exactly.
        # The cloud samples 256 quasi-random directions per atom, so the tolerance
        # is a few percent, not the 1e-4 of a 40 000-point count.
        probe = 1.4
        ρ = 1.5 + probe
        for d in (0.5, 1.0, 1.7, 2.5, 3.3, 4.2, 5.0, 5.7)
            @test 0.0 < d < 2ρ
            exact = 2 * sasaCapExposed(ρ, d)
            m = sasaMol(["q", "q"], [(0.0, 0.0, 0.0), (d, 0.0, 0.0)])
            @test abs(sasaTotal(m; probe = probe) - exact) < SASA_CAP_RTOL * exact
        end
    end

    @testset "determinism (quasi-random, not random)" begin
        probe = 1.4
        els, crds = ["q", "a", "b", "c"],
        [(0.0, 0.0, 0.0), (2.0, 0.0, 0.0), (0.0, 3.0, 0.0), (1.0, 1.0, 1.0)]
        m = sasaMol(els, crds)
        ref = Geometry.sasa(m; probe = probe)
        # `sasa` gives (areas, weights, bead classes): the numbers agree to rounding, the
        # classes exactly
        same(a, b) = a[1] ≈ b[1] && a[2] ≈ b[2] && a[3] == b[3]
        for _ in 1:3
            @test same(Geometry.sasa(m; probe = probe), ref)
        end
        # a freshly-built but geometrically identical molecule agrees too
        @test same(Geometry.sasa(sasaMol(els, crds); probe = probe), ref)
    end

    @testset "probe scaling on a lone atom is exactly (r + probe)²" begin
        m = sasaMol(["a"], [(1.0, 2.0, 3.0)])         # r = 1.0
        v0 = sasaTotal(m; probe = 0.0)
        v1 = sasaTotal(m; probe = 1.5)
        v2 = sasaTotal(m; probe = 4.0)
        @test v0 ≈ sasaFull(1.0, 0.0) rtol = 1e-12
        @test v1 / v0 ≈ (2.5 / 1.0)^2 rtol = 1e-12
        @test v2 / v0 ≈ (5.0 / 1.0)^2 rtol = 1e-12
    end

    @testset "blocked (point test) unit tests" begin
        # atom 1 at origin (r = 1.0), atom 2 at x = 3.0 (r = 1.0), probe = 0.5
        # -> expanded radii 1.5 each.
        crds = [0.0 3.0; 0.0 0.0; 0.0 0.0]
        rads = [1.0, 1.0]
        probe = 0.5

        # strictly inside candidate 2's expanded sphere
        @test blocked((3.2, 0.0, 0.0), [1, 2], crds, rads, probe, 1)
        @test blocked((3.0, 0.4, -0.3), [2], crds, rads, probe, 1)

        # strictly outside every candidate's expanded sphere
        @test !blocked((10.0, 0.0, 0.0), [1, 2], crds, rads, probe, 1)
        @test !blocked((1.5 + 1e-9, 0.0, 0.0), [1, 2], crds, rads, probe, 2)

        # `self` is skipped even for a point ON self's own expanded sphere ...
        @test !blocked((1.5, 0.0, 0.0), [1], crds, rads, probe, 1)
        @test !blocked((0.0, 0.0, 1.5), [1], crds, rads, probe, 1)
        # ... and even for a point deep INSIDE self (self's own centre)
        @test !blocked((0.0, 0.0, 0.0), [1], crds, rads, probe, 1)
        @test !blocked((0.0, 0.0, 0.0), [1, 2], crds, rads, probe, 1)
        # the same point IS occluded once atom 1 is not `self`
        @test blocked((0.0, 0.0, 0.0), [1, 2], crds, rads, probe, 2)

        # degenerate candidate lists
        @test !blocked((0.0, 0.0, 0.0), Int[], crds, rads, probe, 1)
        # inside 2, but not a candidate
        @test !blocked((3.0, 0.0, 0.0), Int[], crds, rads, probe, 1)
        @test !blocked((3.0, 0.0, 0.0), [2], crds, rads, probe, 2)     # only self

        # boundary: `dst² ≤ ρ_c²` is inclusive, so exactly on the surface counts
        @test blocked((1.5, 0.0, 0.0), [1], crds, rads, probe, 2)

        # probe widens the occluding sphere
        @test !blocked((2.0, 0.0, 0.0), [1], crds, rads, 0.5, 2)   # ρ = 1.5 < 2.0
        @test blocked((2.0, 0.0, 0.0), [1], crds, rads, 1.5, 2)    # ρ = 2.5 > 2.0

        @test blocked((3.2, 0.0, 0.0), [1, 2], crds, rads, probe, 1) isa Bool
    end

    @testset "sasa: the accessible surface as a point cloud" begin
        # A lone atom is ALL_EXPOSED, so every sampled direction survives and
        # each stands for an exact 1/nPts of the analytic sphere.
        probe = 1.4
        r = 1.5
        ρ = r + probe
        # a lone atom is ALL_EXPOSED; its area is small enough that the derived
        # budget floors at SHELL_MIN_POINTS, and every bead carries an equal share
        m = sasaMol(["q"], [(3.0, -2.0, 7.0)])
        pts, pa, cls = Geometry.sasa(m; probe = probe)

        @test size(pts) == (3, SHELL_MIN_POINTS)
        @test length(pa) == SHELL_MIN_POINTS
        @test all(a -> a ≈ 4π * ρ^2 / SHELL_MIN_POINTS, pa)
        @test sum(pa) ≈ sasaFull(r, probe)
        @test all(==(Geometry.CONVEX), cls)      # a lone sphere is convex everywhere

        # an explicit budget overrides the derived one
        pe, _, _ = Geometry.sasa(m; probe = probe, nTarget = 200)
        @test size(pe, 2) == 200

        # every point sits on the expanded sphere, in the molecule's own centred frame .
        atom = MolecularStructure.coordsCartesian(m)[:, 1]
        for k in axes(pts, 2)
            @test isapprox(
                sqrt(sum(abs2, pts[:, k] .- atom)),
                ρ;
                atol = 1e-1 * DEFAULT_ATOL,
            )
        end

        # A fully engulfed atom contributes no points at all: the cloud is the
        # accessible surface, and it has none.
        mc = sasaMol(["a", "b"], [(0.0, 0.0, 0.0), (0.0, 0.0, 0.0)])
        pc, ac, _ = Geometry.sasa(mc; probe = probe)
        # both atoms are coincident; the larger engulfs the smaller, so at most
        # one atom's worth of points can survive
        @test size(pc, 2) == length(ac)
        @test size(pc, 2) ≤ SHELL_SURFACE_DIRS

        # Total cloud area tracks the analytic exposed area of two overlapping
        # equal spheres (radius 1.5 + probe, centres 2.0 apart).
        m2 = sasaMol(["q", "q"], [(0.0, 0.0, 0.0), (2.0, 0.0, 0.0)])
        _, pa2, _ = Geometry.sasa(m2; probe = probe)
        @test isapprox(sum(pa2), 2 * sasaCapExposed(1.5 + probe, 2.0); rtol = 1e-2)

        # the budget caps the cloud and preserves the area it represents
        for n in (16, 64, 256)
            pn, an, _ = Geometry.sasa(m2; probe = probe, nTarget = n)
            @test size(pn, 2) ≤ n
            @test isapprox(sum(an), sum(pa2); rtol = 5e-2)
        end

        @test_throws DomainError Geometry.sasa(m2; nTarget = 0)
        @test_throws DomainError Geometry.sasa(m2; nTarget = -3)
        @test_throws DomainError Geometry.sasa(m2; probe = -1e-9)

        # a sealed void inside a dense shell is CAVITY throughout, while the
        # same construction with no void has none; detection holds while the
        # void fits inside the ray range and degrades to open surface past it.
        # (`sph` comes from test/unit-tests/geometry.jl, included at the top.)
        for R in (4.0, 5.0, 6.0)
            hp, _, hc = Geometry.sasa(
                sasaMol(fill("q", 300), sph(R, 300)); probe = probe)
            inner = [k for k in axes(hp, 2) if sqrt(sum(abs2, hp[:, k])) < R]
            @test !isempty(inner)
            @test all(k -> hc[k] == Geometry.CAVITY, inner)
        end
    end

    @testset "_sasaLoop: vectorized cap test and witness pass" begin
        # dense 5×5×5 lattice (buried interior, partly exposed faces and edges) plus one
        # isolated, fully exposed atom
        probe = 1.4
        crds = witnessLattice()
        m = sasaMol(fill("q", length(crds)), crds)
        xyz = MolecularStructure.coordsCartesian(m)
        rads = MolecularStructure.radii(m)
        rmax = MolecularStructure.rMax(m)
        tree = MolecularStructure.neighbourTree(m)
        pmap = BAYSOL.Geometry.plasticPoints(SHELL_SURFACE_DIRS)

        # reference: every direction through the per-point `blocked` test
        refCounts = map(axes(xyz, 2)) do i
            ρ = rads[i] + probe
            cand = Geometry.inrange(tree, xyz[:, i], ρ + rmax + probe)
            count(
                u ->
                    !blocked(
                        (xyz[1, i] + ρ * u[1], xyz[2, i] + ρ * u[2], xyz[3, i] + ρ * u[3]),
                        cand, xyz, rads, probe, i), pmap)
        end
        @test any(==(0), refCounts) && any(==(SHELL_SURFACE_DIRS), refCounts) &&
              any(c -> 0 < c < SHELL_SURFACE_DIRS, refCounts)

        # witness pass off (nOcc = nPts): exactly the reference
        _, _, _, c0 = Geometry._sasaLoop(
            tree,
            xyz,
            rads,
            rmax,
            pmap,
            probe,
            SHELL_SURFACE_DIRS,
            SHELL_SURFACE_DIRS,
        )
        @test c0 == refCounts

        # witness pass on: an atom bails iff none of its first SASA_EARLY_EXIT_DIRS
        # directions is open, and every other atom is unchanged
        _, _, _, c1 = Geometry._sasaLoop(
            tree,
            xyz,
            rads,
            rmax,
            pmap,
            probe,
            SHELL_SURFACE_DIRS,
            SASA_EARLY_EXIT_DIRS,
        )
        for i in axes(xyz, 2)
            ρ = rads[i] + probe
            cand = Geometry.inrange(tree, xyz[:, i], ρ + rmax + probe)
            openPrefix = any(
                u ->
                    !blocked(
                        (xyz[1, i] + ρ * u[1], xyz[2, i] + ρ * u[2], xyz[3, i] + ρ * u[3]),
                        cand, xyz, rads, probe, i), pmap[1:SASA_EARLY_EXIT_DIRS])
            @test c1[i] == (openPrefix ? refCounts[i] : 0)
        end
    end

    @testset "witness pass: large atoms at the surface (gauge of lost area)" begin
        # One large atom (r = 2.0, 3.48 = largest on file, 5.0) on the face of a dense
        # lattice, swept through the depths where only a sliver of it is exposed: the
        # regime where an exposed atom can have no open point among its first
        # SASA_EARLY_EXIT_DIRS directions and bail. Compares every case against the
        # pass turned off (nOcc = nPts) and logs the lost area. (`surfaceAtomCases`,
        # `jitteredLattice` come from test/unit-tests/geometry.jl.)
        probe = 1.4
        pmap = BAYSOL.Geometry.plasticPoints(SHELL_SURFACE_DIRS)
        # large atom's area, pass off / on
        area = Dict(r => [0.0, 0.0] for (_, r) in SURFACE_ATOM_RADII)
        # exposed, sliver (≤ 5 %), bailed cases
        cnt = Dict(r => [0, 0, 0] for (_, r) in SURFACE_ATOM_RADII)
        totOff = 0.0
        totOn = 0.0
        for c in surfaceAtomCases(; probe = probe)
            m             = sasaMol(c.elms, c.crds)
            xyz           = MolecularStructure.coordsCartesian(m)
            rads          = MolecularStructure.radii(m)
            rmax          = MolecularStructure.rMax(m)
            tree          = MolecularStructure.neighbourTree(m)
            args          = (tree, xyz, rads, rmax, pmap, probe, SHELL_SURFACE_DIRS)
            _, _, _, cOff = Geometry._sasaLoop(args..., SHELL_SURFACE_DIRS)
            _, _, _, cOn  = Geometry._sasaLoop(args..., SASA_EARLY_EXIT_DIRS)
            w             = [4π * (r + probe)^2 / SHELL_SURFACE_DIRS for r in rads]

            # the pass only ever drops a whole atom, and only one whose true exposure is
            # within the rule-of-three bound of SASA_EARLY_EXIT_DIRS
            @test all(i -> cOn[i] == cOff[i] || cOn[i] == 0, eachindex(cOn))
            @test all(
                i ->
                    cOn[i] == cOff[i] ||
                    cOff[i] / SHELL_SURFACE_DIRS ≤ 3 / SASA_EARLY_EXIT_DIRS,
                eachindex(cOn),
            )

            totOff += sum(cOff .* w)
            totOn += sum(cOn .* w)
            a = area[c.r]
            n = cnt[c.r]
            a[1] += cOff[end] * w[end]
            a[2] += cOn[end] * w[end]
            cOff[end] > 0 && (n[1] += 1)
            0 < cOff[end] ≤ 0.05 * SHELL_SURFACE_DIRS && (n[2] += 1)
            cOff[end] > 0 && cOn[end] == 0 && (n[3] += 1)
        end
        for (_, r) in SURFACE_ATOM_RADII
            a = area[r]
            n = cnt[r]
            @test n[2] > 0                           # the sweep reaches the sliver regime
            loss = 1 - a[2] / a[1]
            @test loss ≤ SASA_WITNESS_LOSS_MAX
            @info "witness pass, large surface atom r = $(r) Å: exposed in $(n[1]) cases " *
                  (
                      "($(n[2]) sliver ≤ 5 %), $(n[3]) bailed; " *
                      "its area $(round(a[1]; digits = 1)) → "
                  ) *
                  "$(round(a[2]; digits = 1)) Å² (lost $(round(100loss; digits = 2)) %)"
        end
        @test 1 - totOn / totOff ≤ SASA_WITNESS_LOSS_MAX
        @info "witness pass, all surface-atom cases: $(round(totOff; digits = 1)) → " *
              (
                  "$(round(totOn; digits = 1)) Å² (lost " *
                  "$(round(100(1 - totOn / totOff); digits = 3)) %; "
              ) *
              "budget $(round(100SASA_WITNESS_LOSS_MAX; digits = 2)) %)"
    end

    @testset "SASA draws from the hoisted PlasticSequence module" begin
        # SASA's sampling is the plastic sequence, now hoisted out into its own
        # domain-agnostic module; its own behaviour is covered in
        # test-plasticmap.jl, this just confirms the dependency is reachable
        # and functional from here.
        @test length(BAYSOL.Geometry.plasticPoints(8)) == 8
    end
    @testset "sasa: the shell settings are keywords (defaults unchanged, changes act)" begin
        # a 3×3×3 block of atoms
        m = sasaMol(
            fill("c", 27),
            [(2.4i, 2.4j, 2.4k) for i in 0:2 for j in 0:2 for k in 0:2],
        )
        base = Geometry.sasa(m)
        countOf(r) = size(r[1], 2)
        # every keyword at its constant is the default
        same = Geometry.sasa(
            m; shellAreaPerPoint = Geometry.SHELL_AREA_PER_POINT,
            shellMinPoints = SHELL_MIN_POINTS, shellSurfaceDirs = SHELL_SURFACE_DIRS,
            sasaEarlyExitDirs = SASA_EARLY_EXIT_DIRS,
            beadRayRange = Geometry.BEAD_RAY_RANGE,
            beadRayDirs = Geometry.BEAD_RAY_DIRS,
        )
        @test same == base
        # the budget is the area's, not the floor
        @test countOf(base) > SHELL_MIN_POINTS
        # the budget: each bead stands for more area, so there are fewer of them; the floor
        # holds a small budget up
        @test countOf(Geometry.sasa(m; shellAreaPerPoint = 8.0)) < countOf(base)
        @test countOf(
            Geometry.sasa(m; shellAreaPerPoint = 1e6, shellMinPoints = 70),
        ) ==
              70
        # the directions per atom, and the witness pass (off at
        # sasaEarlyExitDirs == shellSurfaceDirs: it can only add area)
        @test Geometry.sasa(m; shellSurfaceDirs = 128)[1] != base[1]
        full = Geometry.sasa(m; sasaEarlyExitDirs = SHELL_SURFACE_DIRS)
        @test sum(full[2]) ≥ sum(base[2]) - 1e-9
        # no bead has a neighbour within a vanishing range: all are open surface
        @test all(==(Geometry.CONVEX), Geometry.sasa(m; beadRayRange = 1e-3)[3])
        @test Geometry.sasa(m; beadRayDirs = 1)[3] isa Vector{Geometry.BeadClass}
        # the limits of the settings
        for bad in (
            (; shellAreaPerPoint = 0.0), (; shellMinPoints = 0),
            (; shellSurfaceDirs = 0), (; sasaEarlyExitDirs = SHELL_SURFACE_DIRS + 1),
            (; sasaEarlyExitDirs = 0),
            (; beadRayRange = 0.0), (; beadRayDirs = 0),
        )
            @test_throws DomainError Geometry.sasa(m; bad...)
        end
    end
end
