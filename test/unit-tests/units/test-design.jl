# SPDX-License-Identifier: GPL-3.0-or-later

include(joinpath(@__DIR__, "..", "testsetup.jl"))

module NtTest_design

using Test
using BAYSOL.Hydrogenator: designFormat, designFrames, designTopology, isDesignInput,
    _interaction, _relaxInput, _splitFrames, _designManifest, _designTag,
    _cadnanoLattice,
    buildDesign, DesignTools, DesignError
using BAYSOL.Scattering: ForwardCache, _meanCache, intensityTerms

@testset "design chain: formats and inputs" begin
    mktempdir() do dir
        file(name, text) = (write(joinpath(dir, name), text); joinpath(dir, name))
        @test designFormat(file("a.json", "{\"vstrands\": []}")) === :cadnano
        @test designFormat(file("b.json", "{\"helices\": []}")) === :scadnano
        @test designFormat(file("c.json", "{}")) === :tiamat
        @test designFormat("d.sc") === :scadnano
        @test designFormat("e.cndo") === :cando
        @test designFormat("f.pdb") === nothing
        @test _interaction(file("dna.top", "2 1\n1 A -1 1\n1 T 0 -1\n")) == "DNA2"
        @test _interaction(file("rna.top", "2 1\n1 A -1 1\n1 U 0 -1\n")) == "RNA2"
        @test _interaction(file("mix.top", "2 1\n1 T -1 1\n1 U 0 -1\n")) == "NA"
    end
    text = _relaxInput(:min, "t.top", "c.dat", "l.dat"; interaction = "DNA2")
    @test occursin("sim_type = min\n", text)
    @test !occursin("thermostat", text)
    text = _relaxInput(:md, "t.top", "c.dat", "l.dat"; interaction = "RNA2")
    @test occursin("interaction_type = RNA2\n", text)
    @test occursin("thermostat = langevin\n", text)
end

@testset "design chain: frames and reuse" begin
    mktempdir() do dir
        conf = joinpath(dir, "run.dat")
        write(conf, "t = 0\nb = 1 1 1\n1\nt = 5\nb = 1 1 1\n2\n")
        @test _splitFrames(conf) == ["t = 0\nb = 1 1 1\n1\n", "t = 5\nb = 1 1 1\n2\n"]
        top = joinpath(dir, "run.top")
        write(top, "1 1\n1 A -1 -1\n")
        @test designTopology(conf) == top
        @test designFrames(conf) == 2
        @test designFrames(joinpath(dir, "a.sc")) == 1
        @test isDesignInput(conf) && !isDesignInput("a.cif") && !isDesignInput(top)
        @test_throws DesignError designTopology(joinpath(dir, "other.dat"))
        settings = string.([
            nothing, 27.0, 0.5, 2000, 1_000_000, 5.0, 10.0, 5000,
        ])
        out = joinpath(dir, "out")
        mkpath(out)
        tag = _designTag([conf, top], settings)
        cifs = [joinpath(out, "run_$(tag)_frame000$i.cif") for i in 1:2]
        foreach(cif -> write(cif, "x"), cifs)
        # A complete set of the same inputs and settings needs no program.
        none = DesignTools("", "", "")
        @test buildDesign(none, conf, out; topology = top) == cifs
        @test _designManifest([conf], settings) != _designManifest([top], settings)
    end
end

@testset "design chain: cadnano lattice" begin
    file(n) =
        "{\"vstrands\": [{\"scaf\": [" * join(fill("[-1,-1,-1,-1]", n), ",") *
        "], \"stap\": []}]}"
    @test _cadnanoLattice(file(64), "auto") == "sq"
    @test _cadnanoLattice(file(42), "auto") == "he"
    @test _cadnanoLattice(file(672), "he") == "he"
    @test_throws DesignError _cadnanoLattice(file(672), "auto")
    @test_throws DesignError _cadnanoLattice("{}", "auto")
end

@testset "design chain: the mean of an ensemble" begin
    q = [0.1, 0.2]
    one(k) = ForwardCache(fill(Float64(k), 5, 5, 2), fill(Float64(k), 2, 15), q, 1.5,
        String[], 10, 3)
    mean = _meanCache([one(1), one(3)])
    @test all(==(2.0), mean.G) && all(==(2.0), mean.gc)
    @test mean.rM == 1.5 && mean.nAtoms == 10
    @test _meanCache([one(1)]).G == one(1).G
    @test_throws ArgumentError _meanCache(ForwardCache[])
    # I(q) is linear in G, so the mean G gives the mean of the intensities.
    δρ = (0.2, 0.1, 0.0)
    of(cache) = intensityTerms(cache, 0.33, δρ)
    @test all(of(mean)[1] .≈ (of(one(1))[1] .+ of(one(3))[1]) ./ 2)
end

end # module
