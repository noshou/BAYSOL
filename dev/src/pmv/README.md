# pmv: partial molar volumes by 3D-RISM

The sources of `bysl extract pmv` (module `Pmv`). The other developer commands are in [the developer commands](../../README.md).

Reconstructs the partial molar volume (PMV, cm3/mol) of a solute that has no measurement,
for the `estimated` rows of the bulk-electron-density tables
(`src/bulk-electron-density/polymers/` and `non-biological/`). The tools: a 3D-RISM
driver, a Bayesian group correction fitted to measured solutes, and read-only diagnostics.
All of it is `dev/src/pmv/` (module `Pmv`, run as `bysl extract pmv --out DIR SUBCOMMAND
...`); it has no other file.

## Data inside `pmv.jl`

Nothing is read at fit time: BAYSOL itself only reads the finished tables under
`src/bulk-electron-density/`. `pmv.jl` is the workshop that produces their `estimated`
rows, and its two bundled tables are the inputs of every command. Each is CSV text in the
source, aligned as a table (columns padded to one width and separated by `|`, which occurs in
no field; numbers right-aligned, text left-aligned; every line within 92 characters), read at
module load by CSV.jl with `stripwhitespace = true` into a named constant.

**`CALIBRATION_CSV` / `CALIBRATION`**: one measured solute per line, in three aligned tables
keyed by `id` (`CALIBRATION_CSV`: `id | charge | nconf | v_meas | fit | source`,
`CALIBRATION_NAMES_CSV`: `id | name`, `CALIBRATION_SMILES_CSV`: `id | smiles`; a SMILES
or a name is too long to share a line); `CALIBRATION` joins them into the rows
`id name smiles charge nconf v_meas provenance fit`. `source` is the DOI (`derived:DOI`,
`monomer:DOI`, or `unverified`), which becomes the provenance text. `v_meas` is the measured
PMV (cm3/mol, 25 C, infinite dilution) with its DOI in `source`; `nconf` is how many
conformers its RISM run should use; `fit = 1` puts the line into the group-correction fit,
`fit = 0` holds it out (the `holdout` report checks it against the model). It is the *only*
place the model learns from, so a wrong `v_meas` moves every estimate: change it by hand
in the source, then run `fit` again. The `id` (`K001`...) doubles as the RISM name.

**`RESULTS_CSV` / `RESULTS`**: the finished 3D-RISM runs the tool still reads, `name | n |
mean | sd` (`mean` is the raw RISM volume R of the conformer mean, `sd` the conformer
spread, `nan` for one conformer). It holds the 90 calibration solutes, the 105 runs behind
the `estimated` rows that `row` wrote (the `tables` check finds a row's run by n and mean)
and `TRIS0`, the anchor of the bis-tris species: 196 runs. Runs nothing reads (the
runs of rows whose note is free text or anchored, superseded runs: OG, sucrose, R039 to
R041, LMNG, R045 to R078, A001 to A008) were dropped on 2026-11-19 together with the old data folder. A run made now lands in `<out>/results.tsv`. That file is read on top
of the bundled runs (the last line of a name wins), and `batch` resumes from it. To keep
a new run, add its line to `RESULTS_CSV` by hand; a table row keeps its own numbers in its
note either way.

Typical questions:

| I want to | do this |
| --- | --- |
| see which calibration solutes or table rows still have no run | `bysl extract pmv --out DIR status` |
| refit the group correction after editing `CALIBRATION_CSV` or adding runs | `bysl extract pmv --out DIR fit` (writes `DIR/coefficients.json`) |
| know how good the fit is | `... diagnostics cv`, then `residuals` (a large `z` marks a solute the 11 groups cannot describe) |
| estimate a new compound | `run NAME SMILES NCONF CHARGE`, `fit` if needed, `estimate NAME SMILES` (section below) |
| check that the tables still agree with the runs | `... diagnostics tables` |
| try the tool without Amber or hours of compute | `bysl extract pmv --out DIR selftest` (seconds, synthetic) |
| test `run` on something tiny | `bysl extract pmv --out /tmp/o run K001 CCO 1 0` (ethanol, about 7 s) |

## Output folder

`--out DIR` is required (no default inside the repository) and holds everything the tool
generates: `DIR/work` (one folder per molecule and conformer, with the Amber files),
`DIR/results.tsv` (`name n mean sd buffer grid tolerance`, tab separated), `coefficients.json`
and `diagnostics/`. The global option goes BEFORE the subcommand. Deleting the folder loses
nothing but time (`fit` and `diagnostics all` rebuild their files).

## Install

- Julia only: the tool is the Julia package `Dev` (`dev/Project.toml`; CSV.jl reads the
  bundled tables, about 0.1 s to load). RDKit is RDKitMinimalLib.jl, which has no MMFF and
  no multi-conformer call, so the conformers of a run are ETKDG embeddings from several
  seeds (`seed`, `seed + 1`, ...), not force-field relaxed (random-coordinate fallback if
  an embedding fails).
- AmberTools (antechamber, parmchk2, tleap, `rism3d.snglpnt`, `cSPCE_kh.xvv`) stays an
  external install, default `~/.conda/envs/amber26` (set `AMBERHOME` otherwise):
  `conda create -n amber26 -c conda-forge ambertools`. Only `run` and `batch` need it.
- `selftest`, `diagnostics`, `status`, `fit`, `estimate`, `row` and `holdout` need no
  external program.
- Run 3D-RISM one job at a time on a quiet machine: it takes every core.

## Method

1. RDKit ETKDG conformers (one embedding per seed, no MMFF; random-coordinate fallback), antechamber
   AM1-BCC / GAFF2 charges, tleap.
2. `rism3d.snglpnt`, cSPC/E water, KH closure, buffer 25 A, grid 0.5 A, tolerance 1e-6,
   centering 2. PMV = `rism_partialMolarVolume` (A^3) x 0.602214076; the run's R is the
   conformer mean, its SD the conformer spread.
3. R is biased by chemical group. The correction `V - R = x . beta` has 11 features (SMARTS
   in `dev/src/pmv/model.jl`, module `Model`: CH3/CH2, CH/C, OH, ether O, carbonyl O, neutral N, aromatic C, charge, S,
   nitrile, rings), fitted on the measured solutes. Conjugate normal-inverse-gamma model:
   prior sd 5 per group, the CH2 term centred on 15.93 minus the RISM slope per CH2
   (n-alkanols of the set), sd 1.5, s ~ InvGamma(2, 2*3^2). A ridge fit (lambda 1e-3) is
   the sanity check. The features were fixed before the LOO error was looked at.
4. Direct estimate: `V = R + x . beta_mean`, sd = quadrature of the predictive sd, the
   conformer error of the mean (SD / sqrt n) and 2.0 for unmodelled chemistry, never below
   4.0. An anchored estimate `V = V_a + (R - R_a)` (anchor decyl maltoside) is reported for
   the held-out solutes only.

## Subcommands

    bysl extract pmv --out DIR run NAME SMILES NCONF CHARGE [--seed N]   one molecule -> results.tsv
    bysl extract pmv --out DIR batch FILE.tsv [--tier T ...] [--nice N]  rows id, smiles, charge, nconf [, tier];
                                                     skips ids already in the results
    bysl extract pmv --out DIR fit                                       DIR/coefficients.json, RMS numbers
    bysl extract pmv --out DIR holdout                                   held-out solutes (JSON)
    bysl extract pmv --out DIR estimate NAME SMILES                      V and sd of a finished run
    bysl extract pmv --out DIR row NAME SMILES COMMON IUPAC FORMULA CHARGE [--alias A ...] [--apply]
    bysl extract pmv selftest                                            synthetic checks, no RISM, seconds
    bysl extract pmv --out DIR status [--specs FILE]                     rows with no finished run
    bysl extract pmv --out DIR diagnostics REPORT [options]              read-only reports, below

`row` prints a polymers row (basis `estimated`, the note format below) and with `--apply`
appends it to `polymers.tsv`, `polymers.json` and `polymers_lookup.json` (idempotent; an
alias another lookup owns is skipped; aliases are never inferred: pass alpha-anomer
spellings with `--alias`). Measured values are never overwritten. Nonbiological rows are
written by hand in the same note format.

Diagnostics (each prints a table and writes `<out>/diagnostics/<report>.tsv`; they never
run RISM and never write outside `<out>`):

| report | content |
| --- | --- |
| `residuals` | per solute (worst LOO first: in-sample, LOO, ridge LOO, z, `!` for abs z above 2.5) and per group feature (n, mean/RMS residual) |
| `cv` | in-sample, LOO and repeated k-fold RMS, Bayesian and ridge (`--k 10 --repeats 20`) |
| `holdout` | the solutes with `fit = 0` against the model, direct and anchored |
| `conformers` | n, mean, SD and standard error of every run; flags single-conformer runs and SD above `--flag 1.0` |
| `coefficients` | prior, posterior mean and sd (Student-t marginal), shift in prior sds, ridge |
| `tables` | every `estimated` row of both tables against the runs; `--specs FILE` also recomputes the correction from the SMILES of a batch spec |
| `status` | calibration solutes, table rows (and `--specs` rows) with no run |
| `all` | all but `status`; exit status 1 if a table row is a MISMATCH or has no run |

`tables` statuses: OK (the raw value and conformer count of the row's note match a run, and
V = raw + correction and the sd reproduce from the note's numbers); MISMATCH (they do not,
or the correction drifted from the current model); `NO_RUN` (no run with that mean and n);
`FREE_TEXT` (the note is not the format `row` writes: a hand-derived or anchored row that no run
can reproduce, listed and not counted as failure). A row's run is found by value, not by
name, because the tables do not store the RISM name. On the tables of 2026-11-19: 105 OK,
49 FREE_TEXT.

The note of a `row` has the form `3D-RISM raw value R (SD s over n conformers) plus the Bayesian group correction c (predictive sd p); ...`; `tables` parses exactly this, so do
not reword it without changing `NOTE_RE` in `dev/src/pmv/`.

## Add a calibration solute

1. Append a line to each of the three calibration tables in `dev/src/pmv/` (`CALIBRATION_CSV`,
   `CALIBRATION_NAMES_CSV`, `CALIBRATION_SMILES_CSV`), padded to the column widths. Use the next free `K###` id, the measured PMV at 25 C and infinite dilution with
   its DOI in `source`, `fit = 1` (use `fit = 0` to hold it out of the fit).
2. `bysl extract pmv --out DIR run K091 SMILES NCONF CHARGE` (the id is the RISM name; 1 conformer for rigid
   molecules, 3 to 5 for flexible ones), then add its line to `RESULTS_CSV`.
3. `bysl extract pmv --out DIR fit`, then `diagnostics residuals` (a new solute with a large z is
   a sign of a missing group) and `diagnostics cv`.

## Estimate a new compound end to end

1. `bysl extract pmv --out DIR run NAME SMILES NCONF CHARGE` (charge of the species at the buffer pH, e.g. -1
   for a sulfonate; 6 to 10 conformers for flexible molecules, check `diagnostics conformers` afterwards).
2. `bysl extract pmv --out DIR fit` if `coefficients.json` is missing or the calibration changed.
3. `bysl extract pmv --out DIR estimate NAME SMILES` prints R, the correction and `V +- sd`.
4. `bysl extract pmv --out DIR row NAME SMILES COMMON IUPAC FORMULA CHARGE --alias ...` to look at the row,
   then again with `--apply` to write it. Put the run's numbers in the row's note (the note
   format above), and run `diagnostics tables` to confirm the row reproduces.

## Limits

- Monomer at infinite dilution, not micellar. Anions and zwitterions are erratic in raw
  3D-RISM and the correction absorbs only part of it (charged: 9 solutes, RMS LOO 6.8).
  Elements without GAFF2/AM1-BCC parameters (As) and salts have no run. Arsenic rows are
  the phosphorus analogue (P for As) plus a P to As step of +5.29, the measured arsenic
  acid (53.0) minus phosphoric acid (47.71), once per arsenic atom; the step is
  not checked for other molecules.
- 11 groups from 88 solutes: sparse groups (S, nitrile, 2 solutes each) have posterior
  sds near the prior; aromatic C has 5 solutes. Extrapolating beyond the calibration
  chemistry (large sugars, long surfactants) rests on additivity.
- Large flexible molecules (LMNG) may fail to embed; a random-coordinate fallback exists.
- Rows are matched to runs by value; a re-run with another seed changes the mean and the
  row reports `NO_RUN` until the row is regenerated.
