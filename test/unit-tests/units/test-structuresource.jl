# SPDX-License-Identifier: GPL-3.0-or-later

# Exercises src/molecular-structure/structure-source.jl: resolving a local
# path, a bare RCSB PDB ID, or a URL into a canonical mmCIF (.cif) file, and
# loading that into a Molecule. A .cif is used as it is, a .pdb is converted.
# The PDB-ID and URL branches need real network access (RCSB /
# files.rcsb.org), same assumption as the live propka3 test in test-propka.jl.
include(joinpath(@__DIR__, "..", "testsetup.jl"))

using BAYSOL.MolecularStructure: StructureSource, LocalPathSource, PDBIDSource, URLSource,
    StructureSourceError, resolveStruct, loadMolecule, fileTag,
    Molecule, nAtoms, elms, coordsCartesian, _storeDir, isLigand
using BioStructures:
    BioStructures, MMCIFFormat, PDBFormat, standardselector, heavyatomselector, ishetero,
    resname

include(joinpath(@__DIR__, "..", "floatcompare.jl"))   # close_

# Real, curated PDB structures checked into test/fixtures/molecules/, spanning
# a genuine size range and mixing .pdb/.cif so both LocalPathSource branches
# get exercised on real data (see test/fixtures/README.md for the full table).
# Filenames carry a "-TEST" suffix (not the bare RCSB ID), so a stored file never
# collides with one a real user's own local file would make.
# Every (chain, resname, resnum, atomname) spot-check value below was read off
# the actual downloaded file with BioStructures directly (not from memory),
# then cross-checked against the well-known sequence of each protein.
const _FIXTURE_DIR = joinpath(@__DIR__, "..", "..", "fixtures", "molecules")

# id => (filename, tier, n_heavy_atoms, Dict(chain =>
# (first_resnum, first_resname, last_resnum, last_resname)))
const _FIXTURES = Dict(
    "1CRN" => ("1CRN-TEST.pdb", :small, 327,
        Dict("A" => (1, "THR", 46, "ASN"))),
    "1UBQ" => ("1UBQ-TEST.cif", :small, 602,
        Dict("A" => (1, "MET", 76, "GLY"))),
    "6PTI" => ("6PTI-TEST.pdb", :small, 445,
        Dict("A" => (1, "ARG", 57, "GLY"))),
    "1ZNI" => ("1ZNI-TEST.cif", :small, 806,
        Dict("A" => (1, "GLY", 21, "ASN"), "B" => (1, "PHE", 30, "ALA"),
            "C" => (1, "GLY", 21, "ASN"), "D" => (1, "PHE", 30, "ALA"))),
    "6LYZ" => ("6LYZ-TEST.cif", :medium, 1001,
        Dict("A" => (1, "LYS", 129, "LEU"))),
    "7RSA" => ("7RSA-TEST.pdb", :medium, 951,
        Dict("A" => (1, "LYS", 124, "VAL"))),
    "1MBN" => ("1MBN-TEST.cif", :medium, 1216,
        Dict("A" => (1, "VAL", 153, "GLY"))),
    "4HHB" => ("4HHB-TEST.pdb", :large, 4384,
        Dict("A" => (1, "VAL", 141, "ARG"), "B" => (1, "VAL", 146, "HIS"),
            "C" => (1, "VAL", 141, "ARG"), "D" => (1, "VAL", 146, "HIS"))),
    "1FBI" => ("1FBI-TEST.cif", :large, 8521,
        Dict("H" => (1, "GLN", 221, "PRO"), "L" => (1, "ASP", 214, "CYS"),
            "P" => (1, "ASP", 214, "CYS"), "Q" => (1, "GLN", 221, "PRO"),
            "X" => (1, "LYS", 129, "LEU"), "Y" => (1, "LYS", 129, "LEU"))),
    "1IGT" => ("1IGT-TEST.pdb", :large, 10214,
        Dict("A" => (1, "ASP", 214, "CYS"), "B" => (1, "GLU", 474, "ARG"),
            "C" => (1, "ASP", 214, "CYS"), "D" => (1, "GLU", 474, "ARG"))),
)

# A tiny single-chain mmCIF fixture: one GLY residue (4 heavy atoms + 1 H) in
# chain "A", plus a HETATM water in chain "B" -- both the H and the water must
# be dropped by the standardselector/heavyatomselector filtering.
const _TEST_CIF = """
data_TESTSM
loop_
_atom_site.group_PDB
_atom_site.id
_atom_site.type_symbol
_atom_site.label_atom_id
_atom_site.label_comp_id
_atom_site.label_asym_id
_atom_site.label_seq_id
_atom_site.Cartn_x
_atom_site.Cartn_y
_atom_site.Cartn_z
_atom_site.occupancy
_atom_site.B_iso_or_equiv
_atom_site.auth_seq_id
_atom_site.auth_asym_id
_atom_site.pdbx_PDB_model_num
ATOM 1 N N GLY A 1 1.000 2.000 3.000 1.00 10.00 1 A 1
ATOM 2 C CA GLY A 1 4.000 5.000 6.000 1.00 10.00 1 A 1
ATOM 3 C C GLY A 1 7.000 8.000 9.000 1.00 10.00 1 A 1
ATOM 4 O O GLY A 1 10.000 11.000 12.000 1.00 10.00 1 A 1
ATOM 5 H H GLY A 1 13.000 14.000 15.000 1.00 10.00 1 A 1
HETATM 6 O O HOH B 1 20.000 20.000 20.000 1.00 10.00 100 B 1
"""

# A variant of the above with different coordinates on the CA atom: other content, so
# another file tag.
const _TEST_CIF_OTHER = """
data_TESTSM2
loop_
_atom_site.group_PDB
_atom_site.id
_atom_site.type_symbol
_atom_site.label_atom_id
_atom_site.label_comp_id
_atom_site.label_asym_id
_atom_site.label_seq_id
_atom_site.Cartn_x
_atom_site.Cartn_y
_atom_site.Cartn_z
_atom_site.occupancy
_atom_site.B_iso_or_equiv
_atom_site.auth_seq_id
_atom_site.auth_asym_id
_atom_site.pdbx_PDB_model_num
ATOM 1 N N GLY A 1 1.000 2.000 3.000 1.00 10.00 1 A 1
ATOM 2 C CA GLY A 1 99.000 99.000 99.000 1.00 10.00 1 A 1
ATOM 3 C C GLY A 1 7.000 8.000 9.000 1.00 10.00 1 A 1
ATOM 4 O O GLY A 1 10.000 11.000 12.000 1.00 10.00 1 A 1
"""

# A synthetic mmCIF with a 2-character chain ID, which a .pdb cannot hold. The pipeline
# keeps it as it is.
const _TEST_MULTICHAIN_CIF = """
data_TESTMC
loop_
_atom_site.group_PDB
_atom_site.id
_atom_site.type_symbol
_atom_site.label_atom_id
_atom_site.label_comp_id
_atom_site.label_asym_id
_atom_site.label_seq_id
_atom_site.Cartn_x
_atom_site.Cartn_y
_atom_site.Cartn_z
_atom_site.occupancy
_atom_site.B_iso_or_equiv
_atom_site.auth_seq_id
_atom_site.auth_asym_id
_atom_site.pdbx_PDB_model_num
ATOM 1 N N GLY AA 1 0.000 0.000 0.000 1.00 10.00 1 AA 1
ATOM 2 C CA GLY AA 1 1.000 0.000 0.000 1.00 10.00 1 AA 1
"""

const _TEST_PDB_ID = "1CRN"   # small, real, single-chain, well-known

@testset "StructureSource" begin

    @testset "local .cif is used in place: same path, nothing written" begin
        dir = mktempdir()
        cifPath = joinpath(dir, "inplace-TEST.cif")
        write(cifPath, _TEST_CIF)
        before = readdir(_storeDir())
        resolved = resolveStruct(LocalPathSource(cifPath))
        @test resolved == abspath(cifPath)
        @test readdir(_storeDir()) == before
        @test read(resolved, String) == _TEST_CIF   # not one byte changed
        rm(dir; recursive = true, force = true)
    end

    @testset "local .pdb is converted to a .cif in the store, named by its content" begin
        dir = mktempdir()
        pdbPath = joinpath(dir, "converted-TEST.pdb")
        write(
            pdbPath,
            """
ATOM      1  N   GLY A   1       1.000   2.000   3.000  1.00 10.00           N
ATOM      2  CA  GLY A   1       4.000   5.000   6.000  1.00 10.00           C
END
""",
        )
        resolved = resolveStruct(LocalPathSource(pdbPath))
        @test dirname(resolved) == _storeDir()
        @test endswith(resolved, ".cif")
        @test startswith(basename(resolved), "converted-TEST_")
        @test basename(resolved) == "converted-TEST_" * fileTag(resolved) * ".cif"
        mtime1 = mtime(resolved)
        sleep(1.1)   # coarse mtime resolution on some filesystems
        @test resolveStruct(LocalPathSource(pdbPath)) == resolved
        @test mtime(resolved) == mtime1   # identical content: the file is reused
        # an edited file is another file
        write(pdbPath, replace(read(pdbPath, String), "4.000" => "4.500"))
        other = resolveStruct(LocalPathSource(pdbPath))
        @test other != resolved
        mol = loadMolecule(other)
        @test nAtoms(mol) == 2
        rm(dir; recursive = true, force = true)
        rm(resolved; force = true)
        rm(other; force = true)
    end

    @testset "a loaded .cif keeps its hydrogens and drops its waters" begin
        dir = mktempdir()
        cifPath = joinpath(dir, "fixture-TEST.cif")
        write(cifPath, _TEST_CIF)
        mol = loadMolecule(resolveStruct(LocalPathSource(cifPath)))
        @test nAtoms(mol) == 5                      # N CA C O and the H; the water is out
        @test count(==("h"), lowercase.(elms(mol))) == 1
        ca = BioStructures.read(cifPath, MMCIFFormat)
        @test BioStructures.countatoms(ca) == 6
        rm(dir; recursive = true, force = true)
    end

    @testset "the hydrogens of the file stay only for a local .pdb (as before)" begin
        keeps = BAYSOL.MolecularStructure._keepsFileHydrogens
        @test keeps(LocalPathSource("a/x.pdb"), 1)
        @test keeps(LocalPathSource("a/x.ENT"), 1)
        @test !keeps(LocalPathSource("a/x.pdb"), 2)
        @test !keeps(LocalPathSource("a/x.cif"), 1)
        @test !keeps(PDBIDSource("1CRN"), 1)
        @test !keeps(URLSource("https://example.org/x.pdb", "x"), 1)
        dir = mktempdir()
        cifPath = joinpath(dir, "fixture-TEST.cif")
        write(cifPath, _TEST_CIF)
        @test nAtoms(loadMolecule(cifPath)) == 5
        @test nAtoms(loadMolecule(cifPath; hydrogens = false)) == 4
        rm(dir; recursive = true, force = true)
    end

    @testset "a later model is written to a file of its own" begin
        dir = mktempdir()
        cifPath = joinpath(dir, "twomodels-TEST.cif")
        header = join(split(_TEST_CIF, "\n")[1:17], "\n")
        model(k, x) = join(
            [
                "ATOM $(k * 10 + i) C CA GLY A $i $(x + i).000 0.000 0.000 1.00 10.00 " *
                "$i A $k" for i in 1:3
            ],
            "\n",
        )
        write(cifPath, header * "\n" * model(1, 0) * "\n" * model(2, 100) * "\n")
        first = resolveStruct(LocalPathSource(cifPath))
        @test first == abspath(cifPath)
        later = resolveStruct(LocalPathSource(cifPath); model = 2)
        @test later != first
        @test startswith(basename(later), "twomodels-TEST_model2_")
        @test nAtoms(loadMolecule(later)) == 3
        # the centre moves with the model: x runs 101..103, so the first atom is at -1
        @test coordsCartesian(loadMolecule(later))[1, 1] ≈ -1.0
        @test_throws StructureSourceError resolveStruct(LocalPathSource(cifPath); model = 3)
        @test_throws StructureSourceError resolveStruct(LocalPathSource(cifPath); model = 0)
        rm(dir; recursive = true, force = true)
        rm(later; force = true)
    end

    @testset "bad local inputs raise StructureSourceError" begin
        @test_throws StructureSourceError resolveStruct(
            LocalPathSource("/no/such/path/does-not-exist.pdb"))

        dir = mktempdir()
        badExt = joinpath(dir, "structure.xyz")
        write(badExt, "not a real structure file")
        @test_throws StructureSourceError resolveStruct(LocalPathSource(badExt))
        noAtoms = joinpath(dir, "empty-TEST.cif")
        write(noAtoms, "data_EMPTY\n_entry.id EMPTY\n")
        @test_throws StructureSourceError resolveStruct(LocalPathSource(noAtoms))
        rm(dir; recursive = true, force = true)
    end

    @testset "a multi-character chain id is kept and loads" begin
        dir = mktempdir()
        cifPath = joinpath(dir, "multichain_fixture-TEST.cif")
        write(cifPath, _TEST_MULTICHAIN_CIF)
        resolved = resolveStruct(LocalPathSource(cifPath))
        @test resolved == abspath(cifPath)
        @test nAtoms(loadMolecule(resolved)) == 2
        rm(dir; recursive = true, force = true)
    end

    @testset "bad PDB ID raises StructureSourceError" begin
        @test_throws StructureSourceError resolveStruct(PDBIDSource("ZZZZ"))
    end

    @testset "URLSource constructor requires a non-empty id" begin
        @test_throws StructureSourceError URLSource("https://example.invalid/nope.pdb", "")
    end

    @testset "bad URL raises StructureSourceError" begin
        @test_throws StructureSourceError resolveStruct(
            URLSource(
                "https://this-host-should-not-resolve.invalid/nope.pdb",
                "bad-url-TEST",
            ))
    end

    @testset "live PDB-ID fetch: caches, second call does not re-fetch" begin
        cachePath = joinpath(_storeDir(), _TEST_PDB_ID * ".cif")
        rm(cachePath; force = true)   # start clean regardless of prior runs

        resolved1 = resolveStruct(PDBIDSource(_TEST_PDB_ID))
        @test resolved1 == cachePath
        @test isfile(cachePath)
        mtime1 = mtime(cachePath)

        sleep(1.1)   # coarse mtime resolution on some filesystems
        resolved2 = resolveStruct(PDBIDSource(lowercase(_TEST_PDB_ID)))
        @test resolved2 == cachePath
        @test mtime(cachePath) == mtime1   # untouched: no re-fetch/re-write

        struc = BioStructures.read(cachePath, MMCIFFormat)
        atoms = BioStructures.collectatoms(struc[1], standardselector, heavyatomselector)
        @test length(atoms) > 0
        @test all(a -> BioStructures.element(a) != "H", atoms)   # no hydrogens
    end

    @testset "loadMolecule end-to-end on the fetched PDB ID" begin
        path = resolveStruct(PDBIDSource(_TEST_PDB_ID))
        mol = loadMolecule(path)
        @test mol isa Molecule

        n = nAtoms(mol)
        @test n > 0
        @test length(elms(mol)) == n
        @test size(coordsCartesian(mol)) == (3, n)
        @test !any(e -> lowercase(e) == "h", elms(mol))   # heavy atoms only
    end

    @testset "live URL fetch: identical content on repeat call returns the same file" begin
        url = "https://files.rcsb.org/download/1CRN.pdb"
        id = "1CRN-url-TEST"
        cachePath = joinpath(_storeDir(), id * ".cif")
        rm(cachePath; force = true)

        resolved1 = resolveStruct(URLSource(url, id))
        @test resolved1 == cachePath
        @test isfile(cachePath)
        @test nAtoms(loadMolecule(cachePath)) > 0

        # A second call always re-fetches, but identical downloaded content must
        # resolve to the same file rather than erroring or duplicating it.
        resolved2 = resolveStruct(URLSource(url, id))
        @test resolved2 == cachePath
        @test read(resolved2) == read(resolved1)

        rm(cachePath; force = true)
    end

    # …StructureSourceError
    @testset "live URL fetch: colliding content under the same id raises" begin
        realUrl = "https://files.rcsb.org/download/1CRN.pdb"
        otherUrl = "https://files.rcsb.org/download/1UBQ.pdb"
        id = "collide-url-TEST"
        cachePath = joinpath(_storeDir(), id * ".cif")
        rm(cachePath; force = true)

        resolveStruct(URLSource(realUrl, id))   # seed the cache
        @test isfile(cachePath)

        err = try
            resolveStruct(URLSource(otherUrl, id))
            nothing
        catch e
            e
        end
        @test err isa StructureSourceError
        @test occursin(id, sprint(showerror, err))

        rm(cachePath; force = true)
    end

    fixtures = sort(collect(_FIXTURES))
    @testset "LocalPathSource: $(fx[1]), $(fx[2][2]), $(fx[2][1])" for fx in fixtures
        id, meta = fx
        fname, tier, expectedN, expectedChains = meta
        path = joinpath(_FIXTURE_DIR, fname)
        @test isfile(path)

        isCif = lowercase(splitext(fname)[2]) in (".cif", ".mmcif")
        resolved = resolveStruct(LocalPathSource(path))
        try
            @test endswith(resolved, ".cif")
            if isCif
                @test resolved == abspath(path)   # used in place
            else
                @test dirname(resolved) == _storeDir()   # converted into the store
            end

            # Spot-check atom identity/geometry straight off the resolved .cif via
            # BioStructures, independent of loadMolecule.
            struc = BioStructures.read(resolved, MMCIFFormat)
            atoms =
                BioStructures.collectatoms(struc[1], standardselector, heavyatomselector)
            isCif && @test length(atoms) == expectedN
            @test all(a -> BioStructures.element(a) != "H", atoms)   # no hydrogens
            for (chain, (frNum, frName, laNum, laName)) in expectedChains
                chainAtoms = filter(a -> BioStructures.chainid(a) == chain, atoms)
                @test !isempty(chainAtoms)
                nums   = [BioStructures.resnumber(a) for a in chainAtoms]
                firstA = chainAtoms[argmin(nums)]
                lastA  = chainAtoms[argmax(nums)]
                @test BioStructures.resnumber(firstA) == frNum
                @test BioStructures.resname(firstA) == frName
                @test BioStructures.resnumber(lastA) == laNum
                @test BioStructures.resname(lastA) == laName
            end

            # loadMolecule end-to-end: internally consistent, no garbage coords. Its
            # atom count is checked against an independent standardselector-only
            # oracle read off the ORIGINAL file (a raw .pdb may carry hydrogens, which
            # the loader keeps).
            orig = BioStructures.read(path, isCif ? MMCIFFormat : PDBFormat)
            standardOnlyN = length(BioStructures.collectatoms(orig[1], standardselector))
            # the loader also keeps the ligands (heme, sugars, ions, ...; owner 2026-11-11),
            # counted here straight off the parsed model
            ligandN = count(
                a -> ishetero(a) && isLigand(resname(a)),
                BioStructures.collectatoms(orig[1]),
            )
            mol = loadMolecule(resolved)
            n = nAtoms(mol)
            @test n == standardOnlyN + ligandN
            @test nAtoms(loadMolecule(resolved; ligands = false)) == standardOnlyN
            isCif && @test n == expectedN + ligandN
            cc = coordsCartesian(mol)
            @test size(cc) == (3, n)
            @test all(isfinite, cc)
        finally
            isCif || rm(resolved; force = true)
        end
    end

    @testset "cross-consistency: local fixture vs live PDBIDSource fetch ($id)" for id in [
        "1UBQ",
        "6LYZ",
        "4HHB",
    ]
        fname, _, _, _ = _FIXTURES[id]
        fixturePath = joinpath(_FIXTURE_DIR, fname)
        isCif = lowercase(splitext(fname)[2]) in (".cif", ".mmcif")

        localResolved = resolveStruct(LocalPathSource(fixturePath))
        molLocal = loadMolecule(localResolved)

        # Force a genuine fresh network fetch for the PDB-ID path.
        netCache = joinpath(_storeDir(), uppercase(id) * ".cif")
        rm(netCache; force = true)
        netResolved = resolveStruct(PDBIDSource(id))
        molNet = loadMolecule(netResolved)

        # the fixture is a distinct file ("-TEST" suffix) from the fetched one
        @test localResolved != netCache

        @test nAtoms(molLocal) == nAtoms(molNet)
        @test elms(molLocal) == elms(molNet)

        ccLocal = coordsCartesian(molLocal)
        ccNet   = coordsCartesian(molNet)
        @test size(ccLocal) == size(ccNet)
        @test all(
            close_(ccLocal[i], ccNet[i]; atol = 1.0e-3) for i in eachindex(ccLocal)
        )

        isCif || rm(localResolved; force = true)
    end

end
