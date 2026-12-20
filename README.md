# BAYSOL: Bayesian CRYSOL

BAYSOL fits SAXS and WAXS curves of proteins and DNA/RNA the way CRYSOL does, but Bayesian. It
samples the posterior of the solvent density and the hydration-shell contrasts with NUTS instead of
fitting them to a single point, and fits CRYSOL's excluded-volume correction for each draw. Give it a measured
curve, a 3D structure (PDB or mmCIF) and the buffer recipe. It returns the fit parameters with
their uncertainties, not one best guess.

**Current release: 0.7.0 (`acide_désoxyribonucléique`)**, a pre-release. See [Known bugs](guides/known-bugs.md).

## Where to start

| You want to | Read |
|---|---|
| Install the packaged app, or run from source | [Install BAYSOL](guides/install.md) |
| Fit a curve with menus and forms, no code | [The terminal interface: a first project](guides/terminal-quickstart.md), then the [reference of every screen and key](tui/README.md) |
| Fit from a short script (batches, RNA/DNA example) | [Run it from a script](guides/script-guide.md) |
| Call the package from Julia | For Julia users, below, and the [Pipeline guide](src/pipeline/README.md) |
| Know what is broken | [Known bugs](guides/known-bugs.md) |
| Know how to report and check a result | [Notes on validating and reporting results](guides/validation-notes.md) and What the numbers mean (below) |
| Browse worked examples | [fitting tests](test/fitting_tests/README.md): 300 SASBDB entries (protein, DNA, RNA), each a copyable script |
| Work on the code | [How the code fits together](guides/code-overview.md), For developers (below), the [dev tools](dev/README.md) |
| Know how the CI tests and builds run | [Continuous integration](guides/ci.md) |

The module guides (one `README.md` per folder of `src/`) are also pages of the
[documentation site](https://noshou.github.io/BAYSOL/): data grid, runtime, geometry, bulk
electron density, molecular structure, hydrogenator, scattering, inference and pipeline.

## For Julia users

```julia
using BAYSOL
seed = BAYSOL.seedModel(structure, energy, q, I, σ, pH, σ_pH, solutes)
res  = BAYSOL.runModel(seed)                    # NUTS: 300 warm-up + 700 draws, 8 chains
BAYSOL.results(res, seed; dir = "out")           # terminal plots, pgfplots .tex files, out/res.xlsx
BAYSOL.printSummary(res)                        # χ², the parameters, the checks, the files
```

`results` also takes `compile = true` (PDF, SVG or PNG; needs `lualatex` or `xelatex`), a `PlotStyle`, a `font`, and `runLog = true` for the run log. Every option is explained in the [Pipeline guide](src/pipeline/README.md). Start Julia with `julia -t auto` to use several threads; results are the same at any thread count ([Runtime guide](src/runtime/README.md)).

## For developers: the tools and the tests

BAYSOL and its tools are all Julia. The tools (tests, result comparison, formatting, benchmarks,
figures, the docs build) are the package `Dev` in [`dev/`](dev/README.md). One script, `dev/bysl.jl`,
starts them on Linux, macOS and Windows.

### What to install

| Tool | Used for | Needed? |
|------|----------|---------|
| **Julia 1.12** | the package, the tools, the unit suite, the docs build | yes (as in "Step 2" above; `JULIA=/path/to/julia` picks another) |
| **git** | `bysl results compare` reads other revisions | for that |
| **LuaLaTeX or XeLaTeX** (TeX Live), plus poppler for PNG/SVG | `bysl plots`; compiling figures (the `.tex` files are written without it) | optional (the minimum: `bysl deps`) |

### One-time setup

Instantiate the Julia environments you will use, from the repository root:

```
julia --project=dev -e 'using Pkg; Pkg.instantiate()'                   # the tools
julia --project=dev/test -e 'using Pkg; Pkg.instantiate()'              # the tools' tests
julia --project=test -e 'using Pkg; Pkg.instantiate()'                  # the unit suite
julia --project=test/fitting_tests -e 'using Pkg; Pkg.instantiate()'    # the fitting tests
julia --project=test/format -e 'using Pkg; Pkg.instantiate()'           # JuliaFormatter, for bysl fmt
julia --project=docs -e 'using Pkg; Pkg.instantiate()'                  # the docs build
```

### Running the tools

```
alias bysl='julia --startup-file=no -O0 --compile=min /path/to/BAYSOL/dev/bysl.jl'
bysl help                    # every tool with a line each
bysl <tool> --help           # the usage of one tool
```

| Command | What it does |
|---------|--------------|
| `bysl unit [names]` | the Julia unit suite (names pick the files: `bysl unit shannon wls`) |
| `bysl test [names]` | the tests of the tools themselves |
| `bysl fits list`, `bysl fits run SASDMJ9` | the fitting tests, and running one (all if none is named) |
| `bysl precommit` | every check before a commit (`--quick`: only the fast ones) |
| `bysl fmt`, `bysl fmt --lines` | format the code, find lines over 92 characters |
| `bysl docs` | build this documentation site (strict) |
| `bysl plots render DIR` | turn the figures' `.tex` files into PDF, SVG or PNG |
| `bysl results compare REV` | compare fitting-test results with a git revision |
| `bysl results table --update` | regenerate the Results table in the fitting-test README |
| `bysl fits bench` | the cold/steady benchmark (prints its plan unless `--approved`) |
| `bysl deps` | what a developer needs (git, Node, 7-Zip, TeX, ...), what this machine has, how to install the rest |
| `bysl pkg` | build the packaged app for this system (a long job; not yet run on Windows or macOS) |

### Where things are

- [dev/README.md](dev/README.md): every tool, its options, the benchmark protocol and the diagnostics.
- [test/README.md](test/README.md): the test tree. [Unit tests](test/unit-tests/README.md), [fitting tests](test/fitting_tests/README.md) (worked examples, with the Results table), [baselines](test/baselines/README.md) (the reference benchmark of each release), [fixtures](test/fixtures/README.md) (the data the tests read) and [visualizations](test/visualize/README.md).
- `dev/test/`: the tests of the tools (run by `bysl test`).
- Before a commit, run `bysl precommit`: the tool tests, the unit suite, formatting, the line-length check, the Results-table check and a strict docs build.

## What the numbers mean

Two values describe the physics of the sample: the electron density of the buffer (`rhoE`, ρₑ) and
the excluded-volume correction (`c1`). Report these two. The hydration-shell and cavity contrasts
(`deltaRho1` to `3`), the `scale` and the background (`bkgrndCorr`) are nuisance parameters. The data
constrain them weakly, and they are not physical measurements. Their values can change much between
seeds, so do not interpret a single value.

A small change of χ² between seeds or processors is expected. The same seed on the same processor
model gives the same numbers. A different processor model rounds differently, so the sampler takes a
different path. If the posterior has more than one solution, a run can find a different one, and then
`c1` changes too. So repeat an important fit with a second seed, and compare `rhoE` and `c1`
(see [Notes on validating and reporting results](guides/validation-notes.md)).

The reported parameters and uncertainties are conditional on the Gaussian scattering model, the measurement errors and the priors. The errors are not inflated, and no correlated discrepancy is modelled. So a systematic misfit shows up as a large χ², not as wider intervals.

## Planned work

No dates or promises. The details of every open problem are in [Known bugs](guides/known-bugs.md).

### Bug fixes

**Figures and the terminal interface**

- [ ] Rendered (sixel) figures: lag, blur and overflow past the box.
- [ ] macOS: the window that stays after quitting, the clipped app icon, the look with the default Terminal font.
- [ ] macOS: in the built-in Terminal the setup wizard's logo is badly drawn and its clock does not update properly (iTerm2 is fine).

**Installers**

- [ ] Windows: lower the free space needed during the install.
- [ ] macOS: a smaller installed folder.
- [ ] Remove the build machine's paths from the program.

**Fitting**

- [ ] Review the entries whose excluded-volume correction c1 saturates, and validate the sampled c1 again.
- [ ] Find out why some fits sit close to the convergence limits and depend on the seed or the CPU.

### Additions

- [ ] An updater: first a check for a newer version, then an update that swaps the install folder and keeps the old one (macOS and Linux, then Windows). Needs published, signed releases; the network check can be turned off.
- [ ] A `.pkg` installer for macOS.
- [ ] Clean-machine install tests for macOS.
- [ ] A faster package build that uses more of the machine.
- [ ] Comparison with CRYSOL3, FoXS and Pepsi-SAXS (before 1.0.0).

### Future release

Not part of the next bug-fix release. These need a release of their own.

- [ ] A `.cif` model (a file, a PDB ID or a URL) loses its hydrogens when `addHydrogens = false`, and a `.pdb` keeps them. This is kept so that no fit changes. The `.cif` file now has its hydrogens, so a later release can make both formats keep them.
- [ ] oxDNA (DNA), oxRNA (RNA) and oxNA (DNA-RNA hybrid) input, all three in the first version (topology and configuration, one or more frames): build an all-atom model, minimize its energy with restraints, and save a hydrogenated `.cif` that the user can get. The oxDNA files are read with OAT (oxDNA analysis tools) and the structure is minimized with OpenMM. Both run in the Python program `baysol-pytools`, frozen by Nuitka, like `propka` and `pdb2pqr`. Large structures are stored as mmCIF and hydrogenated in chunks. A group of chains in contact with more than 45,000 heavy atoms still stops with an error. Raw caDNAno files are not an input. A step that builds the all-atom model from the oxDNA model is still to design. OAT has no such step.

Decision (2026-12-15): OpenMM, with the AMBER OL15 (DNA) and OL3 (RNA) force fields and the OBC2 implicit solvent. A study measured these points on a DNA duplex (1BNA, 758 atoms) and an RNA duplex (1RNA, 880 atoms), on the CPU:

- OpenMM and Molly.jl give the same energy at the start (to 0.1 kJ/mol) with the same force field. OpenMM minimizes in 2 to 4 s. Molly.jl needs 19 to 27 s with its steepest descent minimizer (about 9 times slower) and stops at a higher energy.
- Frozen by Nuitka, OpenMM runs as fast as plain Python. It needs one plugin, `libOpenMMCPU.so` (0.7 MB), which must be copied after the build. It must load the plugin once, because a second load crashes the program.
- OAT 2.0.5 reads oxDNA topology and configuration files in the frozen program.
- Tested on 6 DNA, RNA and hybrid duplexes and one 155-nucleotide RNA (5045 atoms): free, restrained and noisy-start minimization keep the helix (RMSD 0.3 to 0.9 A, worst bond 0.04 A). The 5045-atom RNA needs 4 minutes for 1000 iterations. A converted oxDNA file is not yet tested. The loader must give standard residue names, 5' OH ends, no ions or ligands and a complete backbone. Modified bases have no template.

Aggressive stripping: the frozen program does not ship what the minimizer does not use. These packages are not shipped: `matplotlib`, `scipy` and `scikit-learn` (OAT lists them, but the program ran without them), all OpenMM plugins except the CPU plugin, the force field files that are not used, and the BLAS library of numpy (as for `pdb2pqr`). In the study, leaving out the three packages cut the program from 434 MiB (32 minutes to build) to 172 MiB (5 minutes). The other cuts are not measured. Check each cut with a test run of the frozen program, and never strip a file that Python needs at start-up.

Other minimizers, read from the documentation and not run:

| Tool | Pros | Cons |
| --- | --- | --- |
| [OpenMM](https://openmm.org) (chosen) | Mature, with AMBER DNA force fields and implicit solvent. Reads and writes `.cif`. Fast on the CPU. Frozen program tested. | Python and C++ in the package. The plugin copy step and the load-once rule. |
| [Molly.jl](https://github.com/JuliaMolSim/Molly.jl) | Julia, so no Python and no Nuitka step. Reads the OpenMM `.xml` force fields. | About 9 times slower than OpenMM here. Chemfiles adds false `O3'`-`O3'` bonds to nucleic-acid `.pdb` files, so a workaround on an internal Molly function is needed. 75 more packages (GPU and kernel packages among them), with an install size not measured. No DNA test in its repository. |
| [GROMACS](https://www.gromacs.org) | Mature and very fast on CPUs. Minimizers `steep`, `cg` and `l-bfgs`. | Removed implicit solvent in version 2019, so a nucleic acid needs explicit water and ions, or a vacuum run that distorts the charged backbone. Needs `pdb2gmx` with matching residue names. OL15 is not in the standard set. Uses `.gro` and `.pdb`, not `.cif`. No official Windows binary. The conda-forge platforms are not checked. |
| [AmberTools](https://ambermd.org/AmberTools.php) (`sander`) | The reference tools for AMBER force fields. Generalized Born implicit solvent (`igb` 1, 2, 5, 7, 8). Open source (GPL, and LGPL for `sander`). The conda-forge package is about 90 to 100 MB. | Needs `tleap` and topology files (`prmtop`). No Windows package on conda-forge was found. Mixes many programs and licenses. |
| [xtb](https://github.com/grimme-lab/xtb) with GFN-FF | One program. Reads `.pdb`. Geometry optimization with the ALPB implicit solvent, which GFN-FF supports. Cost grows with the square of the atom count. | A general force field, not tuned for nucleic acids. No DNA or RNA benchmark found, so the helix geometry may change. License and platforms not checked. |

Not chosen without a test: Tinker (proprietary freeware with a non-commercial license), LAMMPS (no Generalized Born solvent found, AMBER input only through `prmtop` and `parmed`, Windows only through WSL2).

### Further ahead

- [ ] Ensemble modelling.
- [ ] Polydispersity: fit a sample with particles of more than one size or oligomeric state (for example, monomer and dimer), with the fraction of each as a fitted parameter. Details below.
- [ ] A distroless container image (below).

#### Polydispersity

A plan, not a feature: nothing here is designed in detail, built or tested.

Today BAYSOL fits one structure to one curve, so it assumes that all particles in the sample are the same. A sample with a monomer and a dimer, or with a complex that is partly apart, does not agree with this assumption. The fit then gets a high χ², or the nuisance parameters move to hide the error.

The first version is a mixture of a small number of known structures:

- The user gives one `.pdb` or `.cif` model for each species.
- The curve is the sum of the curves of the species: I(q) = scale × Σ nᵢ Iᵢ(q) + background, where nᵢ is the number fraction of species i and the fractions add to 1.
- The sampler gets the fractions as new parameters, with a prior on the set of fractions (for example, Dirichlet). The user can give a prior from another measurement, such as SEC-MALS or analytical ultracentrifugation.
- The buffer density is one value for all species.
- The report gives the posterior of each fraction, as a number fraction and as a volume fraction.

The second step is a spread, like the polydispersity function of [SasView](https://www.sasview.org). SasView gives a size parameter of a shape model (for example, a radius) a distribution, such as Gaussian, lognormal or Schulz, and fits its width. An atomic model has no radius to vary, so in BAYSOL:

- The user gives a series of structures along one variable (for example, the number of subunits or the length of a DNA duplex).
- The fraction of each structure comes from the distribution. The sampler fits the center and the width, not one fraction for each structure.
- This has two parameters for any number of structures, but it assumes the form of the distribution.

Questions to answer before the design:

- One set of hydration-shell contrasts and one `c1` for all species, or one set for each species? One set has fewer parameters.
- When can the data separate the fractions? Species with almost the same shape give almost the same curve. The report must say when a fraction is not constrained.
- How to compare one, two or more species, so that an extra species is not added only to lower χ².
- The calculation time and the memory increase with the number of species.
- Validation: synthetic mixtures with known fractions, then measured mixtures. Compare with OLIGOMER (ATSAS), which fits volume fractions from the curves of known components.

Not part of these two steps: a distribution over shapes with no atomic model, structures that change shape (see ensemble modelling), and interactions between particles (a structure factor).

## To do in a future release, after the bug fixes: a distroless container image

A plan, not a feature: nothing here is built or tested yet. The image is a fourth, headless package beside the `.run`, `.exe` and `.dmg`, and does not replace them. It is a Linux image (`amd64` and `arm64`): macOS and Windows would run it in a Linux virtual machine, and a single native file for all three systems is not planned.

**1. Trial by hand (do this first)**

- [ ] Unpack the Linux bundle into a `distroless/cc` base with a glibc of 2.34 or newer, and pin the base by digest.
- [ ] List what the base lacks (run `ldd` on each binary of the bundle; `libatomic` is the likely one). Copy in only what is missing.
- [ ] Run `baysol version`, then one `baysol run` of a small project with no network.
- [ ] Go on only if both work and the fit gives the same results as the `.run` on the same machine with the same seed.

**2. The image**

- [ ] A `bysl` command (Julia, no shell scripts) that builds the image from a finished bundle, without compiling it again.
- [ ] Copy the bundle in already unpacked: no `.run`, SquashFS, FUSE, setup wizard, icons or launcher script.
- [ ] Set `BAYSOL_BUNDLE`, `BAYSOL_HOME` and `BAYSOL_CACHE`; run as a user that is not root.
- [ ] Mount points for the data, cache and temporary folders; the root file system can be read-only.
- [ ] Carry the licence texts of everything in the image.

**3. What changes inside a container**

- [ ] There is no shell: find every place that starts `sh` or `$SHELL` (`tui/src/core/terminal.ts`, `tui/src/core/file-system.ts`), and hide the action or fail with a clear message.
- [ ] There is no LaTeX or poppler: check that a run which asks for compiled figures warns and still writes the `.tex` files.
- [ ] Without network, a residue newer than the component table cannot be downloaded: check the error message.
- [ ] Check the thread count under a CPU limit and the failure under a memory limit.
- [ ] Check that files written to a mounted folder belong to the user, with Docker and with rootless Podman.

**4. The terminal interface (decide after step 2)**

- [ ] Choose between headless only (`baysol run`) and shipping `baysol-tui` too.
- [ ] If shipped: it needs `docker run -it`, only sees mounted folders, and unpacks its native files into the cache folder. Check colours, keys, resizing and sixel figures.

**5. Tests**

- [ ] Both architectures, each built and run on its own hardware (the build does not cross-compile).
- [ ] Docker, Podman and Apptainer (the image converted to a `.sif` file, run on a cluster without root).
- [ ] Record the size of the image, as downloaded and as stored, and the start time (timing runs need a quiet machine).

**6. Release**

- [ ] Decide where the image is published, and sign it or publish its checksum.
- [ ] Add a container section to [Install BAYSOL](guides/install.md): the run command with its mounts.
- [ ] State there that a container does not make results identical across `arm64` and `x86_64` (see [Known bugs](guides/known-bugs.md)).
