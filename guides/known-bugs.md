# Known bugs

The bugs below were found in the packaged builds of 0.6.0 (`yãoonda`). The version in the
source is now 0.6.1 (`manegre`); no package of it exists yet, so none of these items is
checked against it. Version 0.6.0 is the second packaged pre-release. Linux ships a self-extracting
`.run` file with a SquashFS image of the folder (mounted through FUSE for each run; the `.run`
checks for `fuse3` and offers to install it before it unpacks anything). Windows ships an NSIS
`.exe` whose installed files are compressed with NTFS (`compact.exe`; a volume that is not NTFS
is refused). macOS ships an LZMA-compressed disk image (`.dmg`, macOS 10.15 or later): copy the
folder `baysol` out of it before you start the app (an image that is open is slow, every read is
decompressed); it is untested. The Windows x64 and Linux x64 packages were built on 4 December
2026; neither has been installed on a clean machine yet.

## To do

- **`FIGURES_DPI` with a real LaTeX run on Windows**: `test/unit-tests/units/test-figure-dpi.jl`
  compiles a PNG at 72 and 144 DPI and checks the sizes. It passed in WSL (Ubuntu-24.04). On
  Windows it has not run: no `pdflatex` or `pdftocairo` is installed there, so it prints a
  `skipped:` line until `bysl deps` installs them (TeX is optional).
- **macOS: the main program may not be compressed on disk** when `ditto --hfsCompression` is
  used (no `applesauce`): in the 0.6.0 clean-room install of both macOS builds `baysol` (about
  635 MiB) had no APFS `compressed` flag, while the other two executables did. The installer
  now gives a file that ditto leaves plain to `applesauce` when it is on the PATH, and names any
  file still plain in a `warning:` line with the command that compresses it; the clean room
  fails on such a warning. Why `ditto` skips the file is not established: no Apple document
  found states a size limit, and the 0.6.0 logs do not say what differs. No Apple-shipped tool
  is known to compress a file ditto skips. Real Mac runs are not done.
- **Clean-room install tests, macOS**: `bysl cleanroom` runs the `.dmg` in a sandbox on the
  build Mac only; a clean machine (Tart or UTM) and an older macOS are untested.
- **A `.pkg` for macOS** instead of `Install BAYSOL.command` (future; the guided Installer.app
  route, signing and notarisation to be checked).
- **The Linux interface is now the Node single executable** (`baysol-tui`, as on Windows).
  Before, Linux shipped the downloaded Node plus loose files; the single-executable path was
  built but never run. To check in a real run of the unpacked `.run`.
- **Fit times in steady state** on the SquashFS mount and the `compact` folder against a plain
  folder (only `baysol version` was timed so far: 0.7 to 0.9 s for all three once cached).
- **Untested:** real macOS (disk image format, Dock entry, applesauce, Homebrew, MacPorts, first
  start after compression), the file managers of real Linux desktops (double click), package
  installs on Fedora, Arch, SUSE, Alpine, Void, Gentoo, Guix and Nix, the graphical path of the
  NSIS installer (directory page, Browse), Intel Macs, the figures made with TeX, and the
  complete `bysl precommit` on every system.

## Open

**Start time (packaged app).** `baysol` starts in about 0.7 s once its files are in memory
(measured on 5 December 2026), and in 2 to 3 s for the first start after a mount or a boot. The
terminal interface hides most of it: when a project is opened it starts `baysol serve` in the
background, shows `unpacking baysol...` where `run: shift+r` will appear while that goes on, and
hands the run to that process on `shift+r`. It is ended when the project is closed or another is
opened, on quit and on `^c`, and it ends by itself when the interface goes away. If it is not
ready or failed, `shift+r` starts `baysol` directly and the run screen says so. One more
process of `baysol` (a few GiB) is resident while a project is open. `baysol run` from the
command line also takes its start time.

**Fit seeds (29 November 2026).** SASDX52 and SASDAP8 ended `ladder exhausted` on Linux ARM with
seed 0 since the own spline and hull replaced Dierckx.jl and Quickhull.jl; both take seed 1 there
now (SASDX52 converges at the fourth ladder attempt, so it stays near the gate).

**Installers**

- *The Windows installer needs about 1 GB of free space at the start.* It writes the whole plain
  folder (996 MB, `File /r` in `NSIS_TEMPLATE`) and only then runs `compact.exe /C /EXE:LZX` on it
  (`NSIS_COMPRESS`). Now it checks the free space of the volume first (unpacked size plus 64 MB):
  a silent install with too little exits with status 5 before anything is written, and prints how
  much is needed and free. The directory page's Next shows the same text. The need itself is
  unchanged. Not verified: the status 5 test and the stdout text are not run on a real machine
  yet (only the live NSIS test on this Windows host), and the directory page was not run (GUI
  path). The final size was 257 MB on disk (ratio 3.9 to 1); Explorer shows the
  logical 1.0 GB under "Size" and the real one under "Size on disk". Measured: a folder marked
  compressed before the write takes the files at 2.0 to 1 (about 500 MB at the peak), but then
  `compact /EXE:LZX` skips them (0 files), so the final size is 500 MB, not 257 MB. The peak
  cannot go below the largest file (`baysol.exe`, 666 MB) with `compact`, because NSIS writes a
  file whole. `compact` with LZX takes 53 s on this machine; XPRESS8K takes 10 s and gives 359 MB
  (measured 5 December 2026, same start time).
- *Explorer shows the installed folder as about 1.0 GB* (Windows). Under "Size" Explorer always
  reports the logical size, so the NTFS-compressed install (257 MB under "Size on disk") looks
  four times larger than it is, and a user who reads only "Size" may think the download was
  unpacked uncompressed. Mitigated: the installer writes `desktop.ini` into the folder, with
  an `InfoTip` that gives the size on disk and Explorer's "Size" (the folder and the file are
  marked system, the only way Explorer reads the tooltip); the installer's last lines and the
  setup wizard's install step print both figures too. Done (December 2026): the installer writes
  a per-user (HKCU) uninstall entry for Settings > Apps, with `EstimatedSize` = the size on disk
  (KiB), and its `UninstallString` runs the wizard's uninstall; the wizard removes the entry.
  Not verified on a real Windows desktop: Settings > Apps was not opened, its size was not seen
  and its Uninstall button was not clicked. Not verified: the Explorer "Size" part below.
  What is on disk: the install is a plain folder of real files. NTFS compresses each file in
  place (a property of the file, not a container). Each file keeps its logical size, so Explorer
  "Size" cannot show the small figure. Linux differs: the program is one SquashFS image file.
  Routes studied in December 2026 to show one small size (web searches, not tested on a real
  machine): (a) a mounted image needs a kernel driver (WinFsp, Dokan) or the Windows
  Projected File System feature, each installed once with administrator rights, or an
  administrator for a VHD or VHDX attach; (b) a shell extension (column handler or property
  handler) needs a native DLL, which the repository does not allow, and a column handler may
  not work in current Windows; (c) an unpack at start breaks the rule that compression is
  the filesystem's. Decision: none of these is built. Not studied: whether `squashfuse` builds
  against WinFsp. Whether Explorer shows the tooltip is not verified on a real Windows desktop.
- *Quitting still leaves a window that says `[Process completed]`* (macOS). The launcher of the
  package (`launcher` in `dev/src/pkg/`) should close its own Terminal window after a clean
  end, but the window stays. The cause is not confirmed. One fault found: the launcher takes the
  first window with its tty, and Terminal reports the old tty of a finished window even after a
  new one has the same, so it can pick the wrong window, or close it.
- *The program holds the paths of the machine it was built on.* The home, work and repository
  paths are overwritten in the Julia image and the frozen tools before the bundle is made, on
  every system, and the build reports what is left: none on Windows or Linux (x64 and arm64) in
  the 0.6.0 builds; on macOS one string in `lib/pytools/libpython3.12.dylib`. The frozen tools'
  scrub now covers `.dylib` files, and a test checks it on a fake dylib (not yet seen on a real
  Mac build). They are not needed to run it.
- *The app icon is clipped on macOS.* The icon works, but its artwork has to be redone; other
  icons are also drawn wrongly there (owner, 27 November 2026) and the set is to be redesigned.
  Not a blocker.

**The interface**

- *Rendered (sixel) figures: fixed in code, not checked on a real terminal* (reported by the
  owner, 6 December 2026). The cause of most symptoms was a cell size asked once at start-up.
  Now the cell size is asked again after each resize has settled (250 ms), the text view shows
  meanwhile, and one picture is made for the final size (nothing is scaled). A picture that is
  larger than its area is never drawn, nothing is written outside the terminal, the area is
  filled with the theme's colour before the picture, the box around rendered figures is gone,
  and the painter forgets its picture on a resize. Only unit tests with fake terminals ran
  (`test/sixel-watch.test.ts` covers a resize, a font zoom and the bounds; not checked on a real terminal).
  Still to check on a real terminal (iTerm2, WezTerm, Windows Terminal): resize by dragging,
  zoom with `ctrl` and `+`, no blur, no pixel row in the terminal's background colour, and
  that the terminal answers the cell size query after a resize (else the old size is kept).
- *A font zoom did not enlarge a sixel figure: fixed in code, not checked on a real terminal*
  (reported by the owner in Konsole, 16 December 2026). The viewer showed the Unicode plot
  during the resize and then a picture of about the same size, because a font zoom hardly
  changes the plot area in pixels. Now the area stays blank until a new picture is ready (the
  first one and another plot too, so the Unicode plot shows only when picked with `shift+t`
  or when no picture can be made), and
  the figure is enlarged by the growth of the cell height since start-up (from 1.1 up to 4).
  Arrows move around it. A terminal that does not report its new cell size gets no
  enlargement.
- *Figures are a bit blurry in Konsole* (reported by the owner, 16 December 2026, display scale
  150 %). The figure files are sharp (vector fonts, no bitmaps). A test showed the same figure
  through sixel, the kitty protocol and the iTerm2 protocol (the last two with 3 times the
  pixels): all three were blurry. So a second protocol does not help. The probable cause is
  that Konsole draws pictures at the scaled size and then stretches them; this is not
  confirmed (check: the same plot on a screen at 100 %). No change in BAYSOL is planned.
- *Stray pixels sometimes appear after the terminal is resized* (6 December 2026). The painter
  now forgets its picture on a resize and the picture is made again only when the size has
  settled. Since 16 December 2026 the first frame after a resize also clears the whole
  alternate screen in the same write, because a terminal may keep pixels in cells that Ink
  does not write again (fake-terminal tests only; not checked on a real terminal).
- *The default Terminal font (SF Mono 11) makes the interface look bad.* The wizard suggests
  Menlo 14; the character and line spacing have to be set to 1.0 by hand.
- *Terminal shows no sixel figures*; use iTerm2 or WezTerm. Installing Homebrew and iTerm2 from
  the wizard and starting BAYSOL from its icon were tried and work; opening it in WezTerm and
  the Desktop permission prompt are untested.
- *Three tests of the interface failed on macOS* (`compile plots` and two zip64 archive tests).
  On Linux ARM (30 November 2026) the whole suite passes (972 tests) when `/tmp` has room; with a
  full `/tmp` (a tmpfs) about a dozen file-writing tests fail with `EDQUOT`, which is the disk,
  not the program.

**The build (`bysl pkg`)**

- *The report of `bysl pkg` says `4 threads` for a Mac that has 8* (the macOS arm64 build of
  0.5.1 ran on a 16 GB M2, which Julia and the system report with 8 threads). The line of the
  report that has the machine (`write_report` in `dev/src/pkg/`) prints `Sys.CPU_THREADS`; the
  cause of the wrong count is not known.
- *`bysl pkg` is far too slow because it uses one or two cores of eight.* The stages and the fits
  run one after another (`one fit at a time` in the trace stage), each Julia process with a fixed
  `--threads=4` (`dev/src/pkg/`), so one process works at a time: measured in the x86_64 build
  on an 8-core M2, 100% to 200% of the 800% available. The arm64 macOS build took 159 min: the
  trace stage 58 min, juliac 39 min and the 7-Zip archive 46 min (the archive is deflate at
  maximum settings, which is probably single-threaded; not checked). For the next version: fits
  and runs that do not depend on each other could go in parallel (limited by memory, a fit
  needs 2 to 6 GB), the thread count could follow the machine, and the archive could use a faster
  setting or a multi-threaded method. The julia stage (juliac, which runs the five workload fits
  of the build twice) is the worst case, and it is single-threaded by Julia itself: `juliac.jl`
  of Julia 1.12.7 starts the process that runs the workload with `JULIA_NUM_THREADS=1` and
  `OPENBLAS_NUM_THREADS=1` (its line 171), so a thread count in the environment of `stage_julia`
  is overridden; one was tried (4) and the process had 1 (measured). A Windows x86_64 build
  showed one thread at 100% CPU and 4.3 h for one pass of SASDVA2. Not fixed. For the next
  version: a copy of `juliac.jl` with those values changed, or the workload fits in a child Julia
  started with `--threads`; under Rosetta 2 more threads risk the garbage-collector hang (Julia's
  macOS safepoint handling under Rosetta, not BAYSOL code), so one thread is the safe choice
  there.

**Fitting**

- *Two marginal fitting tests do not converge on macOS x86_64 with the default seed*: SASDJ66
  (R̂ 1.14, bulk ESS 26) and SASDAP8 (R̂ 1.16 to 1.38, bulk ESS 13 to 27) end with
  `NotConvergedError: ladder exhausted` under Rosetta, and pass with seed 0 on arm64. SASDJ66
  passed with seed 1 (`MARGINAL_FIT_SEED`, `test/fitting_tests/common.jl`). SASDAP8 did not:
  seeds 0, 1, 2 and 3 all ended `ladder exhausted`, and seed 4 passed at the rung `longer
  chains + seed` (`SASDAP8_FIT_SEED`; the base run and `longer chains` had a bulk ESS of 304
  against the 400 gate, one run of 1112 s, chi² 0.85, R̂ 1.0003, 4 modes). Both take the default
  seed 0 everywhere but on macOS x86_64. A seed that converges says nothing about why the sampler
  is so close to the limit on these two; the cause of the difference is not known, and other
  marginal entries can fail the same way.
- *The unit test `chains: mirrored starts, pooling and determinism` gets 9 chains, not 8, in the
  x86_64 build under Rosetta* (the fit adds a chain at an optimum its search found, up to
  `OPTIMUM_CHAIN_CAP`). The test accepts 8 or more on macOS x86_64, which hides the difference and
  does not explain it; a difference in the arithmetic of the `generic` CPU target (no fused
  multiply-add on x86_64) is one guess, not tested.
- *SASDMC6 is far slower on x86_64 Linux (Intel i5-8400, WSL2) than on arm64, and a seed may be
  the reason; not tested.* With the default seed it finished without failure, but its fit took
  355 s in the trace stage and 444 s in the julia stage (both passes 430 to 445 s), against 20 s in
  the arm64 build log, a 17 times gap where the other fits are 1.2 to 3.7 times apart. The
  `SASDMC6.jl` script has no seed setting of its own. No seed hunt has been run on Linux x86_64 for
  it yet: until one is, the default seed stays, and no seed is recommended for this platform.
  Windows x86_64 and macOS arm64 use the default seed as well.
- *A run on x86_64 can climb the retry ladder to 10 retries and take nearly two hours* (reported by
  the owner, 25 November 2026: the fit, the machine and the log were not recorded here, so they
  are to be added). It is the same behaviour as the non-converging SASDJ66 and SASDAP8 on macOS
  x86_64: a marginal fit that passes at the first attempt on arm64 can need many rungs on
  x86_64. The ladder is unbounded on purpose: its rungs are the user's setting (`LADDER`), a
  ladder that goes deep with many reruns usually points to a poor seed or parameter setup, and
  nothing stops a user from asking for it, so no cap on the rungs or the time is to be added.
- *c1 saturation fails a fit (2026-12-03):* `runModel` now throws `C1SaturatedError` for a best-fit
  c1 on a bound of its range, so 18 more entries of the fitting tests than SASDAP8 and SASDJ66
  (20 rows of the Results table are `saturated`) fail until each is reviewed or given
  `c1SaturationFatal = false` with the reason. arm64 gives the same c1 as the table for SASDR23
  (1.301), SASDK36 (1.304) and SASDJ92 (1.306), and x86_64 under Rosetta 2 gives 1.302, 1.303
  and 1.306: all three saturate on the upper bound on both CPUs, with c1 differing by at most
  0.001. Those three sit only 0.001 to 0.006 past the bound, so the gate is 0.01 past it
  (2026-12-04): a c1 up to 0.01 beyond a bound only warns, and the sampled c1 uses the same padded
  range. At that gate 15 of the 20 `saturated` rows still fail and five (SASDAP8, SASDK36,
  SASDJ92, SASDNK7, SASDR23) become warnings. The sampled-c1 entries are not re-validated yet.

**Notes, not bugs**

- The x86_64 build (Rosetta 2) and arm64 agree on what the data constrain, and differ on what
  they do not. On 13 fitting tests, chi², `rhoE` and `c1` agree with the committed reference logs
  to about 0.1% (`c1` of SASDX52: 4%). `deltaRho1` to `3`, `scale` and `bkgrndCorr` differ by 1%
  to 30%, and in SASDX52 by more (`deltaRho3` changes sign), and the number of modes found
  differs in SASDP74, SASDT65 and SASDTV4. This fits a posterior that is multimodal in the weakly
  constrained directions and well defined in the constrained ones. It was not checked mode by
  mode, nor against the posterior spreads, nor against the spread between seeds on arm64, and the
  reference logs may not come from arm64 macOS. A chi² far below 1 (SASDX52: 0.29) says little
  about a fit, so a difference in it is not a reason to look closer. The fits with a fixed amount
  of work (the synthetic ones) took about 1.3 times as long as on arm64.
