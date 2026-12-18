# SPDX-License-Identifier: GPL-3.0-or-later

# Exercises src/molecular-structure/cif.jl (reading, selecting and writing an mmCIF
# dictionary, `keepChains`) and src/hydrogenator/cif-bridge.jl (the chunks that fit a
# `.pdb`, and the merge of the new atoms into the `.cif`). The structures are synthetic:
# lattices of alanine-like atoms, so a structure above 99,999 atoms costs a second, and
# neither pdb2pqr nor propka3 runs here. The run of the real tools through the bridge is
# in test-integration.jl.
include(joinpath(@__DIR__, "..", "testsetup.jl"))

module NtTest_cif_chunks

using Test
using BAYSOL

using BAYSOL.MolecularStructure: readCif, writeCif, selectRows, modelRows, chainKeys,
    authChainIds, keepChains, loadMolecule, nAtoms, StructureSourceError, MMCIFDict,
    isCifPath, fileTag, _storeDir, resolveStruct, LocalPathSource, dropDuplicateRows
using BAYSOL.Hydrogenator: Pdb2pqrError, CHUNK_MAX_HEAVY_ATOMS, chunksOf, _planChunks,
    _newAtoms, _withNewAtoms, _movedAtoms, _unitNumbers, _pdbAtoms, HYDROGENATION_VERSION,
    _hydrogensPathCif, NoTitration
using SHA: sha256

const _FIXTURES = joinpath(@__DIR__, "..", "..", "fixtures", "molecules")

# The columns of the `_atom_site` loop that the tests fill.
const _COLUMNS = (
    "group_PDB", "id", "type_symbol", "label_atom_id", "label_alt_id", "label_comp_id",
    "label_asym_id", "label_entity_id", "label_seq_id", "pdbx_PDB_ins_code", "Cartn_x",
    "Cartn_y", "Cartn_z", "occupancy", "B_iso_or_equiv", "auth_seq_id", "auth_comp_id",
    "auth_asym_id", "auth_atom_id", "pdbx_PDB_model_num",
)

# `chains` is a vector of `(key, author id, origin x, residues, first number)`. Each chain
# has `residues` alanine-like residues of four atoms (N, CA, C, O) on a lattice of 1.5 Å, so
# two chains whose origins are 100 Å apart never touch.
function synthetic(chains; step = 100.0)
    cols = Dict(c => String[] for c in _COLUMNS)
    id = 0
    for (key, auth, x0, residues, first_) in chains
        for r in 0:(residues-1),
            (k, (name, el)) in enumerate(
                (("N", "N"), ("CA", "C"), ("C", "C"), ("O", "O")),
            )

            id += 1
            number = first_ + r
            x = x0 + 1.5 * (r % 40)
            y = 1.5 * ((r ÷ 40) % 40) + 0.4 * k
            z = 1.5 * (r ÷ 1600)
            for (c, v) in zip(
                _COLUMNS,
                ("ATOM", string(id), el, name, ".", "ALA", key, "1", string(r + 1), "?",
                    string(x), string(y), string(z), "1.00", "10.00", string(number),
                    "ALA", auth, name, "1"),
            )
                push!(cols[c], v)
            end
        end
    end
    d = MMCIFDict()
    d["data_"] = ["SYN"]
    for c in _COLUMNS
        d["_atom_site.$c"] = cols[c]
    end
    d["_struct.title"] = ["a synthetic structure"]
    return d
end

@testset "mmCIF dictionary, rows and keepChains" begin
    dir = mktempdir()
    try
        path = joinpath(dir, "syn-TEST.cif")
        writeCif(path, synthetic([("A", "A", 0.0, 3, 1), ("B", "B", 100.0, 2, 1)]))
        d = readCif(path)
        @test length(d["_atom_site.id"]) == 20
        @test readCif(path) === d                       # the last file read is kept
        @test chainKeys(d)[1] == "A" && chainKeys(d)[end] == "B"
        @test modelRows(d, 1) == collect(1:20)
        @test isempty(modelRows(d, 2))
        @test d["_struct.title"] == ["a synthetic structure"]

        # the other fields survive a selection and a write, byte for byte in value
        sub = selectRows(d, 13:20)
        @test sub["_struct.title"] == d["_struct.title"]
        @test length(sub["_atom_site.id"]) == 8
        @test sub["_atom_site.id"][1] == "13"
        out = joinpath(dir, "sub.cif")
        writeCif(out, sub)
        @test readCif(out)["_atom_site.Cartn_x"] == sub["_atom_site.Cartn_x"]

        # keepChains: author ids, a copy in the store named by its content
        @test keepChains(path, String[]) == path
        kept = keepChains(path, ["B"])
        try
            @test dirname(kept) == _storeDir()
            @test startswith(basename(kept), "syn-TEST_chainsB_") && endswith(kept, ".cif")
            @test length(readCif(kept)["_atom_site.id"]) == 8
            @test readCif(kept)["_struct.title"] == ["a synthetic structure"]
            @test_throws StructureSourceError keepChains(path, ["Z"])
            @test nAtoms(loadMolecule(kept)) == 8
        finally
            rm(kept; force = true)
        end
    finally
        rm(dir; recursive = true, force = true)
    end
end

@testset "chains that share an author id stay apart" begin
    dir = mktempdir()
    try
        # two molecules both labelled A and numbered alike, as in SASDAC9
        d = synthetic([("A", "A", 0.0, 3, 1), ("B", "A", 100.0, 3, 1)])
        path = joinpath(dir, "twin-TEST.cif")
        writeCif(path, d)
        @test authChainIds(readCif(path)) == fill("A", 24)
        @test nAtoms(loadMolecule(path)) == 24          # both chains, no duplicate dropped
        chunks = chunksOf(readCif(path), collect(1:24))
        @test length(chunks) == 1
        letters = chunks[1].letter
        @test letters["A"] != letters["B"]              # one chain id each in the `.pdb`
        @test length(unique(values(letters))) == 2
    finally
        rm(dir; recursive = true, force = true)
    end
end

@testset "true duplicate atoms are dropped once" begin
    d = synthetic([("A", "A", 0.0, 2, 1)])
    for c in _COLUMNS                                  # repeat the first atom
        push!(d["_atom_site.$c"], d["_atom_site.$c"][1])
    end
    @test length(dropDuplicateRows(d, 1:9)) == 8
end

@testset "chunks: a structure that fits is one chunk" begin
    d = synthetic([("A", "A", 0.0, 50, 1), ("B", "B", 100.0, 50, 1)])
    plan = _planChunks(d, collect(1:400))
    @test plan == [["A", "B"]]
    chunk = only(chunksOf(d, collect(1:400)))
    @test chunk.rows == collect(1:400)
    atoms = [l for l in split(chunk.text, '\n') if startswith(l, "ATOM")]
    @test length(atoms) == 400
    @test all(l -> length(l) == 78, atoms)
    @test count(==("TER"), split(chunk.text, '\n')) == 2
end

@testset "chunks: a large structure is cut between chains, not inside one" begin
    # six chains of 20,000 atoms, 100 Å apart: 120,000 atoms, above the 99,999 of a `.pdb`
    n = CHUNK_MAX_HEAVY_ATOMS
    chains = [
        (string(Char('A' + i)), string(Char('A' + i)), 200.0 * i, 5000, 1) for i in 0:5
    ]
    d = synthetic(chains)
    rows = collect(1:length(d["_atom_site.id"]))
    @test length(rows) == 120_000
    plan = _planChunks(d, rows)
    @test length(plan) == 2                  # four chains (80,000 atoms), then two
    @test sort(vcat(plan...)) == ["A", "B", "C", "D", "E", "F"]
    @test length.(plan) == [4, 2]
    chunks = chunksOf(d, rows)
    @test sort(vcat((c.rows for c in chunks)...)) == rows   # every row once
    for c in chunks
        @test length(c.rows) <= n
        @test count(l -> startswith(l, "ATOM"), split(c.text, '\n')) == length(c.rows)
    end
    # the whole model loads: more than 99,999 atoms, no limit
    dir = mktempdir()
    try
        path = joinpath(dir, "big-TEST.cif")
        writeCif(path, d)
        @test nAtoms(loadMolecule(path)) == 120_000
    finally
        rm(dir; recursive = true, force = true)
    end
end

@testset "chunks: a contact group above the limit stops with a clear error" begin
    # five chains of 20,000 atoms side by side, 1.5 Å apart in x: all in contact
    chains = [(string(c), string(c), 0.0, 5000, 1) for c in 'A':'E']
    d = synthetic(chains)
    err = try
        _planChunks(d, collect(1:length(d["_atom_site.id"])))
        nothing
    catch e
        e
    end
    @test err isa Pdb2pqrError
    @test occursin("in contact", sprint(showerror, err))
end

@testset "chunks: long chain ids and large residue numbers" begin
    d = synthetic([("AA", "AA", 0.0, 4, 12000), ("AB", "AB", 100.0, 4, -5000)])
    chunk = only(chunksOf(d, collect(1:32)))
    @test length(unique(values(chunk.letter))) == 2    # one-character ids
    @test all(c -> c isa Char, values(chunk.letter))
    # numbers outside -999..9999 are renumbered from 1, in file order
    nr = _unitNumbers(d, 1:16)
    @test nr.number[1:4] == [1, 1, 1, 1] && nr.number[5:8] == [2, 2, 2, 2]
    lines = [l for l in split(chunk.text, '\n') if startswith(l, "ATOM")]
    @test all(l -> tryparse(Int, strip(l[23:26])) !== nothing, lines)
    # every residue of the `.pdb` leads back to its rows of the `.cif`
    @test sum(length, values(chunk.residues)) == 32
end

@testset "merge: a new atom stands where pdb2pqr wrote it" begin
    d = synthetic([("A", "A", 0.0, 3, 1)])
    chunk = only(chunksOf(d, collect(1:12)))
    dir = mktempdir()
    try
        lines = [l for l in split(chunk.text, '\n') if startswith(l, "ATOM")]
        hyd(name, num) =
            "ATOM      0  $name ALA A" * lpad(num, 4) * "       1.000   2.000   3.000" *
            "  1.00  0.00           H"
        # an H before the first atom, then each residue followed by its own hydrogen
        text = vcat(
            hyd("H1 ", 1), lines[1:4], hyd("HA ", 1), lines[5:8], hyd("HA ", 2),
            lines[9:12], hyd("HA ", 3), "END",
        )
        out = joinpath(dir, "out.pdb")
        write(out, join(text, "\n") * "\n")
        added = _newAtoms(d, chunk, out)
        @test length(added) == 4
        merged = _withNewAtoms(d, collect(1:12), added)
        names = merged["_atom_site.label_atom_id"]
        old = d["_atom_site.label_atom_id"]
        @test names == vcat(
            "H1", old[1:4], "HA", old[5:8], "HA", old[9:12], "HA",
        )
        # the old rows keep their relative order
        @test filter(!=("H1"), filter(!=("HA"), names)) == old
        # the atoms are numbered in file order: the loader orders a residue by id
        @test merged["_atom_site.id"] == string.(1:16)
        # an id that another category holds follows its atom (old row 5 is atom 7 now)
        d2 = synthetic([("A", "A", 0.0, 3, 1)])
        d2["_atom_site_anisotrop.id"] = ["5", "1"]
        merged2 = _withNewAtoms(d2, collect(1:12), added)
        @test merged2["_atom_site_anisotrop.id"] == ["7", "2"]
    finally
        rm(dir; recursive = true, force = true)
    end
end

# The cache of the user outlives a version of BAYSOL. If this test fails, the
# file that the merge writes changed for the same input: raise
# HYDROGENATION_VERSION in cif-bridge.jl (it is in the name of the cached file,
# so no older file is read), then put the new number and the new hash here.
@testset "the merged file is pinned to HYDROGENATION_VERSION" begin
    d = synthetic([("A", "A", 0.0, 3, 1)])
    chunk = only(chunksOf(d, collect(1:12)))
    dir = mktempdir()
    try
        lines = [l for l in split(chunk.text, '\n') if startswith(l, "ATOM")]
        hyd(name, num) =
            "ATOM      0  $name ALA A" * lpad(num, 4) * "       1.000   2.000   3.000" *
            "  1.00  0.00           H"
        text = vcat(
            hyd("H1 ", 1), lines[1:4], hyd("HA ", 1), lines[5:8], hyd("HA ", 2),
            lines[9:12], hyd("HA ", 3), "END",
        )
        out = joinpath(dir, "out.pdb")
        write(out, join(text, "\n") * "\n")
        merged = _withNewAtoms(d, collect(1:12), _newAtoms(d, chunk, out))
        file = joinpath(dir, "merged.cif")
        writeCif(file, merged)
        @test HYDROGENATION_VERSION == 1
        @test bytes2hex(sha256(read(file))) ==
              "22ba42b9aa07903495fe5a78d2c970875794ef502c144ff98270ff6943d876c0"
        # the version is in the name of the cached file
        src = joinpath(dir, "SYN.cif")
        writeCif(src, d)
        name = basename(_hydrogensPathCif(src, 7.5, :parse, NoTitration()))
        @test endswith(name, "_pH7.5_parse_notitration_v$(HYDROGENATION_VERSION).cif")
    finally
        rm(dir; recursive = true, force = true)
    end
end

@testset "merge: new atoms follow the old, other fields stay" begin
    d = synthetic([("A", "A", 0.0, 3, 1)])
    d["_atom_site_anisotrop.id"] = ["1", "2"]          # refers to atoms by id
    chunk = only(chunksOf(d, collect(1:12)))
    dir = mktempdir()
    try
        # a fake pdb2pqr output: the input and one hydrogen on each residue, and one
        # added heavy atom (OXT) on the last
        out = joinpath(dir, "out.pdb")
        lines = [l for l in split(chunk.text, '\n') if startswith(l, "ATOM")]
        extra = String[]
        for (i, num) in enumerate(1:3)
            push!(
                extra,
                "ATOM      0  HA  ALA A" * lpad(num, 4) * "       1.000   2.000   3.000" *
                "  1.00  0.00           H",
            )
        end
        push!(
            extra,
            "ATOM      0  OXT ALA A   3       9.000   9.000   9.000  1.00  0.00" *
            "           O",
        )
        write(out, join(vcat(lines, extra, "END"), "\n") * "\n")
        # pdb2pqr shifts the CA of the second residue (a debump step)
        shifted = replace(
            read(out, String),
            r"(ATOM      \d+  CA  ALA A   2    )[^\n]{24}" =>
                s"\1   1.700   2.700   3.700",
        )
        write(out, shifted)
        moved = _movedAtoms(d, chunk, out)
        @test length(moved) == 1 && collect(values(moved))[1][1] == 1.7
        added = _newAtoms(d, chunk, out)
        @test length(added) == 4                       # 3 hydrogens and OXT, no old atom
        @test count(a -> a.atom.name == "HA", added) == 3
        merged = _withNewAtoms(d, collect(1:12), added, moved)
        row = only(keys(moved))
        @test merged["_atom_site.Cartn_x"][row] == "1.700"
        ids = merged["_atom_site.id"]
        @test length(ids) == 16 && length(unique(ids)) == 16
        @test ids == string.(1:16)                     # numbered in file order
        @test merged["_atom_site_anisotrop.id"] == ["1", "2"]
        @test merged["_struct.title"] == d["_struct.title"]
        @test merged["_atom_site.label_atom_id"][13] == "HA"
        @test merged["_atom_site.type_symbol"][13] == "H"
        @test merged["_atom_site.label_asym_id"][13:16] == fill("A", 4)
        @test merged["_atom_site.auth_seq_id"][13:16] == ["1", "2", "3", "3"]
        @test merged["_atom_site.Cartn_x"][16] == "9.000"
        @test length(d["_atom_site.id"]) == 12         # the input is not changed
        # the merged file writes and reads back
        path = joinpath(dir, "merged.cif")
        writeCif(path, merged)
        @test length(readCif(path)["_atom_site.id"]) == 16
        @test nAtoms(loadMolecule(path)) == 16
    finally
        rm(dir; recursive = true, force = true)
    end
end

@testset "a real structure: chunks of 1CRN and 1EHZ cover every atom" begin
    for name in ("1UBQ-TEST.cif", "1EHZ-TEST.cif")
        path = joinpath(_FIXTURES, name)
        d = readCif(path)
        rows = collect(1:length(d["_atom_site.id"]))
        chunks = chunksOf(d, rows)
        @test length(chunks) == 1
        text = [l for l in split(chunks[1].text, '\n') if startswith(l, r"ATOM|HETATM")]
        @test length(text) == length(chunks[1].rows)
        pdb = joinpath(mktempdir(), "chunk.pdb")
        write(pdb, chunks[1].text)
        @test length(_pdbAtoms(pdb)) == length(text)
    end
end

end # module
