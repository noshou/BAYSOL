# SPDX-License-Identifier: GPL-3.0-or-later

# Exercises src/molecular-structure/pdb-to-cif.jl: `pdbToCif`, the conversion of a legacy
# .pdb file to mmCIF. Small synthetic .pdb text is built here. Three fixtures of
# test/fixtures/molecules/ are converted and read back with BioStructures. Pure text and
# file work: no subprocess and no network.
include(joinpath(@__DIR__, "..", "testsetup.jl"))

# Everything below lives in a module of its own, so that the helpers and constants of this
# file cannot clash with those of another file when the aggregator includes them all into
# Main.
module NtTest_pdb_to_cif

using Test
using BAYSOL

using Printf: @sprintf
using BioStructures: BioStructures, MMCIFFormat, PDBFormat

using BAYSOL.MolecularStructure: pdbToCif, StructureSourceError, _pdbInteger

"Folder of the fixtures of the molecule tests."
const _FIXTURES = joinpath(@__DIR__, "..", "..", "fixtures", "molecules")

"Base of the hybrid-36 digits, used to build the test values."
const _HYBRID36_BASE = 36

"The digits of hybrid-36 in upper case, the value of a digit is its index minus one."
const _HYBRID36_DIGITS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"

# An 80-column ATOM or HETATM line, with the fields at the columns of PDB v3.3.
function atomLine(
    rec::AbstractString, serial::AbstractString, name::AbstractString,
    res::AbstractString, chain::AbstractString, resSeq::AbstractString;
    xyz = (1.0, 2.0, 3.0), occ = "1.00", bfac = "10.00", elem = "", charge = "",
    alt = " ", ins = " ",
)::String
    nm = length(name) < 4 ? " " * rpad(name, 3) : name
    xs = join(lpad(@sprintf("%.3f", v), 8) for v in xyz)
    return rpad(rec, 6) * lpad(serial, 5) * " " * rpad(nm, 4) * alt * lpad(res, 3) *
           " " * chain * lpad(resSeq, 4) * ins * "   " * xs * lpad(occ, 6) *
           lpad(bfac, 6) * " "^10 * lpad(elem, 2) * rpad(charge, 2)
end

# The hybrid-36 text of `n` in a field of width `w`. It is the inverse of the decoding.
function hybridText(n::Int, w::Int)::String
    n < 10^w && return lpad(string(n), w)
    top = _HYBRID36_BASE^(w - 1)
    if n - 10^w < 26 * top
        return base36Digits(n - 10^w + 10 * top, w)
    end
    return lowercase(base36Digits(n - 16 * top - 10^w, w))
end

# The base-36 digits of `x` in upper case, with `w` digits.
function base36Digits(x::Int, w::Int)::String
    chars = Vector{Char}(undef, w)
    for k in w:-1:1
        chars[k] = _HYBRID36_DIGITS[x%_HYBRID36_BASE+1]
        x ÷= _HYBRID36_BASE
    end
    return String(chars)
end

"The atoms of a structure as (name, residue, x, y, z), in order."
atomKeys(s) = [
    (BioStructures.atomname(a), BioStructures.resname(a), Tuple(BioStructures.coords(a)))
    for a in BioStructures.collectatoms(s)
]

@testset "pdbToCif" begin
    dir = mktempdir()

    @testset "hybrid-36 numbers" begin
        @test _pdbInteger("A0000") == 100000
        @test _pdbInteger("a0000") == 43770016
        @test _pdbInteger("A000") == 10000
        @test _pdbInteger("a000") == 1223056
        @test _pdbInteger(" 9999") == 9999
        @test _pdbInteger("   -1") == -1
        @test _pdbInteger("-12") == -12
        @test _pdbInteger("ABKP") == 25001
        @test_throws StructureSourceError _pdbInteger("     ")
        @test_throws StructureSourceError _pdbInteger("A-000")
    end

    @testset "protein snippet, every column" begin
        path = joinpath(dir, "snippet.pdb")
        write(
            path,
            join(
                [
                    atomLine("ATOM", "1", "N", "ALA", "A", "1";
                        xyz = (11.104, 6.134, -6.504), occ = "1.00", bfac = "0.00",
                        elem = "N"),
                    atomLine("ATOM", "2", "CA", "ALA", "A", "1";
                        xyz = (11.639, 6.071, -5.147), occ = "0.50", bfac = "12.34",
                        alt = "A"),
                    atomLine("ATOM", "3", "O", "ALA", "A", "1";
                        xyz = (-1.0, 0.25, 100.5), occ = "1.00", bfac = "7.00",
                        elem = "O"),
                ], "\n") * "\nEND\n",
        )
        cifPath = joinpath(dir, "snippet.cif")
        @test pdbToCif(path, cifPath) == cifPath
        d = BioStructures.MMCIFDict(cifPath)
        @test d["data_"] == ["snippet"]
        @test d["_atom_site.group_PDB"] == ["ATOM", "ATOM", "ATOM"]
        @test d["_atom_site.id"] == ["1", "2", "3"]
        @test d["_atom_site.type_symbol"] == ["N", "C", "O"]
        @test d["_atom_site.label_atom_id"] == ["N", "CA", "O"]
        @test d["_atom_site.label_alt_id"] == [".", "A", "."]
        @test d["_atom_site.label_comp_id"] == ["ALA", "ALA", "ALA"]
        @test d["_atom_site.label_asym_id"] == ["A", "A", "A"]
        @test d["_atom_site.label_entity_id"] == ["1", "1", "1"]
        @test d["_atom_site.label_seq_id"] == ["1", "1", "1"]
        @test d["_atom_site.pdbx_PDB_ins_code"] == ["?", "?", "?"]
        @test d["_atom_site.Cartn_x"] == ["11.104", "11.639", "-1.000"]
        @test d["_atom_site.Cartn_y"] == ["6.134", "6.071", "0.250"]
        @test d["_atom_site.Cartn_z"] == ["-6.504", "-5.147", "100.500"]
        @test d["_atom_site.occupancy"] == ["1.00", "0.50", "1.00"]
        @test d["_atom_site.B_iso_or_equiv"] == ["0.00", "12.34", "7.00"]
        @test d["_atom_site.pdbx_formal_charge"] == ["?", "?", "?"]
        @test d["_atom_site.auth_seq_id"] == ["1", "1", "1"]
        @test d["_atom_site.auth_comp_id"] == ["ALA", "ALA", "ALA"]
        @test d["_atom_site.auth_asym_id"] == ["A", "A", "A"]
        @test d["_atom_site.auth_atom_id"] == ["N", "CA", "O"]
        @test d["_atom_site.pdbx_PDB_model_num"] == ["1", "1", "1"]
    end

    @testset "fixtures read back with the same atoms and chains" begin
        for id in ("1CRN", "1BNA", "4HHB")
            pdbPath = joinpath(_FIXTURES, "$id-TEST.pdb")
            cifPath = joinpath(dir, "$id.cif")
            @test pdbToCif(pdbPath, cifPath) == cifPath
            fromCif = BioStructures.read(cifPath, MMCIFFormat)
            fromPdb = BioStructures.read(pdbPath, PDBFormat)
            @test atomKeys(fromCif) == atomKeys(fromPdb)
            # BioStructures takes the chain of a cif from `auth_asym_id` (mmcif.jl), so
            # the chain ids of the cif are the chain ids of the PDB file.
            @test length(BioStructures.collectchains(fromCif)) ==
                  length(BioStructures.collectchains(fromPdb))
        end
    end

    @testset "non-atom records and the semantic fields" begin
        pdbPath = joinpath(_FIXTURES, "1CRN-TEST.pdb")
        cifPath = pdbToCif(pdbPath, joinpath(dir, "1CRN-header.cif"))
        d = BioStructures.MMCIFDict(cifPath)
        expected = String[]
        for raw in eachline(pdbPath)
            line = rstrip(raw)
            isempty(line) && continue
            rec = rstrip(rpad(line, 80)[1:6])
            rec in ("ATOM", "HETATM", "TER", "MODEL", "ENDMDL") && continue
            push!(expected, line)
        end
        @test d["_baysol_pdb_record.line"] == expected
        @test d["_baysol_pdb_record.index"] == string.(1:length(expected))
        @test d["_struct.title"] == [
            "WATER STRUCTURE OF A HYDROPHOBIC PROTEIN AT ATOMIC RESOLUTION. " *
            "PENTAGON RINGS OF WATER MOLECULES IN CRYSTALS OF CRAMBIN",
        ]
        @test d["_cell.length_a"] == ["40.960"]
        @test d["_cell.length_b"] == ["18.650"]
        @test d["_cell.length_c"] == ["22.520"]
        @test d["_cell.angle_alpha"] == ["90.00"]
        @test d["_cell.angle_beta"] == ["90.77"]
        @test d["_cell.angle_gamma"] == ["90.00"]
        @test d["_symmetry.space_group_name_H-M"] == ["P 1 21 1"]
        @test d["data_"] == ["1CRN-TEST"]
    end

    @testset "hybrid-36 serial and residue numbers" begin
        path = joinpath(dir, "big.pdb")
        open(path, "w") do io
            for i in 1:100002
                println(
                    io,
                    atomLine("ATOM", hybridText(i, 5), "CA", "GLY", "A",
                        hybridText((i - 1) ÷ 4 + 1, 4)),
                )
            end
        end
        cifPath = pdbToCif(path, joinpath(dir, "big.cif"))
        d = BioStructures.MMCIFDict(cifPath)
        @test length(d["_atom_site.id"]) == 100002
        @test d["_atom_site.id"][100000] == "100000"
        @test d["_atom_site.id"][end] == "100002"
        @test d["_atom_site.auth_seq_id"][40000] == "10000"
        @test d["_atom_site.auth_seq_id"][end] == "25001"
    end

    @testset "two models" begin
        lines = String[]
        for m in 1:2
            push!(lines, "MODEL     " * lpad(m, 4))
            xyz = (1.0 * m, 0.0, 0.0)
            push!(lines, atomLine("ATOM", "1", "N", "ALA", "A", "1"; xyz = xyz))
            push!(lines, "ENDMDL")
        end
        path = joinpath(dir, "models.pdb")
        write(path, join(lines, "\n") * "\nEND\n")
        d = BioStructures.MMCIFDict(pdbToCif(path, joinpath(dir, "models.cif")))
        @test d["_atom_site.pdbx_PDB_model_num"] == ["1", "2"]
        @test d["_atom_site.label_asym_id"] == ["A", "A"]
        @test d["_atom_site.Cartn_x"] == ["1.000", "2.000"]
    end

    @testset "water after TER" begin
        ter = rpad("TER", 6) * lpad("2", 5) * " "^6 * "ALA" * " " * "A" * lpad("1", 4)
        lines = [
            atomLine("ATOM", "1", "N", "ALA", "A", "1"),
            atomLine("ATOM", "2", "CA", "ALA", "A", "1"),
            ter,
            atomLine("HETATM", "3", "O", "HOH", "A", "101"; elem = "O"),
        ]
        path = joinpath(dir, "water.pdb")
        write(path, join(lines, "\n") * "\nEND\n")
        d = BioStructures.MMCIFDict(pdbToCif(path, joinpath(dir, "water.cif")))
        @test d["_atom_site.group_PDB"] == ["ATOM", "ATOM", "HETATM"]
        @test d["_atom_site.label_asym_id"] == ["A", "A", "A_1"]
        @test d["_atom_site.label_seq_id"] == ["1", "1", "."]
        @test d["_atom_site.label_entity_id"] == ["1", "1", "2"]
        @test d["_atom_site.auth_asym_id"] == ["A", "A", "A"]
        @test d["_atom_site.auth_seq_id"] == ["1", "1", "101"]
    end

    @testset "errors" begin
        cifPath = joinpath(dir, "never.cif")
        @test_throws StructureSourceError pdbToCif(joinpath(dir, "missing.pdb"), cifPath)
        noAtoms = joinpath(dir, "no-atoms.pdb")
        write(noAtoms, "HEADER    TEST\nTITLE     NO ATOMS\nEND\n")
        @test_throws StructureSourceError pdbToCif(noAtoms, cifPath)
        @test !isfile(cifPath)
    end
end

end # module
