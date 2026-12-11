# dev

The developer tools of the repository: one Julia package, `Dev` (this folder: `Project.toml`, `src/`, `test/`), whose tools are run with the launcher `bysl.jl`. `bysl help` lists them with a line each.

```bash
julia --startup-file=no -O0 --compile=min dev/bysl.jl help      # any platform
dev/bysl.jl help                                                # Linux and macOS: the same, through the shebang
alias bysl='julia --startup-file=no -O0 --compile=min /path/to/BAYSOL/dev/bysl.jl'
```

The examples below use the alias, `bysl`.

```bash
bysl unit                                              # the whole Julia unit suite
bysl unit shannon wls                                  # only the test files whose name contains one of these words
bysl fits list                                         # the fitting tests and the tags each takes
bysl fits run                                          # every fitting test
bysl fits run SASDMJ9 SASDTK5                          # just these
bysl fits run SASDMJ9 --report                         # run it, then print its Results-table row
bysl fits run --no-fit --table                         # rewrite the Results table in fitting_tests/README.md from the run logs
bysl fits run SASDMJ9 --fixme                          # run it, then the sampler diagnostics
bysl fits run SASDMJ9 --bench                          # prints the benchmark plan; runs no benchmark
bysl fits run SASDMJ9 --bench --approved               # runs the benchmark (see below)
bysl fits diagnose --residuals                         # no fit named: every run of every fitting test
bysl fits diagnose SASDMJ9                             # every diagnostic part on this fit
bysl fits diagnose --chains --seeds 1,2,3 SASDMJ9      # only the chains, three RNG seeds
bysl fits diagnose --report --out /tmp/d `SASDTK5:fit3_model1`   # one part, written to /tmp/d/report.txt
bysl fits profile SASDMJ9                              # where the static build spends its time
bysl fits radius --out radius.txt                      # r0 of every fit against the reference tool's
bysl results table --update                            # regenerate the Results table in fitting_tests/README.md
bysl results table --check                             # exit 1 if that table is stale
bysl results compare v0.4.0                            # the working tree against a revision
bysl plots render test/fitting_tests --recursive       # render the figures' .tex files to PDF (--type svg|png|jpeg)
bysl plots fonts "TeX Gyre Pagella"                    # is a font available to LaTeX? prints true or false (--list: every font)
bysl vis --list                                        # the visual checks
bysl assets                                            # list the assets; bysl assets logo large shows one
bysl harvest                                           # regenerate the harvested files and constants
bysl harvest solutes --check                           # only compare the solute index with its sources
bysl extract components --check                        # is the bundled component table current?
bysl fmt                                               # format Julia, TypeScript and SCSS, re-wrap prose
bysl fmt --check --julia                               # only list the Julia files that are not formatted
bysl fmt --lines                                       # lines over 92 characters, tabs, TypeScript not indented in 4s
bysl test                                              # the dev tools' tests
bysl test fmt results                                  # only the test files with these words in their name
bysl docs                                              # build the documentation site (strict)
bysl precommit                                         # all pre-commit checks
bysl precommit --quick                                 # only the checks that take a second
bysl cache list                                        # what the tools' programs left in the cache
bysl fixtures list                                     # the archive sets, their archives, what is unpacked
bysl fixtures pack                                     # test/fixtures/experiments/<ID>/ -> <ID>.7z (all, or the IDs named)
bysl fixtures unpack SASDMJ9                           # the archive into the tmp folder (reused if complete)
bysl fixtures clean                                    # remove the unpacked copies (only the tool's own tmp folder)
bysl audit baysol                                      # the libraries a built bundle needs: bundle, system, relies, MISSING
bysl deps                                              # what a developer needs, what this machine has, how to install the rest
bysl deps --yes                                        # install the missing required items (no sudo, no prompts)
bysl deps --manager choco --install-manager            # prefer a package manager; get one when none is found
```

With no file names, the unit suite runs in `UNIT_JOBS` Julia processes at once (default 2; `UNIT_JOBS=1` is one process). The files are shared out by their measured times in `dev/scripts/unittests.jl`. A run that names files stays in one process. `bysl precommit` takes about 5.5 minutes with it.

Every tool prints its usage with `--help`. A tool with subcommands (`fits`, `harvest`, `results`, `plots`, `extract`) lists them; `bysl fits run --help` describes one. The tools that start long jobs (`fits run`, `fits diagnose`, `fits profile`, `fits radius`, `fits bench`, `precommit`) accept `--dry-run`, which prints the commands they would run and runs nothing. They also stop before running anything if a name you give does not exist.

## How the tools run

`bysl.jl` is a small client. The tools run in a **daemon**, a Julia process that stays alive with the tools compiled. The client needs only Julia. A command costs about 100 ms, not a Julia start and a compile.

**In short**

1. You type `bysl <command>`. The client sends the command to the daemon and prints what comes back (stdout, stderr, the exit status).
2. The first command of the day starts the daemon and waits until it answers. Every later command, from any shell, session or checkout, connects to the same daemon.
3. Many callers can talk to the daemon at the same time. What happens next depends on the kind of command:

| Kind | Commands | What the daemon does |
|---|---|---|
| Light | `fmt`, `harvest`, `results`, `deps`, `audit`, `cache`, `fixtures`, `extract`, `plots`, `help` | Runs it at once, inside the daemon. Light commands never wait for each other or for the lock. |
| Heavy | `fits`, `docs`, `unit`, `test`, `precommit`, `vis`, `assets`, `pkg`, `cleanroom`, `ci-run` | Runs it as a sub process, and **only one heavy command runs at a time**. The others wait in a first-in, first-out queue. |
| Per system | `gh-ci` | Not heavy and never queued. It takes the lock of each system it names (`linux-x64`, `windows-x64`, ...), all or none. A busy system **refuses the call at once** (status 3). Calls with other systems run at the same time. A system lock is free again when the jobs of that system end (the controller prints `released: <system>`). |

4. A heavy command that calls `bysl` again (`precommit` calls `test`) does not wait behind itself. It passes a token, `BYSL_LOCK_TOKEN`, and the nested call shares the lock of its parent.
5. `bysl daemon status` shows the running command and the queue. `bysl daemon cancel [N]` ends the running command, or the command at place N.

**Details**

The daemon listens on a Unix domain socket (Linux, macOS) or a named pipe (Windows) that only the user can reach. A command gets its own exit status, its stdout and stderr on separate streams, the working directory it was typed in, and from the environment its `PATH` (sent under the name `PATH` on Windows too) and the variables `BAYSOL_ROOT`, `JULIA`, `BIOME`, `NO_COLOR`, `BYSL_LOCK_TOKEN`, plus every variable whose name starts with `BAYSOL_`, `BYSL_`, `JULIA_` or `UV_`. A value with a newline is not sent.

- The daemon restarts by itself when a source file of the tools has changed, and stops after 8 hours without a command (`BYSL_IDLE=seconds` changes that, `0` means never). `bysl daemon start|stop|status|restart` manages it.
- **One daemon per user**, shared by every checkout and `git worktree`. It always starts from the main checkout, never from a linked worktree (a deleted worktree would take its code away). On Windows the client starts it through WMI (`Win32_Process.Create`), so it is not a child of the terminal, of an ssh session or of a Claude session: a daemon that stays a child loses its console when that session ends, and then every command it starts fails with status `0xC0000142`. On Linux and macOS it is started with `detach` (its own process group; not tested with a closed session). The client waits up to 5 minutes for a cold start (the first start compiles the tools).
- **Where a command runs.** A light command of the checkout the daemon was started from runs inside the daemon. A light command of another checkout runs as a sub process of the daemon with that checkout's own tools. `BYSL_DIRECT=1` runs a light command in a fresh Julia process instead; it never applies to a heavy command.
- **The environment of a command.** A sub process runs with the PATH and the variables that the client sent, not with those of the daemon: the daemon can start from another shell, and on Windows it starts with the machine PATH. So a tool that a setup action adds to the caller's PATH (on GitHub Actions, `setup-node` or `setup-uv`) is found.
- **The heavy-run lock** (`Jobs.HEAVY` lists the commands). The queue is plain first-in, first-out: no polling, no timer. The end of one command hands the lock to the next. A waiting client prints `bysl: waiting for ... (place N in the queue)`. A client that is interrupted (^c) takes its command with it, or leaves the queue. The daemon is neither stopped nor restarted while a command runs or waits. `bysl daemon status` lists the running command with the seconds since its last output (a hung command shows a growing number) and the waiting ones with their place. `bysl daemon cancel` ends the running command (its whole process tree) and frees the lock; `bysl daemon cancel N` takes the command at place N out of the queue. The command that was ended returns a non-zero status. The system locks of `bysl gh-ci` are not in the queue: `bysl daemon status` lists them as `gh-ci: linux-x64 (of <root>, N s)`. Each one ends when the jobs of its system end, or with the command.

- Julia comes from `JULIA` if that is set, otherwise from the `PATH`. `--threads N` (4, auto, 4,1; as `julia -t N`) sets the thread count of the Julia processes a tool starts; the default is one.
- The `-O0 --compile=min` flags of the launcher make Julia interpret the client script instead of compiling it, so a command starts faster.

**The cache.** The programs the tools start (the unit suite, the fits, the benchmark) keep their downloads and derived files in the structure cache, the folder the terminal interface and the launcher use: `BAYSOL_CACHE` if that is an absolute path, otherwise `_structures` in the caches folder (`Platform.cache_dir`: `baysol` in the cache home, `$XDG_CACHE_HOME` or `~/.cache`, `~/Library/Caches` on macOS; on Windows the sibling `%LOCALAPPDATA%\baysol-cache`, since `%LOCALAPPDATA%\baysol` is the projects folder), never a folder of the repository (the old `<repo>/_cache/` is no longer used and can be deleted). What a program creates there is recorded in `dev-cache-manifest.txt` beside the cache, and the daemon removes those files when it exits. Downloaded structures (`.pdb`, `.cif`, `.mmcif`, `.ent`), the component files under `components/` and everything that was in the cache before a program ran stay. `bysl cache list` shows what would go; `bysl cache clear` removes it at once.

## Files


| File or folder                                                                                                                    | What it is                                                                                                                                                                                                                                                       |
| ----------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `bysl.jl`                                                                                                                         | the launcher: client of the daemon, `daemon` management, `BYSL_DIRECT`                                                                                                                                                                                           |
| `Project.toml`, `Manifest.toml`                                                                                                   | the environment of the package `Dev`                                                                                                                                                                                                                             |
| `src/Dev.jl`                                                                                                                      | the registry of the tools and the dispatcher; `server.jl` is the daemon, `common.jl` the helpers every tool shares (the repository root, running programs, git, the fitting-test lookups, number formatting, the cache), `precompile.jl` the precompile workload |
| `src/harvest.jl`, `plots.jl`, `extract.jl`, `checks.jl`, `vis.jl`, `cache.jl`, `audit.jl`, `assets.jl`, `test.jl` | one file per tool (`bysl harvest`, `plots`, `extract`, `precommit` with `unit` and `docs`, `vis`, `cache`, `audit`, `assets`, `test`) |
| `src/pkg/`, `cleanroom/`, `deps/`, `fmt/`, `fits/`, `fixtures/`, `pmv/`, `results/` | the tools of several files: each folder has a root file of the same name (`pkg/pkg.jl`) that holds the module line, its imports and the list of `include`s, nothing else |
| `src/report.jl`                                                                                                                   | the readers of a fitting-test run: `parse_log` turns the sections of a run log (`<ID>.LOG`) into maps of numbers, `parse_report` reads the text reports (`res*.txt`) of older revisions; used by `results.jl`                                                    |
| `test/`                                                                                                                           | the tests of the tools (`runtests.jl`, `test-*.jl`, `helpers.jl`, `data/`) and their own `Project.toml`; run by `bysl test`                                                                                                                                      |
| `scripts/` | programs the tools start in a Julia process of their own (why, and which environment: `scripts/README.md`) |
| `src/fit-seed.jl`, `seed-diagnostics.jl`                                                                                          | the `Seed` a fitting test would sample, built without fitting, and the sampler diagnostics that run on any `Seed`; a unit test includes them (plain files, not part of the module `Dev`: `include`d by the scripts and the unit tests, which have BAYSOL)        |

No Julia file of `dev/` has more than 1000 lines (`bysl fmt --lines` checks it): a tool that
outgrows one file gets a folder as above, and so does its test (`test/pkg/test-pkg.jl`).

To add a tool, write a module with a `run(argv::Vector{String})::Int` and a `USAGE` text in `src/`, include it in `src/Dev.jl` and add it to `TASKS` there; a tool with subcommands nests one module per subcommand (see `harvest.jl`). A tool returns its exit status and never exits the process, since it may run in the daemon; `fail(who, message)` stops it with status 2 and a message. Add its tests to a `test/test-*.jl` file.

## Code conventions

- **Layout.** `bysl fmt` formats the Julia, TypeScript and SCSS files and wraps the prose of the READMEs and docstrings; code lines are at most 92 characters (`bysl fmt --lines` finds the others). Every text file is LF, in the repository and in every checkout: `.gitattributes` says `* text=auto eol=lf` (only `.cmd`, `.bat` and `.ps1` are CRLF), because the tools and the tests compare bytes.
- **The operating system is read in one place.** In Julia that is the root file `platform/`, the module `Platform` (see [the operating-system module](#The-operating-system-module) below); in TypeScript it is `tui/src/core/environment.ts`. The rule: no `Sys.iswindows`, `Sys.isapple`, `Sys.islinux`, `Sys.isunix` or `Sys.which`, and no `process.platform`, anywhere else. Code that works the same on every system is preferred; where it cannot, the switch goes through `Platform` (`Platform.iswindows()`, `Platform.exe`, `Platform.find_tool`, `Platform.cache_dir`, ...) or the `System` of `environment.ts`, so that it is found, tested (with a made-up system or environment) and changed in one file.
- **Numerical tests.** Numbers are compared to rounding or statistically, never bit for bit: see [the unit tests](../test/unit-tests/README.md).

## The operating-system module

`platform/` has no dependencies and is not a package of its own: each package that needs it includes it by its relative path (`src/BAYSOL.jl`, `dev/src/Dev.jl`, the setup wizard, `tui/julia`, `dev/bysl.jl`), which is why the module is `BAYSOL.Platform`, `Dev.Platform`, `SetupWizard.Platform` and so on, one copy in each. It holds the detection (`iswindows`, `ismacos`, `islinux`, `isunix`, `os`, `arch`, `describe`), the names (`exe`, `PATH_SEP`, `DIR_SEPARATORS`, `library_path_variable`, `shell`, `user_id`), the program lookup (`which`, which also sees the Windows app-execution aliases such as juliaup's `julia.exe` and the `npm.cmd` beside the extensionless `npm`; `tool_dirs` and `find_tool`, which look on the `PATH` first and then in the folders where the installers put 7-Zip and LLVM) and the folders: `data_home`, `cache_home`, `config_home`, `runtime_home`, the one cache layout, `cache_dir`, `default_cache`, `default_structure_cache`, `structure_cache`, `within`, and the temporary root, `tmp_dir` and `tmp_process_dir`. The reference of every function is the [Platform API page](@ref BAYSOL.Platform); the TypeScript twin is described in the internals of the terminal interface (`tui/INTERNALS.md`).

**The cache layout** is one default for the whole project. `Platform.cache_dir()` is `baysol` in the cache home (`$XDG_CACHE_HOME` or `~/.cache`; `~/Library/Caches`; on Windows `%LOCALAPPDATA%\baysol-cache`, a sibling of the projects folder `%LOCALAPPDATA%\baysol`, since Windows has one folder for data and caches). Under it, `_structures` is THE cache: `structureCache` in `install.json`, what the launcher exports as `BAYSOL_CACHE` and what the fit reads. It holds only what must last (structures, the font list, the native files of the app), never a temporary file, and only the setup wizard clears it (Clear cache, Uninstall). `install.json` has no `cache` field any more (an old file that still has one is read, the field ignored and not written back). `_cache` beside it, `Platform.default_cache()`, is for the developer tools only: the fixtures unpack to `_cache/fixtures/<set>`. The old `<repo>/_cache/` folder is not used any more (it can still exist, and is ignored by git).

**Temporary files** have one root too: `Platform.tmp_dir()`, `baysol` in the temporary folder of the system, with one folder per process, `Platform.tmp_process_dir()` (`<tmp>/baysol/<pid>/<purpose>/`). The terminal interface makes all of its scratch folders there (`tui/src/core/scratch.ts` is the only code that does) and removes its own on exit; see its internals page.

## bysl fmt

```
bysl fmt [--julia|--ts|--scss] [PATH ...]          # format and re-wrap (rewrite the files)
bysl fmt --check [--julia|--ts|--scss] [PATH ...]  # only list what is not formatted
bysl fmt --lines [PATH ...]                        # report lines over 92 characters, tabs, skewed TypeScript indentation
```

The code rule of the repository is **at most 92 characters per line** in code files (`.jl`, `.ts`, `.tsx`, `.mts`, `.cts`, `.scss`, `.yml`; not Markdown or data). `bysl fmt`:

- formats the Julia files with [JuliaFormatter.jl](https://github.com/domluna/JuliaFormatter.jl) (settings in `.JuliaFormatter.toml`, environment `test/format`) and the SCSS files with its own indentation rules (4 spaces a level);
- trims the trailing white space of TypeScript files and gives them one final newline, then runs [Biome](https://biomejs.dev) on them for the lint only (`biome check`, with `--write` for its safe fixes; settings in `biome.json` at the repository root, where Biome's formatter is off so the author's own layout and alignment stay). The 92-column limit is `bysl fmt --lines`. Biome comes from `BIOME`, `node_modules/.bin/biome` in the root or a folder below it, or the `PATH`; TypeScript files without one are a failure (`npm install --save-dev @biomejs/biome`). With no TypeScript file Biome is not called;
- re-wraps comments and docstrings: every comment block and docstring paragraph that contains a line over the limit is filled again, balanced; a block that fits is left alone, so a second run changes nothing. Plain triple-quoted strings (such as the usage texts) are not docstrings and are left alone;
- gives every code file its license header, `SPDX-License-Identifier: LGPL-3.0-or-later` in the file's comment syntax (the second line after a shebang);
- checks the names (kebab-case files, camelCase and UPPER_CASE identifiers) in `src`, `dev`, `test`, `tui` and, since 2026-11-23, `setup-wizard/` (its entry file is `src/setup-wizard.jl`, the module keeps the name `SetupWizard`; likewise `tui/julia/src/baysol-run.jl` holds `BAYSOLRun`; the `entryfile` of the `Project.toml` names the file);
- checks the release name in `Project.toml` (at most 35 characters) and the names of the constants of every `src/*/Params.jl` (at most 23 characters); both are hard caps, since a longer name is hard to read.

`--check` lists the files that the formatters or the re-wrapping would change, without touching anything. Long string literals and symbols are split by hand. `bysl fmt --lines` also fails on TypeScript indented by anything but a multiple of 4 spaces. A continuation line (a ternary arm, a wrapped argument) goes one whole level deeper, never half a level. Doc-comment lines and template literals are exempt. The check reports every line still over the limit and every tab, and precommit refuses the commit while there is one.

## bysl harvest

```
bysl harvest [defaults|solutes|residues|pmv-mean] [--check]
```

Keeps the generated files and constants in step with their sources. With no name all four run. `--check` changes nothing and exits 1 when something is out of date. `bysl precommit` runs the first form, so the files it changes belong in the commit. The harvested files are JSON.

- **`defaults`** writes `tui/assets/data/default_settings.json` (every setting: its default, type, limits and, where they apply, its choices, shape and part names, in the order of the `SETTING_NAMES` of the `params.jl` files) and `setting_relations.json` (the rules that tie settings together). It runs `dev/scripts/harvest-defaults.jl` in the root project, since it reads the constants of the package. A table that names a setting `SETTING_NAMES` does not list, or a tuple with the wrong number of part names, is an error.
- **`solutes`** writes `tui/assets/data/solute_index.json`: every name a user may type for a solute, to its canonical target (the lower-case IUPAC name of a non-biological solute, the grade of a polymer, the id of a polymer family), from the alias and value tables of `src/bulk-electron-density` and `tui/resources/polymer_families.json`. A polymer's `basis` says what its molarity is per where that is not the moles of chains.
- **`residues`** writes `tui/assets/data/residues.json` from `src/molecular-structure/components.tsv` (three objects, name to letter: `protein` has every peptide-linking component with its one-letter code, the one of the parent for a modified residue, its own for the 22 standard ones, `X` when there is no single standard parent; `dna` and `rna` have every linking component of that class with its base, `N` when the table names none). The terminal interface reads it to turn the residue names of a structure file into a sequence. No cut was needed: the file has about 2,650 entries (37 KB).
- **`pmv-mean`** rewrites the literal of `NONBIO_MEAN_UNCERTAINTY` in `src/bulk-electron-density/bulk-electron-density.jl` to the mean of the stated uncertainties of `nonbiological.json`, rounded to six decimals.

## bysl results

```
bysl results table [--update|--check|--tsv FILE] [ID ...]
bysl results compare [REV ...] [--no-tree] [--csv FILE] [--csv-all FILE]
bysl results compare --bench [OLD.json] NEW.json
```

- **`table`** generates the Results table of `test/fitting_tests/README.md` from the run logs `test/fitting_tests/*/<ID>.LOG`: `--update` rewrites it in place, `--check` exits 1 if it is stale (it compares cell by cell, so padding does not matter), `--tsv FILE` writes every quantity read from the logs, one row per run.
- **`compare`** compares fitting-test results (the run logs) between git revisions and the working tree, which is the column that is judged. With no revision the comparison is with the latest release (the newest tag that starts with `v` and a digit). It prints the time of every stage, the χ² spread and the parameter distributions, the sampler health, the MAP search, the problem sizes, the posterior widths and the worst fits. A key a log does not carry (the dropped chains of an older format, say) shows `-`. `--bench` instead compares the JSON results of `bysl fits bench`: the last file is the one judged, and with a single file it is compared with the newest baseline of the latest release in `test/baselines/`.

## bysl fixtures

```
bysl fixtures list [--set NAME | --root DIR] [--tmp DIR]
bysl fixtures pack [NAME ...] [--set NAME | --root DIR] [--force] [--flat]
bysl fixtures unpack NAME ... [--set NAME | --root DIR] [--tmp DIR]
bysl fixtures clean [--set NAME | --root DIR] [--tmp DIR]
```

The experiment fixtures (`test/fixtures/experiments/<ID>/`) are kept as one archive per entry, `<ID>.7z` next to the folder: 7z, LZMA2, `-mx=9`, solid, 64 MiB dictionary, every entry path starting with `<ID>/` (so `7z x -o<tmp> <ID>.7z` yields `<tmp>/<ID>/`). The 122 entries of 2026-11-18 take 15.7 MB instead of 126 MB.

- **`pack`** writes the archive under a temporary name, checks it with `7z t` and against the folder's file list, and moves it into place; an archive newer than every file of its folder is skipped unless `--force`. Afterwards the plain folder is removed, but only once the archive has been extracted into a scratch folder and found identical to it byte for byte (a mismatch keeps the folder and fails); `--keep-source` keeps the folder. So a new entry is built as a plain folder, packed, and leaves only its `.7z`.
- **`unpack`** extracts into the tmp root, `$BAYSOL_FIXTURES` if set, else `fixtures/experiments` in the fixtures cache (`Platform.default_cache()`, i.e. `_cache` beside `_structures`; outside the repository). A copy is complete when its `<ID>.stamp` (archive size and mtime) matches, and is then reused. The extraction goes into a private folder and is moved into place, so an interrupted run leaves no half folder that looks complete.
- **`clean`** removes only what the tool put in its own tmp root (unpacked folders, stamps, partial folders, the `.baysol-fixtures` marker) and refuses a folder without the marker; a folder that is not empty and was not made by the tool is never used as a tmp root.
- **`fits run`** unpacks the fixtures of each fit BEFORE the fit's process (and clock) starts, exports `BAYSOL_FIXTURES` to it, and removes the copy afterwards, whether the fit succeeded or not, unless `--keep-fixtures`; a copy that was already there (an explicit `unpack`) is left. `fits diagnose` and `fits export` unpack on demand the same way. An entry with a stale archive (a file of the folder is newer) is read from its plain folder, and one without an archive too, until the owner removes the folders.

**Archive sets.** The tool is generic: an archive set is a root folder holding one `<name>.7z` per item (the item's folder `<name>/` inside, or with `pack --flat` the item's files at the top level; `unpack` detects either layout and always yields `<tmp root>/<name>/`). Registered sets (`SETS` in `fixture-store.jl`): `experiments` (`test/fixtures/experiments`, the default) and `synthetic` (`test/fixtures/synthetic`, no archives yet). `--set NAME` picks one, `--root DIR` any other directory (its set name is the folder name); `list` shows packed, stale and unpacked counts per set, and one line per item with `--set`/`--root`. `test/fixtures/molecules` holds loose files, not one folder per item, so it is not a set. The tmp root of a set is `$BAYSOL_FIXTURES` for `experiments` (kept for the fitting scripts), else `$BAYSOL_FIXTURES_<SET>` (upper case, other characters `_`), else `<cache>/fixtures/<set>` (`<cache>` = `Platform.default_cache()`); `--tmp DIR` overrides it. The marker-file safety is the same for every set. `fits run` handles `SYN-*` entries with the `synthetic` set (`$BAYSOL_FIXTURES_SYNTHETIC`, `--keep-fixtures` applies); the synthetic scripts still read `test/fixtures/synthetic/<ID>` by a fixed path, so they need the plain folder until they are switched to an env-aware lookup.

The scripts find their fixtures with `fixtureDir("<ID>")` of `test/fitting_tests/common.jl`: `$BAYSOL_FIXTURES/<ID>` if it exists, else the plain folder, else an error that names `bysl fixtures unpack`. The code is `src/fixture-store.jl` (a plain file, also included by `fit-seed.jl`) and `src/fixtures.jl`; tests in `test/test-fixtures.jl`.

## bysl fits

```
bysl fits list
bysl fits run [ID ...] [--no-fit] [--bench] [--approved] [--report] [--table] [--fixme] [--keep-fixtures] [--trace-compile DIR] [--scratch DIR] [--threads N] [--dry-run]
bysl fits diagnose [--report] [--residuals] [--chains] [options] [ID[:tag] ...]
bysl fits export [ID ...] [--all] [--out DIR] [--dry-run]
bysl fits units [ID ...]                                  # q-unit guard: each script converts nm⁻¹ data (footer or .dat/.fit q-max ratio), nothing else
bysl fits profile ID[:tag] [ID[:tag] ...] [--delay SECONDS] [--nuts] [--dry-run]
bysl fits radius [ID[:tag] ...] --out FILE [--dry-run]
bysl fits bench --approved [--state cold|warm] [--out FILE.json] ID[:tag] ...
```

- **`list`** prints every fitting test with the tags it takes (`fit2_model1 ...`, or `(single run, no tag)`).
- **`run`**: `ID ...` are folders of `test/fitting_tests/` (`SASDMJ9`, `SASDTK5`, ...). If one does not exist, nothing runs and the available folders are listed. With none given, every fitting test runs. Each fit is its script run with the `test/fitting_tests` environment; it rewrites its workbook, its figures and its section of the folder's run log (`<ID>.LOG`).
  - **`--no-fit`** skips the fits themselves, for when only a later step is wanted.
  - The steps run in a fixed order: the fits, then `--bench`, then `--report`, then `--table`, then `--fixme`. A failing step does not stop the later ones; the exit status is 1 if any failed.
  - **`--bench`** also runs the cold / steady-state benchmark on the selected fits, one `ID[:tag]` per run of each script. **Without `--approved` this only prints the benchmark's plan and runs nothing.** **`--approved`** is passed to the benchmark. Benchmark timings are only meaningful on a quiet machine, so a benchmark runs only after the repository owner has approved that run. `--approved` without `--bench` is an error.
  - **`--report`** prints the Results-table rows of the selected fits, from the run logs the fits just wrote. **`--table`** rewrites the Results table in `fitting_tests/README.md` from every run log, whatever IDs are named.
  - **`--trace-compile DIR`** runs each fit with Julia's `--trace-compile=DIR/<ID>.jl` (one file per fit; the flag truncates its file at the start of a process): the file lists the methods the fit's process had to compile at run time, that is, what a precompile workload has not covered.
  - **`--scratch DIR`** runs a copy of each entry under `DIR` (`mirror_entry` in `fits.jl`: the script, `common.jl` and a link to `test/fixtures` in the layout the scripts expect), so the fit's workbook, run log and plots land in `DIR`, and the repository's tracked LOGs, workbooks and plots are not touched. `bysl pkg` uses it for every fit of its trace stage.
  - **`--fixme`** runs the sampler diagnostics (`bysl fits diagnose --report`) on every run of the selected fits: MAP starts, Hessian, step size and tree depth, gradient error, modes. Use it when a fit looks wrong.
- **`diagnose`** runs the diagnostic parts described under "Sampler Diagnostics" below, on fits that already exist, without rerunning their fits or reports.
- **`export`** turns finished fitting tests into projects of the terminal interface, so nothing is typed in by hand: `projects/<ID>/` with `data.tsv` (q in Å⁻¹, from the workbook's `data` sheet), `data.json`, `buffer.json` (the script's `SOLUTES`, the pH, σ, temperature of the folder LOG), `settings.json` (`{}`), `models/` (the fixtures' structures) and one packed run `runs/<stamp>.7z` (`run.json`, `run.LOG`, per model the workbook, its LOG section and the `.tex` figures). Name the IDs or give `--all`; `--out DIR` writes into another projects folder (default: the BAYSOL data folder, `$BAYSOL_HOME` or `$XDG_DATA_HOME/baysol`); `--dry-run` writes nothing. A project that exists is left alone (reported), an entry whose workbook, solutes or structure cannot be read is skipped with the reason and sets exit status 1. The run has no terminal-plot tabs (those exist only on a screen); rerun the model in the TUI for them. Which script a folder has: `<ID>.jl`, else its single `*.jl` (`SASDC57_fit2.jl`); the solutes block may be `SOLUTES` or `SOLUTES_FIT<n>`. `--all` skips folders without a script. A script that builds `SOLUTES` with an `if` (SASDVN2, `:paper`/`:sasbdb`) is skipped with that message: its buffer is typed in the terminal interface. Checked 2026-11-20 on all folders: 296 written, 3 existed, 1 skipped, and the terminal interface lists and reads every project; a real run of an exported SASDMJ9 finished. The sampler keywords of the script's `runModel` call (`δ`, `retryNAdapt`, `retryNDraws`, `chainStartRadii`, `ladder`) become the project's `settings.json`, and the run keeps its own copy of `settings.json`, `buffer.json`, `data.tsv` and `data.json`, so the logs menu's restore options work on it. The curves a script gave to `results` as references (the workbook's `ref_<name>` sheets) are packed as `reference-fit.7z`, with `model-references.json` naming each model's curve and its `{software, refChi2}` from the LOG row `refChi2` (`CRYSOL 1.523`); one model gives the entry `*`, several give one entry per model stem.

  **Parser of a script's `runModel` keywords (`script_overrides`).** The source of truth for what a keyword is: `SETTING_KEYWORDS` in `src/pipeline/settings.jl` (every setting is a keyword of `seedModel`/`runModel`/`results`). The export reads only the keywords in `_SCRIPT_KEYWORDS` (`fits-export.jl`): `δ` (`TARGET_ACCEPT`), `retryNAdapt`, `retryNDraws`, `chainStartRadii`, and `ladder` (one rung per class, `(name = "...", overrides = (SETTING = value,))`; other classes keep the default ladder). Any other keyword is an ERROR (an override is never dropped silently). To wire in or fix a fit's overrides: put them as keywords of the one `runModel(` call of the script, add a new keyword to `_SCRIPT_KEYWORDS` mapping it to its setting name, and add a case to `dev/test/test-export.jl`; a project already exported must be removed by the owner and exported again.
- **`profile`** builds the `Seed` of each fitting test twice in one process (the first call warms the compiler) and profiles the second with Julia's sampling profiler: the stage timings of that build (each static stage with its note, e.g. `[cache hit]` or the residue counts of the nucleotide stages; see "Reports" below) and the samples by function, charged to the innermost BAYSOL function (its own code plus the libraries it calls) and inclusive. The profiler slows the code by a factor of several, so read the proportions, not the seconds. It is how the time in `forwardCache` was found; use `bysl fits bench --approved` or the reports to measure a change.
- **`radius`** writes a text table of the excluded-volume radius r₀ of each fit, BAYSOL's against the reference tool's, to the file named by `--out` (required; an existing file of that name is replaced). With no `ID[:tag]` it covers every folder that has a LOG, else only those runs (`ID` takes all its LOG sections). One box-drawn row per run: the run label, `rM` (the mean atomic radius of the hydrogenated structure, `seed.fw.rM`), BAYSOL's MAP `c1` (the LOG row), BAYSOL's `r₀ = c1·rM`, the reference tool (the first word of the LOG's `refChi2` row) and its own fitted `r₀` (CRYSOL's `Ra` in the `.fit` header; CRYSOL's `Ra` and BAYSOL's r₀ are the same quantity, so both columns are named r₀). A reference r₀ of exactly 1.4 or 1.8 is marked `(at CRYSOL's lower limit)` / `(at CRYSOL's upper limit)`: the limits are inferred from a pile-up of 152 of 193 reference fits at those two values, not documented. A run whose `.fit` header has no `Ra:` (another tool's) is dropped: it has no row, and one summary line (`dropped N runs without a reference r₀ ...`) on stderr and in the file's trailing block says how many. A run whose LOG has no `c1` (a failed run) or whose seed cannot be built is skipped; the skipped runs and the reasons are printed on stderr and form a `skipped:` block of the file. rM needs BAYSOL, so the tool starts one Julia process in `test/fitting_tests` (`scripts/radius.jl`, no fit) that works in two phases. First it reads only the `.fit` header of each run (no structure work; runs without `Ra:` or without a `c1` stop there). Then it builds the `Seed` of the surviving runs. BAYSOL caches hydrogenated structures (`<stem>_pH<pH>_<ff>_<method>.pdb` in the structure cache), so a cached one is reused; the child compares the cache listing before and after each run and the tool prints `N cached, M hydrogenated` on stderr. `--dry-run` prints the child's command and runs nothing. The table builder (`format_radius_table`) is pure and tested without BAYSOL (`test/test-radius.jl`).
- **`bench`** is the cold / steady-state benchmark driver (protocol below): a throwaway depot and repository copy, one `child.jl` process per fit, one JSON result.

## bysl vis

```
bysl vis [NAME ...] [--list] [--dry-run]
```

- **`NAME ...`** are the visual checks (see `--list`): `plastic_2d`, `plastic_3d`, `sasa_hydro` and `sasaHydroReport`. An unknown name stops the run before anything starts. With none given, every check runs, one after the other.
- Each check is one call in a fresh Julia process in `test/visualize`'s own environment. Everything but `sasaHydroReport` opens a window, so it needs a display; `sasaHydroReport` prints numbers only.

## bysl assets

```
bysl assets [NAME ...] [--all] [--dry-run]
```

Lists the assets, or shows one in the terminal. It needs no window, and each file is read again at every run, so an edit shows at the next one.

- **No argument** lists every asset by name with its folder: `wizard-logo` (`setup-wizard/assets/wizard-logo.txt`) and the text files of `tui/assets` (`logo-large`, `logo-small-blocky`, the menu options, the menu arrows).
- **`NAME`** shows one asset: the file name without `.txt`. The words may be separated by spaces: `bysl assets logo small blocky`, `bysl assets logo large`, `bysl assets wizard logo`.
- **`--all`** shows every asset.
- The wizard icon is drawn as the wizard draws it, in colour and plain. In `wizard-logo.txt` a line is a pixel row and its words are the pixels. A pixel is a colour name (`red`, `light_blue`, `gray`: those of Julia's `printstyled`), a number 0 to 255 (xterm), or hex (`#rrggbb`, `#rgb`). A `.` is an empty pixel, so the shape need not be a rectangle. The wizard reads the file when it is compiled.

## bysl unit, bysl test

`bysl unit` runs every `../test/unit-tests/units/test-*.jl` (or, given words, the files whose name contains one of them; a word that matches no file is an error); a new test file is picked up by creating it there. Each file is also runnable on its own (`julia --project=test test/unit-tests/units/test-sampler.jl`).

`bysl test` runs the tests of the dev tools, `test/test-*.jl` and `test/<name>/test-<name>.jl` in this folder, in their own environment (`test/Project.toml`, which has the package `Dev` as a path dependency). They cover the helpers, the formatter and its rules, the harvesters, the readers of the run logs and what is built on them, the extractors, the cache and the command lines of the tools. They run no fit and no benchmark (`fits bench` is tested only without `--approved`, on a sandbox). Given words, only the test files whose name contains one of them run (`bysl test fmt results`); the exit status is 1 if a test fails.

## bysl extract

```
bysl extract formfactor xraydb.sqlite src/scattering/form_factors.sqlite3
bysl extract components [--check|--update] [SOURCE [OUT]] [--val-inference]
bysl extract pmv SUBCOMMAND [args]        # run | batch | fit | holdout | estimate | row
```

Offline tools that regenerate the data bundled with the package; neither runs at run time, and the results are checked in.

**`formfactor`** rebuilds `src/scattering/form_factors.sqlite3` from xraydb's `xraydb.sqlite` (Waasmaier-Kirfel f0, Chantler f1/f2, and deuterium as a copy of hydrogen). It runs `dev/scripts/extract-formfactor.jl` in the root project, which needs SQLite.jl. The database is built in a temporary file next to the destination and renamed over it when it is complete.

**`components`**: `src/molecular-structure/components.tsv` is the built-in lookup of the component dictionary, so that a residue name is classified without a network. The tool regenerates it from the wwPDB file `components.cif.gz` (default `https://files.wwpdb.org/pub/pdb/data/monomers/components.cif.gz`, or a local copy or other URL given as the first argument), reading the gzip as a stream. The file starts with `#` lines (source URL, the file's Last-Modified, the fetch date, `# rows: N`, the column names), then one row per component sorted by id, tab separated:


| Column                | Content                                                                                                                                                            |
| ----------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `id`                  | `_chem_comp.id`                                                                                                                                                    |
| `class`               | `dna` or `rna` when the type contains the word DNA or RNA (so `l-dna linking`, `l-rna linking` and the 3'/5' terminus types are nucleic acids), else `other`       |
| `type`                | `_chem_comp.type`, lower-cased (`non-polymer`, `l-peptide linking`, `dna linking`, ...)                                                                            |
| `parent`              | `_chem_comp.mon_nstd_parent_comp_id` (the standard residue a modified one derives from), `-` when there is none                                                    |
| `formula`             | `_chem_comp.formula` without its quotes (`C2 H4 O3`)                                                                                                               |
| `base`, `base_source` | the natural base (`A`, `C`, `G`, `U`, `T`, `-` when none) of a `dna` or `rna` component and where it comes from: `parent`, `self`, `letter`, `ring`, `name` or `-` |

**How `base` is inferred.** Offline, never at runtime. The signals, in order: the declared parent, the standard residues, the one-letter code, the ring chemistry, the name; when two signals that found a base disagree the result is `-` (no guess). The ring signal reads the bond graph of the heavy atoms by position: it finds the furanose ring (one O, four C), the glycosidic nitrogen on the carbon next to the ring O, prunes the base ring system and numbers it from that nitrogen. Pyrimidine: an amine on C4 and an oxygen on C2 is `C` (an amine only at C5 is not); oxygens on C2 and C4 are a uracil or a thymine, which the ring cannot tell apart (see below), so alone it gives `-` and agrees with a letter or name that says U or T. Purine: an amine on C6 with no amine or oxygen on C2 is `A`; an oxygen on C6 with an amine on C2 is `G`; inosine-like (C6 oxygen, no C2 amine), isoguanine-like and diaminopurine bases are `-`. Abasic sugars, C-nucleosides, dyes and anything without a recognisable base ring are `-`.

`--val-inference` applies the letter, ring and name signals blind to the nucleic components that declare a parent and compares with the base that parent leads to: per signal the coverage and precision, and the confusion counts. On the 2026-10-10 dictionary (562 components): letter 432 found, 100 % correct; ring 250 found, 99.2 % correct; name 404 found, 97.8 % correct; all together 512 found, 99.4 % correct. The ring signal does not decide U against T because the dictionary's parents do not follow the C5 methyl (5-methyluridines have parent `U` in 10 RNA components and `T` in 15; 5-substituted thymidines with another group on C5 have parent `DT`): taking methyl as T and the rest as U was right only 87 % of the time. That validation set is biased toward components whose letter and name were filled in with their parent; on the components without a parent the letter signal finds far fewer.

A missing field reads as `?`, and a tab inside a value becomes a space. `--check` compares the data only (the dates come from the checked-in header), so a newer dictionary shows as a diff of rows. `--update` writes today's date as the fetch date and the download's `Last-Modified` as the source date.

```bash
bysl extract components --check    # download the dictionary, compare with the table; exit 1 if stale
bysl extract components --update   # ... and rewrite src/molecular-structure/components.tsv
bysl extract components components.cif.gz --check   # from a local copy
bysl extract components --val-inference             # precision of the base inference (no table written)
```

## bysl plots

```
bysl plots render DIR [--recursive] [--type pdf|svg|png|jpeg]
bysl plots fonts NAME [NAME ...]
bysl plots fonts --list
```

**`render`** renders the `.tex` figures that `results` writes. `DIR` is the folder with the files; `--recursive` also takes its subfolders. Each file is compiled with `lualatex` (or `xelatex`) in its own folder, with `-interaction=nonstopmode -halt-on-error`, and its `.aux` and `.log` are removed afterwards; a file that fails keeps its `.log` and the others still run. The default `--type pdf` needs only the engine; `svg`, `png` and `jpeg` convert the PDF with poppler's `pdftocairo` and remove it. Output files sit next to their `.tex`. The exit status is 1 if any file failed or no engine is installed. SVG is about four to five times the size of the PDF and its text is outlines, not text, so it is for web pages and slides.

**`fonts`** asks the TeX Live installation whether a font can be used for the figures. For each `NAME` (a `fontspec` name such as `TeX Gyre Pagella` or `Latin Modern Math`; case and spaces do not matter) it prints `NAME: true` or `NAME: false`, and the exit status is 1 if any is `false`. Any font that says `true` is a valid `font` of `results`, as the text font, or as the second entry of a `("Text font", "Math font")` pair. `--list` prints every installed font family (from `fc-list`, or from LuaLaTeX's index where there is none), the math fonts first. The check is `luaotfload-tool --find`, which comes with TeX Live, and it does not rebuild the font database: a font installed since the database was last built needs `luaotfload-tool --update` first. Without `luaotfload-tool` the tool stops with a message, since nothing can be said about a font. `BAYSOL.fontAvailable("NAME")` is the same question from Julia.

## bysl pkg

```
bysl pkg [--out DIR] [--work DIR] [--workload DIR] [--stage NAME] [--resume] [--keep-work] [--defer-cleanroom] [--dry-run]
bysl pkg size DIR [--archive FILE] [--dry-run]
bysl pkg log [NAME...] [--steps]
```

Builds the packaged app for this system: ONE archive per system; nothing is packed (the executables are the ones the stages built):

- Linux `baysol-<semver>-linux-<arch>.run`: a self-extracting file. It starts with a POSIX `sh` header (`LINUX_RUN_HEADER`), then a gzip-compressed tar archive of `baysol/` (`gzip -1`: the image is compressed already, so the gzip layer only adds the CRC32 and length check that makes a damaged download fail the unpack): the SquashFS image `baysol.sqsh` of the bundle, `squashfuse` and the launcher (see below).
  - `sh FILE [--keep] [--no-setup] [DIR]` unpacks `baysol` into DIR. It runs `DIR/baysol/baysol setup --installer` as a foreground child in the terminal it has, and waits for it. It deletes the file only when tar succeeded and the child exited 0 (setup accepted). With `--no-setup` it deletes at once. It never deletes with `--keep`.
  - The statuses 23 (cancelled), 22, 130, 1, a crash, a signal and a closed terminal keep the file. Nothing is ordered by a timer or scheduler.
  - A DIR that already holds `baysol` exits with status 4 before anything is unpacked (the file is kept, the folder left alone), as on Windows.
  - By hand: `tail -c +N FILE | tar -x`, with N from `--help`.
  - Started without a terminal in a graphical session (a double-click, which needs the executable permission once), it relaunches itself in the default terminal. It tries `$TERMINAL`, `xdg-terminal-exec`, `x-terminal-emulator`, then `gio launch` of a temporary `.desktop` file (there is no list of terminal emulators). `BAYSOL_IN_TERMINAL=1` is the loop guard. `BAYSOL_RUN_WAIT=1` makes the window wait for Enter.
  - No mechanism: the file stays, exit 1, and one line goes to `~/baysol-install.log`.
  - The build smoke check sets `BAYSOL_IN_TERMINAL`. The check runs the `.run` from a scratch copy with `--no-setup` (a build never opens a wizard). It asserts exit 0, that the copy is gone, and that `--keep` keeps it.
  - The tests run a fake `baysol` (a Julia script behind an `sh` stub) for each exit status.
- macOS `baysol-<semver>-macos-<arch>.dmg` (an LZMA-compressed disk image from `hdiutil create -format ULMO`, macOS 10.15 and later: the user copies `baysol` out of the mounted image and does not run from it; `Install BAYSOL.command` copies it, runs `BAYSOL.command setup --installer` as a child (`--no-setup` skips it) and starts the detached eject-and-delete job, which waits until the script has exited, only after the child exited 0 and never with `--keep`). An existing `baysol` folder in the destination exits the script with status 4 before anything is written (the image stays).
- Windows ONLY an NSIS installer `baysol-<semver>-windows-<arch>.exe` (solid LZMA, 64 MB dictionary, no zip and no fallback; after the files are installed it compresses them in place with `compact.exe /C /EXE:LZX`; built by `makensis`, which `BAYSOL_MAKENSIS` names, else it is on the PATH or in `Program Files\NSIS`, else the pinned NSIS 3.13 is downloaded once into the tool cache (`PkgTool.nsis_store`), its SHA-256 checked before anything in it runs (`ensure_makensis` in `dev/src/pkg/nsis.jl`; a wrong sum or no network fails the preflight); the script is generated from Julia, `NSIS_TEMPLATE` in `dev/src/pkg/`). The installer creates `baysol` in the folder of the `.exe` (directory page; `/S /D=C:\path` is silent into another folder; `/D=` must be last and unquoted) and, after the files are installed, unless `/S` or `/NOSETUP` (any position), runs `<dir>\baysol\bin\baysol.exe setup --installer` with `ExecWait` (a console window of its own) and deletes itself without asking only when it exited 0 (23, 22, 130, 1, a crash and a program that cannot start keep it); the delete is a hidden `cmd` that retries `del /F /Q` on the installer up to 60 times, 1 s apart, until the file is gone (the file lock orders it, the second is the retry pace), under `/S` after the install as before; the finish page has no checkbox; `--keep` or `/KEEP`, in any position, never deletes; a failure (also an unusable `/D=` folder) exits with status 2 and keeps it. BAYSOL needs an NTFS volume: the directory page does not accept another one (a message says why), a silent install into one exits with status 3 before anything is made. A folder that already holds `baysol` is never installed into: the directory page does not accept it (a message says why), and a silent install into one exits with status 4 before anything is written or deleted (the earlier install is left alone; uninstall it with its setup wizard first). A silent install into a volume with less free space than the unpacked folder plus 64 MiB (`INSTALL_MARGIN_MIB`) exits with status 5 before anything is written or deleted, and prints on standard output how much is needed and how much is free (`WriteStdout`: ANSI text through `WideCharToMultiByte` and `WriteFile`). The room is `install_room_mib`; `FreeRoom` reads the free space with `GetDiskFreeSpaceExW` and `System::Int64Op`. The directory page's Next shows how much is needed and how much is free in a message box and does not go on. A `compact.exe` that cannot run or exits non-zero exits with status 3 after removing the `baysol` folder this run made (the installer is kept; BAYSOL is never left uncompressed). After `compact.exe` the installer measures the folder (`GetSize`, and `GetCompressedFileSizeW` per file through `Locate`; a file that cannot be measured counts at its logical size) and writes `baysol\desktop.ini` (`[.ShellClassInfo]`, `InfoTip=` with the size on disk and Explorer's Size), then marks the file hidden+system and the folder read-only+system (`NSIS_MEASURE`, `NSIS_MEASURE_FN`); the setup wizard prints both sizes after the install (`folderSizes`, Windows only), and its uninstall clears the folder's read-only bit before it removes the folder. No uninstaller program or shortcut. The one other registry write is the per-user uninstall entry `HKCU\Software\Microsoft\Windows\CurrentVersion\Uninstall\BAYSOL` (`uninstall_key`, the name is `Platform.UNINSTALL_KEY_NAME`): written after the measure and before the setup runs (so a wizard uninstall finds it), with `DisplayName`, `DisplayVersion`, `Publisher`, `InstallLocation`, `DisplayIcon` (`baysol.ico`), `UninstallString` (`baysol.exe setup`, the wizard's uninstall), `NoModify` and `NoRepair` = 1, and `EstimatedSize` = the size on disk in KiB, written only when every file was measured (else it is deleted). The wizard's `uninstall` removes it when it leads to the app's folder. The build's smoke runs copies of it silently from another working directory into folders with spaces, compares the installed files and sizes with the bundle (the root `desktop.ini` aside, which must carry `InfoTip=` and the attributes: `folder_tip_problems`), checks the uninstall entry (`uninstall_entry_problems`), and puts the machine's entry back afterwards (`keep_uninstall_entry`); it checks `/NOSETUP` and the delete and `--keep`; the tests check the script text and order (files, wizard, delete only on 0) and run the delete helper for real on Windows against a locked file; the wizard path itself is not run (no GUI automation).

These apply to every build. The download format does not change the size of the installed folder, which holds the three executables, the runtime and one icon file. A build is heavy (about 11 GB of memory in the image build), so it runs only with the owner's go-ahead, one heavy job at a time. `--dry-run` prints the plan and the preflight and builds nothing.

- **Icon:** on macOS the hand-made `icons/icon.icns` is shipped verbatim as `baysol.icns` (`pack_icon`; `check_icns` refuses a missing file, a wrong header or length field, a broken entry or no entry, and nothing falls back to a PNG-built file; changed 2026-11-27, pending a check on macOS). On the other systems the hand-made PNGs in the root of `icons/` (`icon_NxN.png`, `icon_NxN@2x.png`, checked against their headers, never resized or generated) are used as follows: on Linux `pack_icon` copies them as they are to `icons/hicolor/<N>x<N>/baysol.png` in the bundle (1024 px as `512x512@2`; the setup wizard copies them into the `hicolor` theme; no `.icns` is built any more), on Windows they are packed in Julia into `baysol.ico` (sizes up to 256 px, PNG entries). So the PNGs of `icons/` are used for Linux and Windows only. `icon_bytes(system, dir)` (macOS and Windows) and `pack_icon(...; system)` take the system as an argument, so the tests cover all three on any OS. No `.iconset` folder, no `iconutil`. Each bundle holds only its own system's icon at its root: `bundle_icon_problems(bundle, os)` (called through `check_bundle_icons` by the shipped-copy smoke test of the build, so a violation fails the build with the list of problems) requires a non-empty `baysol.ico` (Windows), `baysol.icns` (macOS) or at least one non-empty `icons/hicolor/<size>/baysol.png` (Linux) and refuses the entries of the other systems (`baysol.icns` and `icons` on Windows, `baysol.ico` and `icons` on macOS, `baysol.ico` and `baysol.icns` on Linux); only these root-level entries are looked at, never `julia/` or `lib/pytools`.
- **Strip (stages `tui` and `bundle`):** `llvm-strip --strip-all` on ELF and PE (one tool for ELF, Mach-O and PE; no GNU fallback) on the bundle's own copies, never the Julia installation they came from: every `.so`/`.dylib`/`.dll`, the `baysol` executable (measured on linux-aarch64: most of the saving comes from the libraries, then the executable; `--help`, a real fit and stack traces with file:line unchanged, since that metadata is Julia's, not DWARF) and `baysol-pytools` (with the frozen Python's `.so` files; still runs). The Node binary is stripped BEFORE `postject` injects the blob (147 to 112 MiB; a stripped Node takes the blob and runs), because any strip of the finished `baysol-tui` moves the injected segment and the program prints nothing (measured). `--strip-all` is used because llvm's saves only 17 KB over `--strip-unneeded` (measured; 12 fit runs of each passed, the earlier 12 MiB figure was GNU strip). macOS (`-x` on dylibs, `-S -x` on executables) and Windows are best effort and untested; sign after stripping. Each platform has its own function (`strip_linux`, `strip_macos`, `strip_windows`) building the command lines as pure functions of the tool path and file lists (`strip_command_lines`); `strip_bundle` and `strip_binary` run them and the report gets one `strip:` line with the size before and after. Without `llvm-strip` the step warns in the report and on the terminal and the file stays unstripped; a failing strip fails the stage.
- **Linux and Windows archives:** Linux: the `.run` holds a gzip-compressed tar (`gzip -1`, for its CRC check) of `baysol/` with `baysol.sqsh`, a `mksquashfs` image (zstd level 19, 1 MiB blocks), `squashfuse` and the launcher `LINUX_SQUASH_LAUNCHER`. The launcher mounts the image through FUSE (no root) on `$XDG_RUNTIME_DIR/baysol-<uid>/m.<pid>` for the length of a run, first unmounts the mounts of runs that are gone (their pid ended, or the mount is broken and unreadable) and unmounts at exit, also after INT, TERM and HUP (lazy detach if something still holds it); it sets `BAYSOL_LAUNCHER_DIR` so the setup wizard's menu entry, PATH link and uninstall name the launcher folder and not the temporary mount (`SetupWizard.launcherDir`). BAYSOL writes nothing into its own folder after the build: the smoke steps run the program from the read-only mount. Needs `mksquashfs` (squashfs-tools) and `squashfuse` on the build machine (preflight rows `program mksquashfs`, `program squashfuse`); `BAYSOL_SQUASHFUSE` names the squashfuse to ship, which must be built as in the recipe below: `stage_squash_payload` refuses one that needs any shared library but libc, libm, libpthread, libdl, the dynamic loader and libfuse3, or a `GLIBC_` version above `SQUASH_GLIBC_FLOOR` (the build image's glibc, 2.31, never above the minimum of `Platform.MIN_VERSIONS`), and names what it needs (`dynamic_libraries_problems`). `BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE=1` lets a developer's own tests use another one; a release build never sets it. The payload holds `licenses/` (`squashfuse.txt`, `zstd.txt`, `NOTICE.txt`, and `SOURCES.txt` with the versions, URLs, SHA-256 and this recipe); the `.run` header stops on a musl system (Alpine) before it unpacks anything, and on a glibc older than `Platform.MIN_VERSIONS.system.glibc` (2.34; `glibc_check` fills the number in from the table, the header names both versions and nothing is unpacked; when the version cannot be read the check is skipped). The minimum versions of the user's system are the one table `MIN_VERSIONS` in `platform/` (glibc 2.34, libfuse 3), and the docs quote it (`guides/install.md`). FUSE on the user's side is the system's libfuse3 and `fusermount3` (the guided `fuse3` install). The source tarballs are not shipped: `SOURCES.txt` names them with their SHA-256. Windows: the NSIS installer (above); the installed files are compressed with NTFS transparent compression (`compact.exe /C /EXE:LZX /S:<dir>\baysol`, no unpack at the start); a folder that is not NTFS is refused and a failing `compact.exe` fails the install (status 3). The build log is named after the archive (`baysol-<ver>-<os>-<arch>.LOG`).

**Building the squashfuse of the `.run` (x86-64; the aarch64 variant is in step 9).** It is
squashfuse 0.6.5 (BSD-2-Clause) with libzstd 1.4.4 linked in statically and libfuse3 linked
dynamically (the system's, LGPL-2.1), built on Ubuntu 20.04 so its `GLIBC_` versions stay at
or below 2.31; no lzo, lz4, xz or zlib (lzo is GPL). Nothing is built into the repository.
The build image is an implementation detail: any image whose glibc is at or below the minimum
of the user's system (`Platform.MIN_VERSIONS.system.glibc`, 2.34) would do, and Ubuntu 20.04
(glibc 2.31, `Platform.MIN_VERSIONS.build`) is the one in use.

1. Import the Ubuntu 20.04.5 base rootfs (`ubuntu-base-20.04.5-base-amd64.tar.gz` from
   `https://cdimage.ubuntu.com/ubuntu-base/releases/20.04/release/`) as a fresh WSL distro
   (`wsl --import NAME DIR FILE --version 2`) or in a chroot, and open a shell in it.
2. `apt-get install build-essential pkg-config libfuse3-dev libzstd-dev`
3. `wget https://github.com/vasi/squashfuse/releases/download/0.6.5/squashfuse-0.6.5.tar.gz`
   and check `sha256sum` gives `9ec44b8ee6309e09bdcdeba422edc745e876db16136acacb74ecc7e7131e5763`.
4. `tar xzf squashfuse-0.6.5.tar.gz && cd squashfuse-0.6.5`
5. `./configure --without-xz --without-lzo --without-lz4 --without-zlib
   pkgconfig_ZSTD_LIBS=/usr/lib/x86_64-linux-gnu/libzstd.a pkgconfig_ZSTD_CFLAGS=" "`
   (the `pkgconfig_` overrides make libzstd link as its static archive; libfuse3 stays shared)
6. `make`
7. `strip --strip-all squashfuse`, then copy the file to the build machine.
8. Check it: `readelf -d squashfuse` must list only `libfuse3.so.3`, `libpthread.so.0` and
   `libc.so.6` as `NEEDED`, and `objdump -T squashfuse | grep -o 'GLIBC_[0-9.]*' | sort -uV | tail -1`
   must be 2.31 or lower (this build gives 2.14). Then set `BAYSOL_SQUASHFUSE` to the file and run
   `bysl pkg`. The build machine needs `readelf` (binutils).
   The same file built against libfuse 3.18.3 (`libfuse3.so.4`, the version Fedora 45 ships)
   is a second one: build libfuse with `meson setup build --prefix=PREFIX --libdir=lib
   --buildtype=release -Dutils=false -Dexamples=false -Dtests=false -Duseroot=false
   -Denable-io-uring=false`, point `PKG_CONFIG_PATH` at `PREFIX/lib/pkgconfig` for steps 4 to 7
   and set `BAYSOL_SQUASHFUSE_FUSE4` to it (needed on every processor). The `.run` carries both and
   its launcher uses the first that loads. Built binaries: `squashfuse-0.6.5-x86_64` sha256
   `1c803c66...2909`, `squashfuse-0.6.5-x86_64-fuse4` sha256 `b55c96d8...80be`.
9. aarch64: the same steps with the `ubuntu-base-20.04.5-base-arm64.tar.gz` rootfs (sha256
   `f9b999af...4b52`), on an arm64 machine or in an arm64 chroot, with `libzstd.a` under
   `/usr/lib/aarch64-linux-gnu/`; `ld-linux-aarch64.so.1` is also `NEEDED`. libfuse 3.18.3 was
   built there with meson 1.4.2 from pip and `ninja-build`. Built 2026-12-06 (highest symbol
   `GLIBC_2.17`), kept in `~/.cache/baysol/squashfuse-aarch64/` on the build machine.
   sha256: `squashfuse` `a3310646...958d`, `squashfuse-fuse4` `5bd37097...c13a`.
- **Cores:** `build_cores()` = cores - 1 (at least 1) bounds the Julia threads of the build, which `auto_juliac_threads` caps at one per 2 GiB (`BUILD_THREAD_MEMORY_BYTES`) of the RAM free at the start (1 under Rosetta). The terminal interface starts `baysol serve` as a warm-up (`tui/src/store/run/warm-up.ts`, `tui/julia/src/serve.jl`; kept until measured; see `guides/known-bugs.md`).
- **Archive:** written to the folder the command is run from; `--out DIR` overrides it.
- **Scratch folder** (`--work`): by default `baysol/baysol-pkg-work` in the cache home of the system (`Common.cache_home()`: `~/.cache` on Linux, `~/Library/Caches` on macOS, `%LOCALAPPDATA%` on Windows), no longer under `/tmp` (a tmpfs is too small and is cleared by a reboot). **A build is always cold in what it derives, never in what it only downloads (owner, 2026-12-06):** without `--resume` an earlier folder is removed first, and every program runs with its own caches inside the folder (`cold_env`: `JULIA_DEPOT_PATH` = `<work>/depot`, so the compiled caches are built for real by `Pkg.instantiate` of `tui/julia`, `test` and `test/fitting_tests`; `NUITKA_CACHE_DIR`, and `BAYSOL_CACHE` for the fits' structure downloads), never the user's `~/.julia`. What is only downloaded is kept in the **download store**, the folder `baysol-pkg-downloads` next to the scratch folder (`download_store`): the `uv` cache (`UV_CACHE_DIR`) and the depot's `packages`, `artifacts`, `registries` and `clones`, which the build's depot links to (`link_downloads`; where links cannot be made, as on a Windows account without the privilege, the build downloads into its own depot with a note). So the first build needs the network, and a later build or a retry after a failed stage mostly does not (`uv` still asks the index for the pinned versions). The derived caches (`COLD_CACHES`: depot, `nuitka-cache`, `fit-cache`) are deleted when the archive is written (`remove_caches`, even with `--keep-work`), the folder too; the store is never removed by the tool (remove `baysol-pkg-downloads` yourself to start from nothing). A failed run keeps everything; `--resume` (implied by `--stage`) continues it (`<ID>.done` and stage markers are honoured only then). **`--keep-work`** keeps the rest after a success; it then also holds what the trace fits wrote (workbooks, run logs and plots under `<work>/trace/results`).
- **Cold means nothing compiled is reused:** a build without `--resume` empties the scratch folder and removes from the download store `baysol-pkg-downloads` what was compiled from a download (`uv`'s source builds `uv-cache/sdists-*`, among them numpy, and the squashfuse programs; `remove_built`). Downloads stay. The `pytools` stage ends by starting both tools and, on Linux, checking the glibc their files need (`check_pytools`).
- **Stages** (`--stage NAME` runs one): `pytools` (propka and pdb2pqr frozen with Nuitka; its entry script is the text `PYTOOLS_ENTRY` inside `dev/src/pkg/`, written to `<work>/baysol-pytools.py`), `tui` (Node single executable), `trace`, `julia` (juliac: the `WORKLOAD` fits and the traced statements compiled into `baysol`), `bundle`.
- **Trace stage** (Julia `--trace-compile`, one file per program, one program at a time, 4 threads, the frozen Python tools through `BAYSOL_PYTOOLS`): it replaced the loop over all 300 fitting tests. It runs:

  - the 14 entries of the `TRACE_ENTRIES` table of `pkg.jl` (`id`, `covers`, `workload`): SASDMJ9 protein (the output variants use it), SASDAN8 DNA, SASDAH5 protein and DNA, SASDVA2 ligands and c1 kink, SASDMC6 c1 kink, SASDUX3 99 000 atoms, SASDX52, SASDJ66 and SASDP74 (divergent, marginal, small divergent), SASDG44, SASDAP8, SASDT65 and SASDTV4 (one entry per ladder failure class), SASDCE8 (q blocking); the five with `workload = true` (the first five) are also the `WORKLOAD` compiled into the executable; plus all 34 synthetic entries (`Common.synthetic_ids()`), each by `bysl fits run ID --trace-compile ... --scratch <work>/trace/results --threads 4`, so no tracked file of the repository changes;
  - each `tui/test/*.test.jl` (the unit suite is not traced since 2026-11-29: its 3,459 extra statements only added test-code paths and 4 MiB to the executable);
  - `trace_project_runs`: every `WORKLOAD` project exported by `bysl fits export`, run once by the real `runProjectCli` and once by the real TUI (`tui/test/support/trace-run.ts`, started with `BAYSOL_TRACE_COMPILE`);
  - `trace_output_variants`: `runProject` five times on a copy of the first workload project with a second model (so `compareResults` draws), the settings of `OUTPUT_DRIVER`: `:tui` with the plot sizes, `.tex` figures, rendered pdf/png/svg, another LaTeX font, and two runs that force the `structural` rung (sample c1) and the `generic` rung (the next seed) of the retry ladder for every class through the `ladder` keyword (the rendered variants need `lualatex` and `pdftocairo`, else `.tex` only).

A fit that fails is reported and does not stop the stage.
- **Runtime layout and natives (2026-11-23):** libjulia sits in `julia/` and the private libraries in `julia/julia/`, as libjulia expects (the executable's RUNPATH is patched to both); no symlinks, no `sys.so` (traced: never loaded). The non-stdlib JLL libraries (EarCut, Rmath, OpenSpecFun, Dierckx, SQLite) are found through generated preferences instead of the build machine's artifact path. CondaPkg is not a dependency of the app: `hydrogenator.jl` loads it by `PkgId` only for the development environments, the app uses `BAYSOL_PYTOOLS`. The interface's native files (resvg, pdf-raster + PDFium, 7-Zip) are SEA assets written to the cache on first use (`native_assets`; `notes/tui.md`); `sharp` is gone. The pytools stage drops docstrings and unittest/setuptools/pytest/pydoc (`requests` stays: `pdb2pqr/io.py` imports it).
- **Report (2026-11-23):** the terminal and `baysol-pkg-report.txt` (beside the archive) carry only the status, never the output of the programs. Every stage and every step (each fit, each TUI test, each project run, the output variants, juliac, the archive) runs through `step`: its whole output goes to `<work>/logs/<name>.log`, and the report gets one line with `ok` or `FAIL`, the wall time and the peak RAM and swap of the processes of that step (see *Memory of a stage* below). A failed step adds the lines of its log that matter (`problems`: failed tests, errors) and the log's path; the juliac step adds the `statements: N compiled, M not` line and the workload's `model ... failed` lines (any one of them, or `run cannot start`, fails the `julia` stage). A failed stage ends the build (exit 1) and keeps the scratch folder. The swap guard (`guarded`, kills a job when free swap drops under 500 MiB) is separate.
- **Strip flags (fixed):** stock `juliac.jl` passes `--strip-ir`/`--strip-metadata` to the compile command only under `--trim`. Every build uses `--strip-metadata` (docstrings and source metadata of methods only: safe, nothing a run needs; the IR that run-time inference needs stays, `--strip-ir` would remove it) and `--debug-info=0`; `patched_juliac` (`patch_juliac_text`) rewrites `strip_args` in its copy, and a `juliac.jl` without `strip_args = String[]` exactly once is an error. No environment variable changes it: the mode is the `juliacStrip` row of the build LOG.
- **Size of the bundle (`bysl pkg size`, `dev/src/pkg/size.jl`, tests `dev/test/test-bundle-size.jl`):** `bysl pkg size DIR [--archive FILE]` walks a bundle folder (the unpacked archive or `<work>/bundle/baysol`) and prints the bytes per component (libLLVM, Python tools, `baysol`, `baysol-tui`, Julia runtime and JLL libraries, artifact markers, other), per file kind (shared library, python, julia source, data, executable, other), the 30 largest files, Julia artifacts (named through any `Artifacts.toml` in the bundle) and depot packages, artifact folders no `Artifacts.toml` names (candidates only; not judged when the bundle has none, which is the case for a juliac bundle: its `share/julia/artifacts/<hash>` folders hold a marker), the top-level Python packages of the frozen tools, the test/docs/examples/`*.md`/`.git`/licence files, and duplicates by base name and SHA-256 (identical copies with the wasted bytes; same name with different content, report only). `--archive` adds the compressed size. A full build runs the same measurement after the bundle smoke test and writes it into the build LOG: the rows `bundleBytes` and `archiveBytes` next to `juliacStrip`, and a block `--- size ---` of `group<TAB>name<TAB>bytes` lines; `bysl pkg log` shows the sizes and reads older logs without them. The compressed size is measured only (no format change).
- **Left out of the bundle:** the numpy extension modules neither tool imports (`numpy/random`, `numpy/fft`, numpy's own test modules; `PYTOOLS_SKIP`, `prune_pytools`). The frozen tools are started after packing (`propka3 --help`, `pdb2pqr --help`). On macOS a library that is shipped under two names is stored once, the second name a relative link (`link_copies!`, before strip and signing). Nothing else is pruned or linked.
- **Merging** (`merge_statements(lines; allowed)`): the statements of all trace files, first occurrence kept. It drops those naming `Main`, `Test`, `Dev` or `PkgTool`, and, with `allowed = app_modules()` (the modules of `tui/julia/Manifest.toml` plus `Base` and `Core`), every statement that names a module the app does not hold: the unit suite's helper modules, JET, Aqua, LLVM, GPUCompiler and the like. Reason: 986 statements did not compile in the image (their modules are not in it), so the build failed or warned; the statements of the packages the app does ship keep their coverage. A printed `Char(0x...)` is rewritten to `reinterpret(Char, 0x...)` (the constructor refuses the printed value; the Printf formats of every fit are written that way), so those statements are kept instead of lost.

### Before the first build on Windows or macOS

Neither system has ever run `bysl pkg`. Checked WITHOUT a build (2026-11-24, on Windows 11, Julia 1.12.7):

- **`platform/` is found wherever the checkout is.** Every stage compiles in place from the checkout (`juliac` gets `tui/julia/app/baysol.jl` and the project `tui/julia`, whose `[sources]` are path dependencies `../..` and `../../setup-wizard`); the only copies of the tree are `mirror_entry` and `copy_repo` of `bysl fits`, and `copy_repo` takes every file that git lists (tracked or untracked, not ignored), so the root `platform/` goes along once it is not ignored. Proved by copying the checkout (no `node_modules`, `.git`, `_cache`) to a folder with spaces and an accent in its name and loading `BAYSOL`, `Dev`, `SetupWizard` and `BAYSOLRun` from it.
- **Trace statements:** `BAYSOL.Platform.*`, `SetupWizard.Platform.*` and `BAYSOLRun.Platform.*` are kept, `Dev.Platform.*` and anything else naming `Dev` or `Main` is dropped (unit test `the Platform module in the statements`).
- **Windows runtime DLLs:** all of Julia's `bin` (55 of 62 DLLs, `runtime_files`) is shipped; pruned are the test libraries (`libccalltest`, `libccalllazy*`, `libllvmcalltest`), `libgit2`, `libdSFMT` and `libgmpxx.dll`. Every DLL that `libjulia`, `libjulia-internal`, `libjulia-codegen`, `libopenblas64_` and the rest import (`llvm-objdump -p`) is either shipped or a system DLL. There is no `lib/julia` on Windows: `runtime_layout` puts every DLL, and the JLL libraries, beside the exe (a Windows exe has no RUNPATH).
- **Windows fixes made from reading, not from a run:** `--relative-rpath` is not passed (`juliac.jl` stops with "unimplemented" on Windows); the `gcc` preflight is dropped on Windows; `node.exe` is at the top of the Node zip, not in `bin/`; the zip is unpacked with 7-Zip (the `tar` on the PATH may be Git's GNU tar); `esbuild` and `postject` run as their `.cmd` shims; `patchelf` is installed on Linux only; the Nuitka output name carries `.exe`; `TMP`/`TEMP` point into the scratch folder; `node.exe` is not stripped; a file `llvm-strip` refuses is a warning in the report, no longer a failed build; on macOS `install_name_tool` adds the `julia/julia` rpath that `libjulia-internal` needs.

Facts about the compilers (read from `share/julia/juliac/juliac.jl` and the Nuitka documentation):

- **juliac on Windows** links with `gcc.exe`/`g++.exe` of the lazy artifact `mingw-w64` (GCC 14.2 posix-seh from the PackageCompiler releases), downloaded into the Julia depot by `LazyArtifacts` on first use: no compiler on the PATH, no MSVC `link.exe`, but network access during the `julia` stage (once: the artifact stays in the download store). `JULIA_CC` overrides it. On Linux it looks for `g++`/`clang++`, then `gcc`/`clang`, on the PATH.
- **Nuitka 4.3.5 on Windows** uses the newest MSVC (Visual Studio Build Tools, workload "Desktop development with C++") when installed, else MinGW64 (winlibs) that it downloads itself; `--assume-yes-for-downloads`, which `stage_pytools` passes, answers its prompts (this also downloads the tools unchecked, see Nuitka issue 3997). Python is 3.12 (`PY_VERSION`); `uv` provides it.
- **Node single executable:** `--experimental-sea-config` and `postject` (sentinel `NODE_SEA_FUSE_fce680ab2cc467b6e072b8b5df1996b2`) work on `node.exe`; Windows needs no signature removal before injecting (macOS does: `codesign --remove-signature`). Node 26 also has `node --build-sea`, not used.
- **Needed on the PATH on Windows:** `uv`, `curl` (System32), `npm`, a Julia 1.12 (juliaup) and the checkout's `node_modules` (`npm ci`). 7-Zip (the `node_modules/7zip-bin` copy is used first) and `llvm-strip` (LLVM; without it the bundle is only unstripped) are found without the PATH too, in the folders the installers use (`Platform.find_tool`).

After the first build, check (each command reads files only):

1. `bysl audit baysol --files` (exit status 0, no MISSING; `relies` lines are what the bundle expects the machine to have) on the unpacked bundle: every import of every executable and DLL is shipped (on Windows the same as `llvm-objdump -p baysol.exe | findstr "DLL Name"` for `baysol.exe`, `baysol-tui.exe`, `lib\pytools\baysol-pytools.exe`).
2. `baysol.exe version`, then `baysol.exe run` on a small project: the first run proves that the JLL libraries (SQLite, Rmath, ...) are found beside the exe, and that the artifact marker folders `share\julia\artifacts\<hash>` are enough.
3. `baysol-tui.exe --help`: the SEA blob is injected and the assets are inside.
4. `lib\pytools\baysol-pytools.exe propka3 --help` and `... pdb2pqr --help`: the stripped, frozen Python runs (if it does not, the report's `strip:` line names the refused files; strip a smaller set).
5. `baysol-pkg-report.txt`: no `strip: WARNING` line, no `workload:` failures.
6. macOS only: `codesign -dv baysol` and `./baysol version`; `install_name_tool` and `llvm-strip` invalidate the signature, and Apple Silicon kills an unsigned binary: run `codesign --force --sign - <file>` on `baysol`, `baysol-tui` and every dylib as the last step if so.

Still unverified. If the build fails, look at these first: `llvm-strip` on the Nuitka PE files; `uv`'s Python build under Nuitka on Windows; whether `libjulia-internal.dll` finds the JLL DLLs beside the exe through the default DLL search (the first `baysol.exe run` shows it); `addenv("PATH" => ...)` when the real variable is spelled `Path`.

### The macOS installer: package managers

`Install BAYSOL.command` (`MACOS_INSTALLER`, zsh, `dev/src/pkg/installers/macos.jl`) takes its package-manager text from `platform/`: `Platform.zsh_macos_managers` writes `pm_known` (the order of `Platform.MANAGERS[:macos]`: `brew`, `port`), `brew_url` (read from `Platform.bootstrap(:macos)`), `pm_path` (the manager on the `PATH` or in `Platform.MACOS_MANAGER_HOMES`) and `pm_command MANAGER TOOL` (the command of `Platform.install_commands` for the tools `MACOS_INSTALLER_TOOLS`, `sudo` first for a manager in `Platform.ADMIN_MANAGERS`) into the template; no install command is typed twice by hand, and `dev/test/test-pkg.jl` asserts that every macOS command of those table rows is in the text exactly once. The manager is `BAYSOL_PACKAGE_MANAGER` (`brew` or `port`) when it is installed, else the first installed of the table order; any other value, or a manager that is not installed, is ignored with a note. `applesauce` is Homebrew's only (`brew install Dr-Emann/homebrew-tap/applesauce`; the table has no `port` cell): a Mac without Homebrew (MacPorts only, or no manager) is offered Homebrew as before (default yes, only when applesauce is wanted and there is room); declined or failed, `ditto --hfsCompression` copies. Then `ls -lO` must show the `compressed` flag on `baysol`, `baysol-tui` and `lib/pytools/baysol-pytools`: when one does not, the copy is removed and the install fails with status 1 (the disk image stays; applesauce, if this run installed it, is not offered for removal then). iTerm2 goes through the preferred installed manager (`brew install --cask iterm2`, or `sudo port -N install iTerm2`: the exact command is shown before the question, so the password prompt of `sudo` is expected); when that command fails the other manager is tried (a `sudo` command is asked again); a failure never fails the install; it is never removed; with no manager the installer says that the setup wizard offers it. The Homebrew-removal question is skipped when iTerm2 came through `brew` in the same run. Unverified: no real Mac and no real MacPorts has run it; the tests run the script under `zsh` with fake `brew`, `port`, `sudo`, `curl`, `ditto`, `hdiutil` programs on the `PATH` (Linux and macOS only).

### Machine guards, timeouts, archiver, build paths and parallel jobs (`pkg/machine/`)

All of it is in `dev/src/pkg/machine/`, as pure functions with canned-input tests in `dev/test/test-pkg-machine.jl`. Only Linux has run the real probes; the macOS and Windows ones follow the documented output of `ps`, `diskstat` and PowerShell and are untested on a real machine. The Windows process table of x86_64 reads a Toolhelp32 snapshot (about 4 ms, where the PowerShell query took about 560 ms here); the tests compare it with the PowerShell query on the live process list, and no real Windows x86_64 run of `bysl pkg` has been made since.

- **Memory guard.** Linux: RAM + swap >= 24 GiB in total and, when juliac is going to run, free RAM + swap >= `MIN_FREE_MEMORY_MIB` (20 000), a failed row naming the largest process; stop on free swap < `MIN_FREE_SWAP_MIB`. macOS and Windows make swap files on demand on the system volume, so the preflight row is "RAM + free disk above `MIN_FREE_DISK_MIB` (4096) >= 20 GiB (8 GiB of free disk on a 16 GiB Mac)" and the juliac guard stops the build when the free disk of `swap_volume()` drops under that floor. The guard kills by PID (`kill_tree`: every child of the driver, deepest first; `taskkill /F` on Windows), never `pkill -f`. The lowest free disk seen is the LOG row `minFreeDisk`.
- **Memory of a stage.** `begin_stage` (`dev/src/pkg/`) opens the account of each step before it runs, and `finish_stage` reads it once the step's processes have exited: the OS high-water marks, never a sample. Every spawn of a step goes through `spawn_active` (`rc`, `run_env`, `guarded`, `smoke_run`, the parallel depot jobs), so the figures hold the processes the step spawned and not the bysl driver or the rest of the machine. Linux: each step gets its own `systemd-run --user` slice (`bysl_<pid>_<n>.slice`, kept by a holder unit), and each command the step spawns runs as `systemd-run --user --scope --slice=...`, so the kernel charges it to that slice before it runs. The report takes `memory.peak` (RAM, page cache included) and `memory.swap.peak` (swap) of the slice, and `memory.zswap.current` or zram (compressed, current at the end). Without a user manager the fallback is the largest child's peak RSS (`ru_maxrss` of `RUSAGE_CHILDREN`, partial, counted only when it rose during the step). Windows: one Job Object per step; each child is assigned right after it starts (`OpenProcess`, `AssignProcessToJobObject`); `commit` is the job's `PeakJobMemoryUsed` (commit, not swap); RAM is the sum of the direct children's `PeakWorkingSetSize` (partial: a grandchild created before its parent is assigned is not counted). Windows has no per-step swap counter, so the line has no swap field. macOS (never run on a Mac): the machine's `swapouts` count rise over the step (partial, machine-wide volume); physical memory and footprint are not printed yet. A figure a system does not have is not printed; a missing figure that system normally has gets a short note with its reason. Not verified: the macOS counters; the Windows grandchild race; a sampler of the figures that have no kernel peak (not implemented).
- **macOS memory (NEVER RUN ON A MAC).** `dev/src/pkg/machine/monitor-macos.jl` and `finish_with_monitor(::MacAccount)` were written from the XNU headers and the libproc interface; nothing of them has run on a Mac, and the tests use fake libproc readers. The layouts they rely on (`proc_taskinfo`, 96 bytes; `rusage_info_v4`, 304 bytes, with `ri_phys_footprint` and `ri_lifetime_max_phys_footprint` at their word offsets) are checked when the monitor opens, and a mismatch fails the open with the exact reason, so a wrong layout cannot give figures. The macOS line of a step has three labelled figures: `footprint X MiB (sum of per-process peaks: over N processes, RAM+compressed)` (the lifetime peak footprint of each process, summed; RAM plus compressed memory, never physical memory), `resident Y MiB (sampled 10 ms: concurrent)` (the resident size summed over the processes each tick, the highest sum), and `swap-outs Z MiB (partial: machine-wide swap-out volume)` (the rise of the machine's swap-out count over the step, which includes the other programs). Processes are found each tick with `proc_listchildpids`; one that lives less than a tick can be missed. `bysl pkg memcheck` is the acceptance test on a real Mac: its `footprint` and `resident` checks are lower bounds on the known allocations.
- **Timeouts and hang detector.** A trace fit is ended after `BAYSOL_PKG_FIT_TIMEOUT_MIN` (480), any other trace step or depot install after `BAYSOL_PKG_STEP_TIMEOUT_MIN` (360), and a step whose log did not grow and whose process tree gained under 1 s of CPU for `BAYSOL_PKG_HANG_MIN` (30) minutes is ended as hung (the Rosetta 2 hang sits at 0% CPU). `0` turns a limit off. The processes are killed by PID, the step fails with a `timeout:` line in the report, and `--resume` runs it again (the `.done` marker of a fit is written only for a passed fit). The LOG row `timeouts` names them. CPU time comes from `/proc` (Linux) and `ps` (macOS); Windows gives none, so there only the timeout works. The sampler is not touched.
- **Archiver.** `find_7z` tries `7zz`, `7z`, `7za` on the PATH, then the npm `7za`, and takes the first that starts (`seven_zip_works`) (it unpacks the Node.js zip and the `.7z` of the reference fits; the packages are made with `mksquashfs` (Linux), NSIS (Windows) and `hdiutil` (macOS)). LOG row `archiver`.
- **Build paths in the binary.** After the overwrite below, the build scans the finished bundle read only (always, a warning, no switch) for the home folder, the work folder and the repository path (as written, with the other separator, and as UTF-16 on Windows) and writes the count as the LOG row `buildPathStrings`; before the scan they are overwritten (always: no variable turns it off): the same number of bytes, the letters of the home folder, the work folder and the repository path become `x` (separators stay), in the Julia image `baysol` right after juliac and in the executable of the frozen Python tools in the bundle stage, before the strip and the signing. They are the method file names of the depot packages, of the Julia installation and of our own sources that the image keeps, and the Python of the build in the frozen tools; nothing reads them back (an image scrubbed after the build ran fits and the frozen tools as before, on Windows and Linux, and the smoke test and the smoke fits of a build check it every time). Other places such strings can come from: debug info and line tables of compiled methods (`--debug-info`), method file and line metadata and cached IR in the sysimage (the hidden `--strip-metadata` and `--strip-ir` that `juliac.jl` adds under `--trim` and that `BAYSOL_JULIAC_STRIP` sets), `@__DIR__`/`@__FILE__` constants of packages, depot and artifact paths baked into JLL packages, the Nuitka build of the Python tools and the Node/esbuild/postject side. `BAYSOL_JULIAC_DEBUG_INFO=0|1|2` starts the Julia that runs `juliac.jl` with `--debug-info=N`; `juliac.jl` builds its subprocess commands with `Base.julia_cmd()`, which repeats that level (`-g`), so no edit of `juliac.jl` is needed. Compare `buildPathStrings` of two builds to see what it removed.
- **Parallel jobs.** `BAYSOL_PKG_JOBS=N` (default 1, the behaviour so far; never more than the cores) runs only the three cold-depot `Pkg.instantiate` calls up to N at once: the first alone (it makes the registry and the shared packages), the others start in list order when `fits_memory` allows the peak known from the earlier build LOGs (else 4 GiB) in the free RAM + swap (Linux) or free disk above the floor (macOS, Windows), and always when nothing runs, so it degrades to sequential. Their report lines come after all are done, in order. Nothing else is parallel: the stages, juliac and the trace fits stay sequential, because the step logs redirect the whole process, the fits run in the driver and share scratch folders (`notes/pkg-parallel-design.md`). The risk is Pkg's depot locks under a cold depot; use 1 if an install fails oddly.

## bysl audit

```
bysl audit DIR [--search DIR]... [--files] [--strict]
```

Audits a built bundle (the `baysol/` folder that `bysl pkg` stages, or any folder) without a build: every PE (`.exe`, `.dll`), ELF (`.so`) and Mach-O (`.dylib`) file under `DIR` is found by its signature and its imports are read from the headers, in Julia. That is the choice over `llvm-objdump -p`, `readelf`, `otool -L` or `dumpbin`: one parser per format of about 40 lines, no tool to install, the same result on every system, and the tests run it on files built in the test and on the real files of the machine (`julia`, Node). The allowlist is chosen by the format of the file, not by the system that audits, so a Windows bundle can be audited on Linux.

Each imported library gets one status, and the table shows the worst one per library with the files that need it:

- **bundle**: found in the bundle where the loader of that format looks. PE: beside the importing file, the bundle root and `julia/` (names compare without case). ELF: the `RUNPATH` (else `RPATH`) of the importing file with `$ORIGIN` expanded, nothing beside the file unless the path says so. Mach-O: `@rpath` through the `LC_RPATH` entries, `@loader_path` and `@executable_path` (taken as the bundle root). `--search DIR` adds a folder that the launcher puts on the loader's path (like `LD_LIBRARY_PATH`). A file outside the bundle never counts.
- **system**: present on every clean install. Windows 10 and 11: `kernel32`, `user32`, `advapi32`, `ws2_32`, `ntdll`, `msvcrt`, `ucrtbase`, `api-ms-win-*`, `ext-ms-win-*` and the other system DLLs of `WINDOWS_SYSTEM`. Linux: glibc (`libc`, `libm`, `libdl`, `libpthread`, `librt`, `libutil`, `libresolv`, `libanl`), the dynamic loader and the vDSO. macOS: anything under `/usr/lib/` and `/System/Library/`.
- **relies**: not carried and not always there, so the bundle depends on the machine: `libstdc++.so.6`, `libgcc_s.so.1`, `libgomp`, `libatomic`, `libgfortran` and `libquadmath` on Linux, the Visual C++ runtime (`vcruntime140`, `msvcp140`, `concrt140`, `vcomp140`, ...) on Windows. It is reported, never silently allowed; `--strict` makes it a failure.
- **MISSING**: none of the above. The MinGW runtime of Julia on Windows (`libgcc_s_seh-1`, `libgfortran-5`, `libstdc++-6`, `libwinpthread-1`, `libquadmath-0`) is not a system file, so it is MISSING unless the bundle carries it; a block after the table says for each how many binaries import it and whether the bundle holds it.

`--files` lists the imports of every binary. The exit status is 1 if anything is MISSING or a file with a binary signature cannot be read (the report names it), else 0; 2 for a wrong command line. Weak Mach-O imports (`LC_LOAD_WEAK_DYLIB`) are not needed by definition and are skipped. Run on the `bin/` folder of a Windows Julia 1.12.7 (63 programs and libraries, 263 imports) it finds every import in the folder or in the system list: the MinGW runtime is carried and nothing relies on the machine.

## bysl deps

```
bysl deps [--install NAME]... [--yes] [--install-manager] [--manager NAME]
```

Prints what a developer needs and what this machine has, one line per item with its state (`ok`, `MISSING` for a required item that is absent, `missing` for an optional one, `n/a` for an item that is not for this system, `unavailable` for one that cannot work on it) and its version or the path found, then the exact install command for each missing item on this system, from the package manager of the machine (see **Package managers** below); a route that is no command, such as Node 24 on Debian and Ubuntu, is printed as text. The exit status is 1 if a required item is missing, 2 for a wrong command line.

| Item | Required | Notes |
|---|---|---|
| `julia` | no | informational; 1.12 |
| `git` | yes | |
| `node` | yes | Node 24 or newer, with `npm` |
| `npm-packages` | yes | `node_modules` of the checkout; the install is `npm ci` |
| `7z` | yes | 7-Zip (`7z` or `7zz`) on the PATH for the tests and `bysl fixtures`; `bysl pkg` itself uses the npm `7zip-bin` |
| `xz` | yes | every system: unpacks the Linux Node download (`.tar.xz`) of the `tui` stage; the tests need it. Git for Windows brings it (`mingw64\bin`), macOS `brew install xz`, Linux `xz-utils` |
| `makensis` | no | Windows only: NSIS `makensis`, which `bysl pkg` downloads when none is found: NSIS 3.13 from `downloads.sourceforge.net/project/nsis/NSIS%203/3.13/nsis-3.13.zip`, SHA-256 `ba63dffc4410ee89193e1cb5a41989991bd77c61068da17e3156d136b7b0b3d8` (checked before anything is unpacked, kept in the tool cache). `winget install NSIS.NSIS`, or `BAYSOL_MAKENSIS` naming its `makensis.exe`, use another one; the self-deleting installer `.exe` is built with it |
| `uv`, `curl`, `gcc` | yes | the programs of `PkgTool.preflight_programs` (one list for both tools). On Windows `gcc` is `n/a`: juliac downloads its own MinGW-w64 gcc and Nuitka uses MSVC or downloads MinGW64 (network needed) |
| `tar` | yes | every system: unpacking in the build, and the tests write and read the `.run` payload (`tar -czf`, `tar -xz`) with GNU tar options. Windows: the GNU tar of Git for Windows, never the bsdtar of System32 |
| `bash`, `zsh`, `sh`, `awk` | yes | the tests run the Linux `.run` file (`sh`), the macOS installer script (`zsh`, `awk`) and the launchers on every system. Windows: Git for Windows has `bash`, `sh` and `awk` (`usr\bin`; the `bash.exe` of System32 is the WSL launcher and is not used); `zsh` has no winget package: MSYS2 (`pacman -S zsh`, found in `C:\msys64\usr\bin`) or WSL. macOS: built in. Linux: `apt` |
| `powershell` | yes | Windows only (it ships with Windows): the setup wizard's shortcuts (`WScript.Shell`) and uninstall helper, the TUI file dialog, the process probe of `bysl pkg` (on Windows x86_64 the probe needs no PowerShell) |
| `llvm-strip` | yes | LLVM, the strip tool of `bysl pkg` (the preflight stops without it; on Windows it is also found in `C:\Program Files\LLVM\bin`) |
| `memory` | yes | Linux only: RAM plus swap of at least 24 GiB, the check of `bysl pkg` |
| `rdkit` | no | `RDKit_jll` for the pmv tools. **Windows: unavailable** (its `librdkitcffi.dll` exports none of the functions that RDKitMinimalLib calls, and the newest `RDKit_jll` has no such library): the report says the pmv tools are skipped and no install is ever offered |
| `ambertools` | no | 3D-RISM for `pmv run` and `batch`, through conda; not on Windows |
| `tex-engine`, `tex-packages`, `tex-fonts`, `pdftocairo` | no | TeX for the plots, all optional (see below) |

**Test tools.** The tests run `bash`, `zsh`, `sh`, `awk`, `tar`, `xz`, `7z` and (Windows) `powershell` on every system, and fail with `install <tool>: run `bysl deps`` when one is missing; a part is skipped only for another operating system or processor, and prints a `skipped:` line. `bysl precommit` (also `--quick`) stops before its first step with the same advice when one of them is absent (`Deps.missing_test_tools`). On Windows the POSIX tools are those of Git for Windows or MSYS2 (`Platform.posix_tool`) and the paths given to them are `Platform.posix_path`. The fake programs of the tests are Julia: `dev/test/shell-tools.jl` writes one generic shim script and, per fake program, a one-line `sh` launcher named like the program; the test writes the spec (what it logs, prints and returns).

**TeX (optional).** BAYSOL does not need TeX: the figures are `.tex` files and compiling them is opt-in. When TeX is installed the four items say whether it is enough, each from the code that needs it (`kpsewhich` for files, `luaotfload-tool --find` for fonts, as `bysl plots fonts`). With no TeX they all read `TeX not installed (optional)` and the first prints the minimal install for the system; with TeX but something absent they read `incomplete: missing ...` and print the `tlmgr install ...` line and, for `apt`, `dnf`, `yum` or `pacman`, the line of the package manager of the machine (the other managers' TeX names are not listed). A TeX install is never run, and no TeX item changes the exit status.

| Need | What | Proof in the code |
|---|---|---|
| engine | `lualatex` (default, with `luaotfload`) or `xelatex`; `pdflatex` only for `font = nothing` or a compiler path that is set | `src/pipeline/results/tex-and-axes.jl:670-691`; the default font `params.jl:226-232` |
| class and packages | `standalone.cls`, `tikz.sty`, `pgfplots.sty` (its libraries groupplots, polar, smithchart, statistics, dateplot, ternary, and `tikzlibraryfillbetween.code.tex`), `xcolor.sty`, `fontspec.sty`, `unicode-math.sty`, `lualatex-math.sty` | PGFPlotsX `tikzdocument.jl:135` and `build.jl:94-103`; `results/tex-and-axes.jl:116-129` |
| fonts | `TeX Gyre PagellaX` (TeX Live `newpx`) and `TeX Gyre Pagella Math` (`tex-gyre-math`) | `params.jl:226, 232`; `results/tex-and-axes.jl:88-103` |
| converter | `pdftocairo` (poppler) for PNG, SVG, JPEG; PGFPlotsX also accepts `pdftoppm` (PNG) or `pdf2svg` (SVG); the PDF needs none. No `dvisvgm`, and no TikZ library is loaded | `dev/src/plots.jl:79, 102`; PGFPlotsX `build.jl:140, 188`; `pkg.jl:1016` |

Minimal routes: Linux `apt-get install -y texlive-latex-base texlive-luatex texlive-latex-recommended texlive-latex-extra texlive-pictures texlive-fonts-extra fonts-texgyre-math poppler-utils` (Debian and Ubuntu; the line for `dnf`, `yum` and `pacman` is printed for that manager); macOS `brew install --cask basictex`, then `sudo tlmgr install luatex luaotfload standalone pgf pgfplots xcolor fontspec unicode-math lualatex-math newpx tex-gyre-math` and `brew install poppler` (MacTeX is much bigger); Windows: TeX Live's `install-tl-windows.exe` with `scheme-basic`, then the same `tlmgr install`, or MiKTeX, which installs missing packages on the fly (full TeX Live is large; the sizes of the minimal routes are unverified).

A program that is installed but not on the PATH (on Windows, 7-Zip, LLVM and MinGW are, by default) is reported as such, with advice to add its folder. It is not installed a second time. `npm` is looked up as `npm` and as `npm.cmd`: on Windows `Platform.which("npm")` alone misses it.

**Installing.** `--install NAME` installs one item (repeat the option for more; an optional one too), `--yes` every missing required item that applies to this system. The commands run through a runner that the tests replace, so the tests install nothing. There is no prompt (the daemon does not forward input) and nothing is elevated: a command that needs an administrator (`sudo`, an elevated shell) is printed with "run it yourself" and never run.

**Package managers.** `Platform.package_managers()` (platform/) lists the managers of the machine, the preferred one first; `Platform.package_manager()` is the first. Linux: the system says which manager is its own, no list of distributions: the manager programs on the `PATH` and, of several, the one whose package database installed the shell `sh` (`MANAGER_TABLE` in platform/); `nix` and `brew` (Linuxbrew) come after the native ones. After it come `flatpak` and `snap` when installed, flatpak first: they serve a tool that has no native package, and only apps are in the table for them (`foot`, WezTerm). macOS: `brew`, `port`; Windows: `winget`, `choco`, `scoop`; only those found. The preferred one is the user's: `--manager NAME` or `BAYSOL_PACKAGE_MANAGER` puts that manager first when it is installed (on Linux it can only order flatpak and snap); an unknown or uninstalled name is ignored with a note. One table maps every tool (`git`, `curl`, `tar`, `tail`, `xz`, `gcc`, `llvm-strip`, `7z`, `pdftocairo`, `node`, `uv`, `makensis`, `foot`, `wezterm`, `windows-terminal`, `iterm2`, `applesauce`, `zsh`, `bash`, `latex`) to the package names of each manager (`PACKAGE_ROWS` in platform/); `Platform.install_command(tool, manager)` gives the argument vector (`apt-get install -y`, `dnf install -y`, `yum install -y`, `pacman -S --needed --noconfirm`, `zypper --non-interactive install`, `apk add`, `xbps-install -Sy`, `emerge --ask=n --noreplace`, `guix install`, `nix profile install nixpkgs#NAME`, `snap install`, `flatpak install --user -y --noninteractive flathub`, `brew install`, `port -N install`, `winget install --id ID -e --silent ...`, `choco install -y`, `scoop install`), `nothing` when the manager has no package. The plan of an item is the command of the first manager that has a package and, as fallbacks, those of the next ones. A command that needs rights gets the `sudo` (or `doas`) prefix and is shown, never run: `apt`, `dnf`, `yum`, `pacman`, `zypper`, `apk`, `xbps`, `emerge`, `snap`, `port` unless root, `choco` always (an elevated shell); `nix`, `guix`, `flatpak --user`, `brew`, `scoop` and `winget` run as the user. With `:unknown`, or a tool without a package, the plan has no command: the report says `no package of NAME (what it is for) for the managers ...: install it by hand`, never a guessed command. On a RHEL-like (`ID_LIKE` has `rhel`) `foot` has no package and `7z` and the LaTeX packages need EPEL 10 (the plan says so). Scoop's `extras/` packages are installed after `scoop bucket add extras`.

**Fallbacks and getting a manager.** `--install NAME` and `--yes` walk the plan: the first route runs; when its command fails (the exit status is printed) the next route is tried; a route that needs an administrator is printed and not run, and when the first one needs it nothing else runs; the walk ends after the last route (no command twice). On Linux a tool that is a flatpak or snap app and has no native package gets a note with the command that installs flatpak or snap through the native manager. With no manager found on macOS or Windows, no item has an install command (the report never prints the command of a manager the machine lacks): the route text of each item says that no package manager is installed and names the way to get one, and the report prints it once (macOS: Homebrew's official command, `/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"`; Windows: winget comes with Windows, update App Installer from the Microsoft Store, and Scoop's official line `Invoke-RestMethod -Uri https://get.scoop.sh | Invoke-Expression` after `Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser`; Chocolatey's line needs an elevated shell and is only shown; the rest of the route texts that name a manager (TeX, Julia, `llvm`) name it only when that manager is installed; Linux: the manager comes with the distribution, snapd and flatpak are installed with it) and runs the non-administrator one (Homebrew, Scoop) only with `--install-manager`, never with `--yes` alone.

**Unverified.** The package names were read from the package indexes of Debian 13, Ubuntu 24.04, Fedora 44, Rocky 10, Arch, openSUSE Tumbleweed and Leap 16, Alpine 3.24, Void, nixpkgs unstable, Gentoo, Guix, Homebrew, MacPorts, winget, Chocolatey, Scoop and Flathub on 2026-12-01; nothing was run on a real Fedora, Arch, openSUSE, Alpine, Void, Gentoo, Guix, NixOS, RHEL, macOS with MacPorts or Windows with Chocolatey or Scoop machine. Not verified from the documentation: the install flags of `nix`, `guix`, `snap` and `apk`, whether `choco` needs an elevated shell, which package owns `llvm-strip`, `7zz` and `pdftocairo` on Void and Gentoo, `llvm-strip` in the nix and Guix packages, `npm` in the Guix and Void Node packages, and the TeX name sets of Void, Guix, Gentoo and MacPorts. `nix profile install` needs the `nix-command flakes` features. The `.run` header uses the same table (`Platform.sh_missing_tools`): when a program or library it needs is missing it prints the names and the install command of the detected manager (with `apt-get update` or `apk update` first; without `sudo` or `doas` it says an administrator has to run it). After the commands the item is detected again, and one that is still absent (often a PATH that a new shell would see) is reported as a failure. Items that are `n/a` or `unavailable` here are never installed.

## bysl docs

```
bysl docs
```

Builds the site with Documenter.jl in `../docs/` (`julia --project=docs docs/make.jl`), strict: a broken cross-reference or an undocumented docstring fails the build. It first copies the READMEs of `src/`, `test/` and `dev/` into `docs/src/` (edit a README, never its copy) and writes the site to `../docs/build/`. `bysl precommit` runs the same build as its last step.

## bysl ci-run

```
bysl ci-run [--out DIR] [--skip-build | --defer-cleanroom] [--dry-run] [--threads N]
            [--only STEP,...] [--fit ID,...]
bysl ci-run --clean DIR [--dry-run] [--threads N] [--only STEP,...] [--fit ID,...]
```

The CI run of one system, the command a GitHub runner runs (see `bysl gh-ci` below for the controller). Steps, in order: **deps** (`bysl deps --yes`), **packages** (`Pkg.instantiate()` of `dev`, `test`, `docs`, `setup-wizard` and `tui/julia`), **tool-tests**, **unit-tests**, **tui-tests** (`npm test` in `tui/`), **wizard-tests** (instantiates `setup-wizard/`, then its tests), **fits** (`bysl fits run ID...`, only with `--fit`), **build** (`bysl pkg --out DIR`, with its clean room; `--defer-cleanroom` skips the clean room) and **report** (the path and the size in bytes of each installer of this system in `DIR`). The run stops at the first failed step; the rest show `skipped`, and the exit status is 0 only when every step passed. `--skip-build` runs the first six steps. `--defer-cleanroom` passes `--defer-cleanroom` to `bysl pkg`. `--out` defaults to `gh-ci-out` in the repository (ignored by git). The workflow and the release route: [CI](../guides/ci.md).

`--clean DIR` is the mode of the CI clean job. It runs **packages** (`dev` only), **audit** (not done: `bysl audit` reads a bundle folder, not an installer), **cleanroom** (`bysl cleanroom --installer FILE`, for the one installer of this system in `DIR`) and **marker**. The marker writes `FILE.clean-ok` next to the installer, with the lines `system=`, `sha256=`, `utc=` and `run=` (the `GITHUB_RUN_ID`, or `none`). It is written only when the steps before it passed. `--clean` is exclusive with `--out`, `--skip-build` and `--defer-cleanroom`.

```bash
bysl ci-run --dry-run                      # the steps and their commands, nothing runs
bysl ci-run --skip-build --threads 4       # the six test steps only
bysl ci-run --defer-cleanroom --dry-run    # the build step with --defer-cleanroom
bysl ci-run --clean clean-in --dry-run     # the clean-mode steps for the installer in clean-in
bysl ci-run --fit SASDJ66,SASDX52 --dry-run # deps, packages and the fits step
```

## bysl gh-ci

```
bysl gh-ci [SYSTEM ...] [--only STEP,...] [--fit ID,...] [--dry-run] [--no-wait]
```

The controller of the CI on GitHub. It runs on your machine, starts the workflow for a
snapshot of the working tree and waits for the result. SYSTEM is `linux-x64`, `linux-arm64`,
`windows-x64`, `macos-arm64`, `macos-x64` or `all`. No SYSTEM means all five. Any subset works.

The command takes the daemon lock of each chosen system. It commits a snapshot with a temporary
index, so your branch and index do not change. It pushes the snapshot to the branch
`gh-ci/<UTC yyyymmddHHMMSS>-<systems>`, finds the run of that commit and prints one line when a
job or its step changes. When the jobs of one system end, it prints `released: <system>`, and
that system lock is free at once: rerun one system with `bysl gh-ci <system>` while the others
still run. At the end it prints a summary, cancels the run if it still runs, deletes the branch
and releases the remaining locks. `--dry-run` prints the plan and runs nothing.
`--no-wait` stops after the run is found and keeps the run and the branch; delete the branch
when the run ends.

The exit status is 0 when every chosen system and its clean job passed, 1 when a job failed or
gh is missing or not logged in, 2 for a wrong name or option, and 3 when a chosen system is busy.
The details: [CI](../guides/ci.md).

```bash
bysl gh-ci --dry-run                       # the systems, the branch and the commands
bysl gh-ci windows-x64 macos-arm64         # two systems, then the summary
bysl gh-ci linux-x64 --no-wait             # start the run and keep it
```

### Rerun only what failed

A full CI run takes hours. Rerun only the step or the fit that failed:

- `--only STEP,...` runs only the named steps of `bysl ci-run`. `deps` and `packages` always run
  first. The step names are those of `bysl ci-run` (`tool-tests`, `unit-tests`, `tui-tests`,
  `wizard-tests`, `build`, `report`). `--fit` is the way to run the fits.
- `--fit ID,...` runs `bysl fits run ID...` in a step `fits`. It needs no build. With `--fit`
  alone, a run has only `deps`, `packages` and `fits`, and makes no installer.

Two fits on Linux arm64, then the summary:

```bash
bysl gh-ci linux-arm64 --fit SASDJ66,SASDX52
```

The branch is `gh-ci/<stamp>-linux-arm64__fit=SASDJ66,SASDX52`. The plan job of the workflow
reads the part after `__` and passes `--fit SASDJ66,SASDX52` to `bysl ci-run`. The rules: a fit
ID starts with a letter or a digit, has only letters, digits, `-` and `_`, and never contains
`__`. A bad name or ID fails with status 2 before anything is pushed. The details:
[CI](../guides/ci.md).

## bysl precommit

```
bysl precommit [--quick] [--dry-run] [--threads N]
```

The single entry point to run before a commit; a failing step does not stop the later ones and the exit status is 1 if any failed. Steps, in order: **tool-tests**, **pmv-mean**, **solute-index** and **residue-table** (the harvesters rewrite what is stale; the changed files belong in the commit), **unit-tests**, **concurrency-tests**, **whitespace** (trailing whitespace on the lines you changed, untracked files included, is stripped and reported, never a failure; only a leftover conflict marker fails), **default-settings** (the harvest of the defaults), **ts-format**, **ts-unused** ([Knip](https://knip.dev), config `knip.jsonc`: an unused dependency, file, export or type of `tui/` refuses the commit), **julia-format**, **line-length** (a line over 92 characters, a tab, or TypeScript, Julia or SCSS indented by anything but a multiple of 4 spaces refuses the commit; Julia lines that continue an expression after a trailing operator are exempt, JuliaFormatter aligns those), **results-table**, **q-units** (`bysl fits units`) and **docs-build** (the strict documentation build). `--quick` skips the Julia steps (unit-tests, concurrency-tests, default-settings, julia-format, docs-build). It never runs a fitting test or a benchmark.

**`pmv`** runs `dev/src/pmv/`, the 3D-RISM partial-molar-volume tools (conformers, AmberTools 3D-RISM with cSPC/E water and the KH closure, a Bayesian group correction fitted on measured solutes, candidate rows for `src/bulk-electron-density/polymers/`, and the redo of the old `estimated` rows). It is Julia (RDKit through RDKitMinimalLib.jl, no MMFF: several ETKDG seeds per run); only `run` and `batch` call the external AmberTools of `$AMBERHOME` (default `~/.conda/envs/amber26`). It is not part of `bysl precommit`: a run takes hours of every core. Every command needs `--out DIR`; the section "pmv: partial molar volumes by 3D-RISM" below has the commands, inputs, outputs, run times and the rebuild-from-scratch recipe.

## pmv: partial molar volumes by 3D-RISM

Reconstructs the partial molar volume (PMV, cm3/mol) of a solute that has no measurement,
for the `estimated` rows of the bulk-electron-density tables
(`src/bulk-electron-density/polymers/` and `non-biological/`). The tools: a 3D-RISM
driver, a Bayesian group correction fitted to measured solutes, and read-only diagnostics.
All of it is `dev/src/pmv/` (module `Pmv`, run as `bysl extract pmv --out DIR SUBCOMMAND
...`); it has no other file.

### Data inside `pmv.jl`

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

### Output folder

`--out DIR` is required (no default inside the repository) and holds everything the tool
generates: `DIR/work` (one folder per molecule and conformer, with the Amber files),
`DIR/results.tsv` (`name n mean sd buffer grid tolerance`, tab separated), `coefficients.json`
and `diagnostics/`. The global option goes BEFORE the subcommand. Deleting the folder loses
nothing but time (`fit` and `diagnostics all` rebuild their files).

### Install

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

### Method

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

### Subcommands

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

### Add a calibration solute

1. Append a line to each of the three calibration tables in `dev/src/pmv/` (`CALIBRATION_CSV`,
   `CALIBRATION_NAMES_CSV`, `CALIBRATION_SMILES_CSV`), padded to the column widths. Use the next free `K###` id, the measured PMV at 25 C and infinite dilution with
   its DOI in `source`, `fit = 1` (use `fit = 0` to hold it out of the fit).
2. `bysl extract pmv --out DIR run K091 SMILES NCONF CHARGE` (the id is the RISM name; 1 conformer for rigid
   molecules, 3 to 5 for flexible ones), then add its line to `RESULTS_CSV`.
3. `bysl extract pmv --out DIR fit`, then `diagnostics residuals` (a new solute with a large z is
   a sign of a missing group) and `diagnostics cv`.

### Estimate a new compound end to end

1. `bysl extract pmv --out DIR run NAME SMILES NCONF CHARGE` (charge of the species at the buffer pH, e.g. -1
   for a sulfonate; 6 to 10 conformers for flexible molecules, check `diagnostics conformers` afterwards).
2. `bysl extract pmv --out DIR fit` if `coefficients.json` is missing or the calibration changed.
3. `bysl extract pmv --out DIR estimate NAME SMILES` prints R, the correction and `V +- sd`.
4. `bysl extract pmv --out DIR row NAME SMILES COMMON IUPAC FORMULA CHARGE --alias ...` to look at the row,
   then again with `--apply` to write it. Put the run's numbers in the row's note (the note
   format above), and run `diagnostics tables` to confirm the row reproduces.

### Limits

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

## Clean-room install tests (`bysl cleanroom`)

The shipped installer is installed on a cold system (no Julia depot, no tools on the PATH,
an empty home, no WSLg display). BAYSOL starts there, runs a short fit and is uninstalled.
This is not part of `bysl precommit`: it needs the built installer and downloads root file
systems. Its unit tests (`dev/test/test-cleanroom.jl`, group `cleanroom`) need no VM.

```bash
bysl cleanroom --help
bysl cleanroom --dry-run --target ubuntu --installer FILE   # the plan and every command
bysl cleanroom --installer FILE                             # every target (below)
bysl cleanroom --target alpine --installer FILE             # the refusal check only
bysl cleanroom --installer FILE --workload DIR --project SASDMJ9   # adds the short fit
bysl cleanroom --runner --installer FILE                    # Windows: this machine, no Sandbox
```

`FILE` is the squashfs `.run` on Linux (it needs FUSE), the `.exe` on Windows.

On Windows, the clean room uses the Windows Sandbox. `--runner` replaces it with the runner
target: a fresh user installs the `.exe` on this machine, runs a silent install, a fit and a
`/KEEP` install (the file must stay), then removes the install. A GitHub runner without a
Sandbox selects the runner target by itself (`GITHUB_ACTIONS=true`). The runner target is a
weaker clean system: the build tools stay on the machine (the fresh user hides the depot and
the PATH tools, not the files). The wizard exit codes 23, 22, 130 and 1 are not tested there,
because the silent install does not start the wizard.
`--cache DIR` holds the root file systems (checked by SHA-256 on every download) and the
scratch of the runs.

The file decides the runs. A skipped run is a failure: it prints `FAILED (skipped): <target>:
<reason>` and `bysl cleanroom` exits 1, because an install that was not tested is not a pass.
The dry run lists every plan and exits 0.

**Targets** (both processors; `LINUX_TARGETS` in `dev/src/cleanroom/targets.jl`):

| Kind | Targets |
|---|---|
| install and fit | Ubuntu 24.04 and 22.04, Debian (current) and 12, Fedora, AlmaLinux 10 and 9, Rocky 10, Amazon Linux 2023, Red Hat UBI 9 minimal, openSUSE Tumbleweed, Arch (on arm64 a community build of Arch Linux ARM), Void, Gentoo, Slackware |
| must be refused | Alpine and Void musl, Rocky 8 (glibc 2.28), the Nix image (no standard loader) |

Not covered, by decision: derivatives that share a base above (Mint, Pop!_OS, Kali, Manjaro,
the Ubuntu flavours), openSUSE Leap, openEuler, Azure Linux, and systems that run containers
only (Talos, Flatcar, distroless, Guix System). The Nix image is a stack of layers, which
`wsl --import` cannot read: a WSL run leaves it out.

| Host | Plans |
|---|---|
|---|---|
| Windows x86-64, `.exe` | the Windows Sandbox (a failure with the enabling command when `WindowsSandbox.exe` is missing) |
| Windows x86-64, `.run` | each WSL target: `wsl --import` of a fresh distribution `baysol-clean-<target>`, removed in a `finally` |
| x86-64 WSL that cannot make user namespaces, `.run` | the WSL targets through `/mnt/c/Windows/System32/wsl.exe`; the installer and the workload are copied to the Windows side first (the distributions read the Windows drives only); `--cache` is on the Windows side (default: the `cleanroom` folder of `%LOCALAPPDATA%\baysol-cache\_structures`) |
| Linux (x86-64 or arm64, WSL or not), `.run` | each target in a rootless user namespace (below) |
| macOS, `.dmg` | one sandboxed run on the host (below) |
| Windows arm64 and other systems | failed skips |

**macOS** (`dev/src/cleanroom/macos.jl`) is not a clean machine: it is the host's macOS with
`sandbox-exec` hiding the builder's home, `/opt`, `/usr/local`, `/Applications`, TeX and the
Command Line Tools, an empty environment and an empty home in a temporary folder. It marks the `.dmg` as downloaded,
runs `Install BAYSOL.command --no-setup` (with and without `--keep`, and once more into the
same folder, which must be refused), checks that the mark is cleared and every installed
binary has a valid signature and the package's architecture, then runs `baysol version`, `baysol-tui --help` and the short
fit. Gatekeeper's own prompt cannot be driven: the ad-hoc signed download is rejected and
the user must approve it. Not covered: the setup wizard, the installer's Homebrew,
applesauce and iTerm2 branches (each is answered no), the host's preferences, keychain,
privacy permissions and daemons, and older versions of macOS.

The Linux runner unpacks the target's root file system (the `arm64` file on an arm64 host)
with `unshare --map-root-user --map-auto tar`, device nodes left out. Each step then runs in
`unshare --mount --pid --fork` and `chroot` with an empty environment: `/dev` and `/proc`
mounted, `resolv.conf` copied, the installer's folder bound at `/mnt/host` and the workload
folder at `/mnt/workload`; the network is the host's. The tree is removed in a `finally`. It
needs util-linux `unshare`, `newuidmap` (the uidmap or shadow-utils package) and a range for
the user in `/etc/subuid`; no sudo and no container runtime, and a root process needs no
namespace. `userns_available()` probes this, and `bysl cleanroom` picks the runner by it.

Each Linux target runs as a non-root user with an empty environment (`env -i`): (a) the `.run`
without `fuse3` exits 1 and names the install command and unpacks nothing; (b) what it names is
installed as root and the `.run` unpacks with `--keep --no-setup`; (f) on a copy in the
tester's home, the `.run` without `--keep` is removed after the install (exit 0); (g) on
another copy, `--keep` keeps it; (c) `baysol version` in an empty home runs twice, the first
and the next time are reported; (d) `baysol tui --help` (Windows: `baysol-tui.exe --help`), then the short fit (`baysol run`, few
draws) when `--workload` is given; (e) the install is removed and the home must list as
before. A system BAYSOL cannot run on checks only that the `.run` stops, names glibc and unpacks
nothing. The
Windows Sandbox copies the `.exe` into a writable folder and runs that copy silently without
`/KEEP`: the result must show `SELFDELETE 0` (the copy is gone, waited for up to 90 s). Then
the version, the TUI help and, with `--workload`, the fit; the host waits for the `EXIT` line
of the result file. The wizard path (`setup --installer`, a terminal or a window) is not run
by either runner: nothing here drives a terminal or a GUI.

The build's last step is `bysl cleanroom --installer ARCHIVE` (see `bysl pkg`): a failure
fails the build, the archive stays, and `bysl pkg --resume` writes it again. Its prerequisites
are preflight rows of `bysl pkg`: a Windows host needs the Windows Sandbox (with the enabling
command and "then reboot" when it is off), `wsl.exe` and the cache folder writable; a Linux
host, WSL included, needs the cache and user namespaces (on WSL: the `uidmap` package). A
macOS host has no runner, and neither does a Linux host without user namespaces, so their
full build is refused at preflight, before any stage runs (`--stage` runs no clean-room step
and no preflight row of it).

## Requirements

`julia` (or `JULIA=/path/to/julia`) for everything. `bysl plots` needs a TeX Live installation (`lualatex` or `xelatex`, and `luaotfload-tool` for the fonts) and, for SVG, PNG and JPEG, poppler's `pdftocairo`. `bysl extract formfactor` runs in the root project, which has SQLite.jl.

## Reports

The run log (`test/fitting_tests/<ID>/<ID>.LOG`, one file per fitting-test folder, tracked in git, a section for each run) is the one file the tools read: flat tab-aligned `name<TAB>value` rows (the timing table as a person reads it, between `--- timing ---` and `--- machine ---`), see `BAYSOL.writeLog` and the Pipeline README. `src/report.jl` turns a section into the map of numbers every tool uses (`parse_log`); older revisions keep their results in `res*.txt` text reports (the timing table printed the stages of the static build in the order the pipeline recorded them, a stage's note in square brackets on the lines under it), which `parse_report` reads. No tool reads a workbook.


| Stage (depth 1 of the static build)                             | When                                                                                   | Note                                                                                                                                                                                                                         |
| ----------------------------------------------------------------- | ---------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `resolveStruct`                                                 | always                                                                                 |                                                                                                                                                                                                                              |
| `components`                                                    | always: the component table load and the lookups (builtin table, cache, RCSB download) | `[17 residue names: 17 builtin, 0 cache, 0 download]`                                                                                                                                                                        |
| `structure checks`                                              | always                                                                                 | `[N chains relabelled, M duplicate atoms dropped, K dummy-like findings]`                                                                                                                                                    |
| `classify`                                                      | with hydrogens                                                                         | `[nucleic: AMBER, titration none]`, `[mixed: PARSE, titration propka]`, `[protein: PARSE, titration propka]`, then optional `; N legacy-named ...`, `; N chains relabelled`, `; N dummy-like residues (undefined behaviour)` |
| `propka`                                                        | protein-only and mixed inputs                                                          | `[cache hit]` / `[cache miss]`                                                                                                                                                                                               |
| `pdb2pqr`, `pdb2pqr (nucleic, none)`, `pdb2pqr (mixed, propka)` | one of the three per run (protein-only, nucleic-only, mixed)                           | `[cache hit]` / `[cache miss]`                                                                                                                                                                                               |
| `modified nucleotide hydrogens`                                 | only when the structure has modified nucleotides                                       | `[14 residues: 14 hydrogenated through their base, 0 without a base; 149 hydrogens placed, 232 in the free components' formulas]`                                                                                            |
| `modified amino acid hydrogens`                                 | only when the file has modified amino acids (HETATM, e.g. MSE), on every route         | `[20 residues: 20 hydrogenated through their parent, 0 without a parent; 183 hydrogens placed]`                                                                                                                              |
| `heavy atoms`                                                   | with hydrogens                                                                         | `[N in, N out; R restored, A added by pdb2pqr]`                                                                                                                                                                              |
| `loadMolecule`, `SASA`, ...                                     | always                                                                                 |                                                                                                                                                                                                                              |

How the tools read them (`src/report.jl`, by stage name over the `--- timing ---` block of the run log; a run that lacks a stage, or to which it did not apply, has `""` for it):

- **Keys.** Seconds: `:components`, `:struct_chk`, `:classify`, `:propka`, `:pdb2pqr`, `:moded_hyd` (nucleotides), `:modifiedAminoHydrogens`, `:heavy_atoms` (and the existing `:resolveStruct`, `:loadMolecule`, ...). `:pdb2pqr` is the `pdb2pqr*` stage of the run, whichever of the three variants it was (the patterns match on the prefix, like `propka*`); a run records exactly one. `:componentDownloads` is the `N` of the components note. The notes themselves are in the `stage_notes` of a run (a map from stage name to note; see `stage_notes` in `report.jl`), not among the ordered keys, so the TSV (`bysl results table --tsv`) and `--csv-all` outputs (numbers only) do not change shape.
- **Wall clock without external tools (`:wall_ex`, the convention of every comparison).** wall clock minus `:startup` (process start to `seedModel`) minus `:plot_timing` minus `:propka` minus `:pdb2pqr` (every `pdb2pqr*` stage) minus, only when `:componentDownloads` is above 0, the seconds of `components` (a download is network time, and the stage cannot separate it from the table load; a lookup that downloaded nothing is computing and stays in). Everything else (`classify`, `modified amino acid hydrogens`, `structure checks`, `heavy atoms`, `modified nucleotide hydrogens`, `resolveStruct`) is in-process work and stays in the wall clock. A stage a report lacks contributes nothing, so the 53 reports of the original suite give exactly the numbers they always gave.
- **`bysl results compare`.** The timing table has a row for each stage above (a stage no report of a column has shows `-`, not 0, and its ratio `n/a`; the `pdb2pqr (any variant)` row sums the variant of each run). Below it, the stage notes of the judged revision for every fit that is not a protein-only run with all caches hit (nucleic and mixed fits, a `cache miss`, a download), so the cache and the nucleotide counts behind a time are visible. `bysl results compare --bench` sums the stages by name prefix (`pdb2pqr` takes all three variants; the two `modified ... hydrogens` stages are separate prefixes) and shows a stage that a run did not have as `-`.
- **`profile-seed.jl`** (`bysl fits profile`) prints every static stage with its note.

## Sampler Diagnostics

`bysl fits diagnose` has three parts: `--residuals` (are the residuals at the MAP white) and two that answer "where do this fit's divergences and slow mixing come from?": `--report` (one NUTS chain started at the MAP, with the MAP search, the Hessian and the shape of the posterior around it) and `--chains` (the chains `runModel` actually runs, one line each: eight at the start, then up to a few more started at optima that carry mass; `--retry 1` shows the longer rerun `infer` does when R̂ is above 1.01). The output below is a real run on SASDX52 (16,882 atoms, `lMax` 38, 137 binned points), at the defaults of `runModel` (300 warm-up, 700 draws, target acceptance 95 %). Each numbered block says what it shows and how SASDX52 reads. Lines left out are marked `[…]`.

```bash
bysl fits diagnose --report SASDX52
bysl fits diagnose --chains --seeds 6252506411145483830 SASDX52
bysl fits diagnose --chains --retry 1 --seeds 6252506411145483830 SASDX52
```

`6252506411145483830` is the `rngSeed` row of the fit's own run log, so `--chains` replays that very run; without `--seeds` the seed is 7. The thread count does not change any number.

### Part 1: --report

**1. The fit.** What was loaded: the number of fitted points, atoms, `lMax`, the c1 tolerance, the support of the sampled contrasts, and the χ² of the deposited reference curve on our q set (a floor to compare the fit against).

```text
SASDX52   nQ=137  nAtoms=16882  lMax=38  c1 tol=1.0e-8
δρ₃ support = [-11.35, 2.839]   δρ₁,₂ support = [-10.0, 2.0]
reference curve on our q-set (n=409): χ²_red raw = 0.699, with free scale+offset = 0.701
```

**2. The MAP search and the NUTS run.** `nOk/nStarts` is how many of the L-BFGS starts made gave a result (64 random starts, then a second round of jittered starts around the optima of the first; block 5 lists the 64) and `nModes` how many distinct optima they found. The NUTS line is one chain started at the MAP: the step size ε before and after adaptation, the leapfrog steps and tree depth, and the number of divergent transitions. The window means show whether the trees grow or shrink during warm-up; acceptance should sit at the target (0.95) and `|ΔH|`, the energy error, should be small.

```text
MAP search: 0.1s  nOk=70/70  nModes=2  whitened=true
NUTS: 0.1s  init ε=1.6  final ε=0.4087  mean nSteps=11.8 mean depth=3.33  frac(depth≥10)=0.000  diverged=2
mean nSteps by window: [1:75]=12  [76:450]=12  [251:300]=10  [301:1000]=12
mean accept = 0.927   mean |ΔH| = 0.070
```

**3. Is the Laplace whitening right?** The sampler works in coordinates `w` where the posterior is meant to be a unit Gaussian. `sd` should be near 1 for every axis; the eigenvalues of the draws' covariance say the same without the axes; `skew` away from 0 means a lopsided direction; `ESS` is the effective sample size per axis. The last two lines compare log π at the optimizer's mode with the draws (for a 4-D Gaussian the median draw sits about 1.7 below the mode) and the sampled spread with the Laplace one in the optimizer's coordinates.

```text
post-warmup w: sd = [0.9863, 1.556, 2.145, 1.218]   (1 = the Laplace whitening is right)
  cov(w) eigenvalues = [0.9438, 0.98, 1.236, 6.32]   skew = [0.2042, -0.1343, 1.292, -0.2866]   ESS = [568.7, 44.39, 86.5, 209.9]
ℓπ at L-BFGS mode = 855.8603   best draw = 855.7956   median draw = 854.1010   (4-D Gaussian: median ≈ mode − 1.7)
sampled sd in z / Laplace σ_z = [0.9863, 1.083, 1.074, 2.047]
```

**4. How far each parameter is from its support bound.** In posterior standard deviations. A parameter within a few sd of a bound is cut by the prior's support and its posterior is not Gaussian there.

```text
coordinate   median ξ       sd ξ     distance to nearest support bound / sd
  ρₑ         0.34061    0.000194       1.76e+03
  δρ₁       -0.23194      0.0834           26.8
  δρ₂        -3.4491         1.1           4.97
  δρ₃         1.4416        2.13          0.657
```

**5. The 64 L-BFGS starts.** One line per start in the optimizer's coordinates: the final `f = −log π`, the iterations, whether it stopped on the gradient (`g_conv`) or on the iteration limit, how much the gradient changes between the working c1 tolerance and a much tighter one (a small value means the stop is not a gradient-error artefact) and c1 at the end. Starts that end on the same `f` found the same optimum.

```text
  start 1: f=-831.7659 iters=500 g_conv=false iter_limit=true |∇f(tol) − ∇f(ref)|∞=0.00e+00 c1=1.0875
  start 2: f=-831.7659 iters=500 g_conv=false iter_limit=true |∇f(tol) − ∇f(ref)|∞=3.17e-04 c1=1.0875
  start 3: f=-855.8603 iters=117 g_conv=true iter_limit=false |∇f(tol) − ∇f(ref)|∞=5.91e-06 c1=1.2335
  start 4: f=-831.7659 iters=119 g_conv=true iter_limit=false |∇f(tol) − ∇f(ref)|∞=1.43e-04 c1=1.0875
  […]  (60 more lines, same format)
```

**6. The Hessian at the mode.** Eigenvalues of the second derivative of `f` in the optimizer's coordinates (floor 1.0). Pass 1 is the Hessian used for whitening; pass 2 repeats it at several finite-difference step sizes to show it is stable.

```text
MAP Hessian eigenvalues (floor 1.0): pass 1 = [0.6629, 3.194, 19.44, 1319]
  pass 2, step 0.30·σ_lap: [1, 2.967, 20.16, 1342]
  pass 2, step 0.10·σ_lap: [1, 2.957, 19.65, 1334]
  pass 2, step 0.03·σ_lap: [0.9999, 2.966, 19.57, 1332]
  pass 2, step 0.01·σ_lap: [1, 2.97, 19.54, 1330]
```

**7. Shape along each whitened axis.** `Δf/(s²/2)` at displacements `s` (in whitened sd) from the mode: 1 everywhere is a Gaussian, above 1 is steeper than the whitening assumed (a wall), below 1 is flatter (a tail). The scans below it report, per axis, the noise from the c1 tolerance, the median and maximum curvature `f''` and the range of the profiled c1, with `jumps` counting discontinuities of c1 (a jump would break the gradient).

```text
Δf/(s²/2) along whitened axes (1 = Gaussian), s = -10,-5,-3,-2,-1,-0.5,0.5,1,2,3,5,10
  w1:        1        1        1        1        1        1        1        1        1        1        1        1
  w2:    0.714    0.727    0.852    0.988     1.02     1.01     0.99    0.985    0.995     1.05     1.66     3.66
  w3:     2.36       13     3.27     2.02     1.37     1.16     0.87    0.768    0.617    0.512    0.381     0.24
  w4:    0.384    0.589    0.717    0.796     0.89    0.942     1.06     1.13     1.29     1.47     1.98        5
  w1 scan: c1-tol noise=8.55e-10  f''(median)=1 f''(max)=1 at s=1.88  c1 range=[1.2327,1.2342] jumps=0
  w2 scan: c1-tol noise=1.04e-09  f''(median)=0.997 f''(max)=2 at s=2.98  c1 range=[1.2046,1.2389] jumps=0
  w3 scan: c1-tol noise=1.03e-09  f''(median)=0.997 f''(max)=19.6 at s=-2.98  c1 range=[1.2170,1.2461] jumps=0
  w4 scan: c1-tol noise=7.37e-10  f''(median)=0.999 f''(max)=2.87 at s=2.98  c1 range=[1.2255,1.2420] jumps=0
```

**8. The distinct optima.** Each optimum with its position ξ, the Hessian eigenvalues and its Laplace log-mass, `−f − ½ log det H`, and the difference from the best: a mode that merely exists is told from one that carries probability.

```text
distinct optima: 2
  mode 1: f=-855.860 ξ=[0.3406, -0.2077, -3.239, 1.172]  H-eig=[0.9999, 2.96, 19.16, 1332]  log Laplace mass=850.244 (Δ vs best = 0 nats)
  mode 2: f=-831.766 ξ=[0.3406, 0.753, 1.627, -5.62]  H-eig=[0.9955, 1.213, 3.198, 90.48]  log Laplace mass=828.838 (Δ vs best = -21.4 nats)
```

**9. Gradient error and the stable step size.** The first line is the error the c1 tolerance puts in the gradient NUTS uses, against the size of the gradient (error ≪ gradient means it is not the cause of trouble). The second is the largest curvature `λ_max` along the draws and the step size ε a leapfrog integrator is stable for at that curvature, against the ε the sampler adapted.

```text
gradient error from the c1 tolerance in w: min/median/max = [0, 6.698e-05, 0.001394]  vs |∇ℓπ| median = 1.63   (posterior-scale gradient ≈ 1)
local λ_max(−∇²ℓπ) min/median/max = [0.9999, 1.139, 63.91]  → stable ε < [0.2502, 1.874] (worst, median);  adapted ε = 0.4087
```

### Part 2: --chains

One line per chain of `infer`, the chains `runModel` pools, for the run with the run's own `rngSeed` (the `run` sheet). The first eight chains are fixed: two at the MAP and three mirrored pairs further out. Chains after the eighth are started at optima that the harvest of the first chains' draws found to carry mass (see below), and their `start σ` is the optimum's distance from the MAP. Columns: `start σ`, the distance of the chain's start from the MAP in posterior sd (negative is the mirrored chain of a pair); `mode`, the posterior mode it settled in; `pooled`; `kept`, its post-warm-up draws that the pool keeps (a chain in a mode with no mass keeps none); `div` and `div%`, divergent transitions among them; `warm-up div`, divergences during warm-up (not part of the posterior); `ε`, `steps` and `accept`, its mean step size, leapfrog steps and acceptance; `mean log π`. After the table, every divergent draw: chain, iteration, ξ = (ρₑ, δρ₁, δρ₂, δρ₃), log π against the chain's median, leapfrog steps and tree depth.

**10. The run `runModel` does** (300 warm-up, 700 draws):

```text
SASDX52: 10 chains, 300 warm-up + 700 draws, rngSeed 6252506411145483830, δ 95
chain  start σ   mode  pooled  kept  div  div%  warm-up div       ε  steps  accept   mean log π
    1    +0.00      1  yes      700    0   0.0            1  0.2561   14.6   0.980       853.72
    2    +0.00      1  yes      700    1   0.1            4  0.2429   13.0   0.944       853.68
    3    +4.00      1  yes      700    0   0.0            4  0.1704   18.9   0.985       853.64
    4    -4.00      1  yes      700    0   0.0            4  0.2886   10.7   0.952       853.50
    5   +10.00      1  yes      700    0   0.0            3  0.4885    7.3   0.953       853.37
    6   -10.00      1  yes      700    0   0.0            4  0.0849   39.4   0.979       853.59
    7   +20.00      2  yes        0  no post-warm-up draws kept (negligible mode)
    8   -20.00      1  yes      700    1   0.1            5  0.5129    6.8   0.933       853.61
    9    +5.43      1  yes      700    3   0.4            3  0.3687    9.9   0.947       853.31
   10    +5.43      1  yes      700    0   0.0            3  0.2283   15.2   0.976       853.58
pooled kept draws: 6300, divergent: 5 (0.08 %)
divergent draws:
  chain 2 iteration 616  ξ = [0.34048, -0.40858, -5.7518, -6.1068]  log π +853.76 vs chain median +854.01  steps 14  depth 3
  chain 8 iteration 439  ξ = [0.34071, -0.23005, -2.8651, 2.5518]  log π +853.26 vs chain median +854.00  steps 9  depth 3
  chain 9 iteration 507  ξ = [0.34036, -0.14617, -2.2836, 2.7934]  log π +849.58 vs chain median +853.73  steps 11  depth 3
  chain 9 iteration 584  ξ = [0.34106, -0.31662, -5.6875, -3.7399]  log π +849.42 vs chain median +853.73  steps 11  depth 3
  chain 9 iteration 688  ξ = [0.34038, -0.52483, -7.2085, -5.0625]  log π +846.99 vs chain median +853.73  steps 4  depth 2
```

**11. The retry** (`--retry 1`: 2000 warm-up, 2000 draws, seeds derived from the run's, as `infer` does when R̂ is above 1.01):

```text
SASDX52: 9 chains, 2000 warm-up + 2000 draws, rngSeed 6252506411145483830, δ 95
chain  start σ   mode  pooled  kept  div  div%  warm-up div       ε  steps  accept   mean log π
    1    +0.00      1  yes     2000   26   1.3            9  0.2622   11.7   0.909       853.64
    2    +0.00      2  yes     2000  886  44.3            7  0.1827    8.9   0.405       853.24
    3    +4.00      1  yes     2000    4   0.2            7  0.3180   10.7   0.957       853.55
    4    -4.00      1  yes     2000   16   0.8            8  0.3053   11.4   0.952       853.76
    5   +10.00      1  yes     2000    4   0.2            8  0.5052    6.5   0.917       853.73
    6   -10.00      1  yes     2000   23   1.1            8  0.2737   11.8   0.918       853.53
    7   +20.00      3  yes        0  no post-warm-up draws kept (negligible mode)
    8   -20.00      1  yes     2000    2   0.1            5  0.2619   12.3   0.965       853.53
    9    +5.42      1  yes     2000    9   0.5            4  0.2907   11.6   0.942       853.51
pooled kept draws: 16000, divergent: 970 (6.06 %)
divergent draws (first 12 of 970):
  chain 1 iteration 3046  ξ = [0.3406, -0.39279, -4.999, -6.5333]  log π +854.76 vs chain median +853.96  steps 3  depth 1
  chain 1 iteration 3049  ξ = [0.3406, -0.36977, -4.8604, -6.2187]  log π +855.33 vs chain median +853.96  steps 4  depth 2
  […]  (10 more, all chain 1)
```

## Benchmarks: cold start and steady state

Performance claims in this repository are measured from a **cold state** and reported next to a **steady state**, so a speedup never comes from a cache that a user does not have on first use.

```bash
bysl fits bench --approved --state cold --out test/baselines/<name>.json SASDMJ9 `SASDTK5:fit3_model1` SASDN32
bysl results compare --bench new.json     # against the latest release's baseline
```

The cold state's temporary directory is deleted when the run ends (also on failure; the links to your depot are unlinked, never followed); `--keep` leaves it in place.

### What "cold" wipes

`bysl fits bench --state cold` never touches your real depot, cache or repository. It builds, in a temporary directory:


| wiped (absent in the cold state)                                                                                                               | kept (a user has it after installing)                                                                                |
| ------------------------------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------- |
| the Julia compiled caches (`compiled/`), so BAYSOL and its dependencies are precompiled for real                                               | package sources, artifacts, registries (`packages/`, `artifacts/`, `registries/`, `clones/`)                         |
| the cache (downloaded PDBs, `.pka` and protonated-PDB outputs; the cold state uses a cache folder of its own): propka and pdb2pqr run for real | the provisioned conda environment (`conda_environments/`): provisioning is a one-off network cost, not measured here |
| result files (`res*.xlsx`, figures; the run logs `*.LOG` are tracked), `docs/`, `sources/`, `manuscript/`, any local sysimage                  | tracked and untracked-unignored files of the working tree                                                            |

### What is reported

For each fit, in a fresh process (`child.jl` does the fit **twice** in one process):

- **install**: `Pkg.instantiate()` + `Pkg.precompile()` seconds (zero extra work in the warm state);
- **using BAYSOL**: loading the precompiled package;
- **first fit**: script prelude and `seedModel` (`seedS`), then `runModel` (`runS`), with the per-stage
  seconds, compile seconds and GC seconds from the pipeline's own `Timing` log;
- **steady fit**: the second fit, with everything already compiled.

Both fits run with the same pinned `rngSeed = 1` (`RNG_SEED` in `child.jl`; the JSON records it, and the number of chains), so a benchmark repeats the same work. A fresh seed each time does not: the MAP search can find a second optimum, which starts two extra chains and costs 60 to 90 % of `runModel` (on `SASDTK5:fit3_model1` about one seed in six). The same seed in two revisions is the same work only while the model inputs are the same: a change of the buffer table changes a prior, and so the starting points. Check `nChains` in both results before reading a difference as speed. `--threads N` sets `JULIA_NUM_THREADS` for the measured process (the v0.3.0 baseline was 4).

Keep the two apart: first-fit minus steady-fit is compilation, and PrecompileTools-style work trades first-fit time for install time, so both rows must be compared. Never quote a warm-state number as what a user gets. The report convention of the fitting tests (wall clock excluding propka, every pdb2pqr stage and a component download; see the stage section above) is unchanged; in the cold state those stages run for real and appear as their own rows.

### Rules

- **Benchmarks are only run with the repository owner's explicit approval, per run, because they need a quiet machine.** `bysl fits bench` prints its plan unless `--approved` is passed, and `--approved` is added only after the owner has said yes to this run (a safeguard against careless runs, not a security measure).
- One process at a time, a quiet machine (for example: check for `DisplayLinkManager` and `baloo` CPU use first), no parallel runs.
- Compare like with like: a cold run against a cold run of an earlier commit (use `git worktree`/`git stash` to build the earlier tree), never against warm numbers or the committed run logs (`*.LOG`) timings, which are warm-cache.
- [`../test/baselines/`](../test/baselines/README.md) holds the machine-specific reference run of each release (the default for `bysl results compare --bench` is the latest release's; host and CPU are recorded in `meta`); compare only within a host.
