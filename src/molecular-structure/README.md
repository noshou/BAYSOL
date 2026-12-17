# MolecularStructure

Converts a PDB ID, a local `.pdb`/`.cif` file or a URL into a parsed structure suitable for the forward model (`Scattering.forwardCache`). The canonical format is **mmCIF**: a `.cif` is used as it is, a `.pdb` is converted once, and every later step reads the `.cif`.

1. **Resolve** a source to a canonical local `.cif` (`structure-source.jl`). Nothing is taken out: the file keeps its waters, hydrogens, ligands and metadata. The loader (`loadMolecule`) reads the first model: the heavy atoms and hydrogens of the polymer (protein, DNA/RNA, modified residues written as HETATM included) and every other non-water HETATM group (heme, ions, sugars, cofactors, `UNK`; `KEEP_LIGANDS`), no waters.
2. **Add hydrogens** (optional) with [`Hydrogenator`](@ref BAYSOL.Hydrogenator), which has its own README. `seedModel(...; addHydrogens=false)` skips it, for pre-hydrogenated models (which pdb2pqr refuses, e.g. SASDP48). The hydrogenator caches in `_storeDir()`, the structure cache this module provides (`Platform.structure_cache()`: `_structures` in the system's caches folder, or the absolute path in the environment variable `BAYSOL_CACHE`). The launcher and the terminal interface set `BAYSOL_CACHE`. For a project that keeps its models in `models.7z`, each run gets a private folder with the files generated before, and stores them back after the run. A script uses the default. The report marks each step `[cache hit]` or `[cache miss]`.
3. **Parse** into a `Molecule` (`mols.jl`).

```julia
using BAYSOL.MolecularStructure: LocalPathSource, resolveStruct, loadMolecule
using BAYSOL.Hydrogenator: propkaPkas, resolveHydrogens, Propka

path  = resolveStruct(LocalPathSource(structurePath))   # a .cif or .pdb; gives a .cif
hpath = resolveHydrogens(path, pH; titration = Propka(propkaPkas(path)))
mol   = loadMolecule(hpath)
```

Files: `atomic-radii.jl` (element/ion → radius), `components.jl` (what a residue name is), `checks.jl` (repairs and dummy-model detection), `cif.jl` (reading, selecting and writing an mmCIF dictionary), `pdb-to-cif.jl` (the `.pdb` converter), `structure-source.jl`, `mols.jl`. The per-atom excluded volumes behind `vols(mol)` and the surface sampling are in [`Geometry`](@ref BAYSOL.Geometry); `Molecule` is a `Geometry.SphereCloud`.

## Molecule

```julia
mol = create("my-mol", elements, coords)   # coords: any iterable of 3-vectors
coordsCartesian(mol)   # (3, n) centred (x, y, z)
coordsSpherical(mol)   # (3, n) (r, θ, φ), θ = acos(z/r) ∈ [0, π], φ = atan(y, x) ∈ (-π, π]
radii(mol)              # van der Waals radii, lazy, via `lookupRadii`
vols(mol)               # per-atom excluded volume (Geometry); NOT (4/3)π·radii³
rMax(mol)              # largest radius (neighbour-filter bound of `Geometry.sasa`)
```

`create` translates the coordinates to the **centroid**, `c_i ← c_i − (1/n)Σ c_k`, and computes both frames eagerly; radii, volumes and `rMax` are `Runtime.Lazy` values resolved on first use. The intensity is independent of the origin but the multipole truncation is not: at the centroid the radii `r_i` are smallest, so fewer degrees `l` are needed (Scattering) and the radius-sorted tiling is tighter. `r = 0` is handled explicitly (the angle is unobservable, `j_l(0) = 0` for `l > 0`).

`loadMolecule(path)` reads a `.cif` (a `.pdb` is converted first). It reads the first model whatever its number, so an ensemble member extracted to its own file loads. It reads the ATOM records, and the HETATM records of nucleotides and amino acids (`polymerSelector`; one `@info` per structure names the modified amino acids kept). With `ligands = true` (the default, `KEEP_LIGANDS`), it also reads the HETATM **ligands** (`ligandSelector`: heme, nucleotide triphosphates, sugars, glycerol, detergent heads, ions such as `MG`, `ZN`, `K`; one `@info` per structure names them). A ligand is **every HETATM group that is not a polymer residue and not a water** (`HOH WAT DOD H2O`). Its atoms are selected one by one, when the element (the element column, else the atom name) is one the radius table knows. This includes the placeholders `UNK` and `UNL`, and any residue the dictionary does not know (or cannot look up offline). Such a residue is kept with the elements of the file. One `@warn` per structure names it and the residue count. `hasKnownComposition` only decides whether that warning fires: every token of the dictionary formula must be an element of the radius table. An atom of an unknown element (`X` of `DUM`) is dropped, with one `@warn` naming the residue and the count. Nothing is dropped silently. Ligands are heavy atoms without hydrogens, as in CRYSOL, which reads every non-water record. They enter the excluded volume and the accessible surface like any atom. Ions scatter as neutral atoms (a Mg²⁺ counts 12 electrons, not 10). Waters stay out, since the hydration shell stands for them. `ligands = false` gives the polymer alone. A file with no atom records raises `MoleculeError`. Chains are told apart by their unique id (`label_asym_id`), so two chains that share an author id and residue numbers both stay in the model, and true duplicate atoms count once (Checks). A multi-character chain id and more than 99,999 atoms are no problem.

## Components

`component(id)` returns what the wwPDB Chemical Component Dictionary says (case-insensitive): `(id, class, type, parent, formula, n_hydrogens, source)`. `class` is `:dna`, `:rna` or `:other`; `n_hydrogens` is read from the formula of the free monomer (deuterium counts as hydrogen); `parent` is the standard residue a modified one derives from, normalised on reading (a list `DT, DT` becomes `DT`, a non-standard parent such as `TTD` is followed up to a standard id), `nothing` if none. `isNucleotide(id)` is true for DNA and RNA components, standard or modified; water names (`HOH WAT DOD H2O`) are false without a lookup. A nucleotide is *modified* when its id is not one of the 14 `STANDARD_NUCLEOTIDES` (`A C G U DA DC DG DT DU DI I N DN T`) nor an Amber name (829 of the 843 DNA/RNA components). Nothing in loading, force-field choice or classification depends on `parent` or `base`; they are used only by the hydrogenation.

The bundled table `components.tsv` has seven columns, `id class type parent formula base base_source` (a five-column table is read too), for all 51,437 components (843 DNA/RNA; `#` lines are comments, `-` is none). `base` is the natural base (`A C G U T`) a component stands for, declared or inferred, and `base_source` says how: `parent` (562), `self` (10), `letter` (8, the dictionary's one-letter code), `ring` (52, ring chemistry; it cannot tell U from T), `name` (41), `-` none (170). The inference is offline, in ``bysl extract components`` (`bysl extract components`), validated against the 562 declared parents (letter 100 %, ring 99.2 %, name 97.8 %; combined 99.4 % precision at 91.1 % coverage). A component read from a cached or downloaded file has the base of its declared parent, else none.

Special cases: the legacy ids `ADE GUA CYT URI THY` (`LEGACY_NUCLEOTIDE_NAMES`) are free bases in the dictionary and stay `:other`. They count as nucleotides only with the sugar-phosphate backbone. That test needs atoms, so it lives in the content scan (rule in the Hydrogenator README). The loader keeps such HETATM residues. The Amber/pdb2pqr names (`RA RC RG`, `DA5 DT3 DAN`, … in `AMBER_NUCLEIC_NAMES`) are nucleotides, and are answered before the table, which uses some of them for unrelated ligands (`RU` stays ruthenium). The free-base ids `ADE CYT GUA THY URA` are not nucleotides.

`isAminoAcid(id)` (not exported) is true for a `peptide linking` component (L, D and plain) or a peptide amino/carboxy terminus, not `peptide-like`; `UNK` is false. `aminoParent(id)` (not exported) is the standard amino acid among the twenty a modified one derives from (`MSE` → `MET`, `SEP` → `SER`, `PTR` → `TYR`; 1138 of 1861), resolved like the nucleotides'. `polymerSelector` (not exported) selects ATOM records plus HETATM of nucleotides and peptide-linking amino acids; `ligandSelector` (not exported) is the loader's atom selector, `polymerSelector` plus every non-water HETATM atom of a known element; `nucleotideSelector` is kept for its own sake.

```julia
using BAYSOL.MolecularStructure: component, isNucleotide, ComponentError
component("psu")        # (id = "PSU", class = :rna, parent = "U", n_hydrogens = 13, source = :builtin, ...)
isNucleotide("5MC")    # true
```

**Lookup order:** (1) the bundled table, read once lazily (`source = :builtin`); (2) the cache `<store>/components/<ID>.cif`, `_storeDir()` being `_structures` (`:cache`); (3) a download from `https://files.rcsb.org/ligands/download/<ID>.cif` into the cache, for a residue newer than the table (`:download`). A download is checked to be a component file before it is moved into place. A file lacking `_chem_comp.id`, `.type` or `.formula`, or with another residue's id, is rejected. A downloaded one raises `ComponentError`. An invalid cached one is removed and fetched once more. Offline, a residue in neither table nor cache raises `ComponentError`. A name that cannot be a wwPDB id (characters other than letters and digits, such as the ion `K+`; longer than five characters; empty) is an unknown non-nucleotide at once, with no network access. A lower-case `k` is the ion `K`. An HTTP 404 (a custom ligand, or an Amber-style name such as `HIE`) is also an unknown non-nucleotide. Nothing is cached or raised. The download goes through the hook `_COMPONENT_DOWNLOAD[]` (`(url, dest)`), which tests replace. Constants: `COMPONENT_CACHE_DIR`, `COMPONENT_URL`, `COMPONENT_TIMEOUT_S`, `WATER_NAMES` in `molecular-structure.jl`. `seedModel` records the `components` stage (names found in the table, cache and by download).

## Checks

- **Chains that reuse an id.** In a `.cif` every chain has a unique key (`label_asym_id`), so nothing is relabelled. The converter (`pdbToCif`) gives each TER-separated polymer block of a `.pdb` its own key: a block that reuses an id (SASDAC9: two 186-nt RNAs both labelled `A`) gets `A_p2`, and ligands and waters get `A_1`, `A_2`, ... A chain that merely continues after a TER keeps its own key as well. Chain letters never reach the scattering model. The hydrogenator gives each chain a one-character `.pdb` id of its own when it needs one (see its README). For a `.pdb` text (the pdb2pqr step only) `sanitizedCopy` still relabels reused ids and, with `waters = true`, removes every water residue (`WATER_NAMES`).
- **True duplicate atoms** (same chain key, residue number, atom name and altloc), which BioStructures refuses and which would count twice, are dropped (the later copies; logged).
- `structureIssues(path)` counts both, without writing; `seedModel` reports them in the `structure checks` stage. The scans (`residueNames`, `legacyNucleotidesInFile`, `structureIssues`, `dummyLikeResidues`) read a `.cif` by its `_atom_site` rows, and a `.pdb` by text.
- **Dummy-atom and fragment models** (`dummyLikeResidues`, `logDummyLike`): BAYSOL's behaviour on CORAL/EOM linker residues, `UNK` dummies, bead models or split-off phosphates is **undefined**. The detector flags and logs one `@warn` per structure, changing nothing: an ATOM-record `UNK/DUM/DUMMY/UNL` residue; an ATOM-record residue of at most 2 heavy atoms that is not a water, ion or component that small; a protein residue lacking `N`, `CA` or `C`; a nucleotide with fewer than four backbone atoms and no base atom; duplicate atoms; more than 5 % (but not all) of the atoms with `B = 0.00` and occupancy 0. Constants `DUMMY_*`. Tested on six real dummy-atom models from SASBDB (all flagged) and the clean fixtures (only genuinely incomplete residues in a few: 6PTI, SASDA52, SASDF42, SASDV94). **B-factors and occupancy are never read** for the model, so an all-zero B column (MD and modelled structures) is not a defect; occupancy 0 on atoms stays flagged because they would count as full atoms.

## Structure Source

`resolveStruct(source; model = 1)` → absolute path of a canonical `.cif`: the first model, or the `model`-th counted from 1 in order of appearance. A later model is written to `<stem>_model<k>_<tag>.cif` in `_storeDir()` with that model's rows only and every other field as it is; one beyond the last is a `StructureSourceError`. The `<tag>` is the first 8 hexadecimal digits of the SHA-256 of the file's content (`fileTag`), so a changed file never reuses a cache of the old one. Nothing is filtered: waters, hydrogens, ligands, alternate locations and all metadata stay.

- `LocalPathSource(path)`: a `.cif`/`.mmcif` is used **in place** (no copy, not one byte changed). A `.pdb` is converted by `pdbToCif` to `<stem>_<tag>.cif` in `_storeDir()`; the same text gives the same file.
- `PDBIDSource(id)`: a 4-character RCSB ID. The mmCIF file is downloaded as it is and stored under the uppercased ID (`<ID>.cif`); a repeat request trusts an existing file.
- `URLSource(url, id)`: legacy `.pdb` or mmCIF (sniffed from the content via the literal `loop_`, not the URL), stored as `<id>.cif` (an mmCIF as it is, a `.pdb` converted; empty `id` raises `StructureSourceError`). Every call re-downloads and byte-compares with an existing file under the id: identical content is reused, different content raises `StructureSourceError`.

### The `.pdb` converter

`pdbToCif(pdbPath, cifPath)` reads the `.pdb` with its own fixed-column parser in one pass, not with BioStructures. It decodes hybrid-36 serials and residue numbers, so a `.pdb` above 99,999 atoms loads. The `_atom_site` loop gets `auth_*` fields from the file's own columns (`auth_asym_id` is the chain id as written) and `label_*` fields it builds: `label_asym_id` is the chain id for the first polymer block of a chain id, `<chain>_p<n>` for a later polymer block that reuses it, and `<chain>_<k>` for each ligand or water group; `label_seq_id` counts the polymer residues from 1 (`.` for other groups). **Metadata is lossless**: every record that is not an atom (`HEADER`, `REMARK`, `SEQRES`, `SSBOND`, `LINK`, `CONECT`, `ANISOU`, ...) is kept as text, in order, in the loop `_baysol_pdb_record` (`index`, `line`). `TITLE` and `CRYST1` are also mapped to `_struct.title`, `_cell.*` and `_symmetry.space_group_name_H-M`. Other records have no mapped field yet.

### `keepChains`

`keepChains(path, chains)` → `path` itself for no chains, else the path of a copy in `_storeDir()` (`<stem>_chains<ids>_<tag>.cif`) holding the rows of the first model whose **author** chain id (`auth_asym_id`, any length, case counts) is one of `chains`, so the polymer and the ligands and waters that carry that id. Every other field of the file is kept. A chain the file lacks is a `StructureSourceError` that lists the ones it has. `seedModel` calls it after `resolveStruct`, from its `model` and `chains` keywords; without them nothing is written and the caches keep their keys.

### Reading a `.cif`

`readCif(path)` returns the whole file as a `BioStructures.MMCIFDict` (the last file read is kept in memory while its size and modification time stay: treat it as read-only). `selectRows` builds a dictionary with some `_atom_site` rows and every other field as it is, `writeCif` writes one. BioStructures writes the dictionary values as they are. It does **not** keep the order of the categories, comments or several data blocks of the original text. This is why an input `.cif` is never rewritten: it is used in place.

## Atomic Radii

`lookupRadii(ions)` over the bundled `atomic_radii.sqlite3` (loaded once), independent of residue identity: the isolated radii that SASA, the hydration shell and the power-diagram excluded volumes are built on. Lookup order: the exact ion in `ionic_radii`; else the nearest charge state for that element from `element_charges`; else the bare-element `atomic_radii` value. A radius ≤ 0 counts as "no entry".


| table                                                      | contents                                                                                                                                                                                                                                                                                                                      |
| ------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `ionic_radii(ion PK, radius pm)`                           | 210 Shannon (1976) ions (10.1107/S0567739476001551) plus Au⁻ (Feldmann 1995, 10.1002/zaac.19956211113) and H⁻ (Pauling 1960); `ion` = lowercase symbol + \|charge\| + sign (`fe3+`, `cl1-`). Three radii are negative (H⁺ −38.0, N⁵⁺ −10.4, C⁴⁺ −8.0 pm): genuine, since the scale is anchored to O²⁻ = 140 pm    |
| `atomic_radii(element PK, radius Å, radius_type, source)` | 118 elements: `vdw` for 98 (Alvarez 2013, 10.1039/c3dt50599e, H–Es minus Po/At/Fr/Ra; Po/At/Fr/Ra from Mantina 2009, 10.1021/jp8111556), `metallic` for Pm (Teatum 1968, no Alvarez data), `covalent` for Fm–Lr and Rf–Og (Pyykkö & Atsumi 2009, 10.1002/chem.200800987; covalent radii run 30–70 % below van der Waals) |
| `element_charges(element, charge, ion → ionic_radii)`     | 212 rows, one per ionic radius: which charge states have data, nearest to a target with one query; rebuild it if `ionic_radii` is regenerated                                                                                                                                                                                 |

`molecular-structure.jl` (which also holds the fixed component-download and structure-check constants) includes these files in dependency order and provides `_storeDir()`. The geometry constants (`N_VOL_SHELL`, `ATOM_BLOCK`, `ATOM_PARALLEL_MIN`) are fixed constants in `geometry.jl`.
