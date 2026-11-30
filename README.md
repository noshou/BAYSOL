# BAYSOL: Bayesian CRYSOL

BAYSOL fits SAXS and SANS curves of proteins and DNA/RNA the way CRYSOL does, but Bayesian: it
samples the posterior of the nuisance parameters (solvent density, excluded-volume correction,
hydration-shell contrasts) with NUTS instead of point-fitting them. Give it a measured curve, a
3D structure (PDB or mmCIF) and the buffer recipe, and it returns the fit parameters with their
uncertainties, not one best guess.

**Current release: 0.5.2 (`yãoonda`)**, a pre-release. Built and checked on Linux (ARM); the
macOS and Windows packages are of 0.5.1. See [Known bugs](guides/known-bugs.md).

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

The module guides (one `README.md` per folder of `src/`) are pages of the
[documentation site](https://noshou.github.io/BAYSOL/) too: data grid, runtime, geometry, bulk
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

BAYSOL is Julia, and so are the tools around it (tests, result comparison, formatting, benchmarks, figures, the docs build). They are the package `Dev` in [`dev/`](dev/README.md), started with one script, `dev/bysl.jl`, on Linux, macOS and Windows.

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
| `bysl audit DIR` | the libraries the binaries of a built bundle need: bundle, system, relies, MISSING |

### Where things are

- [dev/README.md](dev/README.md): every tool, its options, the benchmark protocol and the diagnostics.
- [test/README.md](test/README.md): the test tree. [Unit tests](test/unit-tests/README.md), [fitting tests](test/fitting_tests/README.md) (worked examples, with the Results table), [baselines](test/baselines/README.md) (the reference benchmark of each release), [fixtures](test/fixtures/README.md) (the data the tests read) and [visualizations](test/visualize/README.md).
- `dev/test/`: the tests of the tools (run by `bysl test`).
- Before a commit, run `bysl precommit`: the tool tests, the unit suite, formatting, the line-length check, the Results-table check and a strict docs build.

## What the numbers mean

The reported parameters and uncertainties are conditional on the Gaussian scattering model, the measurement errors and the priors. The errors are not inflated and no correlated discrepancy is modelled, so a systematic misfit of the model shows up as a large χ², not as wider intervals.
