# SPDX-License-Identifier: GPL-3.0-or-later

include(joinpath(@__DIR__, "..", "testsetup.jl"))

module NtTest_design

using Test
using BAYSOL.Hydrogenator: designFormat, _interaction, _relaxInput,
    _splitFrames, _designManifest, buildDesign, DesignTools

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
        settings = string.([
            nothing, 27.0, 0.5, 2000, 1_000_000, 5.0, 10.0, 5000,
        ])
        out = joinpath(dir, "out")
        mkpath(out)
        write(joinpath(out, "run_design.json"), _designManifest([conf, top], settings))
        cifs = [joinpath(out, "run_frame000$i.cif") for i in 1:2]
        foreach(cif -> write(cif, "x"), cifs)
        # A complete set with an equal record needs no program.
        none = DesignTools("", "", "")
        @test buildDesign(none, conf, out; topology = top) == cifs
        @test _designManifest([conf], settings) != _designManifest([top], settings)
    end
end

end # module
