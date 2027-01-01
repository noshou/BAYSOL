# SPDX-License-Identifier: GPL-3.0-or-later

# The scaffold chain on real files, one for each of the nine formats: the tacoxDNA
# converter, the oxDNA relaxation, then OAT and OpenMM to mmCIF. It runs the frozen program
# `baysol-pytools` named by BAYSOL_PYTOOLS. Without the variable, the test prints one
# `skipped:` line. With a variable that names a missing file, the test fails.
# Each format is the archive `test/fixtures/scaffold/<format>.7z` (README.md there).

include(joinpath(@__DIR__, "..", "testsetup.jl"))

module NtTest_scaffoldReal

using Test
using BAYSOL
using BAYSOL.BulkElectronDensity: Solute, NonBiological
using BAYSOL.Hydrogenator: buildScaffold, scaffoldFormat, scaffoldTools
using BAYSOL.MolecularStructure: LocalPathSource

# One molecule in every format: the 28 bp DNA duplex of SASBDB SASDQ69.
# Each converted structure but that of rpoly (always a ring) is fitted
# against the curve of that entry. The file is `<folder>/<name>` in the
# archive of `<folder>` (README.md there says how each was made).
const CASES = [
    (format = :cadnano, file = "cadnano/duplex.json"),
    (format = :scadnano, file = "scadnano/duplex.scadnano"),
    (format = :cando, file = "cando/duplex.cndo"),
    (format = :rpoly, file = "rpoly/duplex.rpoly"),
    (format = :vhelix, file = "vhelix/duplex.ma"),
    (format = :tiamat, file = "tiamat/duplex.dnajson"),
    (format = :pdb, file = "pdb/duplex.pdb"),
    (format = :lammps, file = "lammps/duplex.lammps"),
    (format = :xyz, file = "xyz/duplex.xyz"),
]

# A short oxDNA molecular dynamics and a short OpenMM minimization: the test checks the code
# path, not the physics. The production defaults are `RELAX_MD_STEPS` and
# `MINIMIZE_ITERATIONS`.
const TEST_MD_STEPS = 2000
const TEST_MINIMIZE_ITERATIONS = 25

# the buffer and the conditions of test/fitting_tests/SASDQ69/SASDQ69.jl
const SOLUTES = Solute[
    NonBiological(0.100, 0.001, "potassium chloride"),
    NonBiological(0.050, 0.001, "tris"),
    NonBiological(0.001, 0.00002, "dtt"),
    NonBiological(0.047481, 0.001219, "chloride"),
]
const ENERGY_EV = 12398.42  # 1.0 Å
const PH, σ_PH = 7.0, 0.1
const TEMPERATURE_C = 24.9
# a short sampler run: enough to check the fit path and a rough χ²
const TEST_DRAWS, TEST_ADAPT = 300, 150
# the duplex fits the curve at χ² 0.97 to 1.05; above this the structure is wrong
const MAX_CHI2 = 2.0
# A duplex output against the deposited model: the radius of gyration, and the share of the
# base pairs that are still paired. Over 10 to 12 runs, intact duplexes gave a size of 0.95
# to 1.07 and 20 to 28 of 28 pairs; a duplex that fell apart gave 1 to 13 pairs.
const RG_TOLERANCE = 0.10
const MIN_PAIRED = 0.6
# the largest distance (Å) from the N1 of a purine to the N3 of its partner
const PAIR_DISTANCE = 3.6

"""
The share of the purines of the `_atom_site` rows that have a pyrimidine of another chain
within [`PAIR_DISTANCE`](@ref) (N1 to N3).
"""
function _paired(header, rows)
    column(name) = _column(header, name)
    chain, residue, atom = column("auth_asym_id"), column("label_comp_id"),
    column("label_atom_id")
    xyz = (column("Cartn_x"), column("Cartn_y"), column("Cartn_z"))
    purines, pyrimidines = Tuple{String,NTuple{3,Float64}}[],
    Tuple{String,NTuple{3,Float64}}[]
    for f in _fields.(rows)
        name, base = strip(f[atom], '"'), f[residue]
        at = () -> (String(f[chain]), ntuple(k -> parse(Float64, f[xyz[k]]), 3))
        name == "N1" && base in ("DA", "DG") && push!(purines, at())
        name == "N3" && base in ("DC", "DT") && push!(pyrimidines, at())
    end
    paired = count(purines) do (c, p)
        any(((d, q),) -> d != c && sum(abs2, p .- q) < PAIR_DISTANCE^2, pyrimidines)
    end
    return paired / length(purines)
end

"The radius of gyration (Å) of the points `xyz`."
function _radius(xyz::Vector{NTuple{3,Float64}})
    centre = ntuple(k -> sum(p -> p[k], xyz) / length(xyz), 3)
    return sqrt(sum(p -> sum(abs2, p .- centre), xyz) / length(xyz))
end

"The radius of gyration of the deposited model of SASDQ69."
function _depositedRadius()
    folder = Main.fixtureDir("experiments", "SASDQ69")
    xyz = NTuple{3,Float64}[]
    for line in eachline(joinpath(folder, "SASDQ69_fit1_model1.pdb"))
        startswith(line, "ATOM") || continue
        push!(xyz, ntuple(k -> parse(Float64, line[(23+8k):(30+8k)]), 3))
    end
    return _radius(xyz)
end

"The measured curve of SASDQ69: the q, I and σ of every data line."
function _curve()
    folder = Main.fixtureDir("experiments", "SASDQ69")
    q, I, σ = Float64[], Float64[], Float64[]
    for line in eachline(joinpath(folder, "experimental_data", "SASDQ69.dat"))
        values = tryparse.(Float64, split(line))
        length(values) >= 3 && all(!isnothing, values[1:3]) || continue
        push!(q, values[1])
        push!(I, values[2])
        push!(σ, values[3])
    end
    keep = σ .> 0
    return q[keep], I[keep], σ[keep]
end

"""
The reduced χ² and `c1` of a short fit of the structure file `cif` to the SASDQ69 curve.

`c1` is only reported: a saturated `c1` does not fail this test (open problem). The curve
barely determines `c1` for this duplex, and the converted models often fit it near its
upper bound. Any other error of the fit fails the test.
"""
function _fitChi2(cif::AbstractString)
    q, I, σ = _curve()
    seed = BAYSOL.seedModel(
        LocalPathSource(cif), ENERGY_EV, q, I, σ, PH, σ_PH, SOLUTES;
        addHydrogens = false, t = TEMPERATURE_C,
    )
    result = BAYSOL.runModel(seed, TEST_DRAWS, TEST_ADAPT; c1SaturationFatal = false)
    return result[3][1]["chisqRed"], result[3][1]["exclVolCorr"]
end

"The fields of one mmCIF row, quoted fields kept whole."
_fields(row::AbstractString) = [m.match for m in eachmatch(r"'[^']*'|\"[^\"]*\"|\S+", row)]

"""
    atomSite(path) -> (header, rows)

The column names and the data rows of the `_atom_site` loop of the mmCIF file `path`.
Returns empty vectors when the file has no such loop.
"""
function atomSite(path::AbstractString)
    lines = readlines(path)
    header, rows = String[], String[]
    at = findfirst(
        i ->
            strip(lines[i]) == "loop_" && i < length(lines) &&
            startswith(strip(lines[i+1]), "_atom_site."),
        eachindex(lines),
    )
    at === nothing && return header, rows
    j = at + 1
    while j <= length(lines) && startswith(strip(lines[j]), "_atom_site.")
        push!(header, strip(lines[j]))
        j += 1
    end
    for k in j:length(lines)
        s = strip(lines[k])
        (
            isempty(s) || startswith(s, "#") || startswith(s, "loop_") ||
            startswith(s, "_")
        ) &&
            break
        push!(rows, s)
    end
    return header, rows
end

"The column of `name` in the `_atom_site` header, or 0."
_column(header, name) = something(findfirst(==("_atom_site." * name), header), 0)

"The number of nucleotides and strands of the oxDNA topology file `top`."
function _topology(top::AbstractString)
    lines = filter(!isempty, strip.(readlines(top)))
    header = split(lines[1])
    return parse(Int, header[1]), parse(Int, header[2])
end

"The relaxed topology that the scaffold folder `dir` holds."
function _relaxedTopology(dir::AbstractString)
    tops = filter(f -> endswith(f, "_relaxed.top"), readdir(dir; join = true))
    length(tops) == 1 ||
        error("expected one relaxed topology in $dir, found $(length(tops))")
    return only(tops)
end

# the statements that the build adds by hand (they need no tools): each must still compile
@testset "scaffold chain: the hand-written statements" begin
    scope = Module(:Statements)
    for (id, m) in Base.loaded_modules
        name = Symbol(id.name)
        isdefined(scope, name) || Core.eval(scope, :(const $name = $m))
    end
    root = joinpath(@__DIR__, "..", "..", "..")
    file = joinpath(root, "tui", "julia", "app", "extra-statements.txt")
    for line in filter(startswith("precompile("), readlines(file))
        @test Core.eval(scope, Meta.parse(line))
    end
end

const PYTOOLS = get(ENV, "BAYSOL_PYTOOLS", "")

if isempty(PYTOOLS)
    println(
        "skipped: the scaffold chain on real files (BAYSOL_PYTOOLS is not set to " *
        "the frozen baysol-pytools program)",
    )
elseif !isfile(PYTOOLS)
    @testset "BAYSOL_PYTOOLS is a file: $PYTOOLS" begin
        @test isfile(PYTOOLS)
    end
else
    @testset "scaffold chain on real files" begin
        for case in CASES
            @testset "$(case.format)" begin
                # the archive of the folder (or its plain folder) holds the file
                folder = Main.fixtureDir("scaffold", dirname(case.file))
                source = joinpath(folder, basename(case.file))
                mktempdir() do dir
                    input = joinpath(dir, basename(case.file))
                    cp(source, input)
                    # every format but pdb (BAYSOL reads a structure, with no format)
                    case.format === :pdb || @test scaffoldFormat(input) === case.format
                    # a failing step is a failed test, with its message, and the next
                    # format runs
                    cifs = try
                        buildScaffold(
                            scaffoldTools(), input, joinpath(dir, "out");
                            format = case.format, steps = TEST_MD_STEPS,
                            iterations = TEST_MINIMIZE_ITERATIONS,
                        )
                    catch err
                        println("FAILED $(case.format): ", sprint(showerror, err))
                        nothing
                    end
                    @test cifs !== nothing
                    cifs === nothing && return
                    @test length(cifs) >= 1
                    nucleotides, strands =
                        _topology(_relaxedTopology(joinpath(dir, "out")))
                    for cif in cifs
                        header, rows = atomSite(cif)
                        @test !isempty(rows)
                        @test all(r -> length(_fields(r)) == length(header), rows)
                        # about 32 atoms per nucleotide with hydrogens (measured on the
                        # cando, lammps and pdb outputs); the range allows for the termini
                        @test 25 * nucleotides <= length(rows) <= 40 * nucleotides
                        # one chain for each strand of the topology
                        column = _column(header, "auth_asym_id")
                        chains = unique(_fields(r)[column] for r in rows)
                        @test length(chains) == strands
                    end
                    # an rpoly design is a closed ring: it is not the duplex of the curve
                    case.format === :rpoly && return
                    header, rows = atomSite(first(cifs))
                    columns = ntuple(
                        k -> _column(header, "Cartn_" * ("x", "y", "z")[k]), 3)
                    radius = _radius([
                        ntuple(k -> parse(Float64, fields[columns[k]]), 3) for
                        fields in _fields.(rows)
                    ])
                    chi2, c1 = _fitChi2(first(cifs))
                    ratio = radius / _depositedRadius()
                    paired = _paired(header, rows)
                    println(
                        "fit $(case.format): chi2 $chi2, c1 $c1, size $ratio, " *
                        "paired $paired",
                    )
                    @test paired >= MIN_PAIRED
                    @test abs(ratio - 1) < RG_TOLERANCE
                    @test chi2 < MAX_CHI2
                end
            end
        end
    end
end

end # module
