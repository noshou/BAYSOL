# BAYSOL: Bayesian CRYSOL

Bayesian CRYSOL-style fitting of SAXS curves for proteins and DNA/RNA. Give it a measured curve, a 3D structure and the buffer recipe, and it returns the fit parameters with their uncertainties, not just one best guess.

Two ways to use it, both without writing code:

1. **The terminal interface** (the first guide below, full reference in the [terminal interface guide](tui/README.md)): menus and forms in a terminal window; you make a project, add a model, your curve and your buffer, press one key to run, and read the results there.
2. **A script** (the second guide below, "Second way: run it from a script"): you edit one short text file and run it. This is the way to script and to run batches; Julia users can also call the package directly ("For Julia users", at the end).

- Documentation: [BAYSOL](https://noshou.github.io/BAYSOL/). Each module's README under `src/` is also a page there.
- Worked analyses of 112 SASBDB entries (protein, DNA and RNA; 56 with a single-structure reference fit, 56 replacement entries): [fitting tests](test/fitting_tests/README.md)
- Developer tools (test runners, comparison, benchmarks, figure rendering): [dev](dev/README.md)

## Known bugs

Version 0.5.2 (`yãoonda`) is the second packaged pre-release. Only Linux (ARM) was built and
checked from this source (29 November 2026); the macOS and Windows 11 packages of 0.5.1 are
the last ones built there, and the bugs below that are marked *Fixed in the source* are still in
them. The bundle is much smaller: UPX-packed executables (not on macOS), the interface as a
packed Node plus files (Linux), numpy without its BLAS (Linux), and a download that holds the
launcher and `payload.tar.xz`, which is unpacked in place on the first start (every system; the
macOS and Windows launchers for it are untested). Linux ARM: 1020 MiB unpacked became 282 MiB, and
the archive holds the 159 MiB payload. The first start needs a writable folder and `tar` (`xz` on
Linux).

**Fit seeds (29 November 2026).** SASDX52 and SASDAP8 ended `ladder exhausted` on Linux ARM with
seed 0 since the own spline and hull replaced Dierckx.jl and Quickhull.jl; both take seed 1 there
now (SASDX52 converges at the fourth ladder attempt, so it stays near the gate).

"Fixed in the source" below means that the 0.5.1 macOS package built on 25 November 2026 still
has the bug.

**Status on 27 November 2026 (0.5.2 work, in the source, no package built from it yet).** The
unit tests and the checks of each change pass, and none has been run in a packaged build.
- *Fixed in the source, to confirm in a build:* quitting after an uninstall and the missing
  program message; the files an uninstall left behind (cache folder, empty `settings.json`,
  `<tmp>/baysol`, and the Dock entry on macOS); the test folders left in the temporary folder;
  the yes/no questions of the wizard and the TeX Live note; `(iTerm2 now)` and the Terminal
  spacing question; the memory figures of `bysl pkg` (children of the step only, no inflated
  step times, swap as an increase on macOS, no fake 0), with the fit LOG's new rows
  `machine.free_gib_end` and `machine.peak_rss_gib`; `--resume` no longer skips a failed fit;
  the logical core count in the report (`buildThreads` row); a smoke start of the built
  program; the `libz`/`libpython` lookup of `bysl audit` on macOS (a diagnosis from the code, to
  confirm on a real bundle); `MACOSX_DEPLOYMENT_TARGET` 14.0; a multi-threaded 7-Zip; the
  macOS launcher closing its window by id (hand check on macOS needed).
- *Understood, fix written, to confirm:* the two chi-squared values of SASDMJ9. The export took
  the Shannon-binned curve (137 points) as the measured one, so the packaged program reports
  a binned chi-squared (about 2.6) where the script reports the raw one (0.856). The workbook
  now carries a `dataRaw` sheet and the export prefers it; workbooks written before need a rerun.
- *Chain count test:* the number of chains depends on the optima the MAP search finds, so the
  test now asks for a range, not 8.
- *Still open:* parallel stages of `bysl pkg` and the thread patch of juliac (design), the strip-flag
  build test (`BAYSOL_JULIAC_STRIP`, needs a quiet machine), and everything marked untested below.
  The SIGHUP test of the interface was a race in its helper process (the signal handlers were
  installed after the helper reported its folder); fixed, 5 of 5 runs pass.

**Every system** (shared code; seen on macOS, not yet checked on the others)

- *Uninstalling from the interface returns to the menu.* After the setup wizard, opened with
  `shift+a`, has removed the app, the main menu comes back and its options can still be
  selected. `afterSetup` (`tui/julia/app/bundle.jl`) turns the status `UNINSTALLED` (22) into
  0, and the interface quits only on 22 (`runSetupWizard` in `tui/src/core/file-system.ts`).
- *Opening the wizard after that* shows `could not start the setup wizard: spawnSync .../baysol
  ENOENT`: the program it starts is gone. Until this is fixed, quit BAYSOL with `q` after an
  uninstall.
- *Uninstalling leaves files behind.* After `App and caches` only the projects folder may stay;
  after `Everything` not even that. Left on macOS: an empty `settings.json` in the projects
  folder though there were no projects, the rest of the cache folder beside `_structures` (its
  parent is kept too) and the temporary folder `<tmp>/baysol`. The interface that is still open
  after an uninstall (first bug) can write some of them again.
- *The tests of the interface leave `baysol-help-*` folders* (and `<tmp>/baysol`) in the
  temporary folder.
- *The icon of the setup wizard was shrunk (10 x 5 cells) and is now drawn with coloured spaces
  only* (a plain ASCII box without colour); pending a check in Terminal, iTerm2 and WezTerm.
  Before, it used half blocks (`▀`), and the large logo of the main
  menu uses full blocks (`█`). In a terminal whose font does not fill the cell with them,
  strips of the wrong colour cross the icon and gaps show between the rows of the logo. Seen in
  the Terminal of macOS, where it is fixed in the source (both are drawn with coloured spaces
  there; the new logo of the menu has not been looked at in Terminal yet). Other terminals keep
  the blocks and can show the same.
- *Fixed in the source, pending a check in a real terminal on each OS:* the wizard had far too many options and its questions were not yes or no. Every question is now Yes/No; the only other inputs are default paths (edit or Enter), the threads and one shortcut checklist; the first run is "Change any of these?", "Apply?", "Start BAYSOL now?", and the menu has four entries (Set up/Change, Advanced, Uninstall, Quit). The TeX Live note is no longer a question.
- *`Install LaTeX engine (TeX Live)?` can have no answer that installs it*: it was shown with Not
  now, No and Never ask again only, because an install that needs administrator rights is never
  run by the wizard. It should not be asked as a question then. Fixed in the source: it is a
  printed note, with the command to run (included in the entry above, pending the same check).
- *SASDMJ9 has two chi-squared values*: 0.856 from the script of its fitting test, 2.649 from
  the exported project in the packaged program. The cause is not known.
- *The report and the build log of `bysl pkg` say `ram 0 MiB` and `swap 0 MiB` on macOS and
  Windows*: `write_report` and the build log (`dev/src/pkg.jl`) read `/proc/meminfo`, which only
  Linux has, and print 0 for what is missing. The peak memory of each stage, the preflight for
  24 GiB and the stop on low swap do not run there either.
- *macOS has no fixed swap, so the memory checks of `bysl pkg` need a different design there,
  not only another source for the same numbers.* Linux has a swap size that is set up front
  (`SwapTotal`, `SwapFree`), and the preflight (RAM + swap >= 24 GiB) and the stop on free swap
  under 500 MiB (`swap_low`, `MIN_FREE_SWAP_MIB`) are written for that. macOS makes encrypted
  swap files in `/private/var/vm` on demand, so `sysctl vm.swapusage` says 0 MiB total until
  the system swaps, and how much swap there can be depends on the free disk space of the
  system volume. The juliac stage needs about 24 GiB in all (on Linux, 10 GiB resident and 14 GiB
  swapped), so on a Mac with 16 GB of RAM the build has to be managed by the free disk: a
  preflight of RAM + free disk, a watch of the free disk (and `vm.swapusage`, `hw.memsize`,
  `memory_pressure`) with a stop before the disk is full, and a note of the peak in the report.
- *The report of `bysl pkg` says `4 threads` for a Mac that has 8* (the macOS arm64 build of
  0.5.1 ran on a 16 GB M2, which Julia and the system report with 8 threads). The line of the
  report that has the machine (`write_report` in `dev/src/pkg.jl`) prints `Sys.CPU_THREADS`; the
  cause of the wrong count is not known. With `ram 0 MiB` above, the report cannot be used to
  tell which machine a build ran on, or how much memory it needed.
- *Under Rosetta 2 (an x86_64 build on an Apple Silicon Mac) the free memory is read four times
  too low*, and every fit stops with `MemoryBudgetError`. `_mac_available_memory`
  (`platform.jl`) multiplies the page counts of `host_statistics64`, which the Apple Silicon
  kernel gives in 16384-byte pages, by `getpagesize()`, which a translated process is told is
  4096. Measured on a 16 GB M2: 2.03 GiB read under Rosetta, 8.04 GiB native. Fixed: the page
  size now comes from `host_page_size` (16384 in both), which gave 8.09 GiB under Rosetta. The
  fix has no test yet (the bug cannot be seen in a native run). Real Intel Macs have 4096 in
  both and were never affected.
- *The unit test `chains: mirrored starts, pooling and determinism` fails in the x86_64 build
  under Rosetta*: `test-sampler.jl:426` expects `d.nChains == N_CHAINS == 8` and gets 9 (the
  fit adds a chain at an optimum its search found, up to `OPTIMUM_CHAIN_CAP`, so the count
  depends on the optima found). The fixed seed passes in the arm64 build. The cause is not
  known; a difference of the arithmetic of the `generic` CPU target (no fused multiply-add on
  x86_64) is one guess, not tested. On macOS x86_64 the test now accepts 8 or more chains and
  every other system still demands exactly 8, which hides the difference and does not explain
  it.
- *Two marginal fitting tests do not converge on macOS x86_64 with the default seed*: SASDJ66
  (R̂ 1.14, bulk ESS 26) and SASDAP8 (R̂ 1.16 to 1.38, bulk ESS 13 to 27) end with
  `NotConvergedError: ladder exhausted` under Rosetta, and pass with seed 0 on arm64. SASDJ66
  passed with seed 1 (`MARGINAL_FIT_SEED`, `test/fitting_tests/common.jl`). SASDAP8 did not:
  seeds 0, 1, 2 and 3 all ended `ladder exhausted`, and seed 4 passed at the rung `longer
  chains + seed` (`SASDAP8_FIT_SEED`; the base run and `longer chains` had a bulk ESS of 304
  against the 400 gate, one run of 1112 s, chi² 0.85, R̂ 1.0003, 4 modes). Both take the default
  seed 0 everywhere but on macOS x86_64. A seed that converges says nothing about why the
  sampler is so close to the limit on these two; the cause of the difference is not known, and
  other marginal entries can fail the same way.
- *SASDMC6 is far slower on x86_64 Linux (Intel i5-8400, WSL2) than on arm64, and a seed may be
  the reason; not tested.* With the default seed it finished without failure, but its fit took
  355 s in the trace stage and 444 s in the julia stage (both passes 430 to 445 s), against 20 s in
  the arm64 build log, a 17 times gap where the other fits are 1.2 to 3.7 times apart. The
  `SASDMC6.jl` script has no seed setting of its own. No seed hunt has been run on Linux x86_64 for
  it yet: until one is, the default seed stays, and no seed is recommended for this platform.
  Windows x86_64 and macOS arm64 use the default seed as well.
- *`bysl pkg` could not start the x64 7-Zip of `7zip-bin` on Intel macOS or under Rosetta 2*: the
  npm package ships `mac/x64/7za` without the execute bit (only `mac/arm64/7za` has it, and
  `7zip-bin` has no install script), so the build stopped with `IOError: could not spawn` at its
  first use. Fixed: `find_7z` (`dev/src/pkg.jl`) makes the bundled `7za` executable. Untested on
  a real Intel Mac.
- *Under Rosetta 2 an interface run of the trace stage of `bysl pkg` hung for ever, twice* (the
  interface runs of SASDAH5 and SASDVA2, 1 h 48 min and 56 min at 0% CPU when they were
  killed, the same two steps take 25 s and 3 min on arm64). Stack samples of the second one
  (`sample`, taken before killing it) show the cause: the main thread of Julia is in the garbage
  collector (`gcCheckpoint`, `gc-pause.jl`, into `jl_gc_wait_for_the_world`), waiting for the
  other threads to stop at a safepoint; the thread that handles the safepoint faults
  (`mach_segv_listener`) is stuck in `thread_get_state` inside Rosetta; the 8 worker threads
  wait for it. It is Julia's macOS safepoint handling under Rosetta, not BAYSOL code. The
  interface starts Julia with `--threads=auto,1` (8 threads on an 8-core Mac); the fits and the
  command-line runs of the same build used 4 threads and did not hang in about 50 runs, so 4
  threads is the working assumption, not a proven safe number. Fixed in two places: the trace
  stage sets `BAYSOL_THREADS=4` for the interface runs (`trace_env`), and the packaged app
  starts itself with at most 4 threads under Rosetta 2 when the user has set no thread count
  (`withThreads`, `Platform.isrosetta` in `platform.jl`). Neither is tested in a real run yet;
  the Rosetta check was tested alone (true under Rosetta, false native). A stuck pair can still
  be killed by hand, and the step then counts as ended, like a failed fit (see below).
- *`bysl pkg` is far too slow because it uses one or two cores of eight.* The stages and the fits
  run one after another (`one fit at a time` in the trace stage), each Julia process with a fixed
  `--threads=4` (`dev/src/pkg.jl`), so one process works at a time: measured in the x86_64 build
  on an 8-core M2, 100% to 200% of the 800% available. The arm64 macOS build took 159 min: the
  trace stage 58 min, juliac 39 min and the 7-Zip archive 46 min (the archive is deflate at
  maximum settings, which is probably single-threaded; not checked). For the next version:
  fits and runs that do not depend on each other could go in parallel (limited by memory, a fit
  needs 2 to 6 GB), the thread count could follow the machine, and the archive could use a
  faster setting or a multi-threaded method. The julia stage (juliac, which runs the five workload fits of the build twice) is the
  worst case, and it is single-threaded by Julia itself: `juliac.jl` of Julia 1.12.7 starts the
  process that runs the workload with `JULIA_NUM_THREADS=1` and `OPENBLAS_NUM_THREADS=1` (its
  line 171), so a thread count in the environment of `stage_julia` is overridden; one was tried
  (4) and the process had 1 (measured). A Windows x86_64 build showed one thread at 100% CPU and
  4.3 h for one pass of SASDVA2. Not fixed. For the next version: a copy of `juliac.jl` with
  those values changed, or the workload fits in a child Julia started with `--threads`; under
  Rosetta 2 more threads risk the garbage-collector hang described above, so one thread is the
  safe choice there.
- *A run on x86_64 can climb the retry ladder to 10 retries and take nearly two hours* (reported by
  the owner, 25 November 2026: the fit, the machine and the log were not recorded here, so
  they are to be added). It is the same behaviour as the non-converging SASDJ66 and SASDAP8 on
  macOS x86_64: a marginal fit that passes at the first attempt on arm64 can need many rungs on
  x86_64. The ladder is unbounded on purpose: its rungs are the user's setting (`LADDER`), a
  ladder that goes deep with many reruns usually points to a poor seed or parameter setup, and
  nothing stops a user from asking for it, so no cap on the rungs or the time is to be added.
  The x86_64 build under Rosetta 2 was watched at SASDVA2 (its command-line run in the trace
  stage): after the kink fallback it had started its first rung (`delta 99`) within 15 minutes
  and was still in it after 28, where arm64 passes that run in about 130 s; the depth it
  reached is not recorded here.
- *`bysl pkg --resume` skips a fit that failed*: the trace stage writes the marker of a fit
  (`trace/fits/<id>.done`) when the fit has been run, also when it failed, and a resumed build
  skips every fit that has one. After a build that failed because the fits failed (seen when the
  memory guard stopped all 48 of them under Rosetta), the resume found no workbook of any fit
  and stopped at the export of the workload projects (`no workbook (res*.xlsx): the fit has
  not been run`). The marker should be written only for a fit that passed; a workaround is to
  delete `trace/fits/*.done` in the work folder before resuming.
- *`bysl pkg` does not start the program it built*, so a package that cannot start passes.
- *`bysl audit` lists `libz` and `libpython` as missing* in the macOS bundle, where both are
  shipped and found.

**macOS**

- *Quitting still leaves a window that says `[Process completed]`.* The launcher of the package
  (`launcher` in `dev/src/pkg.jl`) should close its own Terminal window after a clean end, but
  the window stays. The cause is not confirmed. One fault found: the launcher takes the first
  window with its tty, and Terminal reports the old tty of a finished window even after a new
  one has the same, so it can pick the wrong window, or close it.
- *The program is marked as needing macOS 26*, the system it was built on, so it may not start
  on an older one (not tried). Most of the bundle needs 11.0 and numpy 14.0; setting
  `MACOSX_DEPLOYMENT_TARGET=14.0` in `bysl pkg` is to be tried.
- *The program holds the paths of the machine it was built on* (about 8200 strings with the home
  folder, so also the user name of the builder). They are not needed to run it. Seen on macOS;
  a build on another system can have the same.
- *The default Terminal font (SF Mono 11) makes the interface look bad.* The wizard suggests
  Menlo 14; the character and line spacing have to be set to 1.0 by hand.
- *Terminal shows no sixel figures*; use iTerm2 or WezTerm. Installing Homebrew and iTerm2 from
  the wizard and starting BAYSOL from its icon were tried and work; opening it in WezTerm and
  the Desktop permission prompt are untested.
- *`Change the Terminal spacing?` changes nothing*: it shows the steps and offers `I changed it`.
  It should be Yes or No, and Yes should set the spacing to 1.0. Terminal has no scripting for
  it; importing a profile with that spacing is to be tried.
- *`The icon opens it in:` says `Automatic (iTerm2 now)`*: the `(iTerm2 now)` should go.
- *Uninstalling leaves the icon in the Dock* (macOS only: on Linux with GNOME `_unpin` removes
  the pin), where it points to the deleted `BAYSOL.app`. The uninstall should remove every Dock
  entry of `org.baysol.app`, also one the user dragged there (the wizard makes none and so lists
  none in its manifest).
- *The app icon is clipped.* The icon works, but its artwork has to be redone for macOS.
  Changed in the source (27 November 2026), pending a check on macOS: the macOS build now
  ships the hand-made `icons/icon.icns` verbatim instead of an `.icns` built from the PNG sizes.
  Other icons are also drawn wrongly on macOS (owner, 27 November 2026); the set is to be
  redesigned. Not a blocker.
- *Build status by platform (owner, 27 November 2026):* only Linux arm64 and macOS arm64 have
  been seen to work end to end; Windows x64, Linux x86_64 and macOS x86_64 have built but are not
  validated end to end.
- *Some texts still say that macOS is untested*, also below.
- *Three tests of the interface fail*: `compile plots` and two of the zip64 archive tests (955
  of 958 pass). Once a fourth failed that passed in three reruns; which one was not
  recorded.
- *Intel Macs, the figures made with TeX and the complete `bysl precommit` are untested.*
- *Note, not a bug: the x86_64 build (Rosetta 2) and arm64 agree on what the data constrain, and
  differ on what they do not.* On 13 fitting tests, chi², `rhoE` and `c1` agree with the
  committed reference logs to about 0.1% (`c1` of SASDX52: 4%). `deltaRho1` to `3`, `scale` and
  `bkgrndCorr` differ by 1% to 30%, and in SASDX52 by more (`deltaRho3` changes sign), and the
  number of modes found differs in SASDP74, SASDT65 and SASDTV4. This fits a posterior that is
  multimodal in the weakly constrained directions and well defined in the constrained ones. It
  was not checked mode by mode, nor against the posterior spreads, nor against the spread
  between seeds on arm64, and the reference logs may not come from arm64 macOS. A chi² far below
  1 (SASDX52: 0.29) says little about a fit, so a difference in it is not a reason to look
  closer. The fits with a fixed amount of work (the synthetic ones) took about 1.3 times as long
  as on arm64.

## Notes on validating and reporting results (draft, to be checked with a statistician)

Written down on 25 November 2026 from a discussion of the x86_64 macOS build; it has not been
reviewed by a statistician, and it is guidance, not a validation.

- *Reproducing CRYSOL curves does not validate the posterior.* It shows that the forward model
  gives CRYSOL-quality curves. Whether the credible intervals are honest is a separate question:
  different parameter sets can give the same curve (the mode counts of the fitting tests). The
  `SYN-` entries have known true parameters, so the coverage of the intervals of `rhoE` and
  `c1` over many synthetic runs can be checked directly.
- *Report:* the constrained parameters (`rhoE`, `c1`) with credible intervals, not only the MAP;
  chi² with its q range, `nQChi2` and degrees of freedom; whether R̂, ESS and the divergence
  checks passed, the number of modes and the ladder rung that passed (the retries change the
  sampler settings); the commit, the seed and the architecture; the weakly constrained
  parameters (`deltaRho1` to `3`, `scale`, `bkgrndCorr`) as nuisance parameters with their
  intervals, labelled as weakly identified.
- *Do not report:* a single value of a weakly constrained parameter as a physical quantity (a
  MAP of a multimodal region is the mode that run found); a chi² far below 1 as evidence of a
  good fit; a result found by trying seeds until one converges, without saying so (give the
  rate over seeds). The seed of SASDJ66 and SASDAP8 on macOS x86_64 is such a workaround.
- *Sensitivity checks that are safe:* the seed, the q range and binning, and the priors of the
  weakly constrained parameters; if `rhoE` and `c1` do not move, the claim about them is
  supported. Fixing the hydration-shell contrasts is an ablation to try: compare the widths of
  the intervals as well as the values, since fixing a nuisance parameter makes the others look
  too sure. Do not remove the per-draw fitted `scale`, background and `c1`: they define how the
  curve is scored.

## Use BAYSOL from the terminal interface (no coding)

The terminal interface (TUI) is the first way to use BAYSOL: a full-screen program that runs in
a terminal window, with menus, forms and tables, and no code to write. You make a *project*, put
a 3D model, your curve and your buffer into it, press one key to fit, and read the results in the
same window. It runs on **Linux, macOS and Windows**. The second way, for scripting and for
batches, is the script guide ("Second way: run it from a script") further down. The full
reference of every screen, key and file is the [terminal interface guide](tui/README.md).

> **Status, said plainly.** The developers have run the interface on **Linux (ARM)** and on
> **Windows 11**. **macOS has not been tested**: its parts (opening a folder or a file chooser
> from the interface, stopping a run) are written from the documentation of that system.
> Everything you do inside the interface (menus, forms, tables, viewers) works the same on every
> system.

### What you need

| What | Version | Check it with |
|------|---------|---------------|
| **Julia** | 1.12 | `julia --version` |
| **Node.js** (runs the interface) | 24 or newer | `node --version` |
| **BAYSOL** itself | a folder with `tui/` in it | |
| A terminal at least **80 columns by 24 rows**, ideally with 24-bit colour | | |

- *Julia*: install it as in Step 2 of the script guide below (`juliaup`, `winget`).
- *Node.js*: from <https://nodejs.org> (the LTS download), or `winget install OpenJS.NodeJS` on
  Windows, or your package manager, or `nvm`. `npm` comes with it.
- *BAYSOL*: download and unzip it as in Step 3 of the script guide, or `git clone` it, **from a
  version that contains the `tui/` folder**. In the commands below the folder is `BAYSOL`.
- *Your data*: a 3D model of your molecule (a `.cif` or `.pdb` file), your curve as a text file or
  a spreadsheet (`.xlsx`) with the columns q, I(q) and its error, and your buffer recipe (what is
  in the buffer, in mM, and its pH). You also need the X-ray energy in eV and the buffer
  temperature in °C (kept in the buffer). Your measured molecule is **never** listed in the buffer; only what is in
  the blank is.

### Install and start (once, then every time)

In a terminal, in the BAYSOL folder:

```
cd BAYSOL
npm install                                                 # once: the interface's libraries
julia --project=. -e 'using Pkg; Pkg.instantiate(); using BAYSOL'   # once: the fitting code
cd tui
npm start                                                   # every time: starts the interface
```

`npm install` is run **once, at the BAYSOL folder** (not in `tui/`): the repository has one
`node_modules`, shared by the `tui` folder. The `julia` line downloads and compiles BAYSOL and
takes several minutes; it is only so that your first fit is not the one that waits. The first
fit still downloads the helper programs PROPKA and pdb2pqr (they add hydrogen atoms) and needs
internet.

The interface needs a real terminal: started with its output redirected it prints
`BAYSOL: this program needs a terminal` and stops. If the terminal is smaller than 80 x 24 it shows a message;
make the window bigger and the screen comes back as it was.

**Where BAYSOL keeps your work** (the *data folder*, made on first start):

| System | Data folder | Downloaded structures (a cache you may delete; the setup wizard's `_structures`) |
|--------|-------------|---------------------------------|
| Linux | `$XDG_DATA_HOME/baysol`, else `~/.local/share/baysol` | `$XDG_CACHE_HOME/baysol/_structures`, else `~/.cache/baysol/_structures` |
| macOS | `~/Library/Application Support/baysol` | `~/Library/Caches/baysol/_structures` |
| Windows | `%LOCALAPPDATA%\baysol` | `%LOCALAPPDATA%\baysol-cache\_structures` (a sibling of the data folder, so the cache is not swept up with your work; the same with or without the setup wizard) |

Set the environment variable `BAYSOL_HOME` (an absolute path) to use another folder, and
`BAYSOL_CACHE` for the cache; a relative path is ignored. To try the interface without touching
your real work: `BAYSOL_HOME=/tmp/baysol-try npm start`.

### The packaged app and its setup wizard

If you have the packaged app instead of the source, start it with `baysol`. The first start opens a
small **setup wizard** (projects folder, caches, threads per fit, menu entry, Desktop icon, taskbar pin (GNOME) and PATH link; nothing is
written until you choose Apply). It comes back with `baysol setup` or with **shift+a** on the main menu, and
also repairs the shortcuts and **uninstalls** (the app and caches, keeping your projects, or everything: type
`delete` to confirm). The launcher passes the app's folder to the program as `BAYSOL_BUNDLE`.

#### Installing the packaged app on macOS (Apple Silicon)

The app is signed ad hoc, not with a paid Apple Developer ID, so macOS blocks a copy that was
downloaded with a browser or came by AirDrop, e-mail or a chat program. There are two ways.

**With curl** (a file it downloads is not marked, so nothing is blocked), once the package is
attached to the release:

```
curl -fLO https://github.com/noshou/BAYSOL/releases/download/v0.5.1/baysol-0.5.1-macos-arm64.zip
unzip baysol-0.5.1-macos-arm64.zip
./baysol/baysol
```

**Downloaded in another way:** if macOS says that it cannot check the program, or that it is from
an unidentified developer, unpack the ZIP, open Terminal in the folder it was unpacked in, remove
the mark and start it:

```
xattr -dr com.apple.quarantine baysol
./baysol/baysol
```

Do this only for a package you got from the BAYSOL releases page. A Mac that a school or company
manages can refuse it all the same.

### The main menu

The first screen is the main menu with the logo, the release name and six options: **new
project**, **load project**, **open** (the data folder in your file manager, with a shell in it
until you leave it), **settings** (the global ones), **help** (a page about the projects, the keys, the setup
wizard and uninstalling) and **quit**.

- Move with the arrow keys and press **Enter**, or press the option's letter: `n`, `l`, `o`, `s`,
  `h`, `q`. The box at the bottom lists the keys that work from where the cursor is, and nothing else.
- **`q`** in the main menu quits. **^c** and **^d** quit from anywhere (they also stop a
  run that is going). **Esc never quits**: it only closes what is open (a prompt, a list, a
  viewer). **^x** goes back one screen.
- **^t** opens the theme list, on any screen: 20 themes (10 light, 10 dark), each with an
  emoji and its colours. Arrows move, Enter picks, Esc leaves. The theme you leave in is the one the
  next start uses.

### Make a project

A project is a folder that holds one analysis: models, data, buffer, settings and the runs.

1. Press `n` (**new project**), type a name and press Enter. A name has letters, digits, `.`,
   `_` and `-`, starts with a letter or digit, has at most 40 characters, and is unique
   (capital letters do not count).
2. The **project menu** opens: `models`, `data`, `buffer`, `logs`, `settings`, `open...` (hotkeys
   `m`, `d`, `b`, `g`, `s`, `o`). `^x` goes back to the main menu; later, `l` (**load project**) in the main menu
   lists your projects (`^r` there deletes one, after a question).

A new project gets a copy of the global settings; its own can then differ.

### 1. Add the 3D model

Open **models** (`m`). Type or paste the **full path** of a `.cif` or `.pdb` file and press Enter
(Tab completes a name; on an empty field, `^v` opens your system's file chooser, and `shift+h` lists the
models already in the project). The file is **copied** into the project's `models/` folder; your
original is never touched. You can add several models: each is fitted in turn, in one run.
`^r` on the model list deletes a model from the project (after a question). `^o` on the list opens the
**settings of that model**: the project's sheets, showing which settings the model overrides (`overridden`)
and which it takes from the project (`inherited`, muted); `^r` there gives a group the project's values
again. They are saved in `model-settings.json` of the project, only what differs. Settings of the whole run
(the figures' look, `TABLE_SIGFIGS`, `FIGURES_*`) are not offered for a model.

If you only have a sequence, make a 3D model with another program first: BAYSOL fits a
structure, not a sequence.

### 2. Import the curve

Open **data** (`d`) and choose **load a file**. Give the full path of your curve: any delimited
text file (`.dat`, `.fit`, `.csv`, `.tsv`, `.txt`, anything; the path suggestions and the file picker list those and the usual curve names; tabs, commas, semicolons, `|` or aligned
columns) or an `.xlsx` workbook (its first sheet). The **import screen** opens: on the left the
options, on the right a live preview of how the file is read, with the file's own line numbers.

```
 data · demo · SASDMJ9.dat

 ╭────────────────────────────────╮ ╭─────────────────────────────────────────╮
 │ > separator auto (whitespace)  │ │     line │ col:1  │ col:2  │ col:3      │
 │   comments  on                 │ │ ─────────┼────────┼────────┼────────    │
 │   skip rows 0                  │ │        6 │ 0.671… │ 0.226… │ 0.174…     │
 │   header    auto (no)          │ │        7 │ 0.698… │ 0.222… │ 0.142…     │
 │   I(q)      col:2              │ │        8 │ 0.725… │ 0.180… │ 0.121…     │
 │   q         col:1              │ │        9 │ 0.753… │ 0.226… │ 0.103…     │
 │   sigma     col:3              │ │       10 │ 0.780… │ 0.174… │ 0.908…     │
 ╰────────────────────────────────╯ ╰─────────────────────────────────────────╯
```

- **Header text is found for you.** The data start at the first line that splits into at least two
  numbers, and end at the first line that is not data (a footer); the text above it (such as the
  five header lines of a SASBDB `.dat` file, shown above as "line 6" onward) is skipped.
  Use `skip rows` only if a header has numbers in it.
- `separator` (auto, tab, comma, semicolon, whitespace), `comments` (lines starting with `#`,
  `;`, `%` or `!`) and `header` (auto, yes, no: is there a row of column names?) turn with
  **Enter** or the left and right arrows. `skip rows` takes a number. Up and down, or **Tab** and
  **shift+tab**, move between the options.
- **The three columns** `I(q)`, `q` and `sigma` start as a guess. Enter on one opens a prompt:
  type a **column number** (`2` or `col:2`) or a **header name** (any capitals; Tab completes).
  Sigma, the error of each point, is required.
- Press **`^w`** to import. The first problem stops the import, names the line and column
  (`line 7, column err: "abc" is no number`) and writes nothing. A row whose q or sigma is not above 0, and a row
  repeated exactly, is dropped and counted (`dropped 2 rows (q or sigma <= 0, or repeated)`). At least 3
  points are needed, and q must not go back (a repeated q is fine).

The import writes a clean `data.tsv` in the project (q, I, sigma; no header); your file is never
changed. Back on the data screen, two more things are required:

```
 data · demo

 ╭────────────────────────────────────────────────────────────────────────────╮
 │ points   2048                                                              │
 │ q range  0.067102 to 5.6685 nm⁻¹                                           │
 │ source   …/files/SASDMJ9.dat                                               │
 │ columns  I(q)=col:2, q=col:1, sigma=col:3                                  │
 │ read as  auto, skip 0, comments on, header auto                            │
 │ energy   12000 eV                                                          │
 ╰────────────────────────────────────────────────────────────────────────────╯

   load a file
   change the columns
   units
 > energy
```

- **`q units`**: Enter or `^k` turns `nm⁻¹` and `Å⁻¹` and saves it at once (`^k` is the unit key of q, energy and concentrations). A new
  curve starts as `Å⁻¹`, so **set it right**: a curve in nm⁻¹ read as Å⁻¹ gives absurd fits.
- **`energy`**: the X-ray energy as a wavelength in nm by default (above 0; `^k` relabels the unit nm, Å, eV or keV: the number is kept, Julia converts at run time). There is no default.
- **`change the columns`** reopens the import with the choices you made, so you can correct them.
- **`reference fit`** lists the **reference curves** of the project (the depositor's CRYSOL or FoXS fit, for
  the comparison figure of a run). `shift+a` adds one from any table, through the same import screen with
  only `q` and `I(q)` (and an optional `sigma`, `none` by default); the curve must be in the same units as
  the data. It is saved as a clean `<name>.tsv` in the project's `reference-fit/` folder (a taken name gets
  `-2`, `-3`; nothing is overwritten) and `^r` deletes the highlighted one, after a question. Adding needs the
  data first. On macOS the file chooser of this option is untested like the others.

### 3. Set up the buffer

Open **buffer** (`b`). It has the rows `buffer (N solutes)`, `custom solutes (N)`, `load a recipe`,
`new recipe` and, once the buffer has solutes, `save current recipe globally`. Open the first for the table of
solutes. A **recipe** is a named buffer saved for every project (with its pH and σ): save the current buffer as
one, or load one into this project's table (the list narrows as you type; nothing changes on disk until `^w`; a buffer that has solutes asks
`replace N solutes with recipe "NAME"?`). `^e` in the global settings menu opens the recipes and the custom
solutes. The recipes table saves every edit by itself; `^r` marks a recipe and `^w` (shown only then) deletes the marked ones. The project, the buffer and each recipe can carry titled **notes** (`shift+n` in the project menu and on the
buffer table and the recipes table; a small built-in editor, no length limit; `^w` saves; leaving with an unsaved edit asks `discard 1 change?` (Enter drops it); the buffer's notes are written at once, only solutes and pH wait for `^w`); the project's notes travel in
every run's archive.

**Buffer templates (`shift+b` on the table):** pick a standard buffer (Tris, HEPES, MES, phosphate, citrate, PBS, ...), type the concentration and the pH, and the rows of the buffer and of the counter-ion that titrating it to that pH adds are filled in, with uncertainties, from sourced constants (pK at the temperature of the pH, Davies activity, self-consistent ionic strength; assumptions: pH set at the buffer's temperature unless you choose 22 °C or another, HCl for amine bases, NaOH otherwise). The rows follow the pH row (and the temperature, when set at the buffer's) until you edit one by hand; pick the template again to change it. Two rows of the same solute (`cl-`, `chloride`) are refused.

```
 buffer · demo

     pH         │ σ          │ T °C
 ───────────────┼────────────┼────────────
     7.4        │ 0.1        │ 25

     solute                │ params                       │    [mM] │   ±[mM]
 ──────────────────────────┼──────────────────────────────┼─────────┼─────────
 >   nacl                  │ n/a                          │     200 │      10
```

- **`^g`** sets the **pH and its uncertainty σ** in one prompt (`7.4 0.1`; σ is optional and
  defaults to 0.1), then the **temperature** in °C in a second prompt (0 to 100; it starts at the
  buffer's, else your last run's, else 25). Without a pH and a temperature the buffer is not ready.
- **`^n`** adds a small molecule (salt, buffer, sugar, ...): type a name, pick a suggestion with
  Enter (Tab completes), then the concentration (**in mM**, until you turn the unit) and its **uncertainty ±**.
  **`^p`** adds a polymer by grade or family (for example `PEG 3350`: type the molar mass in g/mol from the bottle label; the second choice, number of repeat units, gives `PEG n=22`), **`^f`** a protein, and
  **`^e`** DNA or RNA, from a FASTA or FASTQ file (the full path; every record of the file becomes a
  row, all with the same concentration and uncertainty, which you can then edit) or from the sequence
  itself, typed or pasted (a whole FASTA is fine). A PDB or mmCIF file works as a source too (its `SEQRES` chains or `_entity_poly` entities of that kind; chains with the same sequence are one row; a file with none of the kind names the key that adds the kind it has; a PDB without `SEQRES`, as most SASBDB models, gives its chains from the ATOM records of the first MODEL). Spaces, line breaks, the `>` line and the numbers of a
  GenBank-style listing are dropped and letters made upper-case; any other wrong character is an error
  that names it and its place (`invalid residue '-' at 12`), and nothing is repaired silently. These are things *in the buffer*, not your measured molecule.
- **`^k`** turns the unit of the concentrations and their ± (mM, then M, then µM, then mM again). It
  changes only what is shown and typed: the file keeps mM. Small or large numbers show as `3e-7`. The unit
  is kept per buffer (`conc-unit` in its `buffer.json`, saved at once) and the table opens in it again.
- **`⏎`** edits the row under the cursor, **`^r`** marks it for removal, **`^u`** undoes, and
  **`^w`** saves every change (a `*` marks what is not saved yet).
- A name BAYSOL does not know shows `no match (custom: buffer>custom solutes)`. Open
  **custom solutes** on the buffer page, press `^n`, and type its name, its **formula** (it gives the
  **Z**, the number of electrons, and a preview shows how it adds up; an unknown element is told), its
  partial molar volume (PMV, cm³/mol) and optionally its uncertainty; press `^w` to add it to the table and
  `^w` again to save. It is then offered by `^n` in every project. For a polymer of your own, press `^p`
  instead: a name, up to four kinds of repeat unit (label, formula, Z, PMV per unit, ±), the end groups,
  and a preview of the chain's Z and PMV; it is offered by `^p` in the buffer, which then asks how many
  of each unit there are.

### 4. Settings (usually leave them)

`settings` in the project menu opens four sheets: `output`, `model`, `sampler` and `plots`
(hotkeys `u`, `m`, `a`, `p`). Each is a list of settings in groups (left and right arrows switch
group), with a description of the highlighted one under it. The defaults are sound: 300 warm-up
and 700 kept draws on each of 8 chains is the sampler default.

- **Enter** edits: yes/no turns over, a colour is picked from a list (or typed as `#rrggbb`),
  a font from the fonts installed on this machine (the math font only from fonts with a `MATH` table),
  anything else is typed on one line. Every value is checked as you type it.
- `*` marks a change not saved yet, `!` a setting that cannot be saved (its message stays until
  the next key). **`^w`** saves, **`^u`** undoes the one under the cursor, **`^r`** resets the
  group to its default (in a project: to the global value).
- Every setting is on a sheet. A run that does not converge at the first pass is rerun once longer
  (`RETRY_N_ADAPT`, `RETRY_N_DRAWS`), so a small sampler can end as a longer run. The ones you may want: `N_ADAPT` and `N_DRAWS` (the
  sampler's length), `RNG_SEED` (the same seed gives the same result), `N_CHAINS`,
  `VAL_SIGMA` (the half-width of the reported interval in standard deviations; 2 is about 95 %),
  `FIGURES_FORMATS` (PDF/PNG/SVG figures; needs LaTeX), `FIGURES_DIR` (the plot folder),
  `TABLE_DIR` (the data folder) and `FIGURES_COMPILER` (the LaTeX compiler) and the colours,
  line widths and fonts of the `plots` sheet.
- The comparison figure's colours, markers and sizes of the terminal plots are lists typed on one line:
  `#D55E00, #0072B2, red`, `o, square, triangle` and `76x5, 100x9` (a wrong line is refused and stays).
- The `model` sheet also selects data and structure: `Q_MIN`/`Q_MAX` (q limits in Å⁻¹, `none` for no limit),
  `SIGMA_SCALE`, `EXCLUDE_Q` (ranges typed `0.1-0.2, 0.5-0.6`), `CHAINS` (`A B`, empty for all chains),
  `MODEL` and `ADD_HYDROGENS`.
- The main menu's `settings` edits the **global** settings, which new projects copy.

### 5. Run

When the project has a model, a buffer (with at least one solute, a pH and a temperature) and data (with its
energy), the project menu shows **`run: shift+r`** at the bottom. Press **shift+r**.

1. The run starts at once, at the buffer's temperature (set with `^g` after the pH and σ; the
   prompt starts at your last run's temperature, so Enter does it).
2. The **run screen** shows Julia's output live. The keys are locked; the footer says
   `abort and quit: ^c`. A fit takes from minutes to much longer, and the first one is slower because
   of the compile.
3. At the end the counter says `done`, `failed` or `aborted` and **Enter** goes back to the project
   menu. A failed run shows the first line of its error.

**A fit that takes far longer than similar ones.** When the first attempt is borderline (the
chains nearly agree, `R̂` just above 1.01), the retry ladder runs longer warm-ups and longer
chains, and each rung costs more than the one before; the ladder does not guarantee that the
fit ends in convergence. The number of attempts also depends on the seed and on the computer:
the same fit can take 3 attempts on one machine and 10 on another. If a fit is much slower than
usual, stop it with **^c** and try another **RNG seed** (Settings, sampler, sampling) or a
shorter **retry ladder** (Settings, sampler, retry ladder) before allowing more; a different seed
costs one normal attempt, but do not shop for a seed that passes: report the one you used. A failed run still writes its log, with the class of the failure.

**^c (or ^d) stops the run and quits the program**: Julia is asked to finish its log, then
stopped. Only one run per project can be live at once: another start says
`a run is in progress (pid N)`. While it runs you can edit nothing that it uses: it works on a copy of your project
files made at the start.

### 6. Read the results

`open...` (`o`) in the project menu. With no run yet it opens the project folder in your file
manager. Once a run exists it offers `open project folder` and **`open runs`**.

```
 open · runs                                                      project: demo

 > 10:15:00:000 EST -05:00 · 2026-11-07 lyz  done


 ╭╮ ╭╮╷ ╷╭╮╭╮╷
 ├┴╮├┤╰┬╯╰╮│││    open: ⏎    ┃ delete run: ^r
 ╰─╯╵╵ ╵ ╰╯╰╯╰─   run.LOG: ^l ┃ back: ^x
```

- The list shows each run (named by its UTC start time, newest first) and, under it, one row per
  model with its state: `done`, `failed`, `aborted`, `interrupted`. A model that did not finish
  says why in the note row.
- **Enter** on a `done` model opens the **results workbook** (`<model>.xlsx`) in a viewer, one
  tab per sheet: **Tab** and **shift+tab** change sheet, the arrows move the cursor.
  **`shift+p`** switches to the **plots** of that model (the same text plots a script prints; one tab per
  plot), and back; **`shift+t`** switches a plot between the text plot and the rendered figure where the
  terminal can draw it.
  The plots are written at several sizes; the viewer shows the largest that fits its window and picks
  again when you resize it.
- A run that made the **comparison** (the measured curve, every model and the references on one plot) has one
  more row, `comparison`, after its models: Enter opens its table (no plots). A model that has settings of
  its own is marked `*`, and the note row says which.
- **`^l`** on a run reads its `run.LOG` (the full log, including the sampler's output and the
  errors) in a pager, the same screen as `logs > view run.LOG`: **`shift+↓`** or PgDn a page down,
  **`shift+↑`** or PgUp a page up, `/` find, `shift+j` go to a line, Space mark, `shift+y` copy. Esc closes it.
- **`shift+d`**, **`shift+l`** and **`shift+c`** take files out of a run. **`shift+d`** *moves the data*
  (every model's workbook and the comparison table `.tsv`) to your data folder and **`shift+l`** *moves the tex
  plots* (every `.tex` figure of every model and the comparison) to your plot folder: each opens a dropdown,
  **`move all`** (the whole run) or **`move by model: NAME`** (one model, or the `comparison`). **`shift+c`**
  *compiles* the highlighted row's figures with LaTeX into PDFs in the plot folder. The folders are the
  settings `plot dir` and `data dir` (`output` settings), by default the `plots` and `data` folders of the
  BAYSOL data folder, one folder for all projects. The files go into a folder named for the run inside it
  (`<plot folder>/<run>/`, `<data folder>/<run>/`), named for the model (`<model>.tex`, `<model>.xlsx`,
  `<project>-compare.tsv`); when a name is taken the files of that model get `-2`, `-3`, ... and nothing is
  ever replaced. Compiling needs a LaTeX compiler: with
  `latex compiler path` empty it looks for `lualatex`, then `xelatex`, on the `PATH`, and if there is none it says so
  (set the path in the output settings; a path you set is never replaced by another compiler).
- **`^r`** deletes the whole run, after a question (never one that is still running).

When a run ends, the program **packs** it (the run screen says `packing`): EVERYTHING of the run (`run.json`, the
workbooks, the logs, the inputs, the plots) goes into ONE 7z archive, `runs/<stamp>.7z`, which is tested before the
run folder is removed; if packing fails the folder stays as it was and the note says why. Runs, logs and plots read
the archive, or the plain folder of a run that is still going, alike.

### Logs: read and restore what a run used

`logs` (`g`) in the project menu lists the runs of the project, newest first, with how each ended
(`*` live, `!` interrupted), its models and its size. **Enter** opens a run's options: view its
`run.LOG`, settings, buffer, units and energy, the conditions (temperature, pH, σ, energy as the
log records them), solutes and models; and **restore** its settings, buffer (with pH and σ) or units and
energy into the project. A restore asks one short question (`replace buffer (pH 7.4, σ 0.1)?`) and is
refused while a run is live. Nothing is ever written into a run, and nothing is deleted from here.
(`open...` > `open runs` is for the results workbook and plots, and is where a run is deleted.)

The same files are on disk, for your spreadsheet program, your LaTeX and your records: see below.

### Where everything is on disk

```
<data folder>/
    settings.json            the global settings (only what you changed)
    theme.json               your theme
    custom-solutes.json      your custom solutes
    recipes.json             your saved recipes
    projects/<name>/
        project.json   settings.json   buffer.json
        data.tsv       data.json
        models/                  your .cif / .pdb copies
        runs/<local time, zone, offset, date>.7z  (23-35-29-123_EST_-0500_2026-11-07.7z; the zone is its
                                         abbreviation or, without one, its city: SãoPaulo), ONE file per run
                                         with everything of the run in it, flat:
            run.json run.LOG plots.txt   status, versions, models, timings; the log; the unicode plots
            settings.json buffer.json data.tsv data.json project.json ...   the inputs the run used
                                         (project.json holds the project's notes)
            <model>.xlsx <model>.LOG <model>*.tex <model>-plots.txt   per model
            compare.tsv compare.tex      the comparison
```

Open the project's folder with `open...` > `open project folder` (the main menu's `open` opens
the data folder). Everything is plain JSON, TSV or text, and the interface writes every file
through a temporary file, so a crash never leaves half a file.

### The keys at a glance

| Key | Does |
|-----|------|
| arrows, `⏎` | move, select, edit (a letter on a menu picks its option) |
| `Esc` | closes the open prompt, list, question or viewer; never quits |
| `^x` | back one screen; never quits |
| `q` (main menu), `^c`, `^d` | quit (`^c`/`^d` also stop a run) |
| `^t` | theme list |
| `shift+a` (main menu) | the setup wizard of the packaged app |
| `^w` | save every change on the screen |
| `^u` | undo |
| `^r` | remove or delete the highlighted item (asks first); reset a group of settings |
| `^n`, `^p`, `^f`, `^e` | buffer: add a small molecule, a polymer, a protein, DNA/RNA |
| `^g` | buffer: edit pH, σ and temperature |
| `^k` | buffer: turn the unit of the concentrations (mM, M, µM) |
| `^v`, `shift+h` (empty path field) | open the file chooser; list the models |
| `shift+z` (on an unusable file) | reset it |
| `shift+r` | run (project menu, when ready) |
| `Tab`, `shift+tab`, `shift+p`, `shift+t`, `shift+=` `shift+-` | viewer: next/previous sheet or plot; sheets or plots; plot type; plots zoom |
| `/`, `shift+k`, `shift+i`, `shift+j` | viewer and pager: find, next/previous match, go to a cell (`B7`, `7`, `B`) or a line |
| `Space`, `shift+y`, `shift+u` | viewer and pager: mark, copy to the clipboard; viewer: show formulas |
| `shift+↑` PgUp, `shift+↓` PgDn | viewer and pager: a page up, a page down |
| `^l` | `open runs`: read `run.LOG` |
| `shift+d`, `shift+l`, `shift+c` | `open runs`: move the data, move the tex plots (a dropdown: all, or one model), compile the highlighted row's plots |

### If something goes wrong in the terminal interface

| What you see | What to do |
|---|---|
| `BAYSOL: this program needs a terminal` | Run it from a terminal window, not from a pipe. A launcher with no terminal opens one (on Linux your `$TERMINAL`, the desktop's terminal, or the first known one) that runs the program again. |
| A message instead of the screen | The window is under 80 x 24. Enlarge it. |
| `buffer.json unusable!` (or `data`, `settings`, ...) with `shift+z: reset` | The file was changed outside the interface or is damaged. `shift+z` and Enter **reset** it to empty and keep the old one beside it as `<name>.corrupt`, so nothing is lost. |
| `changed on disk: another copy of BAYSOL saved it; reopen it` | A second copy of the program saved this file meanwhile. Leave the screen and reopen it. |
| `missing components: ...` where `run: shift+r` should be | The box names what is missing (`models`, `solutes`, `pH`, `temperature`, `data`, `energy`); `run: shift+r` replaces it once the list is empty. |
| `a run is in progress (pid N)` | The project already has a live run (maybe in another window). Wait for it, or stop it. A crashed run is marked `interrupted` after a minute and stops blocking. |
| `could not start julia: ...` | `julia` is not on the PATH. Install it, or set the environment variable `JULIA` to its full path. |
| A fit runs far longer than similar ones | The retry ladder is working through a borderline fit and may not converge. Stop it (`^c`), then try another RNG seed or a shorter retry ladder (see "5. Run"). |
| A model is `failed`; its first error line is on the run screen | Read the `ERRORS` section at the end of `run.LOG` (`^l` in `open runs`). Other models in the run are still fitted. |
| `WLSError` in the log | The fit had too few points (fewer than 3) or the model curve is flat across your q range. Check the curve, the q units and the energy. |
| `a number, please` / `from 0 to 100 °C` | The temperature prompt of `^g` in the buffer wants a number in that range. |
| An unknown residue or element error | The model has a residue BAYSOL does not know. It looks names up online: reconnect and retry. |
| Anything else | Send the developers `run.LOG` of the run and the error text. |

---

## Second way: run it from a script, an RNA/DNA experiment (macOS, Linux, Windows; no coding)

*This is the second way to use BAYSOL. The first, the terminal interface above, needs no script.*

This guide takes you from a computer with nothing installed to a finished fit of your RNA or
DNA scattering curve, on **macOS, Linux or Windows**. You will copy and paste commands into a
terminal and edit one small text file. You do not need to write any code.

> **Status, said plainly.** Here you run one short text file (a "script") from a terminal; for
> menus and a run key, use the terminal interface above. The developers have run BAYSOL on **Linux
> (ARM)** and the tests, the tools and the terminal interface on **Windows 11**. **macOS and
> Intel/AMD Linux machines have not been tested yet.** The steps below use only standard
> tools, so they should work, but if one fails, copy the error message from the terminal and
> send it to the developers. **If plain Windows gives you trouble, WSL** (Windows Subsystem
> for Linux, a free Linux inside Windows) is the fallback: follow the Linux steps; see Step 1. "If something goes wrong" lists the problems most likely to come up.

---

### What you need before you start

You need four things. Gather them first.

| # | What | Where it usually comes from | Format |
|---|------|-----------------------------|--------|
| 1 | **The scattering curve** | your beamline, or the SASBDB entry | a text file with three columns: `q`, `intensity`, `error` |
| 2 | **A 3D model of your RNA/DNA** | the PDB (rcsb.org), a model you built, or a prediction | a `.pdb` or `.cif` file, **or** a 4-character PDB ID such as `1EHZ` |
| 3 | **The buffer recipe** | your lab notebook or the SASBDB entry | list of components with concentrations, plus the pH |
| 4 | **The X-ray energy or wavelength**, and the temperature | the beamline | numbers |

#### The most important point: your strand goes in as a 3D model, not as a sequence

BAYSOL calculates the scattering of a **3D structure**. It does not read the sequence of the
molecule you measured, and it cannot predict a 3D structure from one.

- If you have a structure file (`.pdb` or `.cif`), you give BAYSOL the file's location. It reads
  the file itself. You never type or paste the strand, however long it is. See "Loading a very
  long strand without typing it".
- If you only have a sequence, you must first make a 3D model with another program (for example
  an RNA or DNA 3D-modelling server, or a structure predictor). That is outside BAYSOL. The
  quality of the fit depends on how good that model is. Models made only of dummy atoms or
  beads are not what BAYSOL is built for.
- The **sequence** does matter in one case: when the *buffer* contains free DNA or RNA that was
  also in the blank (for example carrier tRNA). "When the buffer itself contains DNA or RNA"
  shows how to load that sequence from a file instead of typing it.

**Never list your measured molecule in the buffer recipe.** BAYSOL measures contrast against the
buffer, so only list what is in the buffer blank.

### What to install (the bare minimum)

You need exactly three things, plus an internet connection for the first run.

1. **Julia**, the programming language BAYSOL runs in (free).
2. **The BAYSOL files** (a free download from GitHub, a single ZIP).
3. **A plain-text editor** to edit one file (one you already have is fine).

You do **not** need to install Python, conda, Git, a C compiler or LaTeX. BAYSOL downloads its
own small helper programs (PROPKA and pdb2pqr, which add hydrogen atoms to your structure) the
first time it runs.

#### Step 1. Open a terminal

A terminal is a window where you type commands. Each command below is typed or pasted there,
followed by **Enter** (**Return** on a Mac).

| Platform | How to open it |
|----------|----------------|
| **macOS** | Press **Cmd + Space**, type `Terminal`, press Return. |
| **Linux** | Open the application called *Terminal* (often **Ctrl + Alt + T**). |
| **Windows** | Open the Start menu, type `PowerShell`, and open **Windows PowerShell**. Use PowerShell, **not** "Command Prompt". |

**Windows only: should you use WSL?** BAYSOL has been run on Windows 11, but Linux is where it
has had the most use, so WSL is the fallback if something fails. In PowerShell run `wsl --install`, restart the computer when
asked, open **Ubuntu** from the Start menu, and then follow every step below **as Linux**. Your
Windows files are visible inside Ubuntu under `/mnt/c/Users/<your name>/`. If you would rather use
plain Windows (the default), the steps below also cover it.

In the rest of this guide, commands marked **macOS / Linux** go in a macOS or Linux terminal (or
Ubuntu under WSL), and commands marked **Windows** go in PowerShell.

#### Step 2. Install Julia

**macOS / Linux.** Paste this line and press Enter:

```
curl -fsSL https://install.julialang.org | sh
```

Accept the defaults when it asks (answer `y`, or press Enter). When it finishes, **close the
terminal completely and open a new one**.

**Windows.** In PowerShell:

```
winget install --name Julia --id 9NJNWW8PVKMN -e -s msstore
```

(Or install "Julia" from the Microsoft Store, or from <https://julialang.org/downloads/>.) Then
**close PowerShell and open a new one**.

**All platforms.** In the new terminal, ask for Julia 1.12 (the version BAYSOL was tested with)
and check it:

```
juliaup add 1.12
juliaup default 1.12
julia --version
```

The last command should print something starting with `julia version 1.12`.

#### Step 3. Download BAYSOL

1. In your browser, open
   <https://github.com/noshou/BAYSOL/archive/refs/tags/v0.5.0.zip>. A ZIP file downloads.
2. Unzip it: double-click it (macOS), right-click and choose *Extract* (Linux), or right-click
   and choose *Extract All* (Windows). A folder called `BAYSOL-0.5.0` appears.
3. Move that folder into your **home folder**: the folder named after you (in Finder's sidebar
   on a Mac, in *Files* on Linux, or `C:\Users\<your name>` on Windows). Do not put it inside
   OneDrive on Windows if you can avoid it.

From here on, the folder is written `~/BAYSOL-0.5.0` on macOS and Linux, and
`$HOME\BAYSOL-0.5.0` on Windows.

#### Step 4. A plain-text editor

You will edit one text file, `run.jl`. It must be saved as **plain text** with **straight
quotes** (`"`), not curly ones (`“ ”`), which break it.

- **Any platform:** the free editor **Visual Studio Code** works everywhere and never changes
  your quotes.
- **macOS, TextEdit** (already installed): open **TextEdit > Settings** (**Preferences** on
  older macOS), then *New Document* > **Plain text**, and under *Options* untick **Smart quotes**
  and **Smart dashes**.
- **Windows, Notepad** (already installed): it saves plain text. When you save, set *Save as
  type* to **All files** and type `run.jl` as the name, so that it does not become `run.jl.txt`.
  In File Explorer, switch on *View > Show > File name extensions* to check.
- **Linux:** any editor (gedit, Kate, nano, …) is fine.

Do **not** use Word, Pages or Google Docs.

### First-time setup of BAYSOL (once)

This downloads BAYSOL's building blocks. It needs internet and takes several minutes. Wait until
the prompt comes back.

**macOS / Linux:**

```
cd ~/BAYSOL-0.5.0
julia --project=test/fitting_tests -e 'using Pkg; Pkg.instantiate()'
```

**Windows:**

```
cd $HOME\BAYSOL-0.5.0
julia --project=test/fitting_tests -e 'using Pkg; Pkg.instantiate()'
```

`cd` means "go into this folder". The second command installs what BAYSOL needs.

#### Check that it works with a ready-made RNA example (recommended)

BAYSOL ships with real RNA examples. This one is a 186-nucleotide ribozyme dimer. Run it from the
same folder:

```
julia --project=test/fitting_tests test/fitting_tests/SASDAC9/SASDAC9.jl
```

(The same line works on every platform.) The first run compiles a lot of code and downloads the
helper programs, so it is slow. It prints progress, draws small text plots, and ends with a
summary. If it reaches the summary, your installation works. Later runs start much faster. (I
have not timed this outside the developers' machine; expect several minutes the first time.)

To stop any run, press **Ctrl + C**.

### Set up your own experiment

#### Make a folder for it

In your file manager, create a folder, for example `my_rna_experiment`, in your home folder. Put
three things inside:

| File | What it is |
|------|------------|
| `data.dat` | your scattering curve (rename your file to this, or change the name in the script) |
| `structure.pdb` | your 3D model (or `structure.cif`) |
| `run.jl` | the script you edit and run (see "The script") |

#### What the curve file must look like

Three columns separated by spaces, tabs or commas: `q`, `intensity`, `error`. Lines at the top or
bottom that are not numbers (headers, comments) are skipped. For example:

```
  0.2098   3456.9   19.47
  0.2159   3432.7   15.36
  0.2219   3378.7   17.39
```

**Check the units of `q`.** BAYSOL works in inverse ångström (Å⁻¹). Many beamlines and SASBDB
files give `q` in inverse nanometres (nm⁻¹). The numbers then run from about 0.2 to 3, not
0.02 to 0.3. The script has one setting for this (`Q_UNITS`). Getting it wrong is the easiest way
to get nonsense, so check it. A `q` that runs up to about 0.3–0.5 is Å⁻¹; one that runs up to
3–5 is nm⁻¹.

#### The script

In your editor, make a new plain-text document and paste everything between the two lines of
`=====` below. Then change **only the "YOUR SETTINGS" block** at the top. Save it as `run.jl` in
your experiment folder.

```julia
# =========================== run.jl ===========================
using BAYSOL
using BAYSOL.MolecularStructure: LocalPathSource, PDBIDSource
using BAYSOL.BulkElectronDensity: Solute, NonBiological, DNA, RNA
using BAYSOL.PhysicalConstants: HC_EV_ANGSTROM

# ------------------------- YOUR SETTINGS -------------------------

const HERE = @__DIR__                     # the folder this file is in; leave as it is

# 1. The curve
const DATA_FILE = joinpath(HERE, "data.dat")
const Q_UNITS   = "1/nm"                  # "1/nm" or "1/A"  (see "What the curve file must look like")
const Q_MAX     = 0.3                     # fit up to this q, in 1/A. 0.3 is a common choice.

# 2. The 3D model. Use ONE of the next two lines (put a # at the start of the other).
const STRUCTURE = LocalPathSource(joinpath(HERE, "structure.pdb"))
# const STRUCTURE = PDBIDSource("1EHZ")   # a PDB ID instead of a file (needs internet)

# 3. The measurement
const PH             = 7.5
const PH_UNCERTAINTY = 0.1                # how well you know the pH; 0.1 is a normal choice
const TEMPERATURE_C  = 25.0
const WAVELENGTH_A   = 1.03               # X-ray wavelength in ångström (0.103 nm = 1.03 A)
const ENERGY_EV      = HC_EV_ANGSTROM / WAVELENGTH_A
# If you know the energy instead, comment the line above and write:  const ENERGY_EV = 12000.0

# 4. The buffer: one line per component, in this form:
#        NonBiological(concentration in mol/L, uncertainty in mol/L, "name"),
#    25 mM = 0.025.  A 1 % uncertainty on 0.025 M is 0.00025.
#    Do NOT list your own RNA/DNA here (see "When the buffer itself contains DNA or RNA").
const SOLUTES = Solute[
    NonBiological(0.025, 0.00025, "potassium chloride"),
    NonBiological(0.010, 0.0002,  "tris"),
    NonBiological(0.005, 0.0001,  "magnesium chloride"),
    # the chloride that comes from adjusting Tris to the pH with HCl:
    NonBiological(0.008462, 0.000441, "chloride"),
]

# ----------------------- END OF YOUR SETTINGS -----------------------

# Reads the curve file: three number columns, anything else is skipped.
function read_curve(path)
    q = Float64[]; I = Float64[]; σ = Float64[]
    for line in eachline(path)
        t = split(replace(strip(line), ',' => ' '))
        length(t) ≥ 3 || continue
        v = tryparse.(Float64, t[1:3])
        any(isnothing, v) && continue
        push!(q, v[1]); push!(I, v[2]); push!(σ, v[3])
    end
    return q, I, σ
end

q, I, σ = read_curve(DATA_FILE)
isempty(q) && error("no numbers found in $DATA_FILE; is it three columns?")
Q_UNITS == "1/nm" && (q = q ./ 10)        # BAYSOL wants 1/A
keep = [i for i in eachindex(q) if q[i] ≤ Q_MAX && σ[i] > 0]
q, I, σ = q[keep], I[keep], σ[keep]
println("Using $(length(q)) data points, q from $(minimum(q)) to $(maximum(q)) 1/A")

# Build the model, sample it, write the results.
seed   = BAYSOL.seedModel(STRUCTURE, ENERGY_EV, q, I, σ, PH, PH_UNCERTAINTY, SOLUTES;
                           t = TEMPERATURE_C)
result = BAYSOL.runModel(seed)
BAYSOL.results(result, seed; dir = HERE, name = "res", font = nothing, runLog = true)
BAYSOL.printSummary(result)
# =========================== end ===========================
```

**What the buffer names mean.** The names (`"potassium chloride"`, `"tris"`) are looked up in a
table BAYSOL ships with. Common names, abbreviations and formulas work for most chemicals. To
check a name (replace `glycerol` with your word):

**macOS / Linux:**

```
grep -i "glycerol" ~/BAYSOL-0.5.0/src/bulk-electron-density/non-biological/nonbio_lookup.json
```

**Windows:**

```
Select-String -Pattern "glycerol" -Path "$HOME\BAYSOL-0.5.0\src\BulkElectronDensity\NonBiological\nonbio_lookup.json"
```

If a line comes back, the name works. If nothing does, try a synonym or the formula. BAYSOL does
not guess buffer components you leave out; list everything that was in the blank. For real
recipes, open one of the example scripts in the `test/fitting_tests` folder of BAYSOL (each
`SASD….jl` file there has its buffer written out with comments) and copy the buffer lines that
look like yours.

### Loading a very long strand without typing it

For the molecule you **measured**, the strand comes in through the structure file, so there is
nothing to type:

- **A file on your computer:** put it in the experiment folder as `structure.pdb` (or `.cif`). The
  line `LocalPathSource(joinpath(HERE, "structure.pdb"))` in the script reads it, however many
  thousands of atoms it holds. If the file has another name, change the name inside the quotes.
- **A file somewhere else:** give its full path inside the quotes, for example
  `LocalPathSource("/Users/yourname/Documents/my_model.pdb")` (macOS), `"/home/yourname/…"`
  (Linux), or `"C:/Users/yourname/Documents/my_model.pdb"` (Windows). **Use forward slashes `/`
  even on Windows**; backslashes need to be doubled (`\\`). To get a file's path, drag the file
  from your file manager into the terminal window (macOS, most Linux terminals and PowerShell
  type the path for you), or on Windows hold **Shift**, right-click the file and choose *Copy as
  path*.
- **A structure from the PDB:** use the commented line `PDBIDSource("1EHZ")` with your own
  4-character ID. BAYSOL downloads it.
- **A link to a file on the web:** `URLSource("https://…/model.pdb", "my_model")`. The second
  text is a short name you choose for it.

BAYSOL reads standard RNA and DNA residues and the usual modified bases (for example
pseudouridine). It adds the hydrogen atoms itself. Bigger structures take longer: the largest
RNA example in the test set has about 12,000 atoms.

### When the buffer itself contains DNA or RNA (long sequence from a file)

This applies only if free DNA or RNA was in the buffer blank. Then BAYSOL needs its sequence
and its concentration. Put the sequence in a text file and let the script read it.

1. Save the sequence as `buffer_strand.txt` in the experiment folder. A plain sequence on one
   or several lines works, and so does the FASTA format (a first line starting with `>`). Use
   `T` for DNA and `U` for RNA.
2. In `run.jl`, add this block **just above** the line `const SOLUTES = Solute[`:

```julia
# Reads a sequence from a file: ignores the ">" name line, spaces and line breaks.
function read_sequence(path)
    lines = [strip(l) for l in eachline(path) if !isempty(strip(l)) && !startswith(strip(l), ">")]
    seq = uppercase(join(lines))
    occursin(r"^[ACGTUNRYSWKMBDHV]+$", seq) ||
        error("$path contains characters that are not nucleotide letters")
    return seq
end
const BUFFER_STRAND = read_sequence(joinpath(HERE, "buffer_strand.txt"))
```

3. Add one line inside the `SOLUTES` list, with `RNA` or `DNA` as appropriate:

```julia
    RNA(5e-5, 5e-6, BUFFER_STRAND),     # concentration in mol/L, then its uncertainty
```

**Working out the concentration.** BAYSOL wants **moles of strands per litre**. If you know
grams per litre (the same number as mg/mL) and the molecular weight of the strand in g/mol:

```
molarity = (g per litre) / (molecular weight)
example: 0.5 mg/mL = 0.5 g/L, for a 10 000 g/mol strand  →  0.5 / 10000 = 0.00005 = 5e-5 mol/L
```

The script stops with a message if the file contains something that is not a nucleotide letter.
Several different buffer strands: save each in its own file and add one `read_sequence` line and
one `RNA(…)` or `DNA(…)` line for each.

### Run it, and read the result

From the BAYSOL folder, run your script. Use your folder's real name.

**macOS / Linux:**

```
cd ~/BAYSOL-0.5.0
julia --project=test/fitting_tests ~/my_rna_experiment/run.jl
```

**Windows:**

```
cd $HOME\BAYSOL-0.5.0
julia --project=test/fitting_tests $HOME\my_rna_experiment\run.jl
```

Tip: type the second command up to `julia --project=test/fitting_tests ` (with the trailing
space) and then drag `run.jl` from your file manager into the terminal window to fill in the
path.

BAYSOL shows its steps, draws small text plots (the fit, the residuals, and one histogram per
parameter), and finishes with a summary. Each run uses a fresh random seed, so repeated runs
differ slightly.

#### What appears in your experiment folder

| File | What it is |
|------|------------|
| `res.xlsx` | A workbook that opens in Excel, Numbers or LibreOffice. It holds the fit, the residuals, the parameter values and uncertainties, and every sample. The `run` sheet explains each row. |
| `plots/` | The figures as `.tex` files (see below). |
| `my_rna_experiment.LOG` | A short record of the run: versions, the fit's χ², the sampler's health, and timings. Keep it with your results. |

#### Reading the summary

The run ends with a few lines that start with `Fit finished:`.

- **`reduced χ² = …`**: how far the model is from the data, scaled by the error bars. A value
  near 1 is a good fit. A value far above 1 means the 3D model does not describe the data well
  (or the error bars are too small). The number is calculated on your measured points.
- **The four parameter lines**: ρₑ is the buffer's electron density, and δρ₁, δρ₂, δρ₃ are the
  contrasts of the water layers around your molecule. Each is printed with an interval.
- **`Checks:`** says whether the sampler converged. Look for `converged` and
  `no divergent transitions`. `NOT converged` means the chains did not agree, and the intervals should not be
  trusted.
- **`Note:` lines** explain anything unusual. For example, that more than 1 % of the steps
  diverged, that the posterior has several modes (two or more equally plausible answers), or
  that a fit parameter sits on its limit. Read them before using the numbers.
- The last lines name the workbook, the figure folder, the log file and the time the run took.

BAYSOL does **not** check your buffer list for you. If a component that was in the blank is
missing from `SOLUTES`, the fit will simply be less accurate, so check the list yourself.

#### Making PDF figures

The figures are written as `.tex` files, which need LaTeX to turn into pictures. LaTeX is a large
install and **is not needed** to run BAYSOL. The easy way: create a free account on the website
Overleaf, upload a `.tex` file from `plots/`, and compile it. (I have not tried Overleaf with
these files; they are standard "standalone" plots from pgfplots, written to work with any
LaTeX engine.) Alternatively, draw your own figures from the numbers in `res.xlsx`.

### If something goes wrong

| What you see | What to do |
|---|---|
| `command not found: julia` (macOS/Linux) or `julia is not recognized` (Windows) | Close the terminal, open a new one and try again. If it still fails, redo Step 2. |
| `could not find file …` or `No such file` | A name or path is wrong. Check the spelling and capital letters of `data.dat`, `structure.pdb` and the folder; drag the file into the terminal to get its exact path. |
| `syntax: invalid character` or strange errors right at the start | Curly quotes crept into `run.jl`. Redo Step 4 and check every `"` is a straight quote. |
| (Windows) `run.jl` is not found although you saved it | It may have been saved as `run.jl.txt`. Turn on *File name extensions* in File Explorer and rename it. |
| `no numbers found in …` | The curve file does not have three number columns. Open it and look. |
| Results look absurd (huge χ², tiny `q` range) | Wrong `Q_UNITS`. See "What the curve file must look like". |
| It stops at "propka" or "pdb2pqr" with a download error | These helpers are fetched on first use and need internet. Connect and rerun. |
| (Windows) errors about a file path or a program that cannot be started | Windows has had less use than Linux. If it persists, use WSL (Step 1) and follow the Linux steps. |
| An error that mentions an unknown residue | Your structure has a residue name BAYSOL does not know. It looks unknown names up online, so reconnect and retry; if it persists, tell the developers the name. |
| A log message about **undefined behaviour** or dummy atoms | Your model looks like a bead or dummy-atom model. BAYSOL expects an atomic model. |
| It seems frozen | The first run can take many minutes with no output while code compiles. Wait; use Ctrl + C only if nothing has happened for a very long time. |
| Anything else | Copy the complete error text from the terminal, plus the `.LOG` file if one exists, and send them to the developers. |

### Checklist

- [ ] Julia installed and `julia --version` shows 1.12
- [ ] The `BAYSOL-0.5.0` folder is in your home folder
- [ ] The first-time setup command finished without errors
- [ ] The RNA example (`SASDAC9`) reached its summary
- [ ] Your folder has `data.dat`, `structure.pdb`, `run.jl`
- [ ] `Q_UNITS`, pH, temperature, wavelength or energy and the buffer in `run.jl` match your measurement
- [ ] Your own RNA/DNA is **not** in the buffer list
- [ ] You ran the script and kept `res.xlsx`, `plots/` and the `.LOG` file together

### Words used here

- **q**: how steeply the X-rays were scattered; the horizontal axis of your curve.
- **Buffer blank**: the same solution without your RNA/DNA, measured and subtracted.
- **Contrast**: how much denser (in electrons) your molecule or its water layer is than the buffer.
- **PDB / mmCIF**: the two standard file types for 3D structures.
- **Terminal**: the text window where you type commands.
- **Script**: a text file of instructions, here `run.jl`.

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
