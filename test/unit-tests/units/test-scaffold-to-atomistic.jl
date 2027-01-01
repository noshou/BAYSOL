# SPDX-License-Identifier: GPL-3.0-or-later

include(joinpath(@__DIR__, "..", "testsetup.jl"))

module NtTest_scaffold

using Test
using BAYSOL.Hydrogenator: scaffoldFormat, scaffoldFrames, scaffoldTopology,
    isScaffoldInput,
    _interaction, _relaxInput, _splitFrames, _scaffoldManifest, _scaffoldTag,
    _tiamatMolecule, _uracilToThymine, _retryNaN,
    _cadnanoLattice, _cpuThreads, _formatArgs, _SCAFFOLD_SCRIPTS, convertScaffold,
    buildScaffold, ox2cif, ScaffoldTools, ScaffoldError
using BAYSOL.Scattering: ForwardCache, _meanCache, intensityTerms

@testset "scaffold chain: formats and inputs" begin
    mktempdir() do dir
        file(name, text) = (write(joinpath(dir, name), text); joinpath(dir, name))
        @test scaffoldFormat(file("a.json", "{\"vstrands\": []}")) === :cadnano
        @test scaffoldFormat(file("b.json", "{\"helices\": []}")) === :scadnano
        @test scaffoldFormat(file("c.dnajson", "{}")) === :tiamat
        @test scaffoldFormat(file("d.sc", "{\"helices\": [{}]}")) === :scadnano
        # a file that is not a scaffold fails at once, and its message names the file
        message(f) =
            try
                scaffoldFormat(f)
                ""
            catch err
                err isa ScaffoldError || rethrow()
                err.msg
            end
        @test occursin("c.json is not a scaffold file", message(file("c.json", "{}")))
        @test occursin("x.json is not valid JSON", message(file("x.json", "{\"a\"")))
        @test occursin("top level is not an object", message(file("y.json", "[1, 2]")))
        @test occursin("no `helices` list", message(file("z.sc", "{\"helices\": 3}")))
        @test occursin("not valid JSON", message(file("w.dnajson", "nope")))
        # a list that is not a list does not make a cadnano file
        @test occursin(
            "v.json is not a scaffold",
            message(file("v.json", "{\"vstrands\": 1}")),
        )
        @test scaffoldFormat("e.cndo") === :cando
        @test scaffoldFormat("f.pdb") === nothing
        @test _interaction(file("dna.top", "2 1\n1 A -1 1\n1 T 0 -1\n")) == "DNA2"
        @test _interaction(file("rna.top", "2 1\n1 A -1 1\n1 U 0 -1\n")) == "RNA2"
        @test _interaction(file("mix.top", "2 1\n1 T -1 1\n1 U 0 -1\n")) == "NA"
        # a Tiamat DNA design may label bases Uracil: they become T
        uracil = file("u.top", "2 1\n1 U -1 1\n123 U 0 -1\n")
        _uracilToThymine(uracil)
        @test read(uracil, String) == "2 1\n1 T -1 1\n123 T 0 -1\n"
        # a Tiamat DNA file may label bases Uracil
        tiamat = file("u.dnajson", "{\"molecule\": \"DNA\", \"type\": \"Uracil\"}")
        @test _tiamatMolecule(tiamat) == "DNA"
        @test _formatArgs(:tiamat, tiamat, "auto") ==
              ["--molecule=DNA", "--tiamat-version=2"]
        @test _tiamatMolecule(file("rna.dnajson", "{\"molecule\": \"RNA\"}")) == "RNA"
    end
    text = _relaxInput(:min, "t.top", "c.dat", "l.dat"; interaction = "DNA2")
    @test occursin("sim_type = min\n", text)
    @test !occursin("thermostat", text)
    text = _relaxInput(:md, "t.top", "c.dat", "l.dat"; interaction = "RNA2")
    @test occursin("interaction_type = RNA2\n", text)
    @test occursin("thermostat = langevin\n", text)
end

@testset "scaffold chain: every converter, with a stand-in program" begin
    mktempdir() do dir
        # The stand-in is a Julia script under the name of each converter: it records its
        # arguments and writes a topology and a configuration, as tacoxDNA does.
        src = joinpath(dir, "src")
        mkpath(src)
        body = join(
            [
                "name = splitext(ARGS[1])[1]",
                "write(\"args.txt\", join(ARGS, \" \"))",
                "write(name * \".top\", \"1 1\\n1 A -1 -1\\n\")",
                "write(name * \".oxdna\", \"t = 0\\n\")",
            ], "\n")
        for script in values(_SCAFFOLD_SCRIPTS)
            write(joinpath(src, script), body)
        end
        tools = ScaffoldTools(joinpath(Sys.BINDIR, Base.julia_exename()), src)
        inputs = Dict(
            :cadnano => "a.json", :scadnano => "a.sc", :cando => "a.cndo",
            :rpoly => "a.rpoly", :vhelix => "a.ma", :tiamat => "a.dnajson",
            :pdb => "a.pdb", :lammps => "a.lmp", :xyz => "a.xyz",
        )
        @test Set(keys(inputs)) == Set(keys(_SCAFFOLD_SCRIPTS))
        for (format, name) in inputs
            input = joinpath(dir, name)
            write(input, format === :cadnano ? "{\"vstrands\": []}" : "{}")
            work = joinpath(dir, "work-" * String(format))
            args = format === :cadnano ? ["sq"] : _formatArgs(format, input, "auto")
            top, conf = convertScaffold(tools, format, input, work; args)
            @test basename(top) == splitext(name)[1] * ".top"
            @test basename(conf) == splitext(name)[1] * ".oxdna"
            @test split(read(joinpath(work, "args.txt"), String)) == [name; args]
        end
        @test_throws ScaffoldError convertScaffold(tools, :nope, "a.json", dir)
        @test _formatArgs(:pdb, "", "auto") == ["53"]
        @test _formatArgs(:xyz, "", "auto") == ["--dsDNA", "--open"]
        @test _formatArgs(:cando, "", "auto") == String[]
        rna = joinpath(dir, "rna.dnajson")
        write(rna, "{\"molecule\": \"RNA\"}")
        @test _formatArgs(:tiamat, rna, "auto") ==
              ["--molecule=RNA", "--tiamat-version=2"]
        dna = joinpath(dir, "dna.dnajson")
        write(dna, "{\"molecule\": \"DNA\"}")
        @test _formatArgs(:tiamat, dna, "auto")[1] == "--molecule=DNA"
    end
end

@testset "scaffold chain: a NaN coordinate of OpenMM runs the step again" begin
    nan = ScaffoldError("openmm.OpenMMException: Particle coordinate is NaN.")
    runs = Ref(0)
    @test _retryNaN(() -> (runs[] += 1) < 2 ? throw(nan) : "ok") == "ok"
    @test runs[] == 2
    runs[] = 0
    @test_throws ScaffoldError _retryNaN(() -> (runs[] += 1; throw(nan)))
    @test runs[] == 3
    runs[] = 0
    @test_throws ScaffoldError _retryNaN(() -> (runs[] += 1; throw(ScaffoldError("no"))))
    @test runs[] == 1
end

@testset "scaffold chain: the CPU threads of OpenMM" begin
    # 0 is automatic: one core stays free, and there is always one thread
    @test _cpuThreads(0) == max(1, Sys.CPU_THREADS - 1)
    @test _cpuThreads(0) >= 1
    @test _cpuThreads(1) == 1
    @test _cpuThreads(6) == 6
    @test_throws ScaffoldError ox2cif(
        ScaffoldTools("", ""), "a.top", "a.dat", "a.cif"; threads = -1,
    )
end

@testset "scaffold chain: frames and reuse" begin
    mktempdir() do dir
        conf = joinpath(dir, "run.dat")
        write(conf, "t = 0\nb = 1 1 1\n1\nt = 5\nb = 1 1 1\n2\n")
        @test _splitFrames(conf) == ["t = 0\nb = 1 1 1\n1\n", "t = 5\nb = 1 1 1\n2\n"]
        top = joinpath(dir, "run.top")
        write(top, "1 1\n1 A -1 -1\n")
        @test scaffoldTopology(conf) == top
        @test scaffoldFrames(conf) == 2
        @test scaffoldFrames(joinpath(dir, "a.sc")) == 1
        @test isScaffoldInput(conf) && !isScaffoldInput("a.cif") && !isScaffoldInput(top)
        @test_throws ScaffoldError scaffoldTopology(joinpath(dir, "other.dat"))
        settings = string.([
            nothing, 27.0, 0.5, 2000, 1_000_000, 5.0, 10.0, 5000,
        ])
        out = joinpath(dir, "out")
        mkpath(out)
        tag = _scaffoldTag([conf, top], settings)
        cifs = [joinpath(out, "run_$(tag)_frame000$i.cif") for i in 1:2]
        foreach(cif -> write(cif, "x"), cifs)
        # A complete set of the same inputs and settings needs no program.
        none = ScaffoldTools("", "")
        @test buildScaffold(none, conf, out; topology = top) == cifs
        @test _scaffoldManifest([conf], settings) != _scaffoldManifest([top], settings)
    end
end

@testset "scaffold chain: cadnano lattice" begin
    file(n) =
        "{\"vstrands\": [{\"scaf\": [" * join(fill("[-1,-1,-1,-1]", n), ",") *
        "], \"stap\": []}]}"
    @test _cadnanoLattice(file(64), "auto") == "sq"
    @test _cadnanoLattice(file(42), "auto") == "he"
    @test _cadnanoLattice(file(672), "he") == "he"
    @test_throws ScaffoldError _cadnanoLattice(file(672), "auto")
    @test_throws ScaffoldError _cadnanoLattice("{}", "auto")
end

@testset "scaffold chain: the mean of an ensemble" begin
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
