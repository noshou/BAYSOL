# Hydrogenator

Turns a heavy-atom structure (a `.cif`, the canonical format) into one with explicit hydrogens, through two external tools run as subprocesses in a CondaPkg-managed Python environment: pdb2pqr (hydrogen placement) and propka3 (per-residue pKa prediction). Both read only legacy `.pdb`, so a `.pdb` exists only inside this module, in a temporary folder, and is deleted after the run (see "From mmCIF to pdb2pqr and back"). It works on files, by path, in the `_structures` store of `MolecularStructure` (or the folder named by `BAYSOL_CACHE`). Generated files are named `<stem>_<tag>_pH<pH>_<ff>_<method>.cif`, with a `.balance` side file, and `<stem>_<tag>_c<k>_<hash>.pka` for PROPKA (one per chunk). A caller that keeps them elsewhere, as the terminal interface does for a project, only has to give Julia that folder. `seedModel` calls it between `resolveStruct` and `loadMolecule`.

References:

- PROPKA3: Olsson et al. (2011), [doi:10.1021/ct100578z](https://doi.org/10.1021/ct100578z)
- PDB2PQR: Dolinsky et al. (2004), [doi:10.1093/nar/gkh381](https://doi.org/10.1093/nar/gkh381)
- PDB2PQR web server and AMBER force-field names: Dolinsky et al. (2007), [doi:10.1093/nar/gkm276](https://doi.org/10.1093/nar/gkm276)

A hydrogen is one electron and a volume, and about 13 % of a protein's electrons (C5H8N1.4O1.5 per residue: 60 electrons, 8 hydrogen; about 7 % for nucleic acids). The contrast is the difference of two nearly equal numbers. With `Z` electrons in volume `V` in solvent of density `ρₑ`, the net count is `Z_net = Z − ρₑ V`. A relative error `ε` in `Z` alone changes it by

```math
\frac{\delta Z_{net}}{Z_{net}}=\frac{\epsilon}{1-\rho_e/\bar\rho_p},\qquad \bar\rho_p=\frac ZV
```

For a protein (`ρ̄_p ≈ 0.43 e·Å⁻³` in water of 0.334) the amplification is ≈ 4.5. Omitting the hydrogens would change the contrast by a factor of order one, not a few percent. The same reasoning is why `ρₑ` of the buffer must be accurate to a fraction of a percent.

The caller chooses the **force field** (`ff`, among `FORCE_FIELDS`) and the **titration** (`Propka()` or `NoTitration()`). `seedModel` chooses both from the content (below). Stages around the pdb2pqr call, one line each in the timing log:

```mermaid
flowchart TD
    A["resolved .pdb"] --> B["components
    residue names looked up"]
    B --> C["structure checks"]
    C --> D{"classify:
    structure content"}
    D -->|protein or mixed| E["propka
    pKas, terminus rule"]
    D -->|nucleic acid only| F["no titration"]
    E --> G["relabel modified residues
    isolate chain ends
    temporary copy"]
    F --> G
    G --> H["pdb2pqr
    PARSE, or AMBER for nucleic only"]
    H --> I["restore names and chain ids
    modified residue hydrogens"]
    I --> J["heavy atoms
    dropped atoms restored"]
    J --> K["hydrogen-included .pdb
    cached"]
```

Files: `hydrogenator.jl` (module, the fixed `DEFAULT_FORCE_FIELD` and `NUCLEIC_FORCE_FIELD`, `TitrationMethod`, `Propka`, `NoTitration`, `FORCE_FIELDS`, CondaPkg tool paths), `propka.jl` (propka3, its `.pka` parser, the terminus rule), `pdb2pqr.jl` (`resolveHydrogens`, the run, `dropBlankLines`, per-chain partition, cache), `content.jl` (`hydrogenationChoice`, the dropped-nucleotide guard, `modifiedHydrogenDeficit`), `cif-bridge.jl` (the chunks: `.cif` to `.pdb` and back), `modified.jl` (`relabelModified`/`restoreModified!`), `incomplete.jl` (`holdBackIncomplete`/`restoreHeldBack!`), `nonnucleotide-chain-ends.jl` (`isolateChainEnds`/`restoreChainEnds!`), `balance.jl` (heavy-atom balance).

## Usage

```julia
using BAYSOL.Hydrogenator: resolveHydrogens, propkaPkas, Propka, NoTitration

hpath = resolveHydrogens(cifPath, pH; titration = Propka())                    # proteins: PARSE + PROPKA
hpath = resolveHydrogens(cifPath, pH; titration = Propka(propkaPkas(cifPath)))  # pKas predicted on this same structure
hpath = resolveHydrogens(cifPath, pH; titration = NoTitration())               # nucleic acid alone
```

`resolveHydrogens(path, pH; ff, titration)` runs `pdb2pqr --ff <FF> [--titration-state-method propka --with-ph <pH>] [flags] --pdb-output <out> <in> <tmp.pqr>` on each chunk of the `.cif` at `path` and returns the path of a hydrogen-included `.cif` in `_storeDir()` named `<stem>_<tag>_pH<pH>_<ff>_<method>.cif` (a repeat call for the same four is a cache hit; `<tag>` is that of the file's content, so an edited file never reuses an old result). A `.pdb` at `path` runs as one piece, as before, and gives a `.pdb` (the low-level form the tests of the pdb2pqr steps use). `ff` is one of `:amber :charmm :parse :peoepb :swanson :tyl06` (default `DEFAULT_FORCE_FIELD = :parse`; unknown raises `Pdb2pqrError`). `titration` defaults to `NoTitration()`: nothing implies PROPKA. `Propka(pKas)` assumes (does not re-verify) the records were predicted on this structure.

## From mmCIF to pdb2pqr and back

pdb2pqr and propka3 read `.pdb` only: at most 99,999 atoms, one-character chain ids, residue numbers of four digits. `cif-bridge.jl` cuts a `.cif` into **chunks** that fit, runs the code of this module on each as a `.pdb`, and puts the result back into the `.cif`.

1. **Rows.** The first model, without the later copies of duplicate atoms, and only the atoms the hydrogenation takes (`_canonicalSelector`: the heavy atoms of the polymer and of the ligands the model keeps; no waters, no hydrogens, no atom of an unknown element).
2. **Chunks.** A model with at most `CHUNK_MAX_HEAVY_ATOMS` (99,999) heavy atoms is one chunk: the serial columns of the `.pdb` input hold no more. The output of pdb2pqr may be larger (hybrid-36 serials), and it is read by column. A larger model is cut **between chains, never inside one**. Chains with atoms within `CHUNK_CONTACT_DISTANCE` (5 Å) form a contact group, because salt bridges, hydrogen bonds and the termini of an interface change the protonation of both chains. The groups are packed, largest first, into chunks. A group that alone exceeds the limit stops with a `Pdb2pqrError` (a halo of neighbouring chains is not built yet).
3. **The `.pdb` of a chunk.** Each chain key (`label_asym_id`) gets a one-character chain id: its author id when free, or shared with another key of the same author id when their residue numbers do not overlap (a ligand under the protein's id, as in a `.pdb`), else the next free character of `CHAIN_LETTERS`. Residue numbers stay as they are when all lie in -999..9999, otherwise the chain is numbered 1, 2, 3, ... Atoms are numbered from 1.
4. **Run.** The chunk goes through the steps below as before (sanitize, hold back, relabel, isolate the chain ends, pdb2pqr, restore), with its own PROPKA run. The pKa records of `propkaPkas(cifPath)` carry the chain **key** of the `.cif`.
5. **Merge.** A heavy atom of the `.cif` keeps its name, id and metadata (so `_atom_site_anisotrop` and the other categories still match) and takes the **coordinates** pdb2pqr wrote (its debump shifts and the atoms the retry steps restored), so the scattering model is as before. From each output the hydrogens and the heavy atoms pdb2pqr added (`OXT`, rebuilt side-chain atoms) are also taken. A new atom copies the identity of its residue from the first atom of the residue (`label_comp_id`, `label_asym_id`, `auth_*`, model number), keeps the atom name of pdb2pqr and takes the ids `max + 1, max + 2, ...`. The input hydrogens are replaced. The hydrogenated file holds the first model.

**Differences from the `.pdb` route.** pdb2pqr renames some residues (`HIS` to `HID`/`HIE`/`HIP`, `CYS` to `CYX`): the hydrogenated `.cif` keeps the original residue name. A blank chain id no longer reaches pdb2pqr: every chain has a letter.

## Choosing the hydrogenation from the content

`seedModel` reads the residue names of the ATOM and HETATM records by a text scan (a file BioStructures rejects still works), looks each up in the component table and chooses (`classify` stage):


| structure content   | `content`  | force field                   | titration       | stages                              |
| --------------------- | ------------ | ------------------------------- | ----------------- | ------------------------------------- |
| amino acids only    | `:protein` | PARSE                         | `Propka(pKas)`  | `propka`, `pdb2pqr`                 |
| DNA/RNA only        | `:nucleic` | AMBER (`NUCLEIC_FORCE_FIELD`) | `NoTitration()` | `pdb2pqr (nucleic, none)`           |
| protein and DNA/RNA | `:mixed`   | PARSE                         | `Propka(pKas)`  | `propka`, `pdb2pqr (mixed, propka)` |

The choice is about robustness, not chemistry. `--pdb-output` places the same hydrogens under PARSE and AMBER (coordinates identical to 0.000 Å on 1BNA, 3HDD, 1CRN; the "zero atoms for DNA" of PARSE holds for the PQR output only). Anything with protein keeps PARSE, because the terminus flags `--neutraln/--neutralc` exist only with PARSE (AMBER exits with an error). A nucleic acid alone has none and gets AMBER, because PARSE aborts its charge check on chimeras such as 246D (an RNA with one deoxy-C). Of 20 nucleic fixtures run through both, 15 gave identical atom counts, and AMBER succeeded where PARSE aborted on 246D. Nucleic-acid hydrogens do not depend on pH (identical at pH 1, 7, 13). PROPKA has no model for bases or phosphates, so a nucleic acid alone runs no PROPKA. In a mixed file the protein stays pH driven.

An unknown residue name carrying at least four of the eight sugar–phosphate atoms `{P, O5', C5', C4', O4', C3', C2', C1'}` is taken to be a nucleotide. After every pdb2pqr run, a text scan checks that each input nucleotide has atoms in the output. If one does not, it raises `Pdb2pqrError` naming the residues.

## Protonation

### From a pKa to a state

For an acid HA ⇌ H⁺ + A⁻, `pH = pKa + log₁₀([A⁻]/[HA])`, so the protonated fraction is

```math
f_{prot}=\frac{1}{1+10^{\,pH-pK_a}}
```

(for a base B the `pKa` is that of BH⁺; the deprotonated fraction is `1/(1+10^{pKa−pH})`). `_groupProtonated` reduces both to one rule: a group is charged iff its charged fraction exceeds ½, i.e. a base is charged iff `pH < pKa`, an acid iff `pH > pKa`, and a group exactly at its `pKa` rounds to uncharged. A group within ≈ ±1 pH unit of its `pKa` is really a mixture (a base at `pH − pKa = −1, 0, +1` is 91 %, 50 %, 9 % protonated) and pdb2pqr places one state; the same groups carry the full fraction in the buffer volume model (BulkElectronDensity).

### PROPKA

Burial, hydrogen bonding and nearby charges shift a titratable group's `pKa` inside a folded protein; PROPKA predicts the shift. `propkaPkas(pdbPath)` runs propka3 once per structure in a private temporary directory in the cache (the `.pka` is cached as `<stem>.pka`), reads it and returns one record `(resname, resnum, chain, pKa)` per standard titratable group (ASP, GLU, CYS, TYR, HIS, LYS, ARG, and the free termini `N+`, `C-`); ligand rows (an extra atom-type column) are skipped and a trailing `*` (coupled residue) stripped. PROPKA reads the whole complex, so the records are computed once and reused for every chain.

### Termini

pdb2pqr's terminus handling is not pH driven (a fixed charged state). Under `Propka`, `_terminusGroups(pKaRecords, pH, chains)` overrides it from the `N+`/`C-` records: a free N-terminus (base) gets `--neutraln` when deprotonated, a free C-terminus (acid) gets `--neutralc` when protonated. The flags are global to a pdb2pqr call, so if chains round differently no single run represents them:

1. compute the flags of every chain from its own records (a chain with none has no free terminus);
2. group the chains by identical flag set (at most four groups, almost always one);
3. one group: a single run on the full structure; several: run on the full original structure once per combination, keep only that group's chains, and merge the retained atoms (exact, since each chain's hydrogens depend only on its own flags).

```mermaid
flowchart TD
    A["PROPKA pKa records<br/>propkaPkas(full_structure)<br/>computed once on the full complex"]
    B["_terminusGroups(pKaRecords, pH, chains)<br/>neutraln / neutralc for each chain"]
    C["Group chains by identical<br/>terminal-flag combination"]

    D["Single flag group"]
    E["Multiple flag groups"]

    F["Run pdb2pqr once on the full<br/>structure with that group's flags"]

    G["For each distinct flag combination"]
    H["Run pdb2pqr on the full original<br/>structure with this group's flags"]
    I["Keep only atoms from this<br/>group's chains"]
    J["Discard atoms from all other chains"]
    K["Merge retained atoms<br/>from all groups"]

    L["Write one hydrogenated PDB"]
    M["Cache: stem_tag_pH#_ff_method.cif"]

    A --> B --> C
    C --> D
    C --> E
    D --> F
    E --> G --> H --> I --> J --> K
    F --> L
    K --> L
    L --> M
```

The conflict check needs only the PROPKA records, so the common case costs nothing extra; the worst case is four pdb2pqr runs (~1 s each on a small protein against ~9 s for the first PROPKA run in a process). `Pdb2pqrError` is raised when pdb2pqr cannot be run or yields no usable output.

## Nucleic acids

**Legacy names.** Older and CHARMM files name the bases `ADE GUA CYT URI THY` (`DAD DCY DGU DTH` are not included: the dictionary has them as D-amino acids and a sugar). The wwPDB uses these ids for the free bases, so `component("ADE")` stays `:other` and the rule needs atoms: a residue is a nucleotide when it has a `P` atom, or at least four of the eight backbone atoms **and** its chain has at least two such residues (a free adenine or adenosine, a lone residue, and ATP/GTP/NAD, whose ids are not in the list, are therefore not mistaken). `THY` is DNA, `URI` is RNA, `ADE GUA CYT` are RNA when the residue has an `O2'` (or `O2*`), else DNA. They run under the canonical standard names, because pdb2pqr exits on `ADE`/`URI` in a ribonucleotide chain and places no hydrogen on `CYT GUA THY` (measured on relabelled 1SDR/1BNA residues). The names come back afterwards. The content scan, the guard, the loader and the hydrogenation all use this rule.

**DNA written as RNA.** pdb2pqr treats a residue named `A C G U` as RNA, so a deoxy DNA written with bare letters (SASDAN8) would get an `O2'` added to every `A C G` and no hydrogen on `T`. In the temporary copy, a residue named `A C G U` with **no** `O2'` is relabelled `DA DC DG DT` (a `U` without `O2'` becomes `DT`) and every `T` becomes `DT`; names are restored afterwards. The decision is per residue, so a chain mixing both (246D) is handled; the cost is that an RNA residue whose `O2'` is merely missing is taken for DNA. On SASDAN8 no `O2'` is added (2044 atoms plus 1111 hydrogens, hydrogens on the thymines).

**Backbone-less residues and the repair limit.** pdb2pqr cannot anchor a residue that lacks its backbone (`Too few atoms present to reconstruct or cap residue`): the C-alpha-only stretches of a CORAL/EOM-style model (SASDC57: 81 residues) or a phosphate split off as a residue (SASDMG6: `DC A31` with four atoms). `holdBackIncomplete` leaves every such residue (a standard amino acid without `N`/`CA`/`C`; a nucleotide with fewer than `BACKBONE_MIN` backbone atoms and no nucleobase atom, the rule of the fragment check) out of the temporary copy and `restoreHeldBack!` appends its records verbatim after the run, without hydrogens, before `restoreDroppedAtoms!`. Separately, pdb2pqr rebuilds missing heavy atoms only while at most 10 % of the heavy atoms are missing and otherwise goes on without repairing, then stops on the hydrogens it put on the incomplete residues (`Found gap in biomolecule structure`; SASDN75 and SASDC57 have truncated side chains). The run therefore starts pdb2pqr through the environment's Python with `pdb2pqr.main.REPAIR_LIMIT` lifted (`PDB2PQR_NO_REPAIR_LIMIT`, `_pdb2pqrCommand`); the side chains it rebuilds are heavy atoms the input did not have, counted and warned about as `added` (SASDN75: 316, SASDC57: 54). Chain gaps (SASDN75) need nothing more. Unit-tested (`bysl unit incomplete_residues`, text work only); SASDC57, SASDN75 and SASDMG6 hydrogenate end to end, **not yet fitted**.

**Blank lines.** pdb2pqr's reader stops at the first blank line of the input and goes on with what it has read, so a deposited header with a blank line (the PHENIX statistics of SASDFZ3, line 68) reached it as a few `REMARK` records and no atoms (`No biomolecule heavy atoms found`, preceded by a harmless `Error parsing line` on a `REMARK`). `dropBlankLines` writes the copy pdb2pqr gets without blank lines, the last step before the run (unit-tested in `bysl unit incomplete_residues`).

**Chain ends.** pdb2pqr patches the 5' end of a nucleic chain only if its first residue is nucleic and the 3' end only if its last is; a lone patch leaves a fractional charge and its total-charge check aborts (SASDNP7: a tRNA ending in MET101; SASDWJ4: a leading 5' GTP). `isolateChainEnds` gives the leading and trailing non-nucleotide run of a nucleic chain (over the whole chain id and each TER segment) a fresh chain id in the temporary copy, and `restoreChainEnds!` maps the ids back before `restoreModified!`/`restoreDroppedAtoms!` and removes the `OXT`/`HXT` pdb2pqr adds to an isolated aminoacyl residue unless the input has them. Ligands pdb2pqr drops are put back after the run (see Heavy atoms), since the loader keeps them. Implemented and unit-tested (`bysl unit chain_ends`), **not yet fitted**.

## Modified residues

pdb2pqr knows only the standard residues. In the temporary copy of its input each modified residue with a known parent is renamed to it with record type ATOM (the standard residue of its base for a nucleotide: RNA `A C G U`, DNA `DA DC DG DT`; the standard amino acid for a modified one, `MSE` → `MET`, `SEP` → `SER`, via `aminoParent`); after the run `restoreModified!` gives each residue its own name, record type, element and original coordinates, matched on chain, number and insertion code stripped (writers align the number differently and pdb2pqr realigns it; a blank chain id comes back named by pdb2pqr and is then matched on the number). Atoms the parent names differently run under the parent's name (`AMINO_ATOM_ALIASES`: the selenium of `MSE` runs as `SD`, without which pdb2pqr drops it and builds a sulfur 2.4 Å away). Heavy atoms that exist only in the modification (the phosphate of `SEP`, `TPO`, `PTR`) are put back by the balance step. Stage notes: `modified nucleotide hydrogens` and `modified amino acid hydrogens` (`[N residues: N hydrogenated through their parent, M without a parent; X hydrogens placed]`).

- **Nucleotides.** The base is the declared parent of the component, else the inferred `base` of the table. An RNA component with base T is run as `U`; a DNA component with base U as `DT` (pdb2pqr accepts `DU` but places no hydrogen on it). On 1EHZ (tRNA-Phe) all 14 modified residues (11 types) have a base: no heavy atom is lost (323 of 323) and 149 hydrogens are placed, against 0 when left alone; the formulas of the 14 components carry 232, so **83 are missing**, ≈ 0.7 % of the electrons of the 76-nt tRNA (about 12,600), a few percent of its contrast with the amplification of 2.5–4.5 above. This approximation (hydrogens that exist only in a modification, such as a methyl's, are not placed; a modified base without a known base gets none; a ligand such as `DCP` is not a nucleotide) is accepted knowingly and recorded as open. `modifiedHydrogenDeficit` reports both counts.
- **D amino acids** are not run as their L parent: pdb2pqr places hydrogens from the L form's internal coordinates (a mirrored alanine run as `ALA` got its `HA` 0.58 Å from `CB`, against 2.05 Å). A D residue keeps its heavy atoms and gets no hydrogens (any already in the file stay).
- **Incomplete residues** run as the parent only if they have every heavy atom of the parent (`STANDARD_AMINO_ATOMS`; `MSE`'s selenium counts as `SD`), because pdb2pqr invents the atoms a residue lacks (homoserine, 32 residues written as ATOM records in SASDR99, run as `SER` would acquire an `OG` and lose the input's hydrogens).
- A parent that is itself non-standard is followed up the table; if the chain does not end in a standard residue, or several different parents are listed, the residue has none and keeps its heavy atoms without hydrogens. Terminal variants (`… amino terminus`) run as their parent. `UNK` and any HETATM residue of unknown composition is kept by the loader like every other non-water group, with the elements of the file and no hydrogens added (see Heavy atoms).

## Heavy atoms

pdb2pqr's `5TERM` patch deletes `P`, `OP1`, `OP2` of the first nucleotide of every chain (1EHZ A1 loses its phosphorus: 1652 → 1651 heavy atoms) and gives its `O5'` an `H5T`. After each run `restoreDroppedAtoms!` compares input and output heavy atoms residue by residue and re-attaches every input atom that has neither an output atom of the same name, nor one within 0.01 Å in its residue, nor a *new* output atom within 3 Å to pair with (pdb2pqr renames some atoms, such as carboxylate `OC1`/`OC2` → `O`/`OXT`, and its HIS/ASN/GLN flips move others: neither is a loss), with the input's coordinates, occupancy, B-factor and element; a restored phosphorus removes the `H5T`. Atoms pdb2pqr **adds** (a protein `OXT`) are only counted and warned about. **Ligands** (owner, 2026-11-11, `MolecularStructure.KEEP_LIGANDS`): the loader keeps every non-water HETATM residue (heme, GTP, sugars, glycerol, ions; since 2026-11-13 also `UNK`, `UNL` and residues without component data, atoms of a known element only). A residue that pdb2pqr leaves out of its output is put back verbatim after the last atom record, with its atoms of a known element, unless it is a water or a polymer residue. (An older note says GTP and GNP; on SASDWJ4 with AMBER the GTP survived, and pdb2pqr keeps heme and the ions of the fixtures.) A ligand never gets hydrogens. pdb2pqr only places them on its own residues, a deficit of a fraction of a percent of the electrons (the 128 of the four hemes of 3ODQ are 0.4 % of the roughly 35,000). Counts go beside the cache file (`<file>.balance`: restored, added, `H5T` removed, ligand atoms put back; a file with only three fields is from an older version and is recomputed) and into the `heavy atoms` stage (`[1821 in, 1821 out; 1 restored, 0 added by pdb2pqr]`, with `, 28 ligand atoms put back` when there are any; counts include ions of the input but no waters).

## Robustness

- Inside a chunk, chains and per-group outputs are read and merged **by text** (the chain-id column, lines verbatim). Files pdb2pqr accepts but BioStructures rejects still work.
- A `.cif` has no 99,999-atom or hybrid-36 problem: the chunk is numbered from 1. For a `.pdb` given directly, hybrid-36 atom serials (`B0205`) are not read by pdb2pqr: the temporary copy renumbers its atoms (ANISOU and CONECT records are left out).
- Reused chain ids and duplicate atoms of a `.pdb` text are repaired in the copy (`MolecularStructure.sanitizedCopy`); a `.cif` needs no such repair, its chain keys are unique.
- **Waters are removed from the copy pdb2pqr gets** (`sanitizedCopy(...; waters = true)`: every `HOH`/`WAT`/`DOD`/`H2O` record, `ANISOU` included): they never scatter in BAYSOL, and pdb2pqr's water optimisation fails (`Unable to find oxygen atom in HOH`) on a water oxygen not named `O`/`OW`, as in old crystal files (`O1`, SASDAX2). The hydrogenated file has no waters.
- The standard error of pdb2pqr and propka3 goes to a file in the temporary directory, and the last relevant lines (`ValueError`, `RuntimeError`, `CRITICAL`, `non-integer charge`, `Giving up`) go into `Pdb2pqrError`/`PropkaError`.
- **Atomic, one computation per structure.** Each output is written in a private temporary directory inside the cache, then renamed into place within one directory (atomic on POSIX). A concurrent reader sees the whole file or none. A per-path lock (`KeyedCache{String,ReentrantLock}`) lets one thread run propka3 per structure. The other threads wait and find the cached `.pka`.

## Open items

Modified bases without a known base get no hydrogens, and hydrogens that exist only in a modification are not placed. Nucleotides are taken as supplied: no pKa model for nucleotide protonation (decided).

```

```

## Scaffold chain (in development)

A scaffold file or an oxDNA configuration becomes atomistic `.cif` files. `runProject` does this for a model of one of these kinds in `models/`, then fits the files with the hydrogens that they hold (no pdb2pqr).

| Input | Extensions | Steps |
|---|---|---|
| cadnano, scadnano, Tiamat | `.json`, `.sc`, `.scadnano`, `.dnajson` | tacoxDNA, oxDNA relaxation, ox2cif step |
| CanDo, rpoly, vHelix, LAMMPS, XYZ | `.cndo`, `.rpoly`, `.ma`, `.lammps`, `.lmp`, `.xyz` | the same |
| oxDNA, oxRNA, oxNA | `.dat`, `.oxdna`, `.conf`, each with its `.top` of the same name | ox2cif step only |

The ox2cif step uses OAT and OpenMM: it adds the hydrogens, minimizes with AMBER14 and implicit solvent, and writes mmCIF. OpenMM sometimes stops with a NaN coordinate for a structure that passes on the next run: the step then runs again, at most three times. Circular strands are closed. The files are `<stem>_<tag>_frame0001.cif` in the structure cache; the tag is of the inputs, the settings and the program, so an existing file is reused. `SCAFFOLD_FRAMES` says how the frames of a trajectory are fitted.

The programs come from `BAYSOL_SCAFFOLD_PYTHON` (a Python with oxpy, the Python binding of oxDNA, OpenMM, OAT, numpy, zstandard and, for scadnano, scadnano) and `BAYSOL_TACOXDNA`. The packaged app holds all of them in `baysol-pytools` (`BAYSOL_PYTOOLS`, set by the launcher), which also runs propka and pdb2pqr: its subcommands are `tacoxdna`, `oxdna`, `ox2cif` and `check`. There is no separate oxDNA program.

Limits: oxDNA relaxation runs at 0.5 M monovalent salt and does not model Mg²⁺. The old oxDNA topology format does not mark a DNA/RNA hybrid. The new topology format is not tested. LAMMPS takes a data file only. A `.pdb` is read as a structure, not as a scaffold. No test has run a full-size origami.
