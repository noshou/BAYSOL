# How the code fits together

BAYSOL is one Julia process. A fit moves through the modules below in this order; each module's
own guide says what it does in detail.

| Step | Module | What it does |
|---|---|---|
| 1 | [MolecularStructure](../src/molecular-structure/README.md) | Reads a PDB ID, a `.pdb`/`.cif` file or a URL into a `Molecule` (elements and coordinates); knows what each residue name is; repairs reused chain ids and duplicate atoms. |
| 2 | [Hydrogenator](../src/hydrogenator/README.md) | Adds hydrogens with pdb2pqr, choosing the protonation from PROPKA pKa values and the pH. Nucleic acids and modified residues have their own paths. |
| 3 | [Geometry](../src/geometry/README.md) | The solvent-accessible surface (convex, concave and cavity points), the excluded volume of each atom, and the point sets both are sampled with. |
| 4 | [DataGrid](../src/data-grid/README.md) | The diameter `D` of the scatterer cloud, the Shannon grid `Δq = π/D`, binning of the measured curve, `lMax`, and the χ² and residual statistics. |
| 5 | [Scattering](../src/scattering/README.md) | The forward model: a spherical-harmonic Gram matrix `G(q)` of five species, built once, so each parameter draw afterwards costs `O(Q)`. |
| 6 | [BulkElectronDensity](../src/bulk-electron-density/README.md) | The electron density `ρₑ` of the buffer, with its uncertainty, from the solutes, the pH and the temperature. |
| 7 | [Inference](../src/inference/README.md) | The likelihood (scale and background profiled, `c1` scanned), the bounded priors, the MAP search and NUTS. |
| 8 | [Pipeline](../src/pipeline/README.md) | `seedModel`, `runModel`, `results`, `writeLog`: the entry points that chain the steps above, plus the figures, the workbook and the run log. |
| | [Runtime](../src/runtime/README.md) | Caching, stage timing, the GC pause and threading that the others run on. |

## The entry points

```julia
seed = BAYSOL.seedModel(structure, energy, q, I, σ, pH, σ_pH, solutes)   # steps 1 to 6
res  = BAYSOL.runModel(seed)                                             # step 7
BAYSOL.results(res, seed; dir = "out")                                   # figures, workbook
```

## Where the other code is

- `tui/`: the terminal interface (TypeScript, Ink). It only reads and writes JSON files and
  starts Julia; see the [terminal interface guide](../tui/README.md) and its [internals](../tui/INTERNALS.md).
- `setup-wizard/`: the installer of the packaged app ([guide](../setup-wizard/README.md)).
- `dev/`: the developer tools, `bysl` ([guide](../dev/README.md)).
- `test/`: the [unit tests](../test/unit-tests/README.md), the [fitting tests](../test/fitting_tests/README.md)
  (300 worked examples) and the [fixtures](../test/fixtures/README.md).
