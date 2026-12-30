# Continuous integration

This guide describes the CI workflow, the controller `bysl gh-ci`, the runner command
`bysl ci-run`, and how a built installer reaches the owner. The workflow file is
`.github/workflows/ci.yml`.

## Who can run the CI

The workflow has no `pull_request` trigger. Only a push to a branch `gh-ci/**` starts it.
Only people with write access to the repository can push these branches.
A person without write access who wants the CI must fork the repository. The fork runs the
workflow on that person's own account and uses that person's minutes. The owner can also give
that person write access. The workflow uses no secret. The release is a draft. Only people
with write access can see a draft. A self-hosted runner is not used, because a fork pull
request could run code on it.

## The jobs

The workflow `ci.yml` has the job `plan` and one job for each system. Each system job calls the
workflow `system.yml`, which has the jobs `build`, `continue`, `finish` and `clean` of that one
system. A system goes on to its next job as soon as its own job ends. It never waits for another
system, so a fast system ends early and a slow one does not hold the others back. GitHub names the
jobs `<system> / <job>`; `bysl gh-ci` removes the part before ` / `. It starts on a push to
`ci` or to a
branch `gh-ci/**`, and on a manual start. It does not run `bysl precommit`. That is a check before
a commit, and the developer runs it on the developer's own machine.

- **plan** runs on `ubuntu-24.04`. It reads the branch name. A branch `gh-ci/<stamp>-<systems>`
  names the systems: `all`, or the names joined with `+`. Any other branch means all five. It
  makes the lists of the chosen systems that the system jobs read. An unknown name fails the job. A part after `__`
  gives the options `only=<steps>`, `fit=<IDs>` and `seeds=<numbers>`; see "Rerun only what
  failed". The plan
  passes them to `bysl ci-run` in the build and clean jobs.
- **build** runs for each chosen system: `linux-x64`, `linux-arm64`, `windows-x64`,
  `macos-arm64` and `macos-x64`. Each runner runs `bysl ci-run --threads 4 --out gh-ci-out`.
  The Windows and macOS runners add `--defer-cleanroom`: their clean room does not run here.
  When the command passes, the job uploads the installer to a draft release.
- **clean** runs for each chosen system among `windows-x64`, `macos-arm64` and
  `macos-x64`. It starts after the `build`, `continue` and `finish` jobs of its own system. It
  does not run when that chain made no installer. Each
  clean job downloads the installer of its own system from the draft release, runs
  `bysl ci-run --clean clean-in`, and uploads the marker file `FILE.clean-ok` to the same
  release. An empty matrix skips the job. A run with `--fit` and no `build` makes no installer,
  so the clean jobs and the release upload are skipped.

The runners do not stop each other: `fail-fast` is off. A failed runner does not cancel the
others. A new push to the same branch cancels the older run of that branch.

## One code target on x86-64

The result of a marginal fit depends on the code that Julia compiles and on the BLAS kernel.
The CI thus gives every x86-64 job the same two settings:

- `JULIA_CPU_TARGET=haswell`, so a compiled package of the cache does not depend on the CPU
  of the runner that made it. The cache holds the depot of the developer tool only. The job
  `build` saves it and the later jobs of the same run restore it. No other run uses it.
- `OPENBLAS_CORETYPE=Haswell`, so OpenBLAS uses one kernel.

`bysl fits run` and `bysl fits diagnose` set them too and start Julia with `-C haswell`.
ARM systems keep the defaults. The shipped program does not change: `bysl pkg` builds it for
the target `generic`.

## Start the CI from your machine: bysl gh-ci

`bysl gh-ci` starts the workflow for the working tree and waits for the result. It runs on a
developer's machine. It needs `git`, and `gh` logged in with `gh auth login`.

```
bysl gh-ci [SYSTEM ...] [--only STEP,...] [--fit ID,...] [--seeds S,...] [--dry-run] [--no-wait]
```

SYSTEM is one of `linux-x64`, `linux-arm64`, `windows-x64`, `macos-arm64`, `macos-x64`, or
`all`. No SYSTEM means all five. Any subset is allowed. A name that is given twice counts once.
The systems run in the fixed order above. `--only` and `--fit` choose the steps of the run; see
"Rerun only what failed".

The steps, in order:

1. The daemon takes the lock of each chosen system. It takes all of them or none. A busy system
   refuses the call at once, and the command exits with status 3.
2. The command commits a snapshot of the working tree. It uses a temporary index. Your branch,
   your index and your files do not change.
3. The command pushes the snapshot to the branch `gh-ci/<UTC yyyymmddHHMMSS>-<systems>`. An example
   is `gh-ci/20261211041500-windows-x64+macos-arm64`.
4. The command finds the run of that commit. It looks for up to 2 minutes. It prints the URL of
   the run.
5. The command watches the run. It prints one line each time a job or its current step changes.
   When the jobs of one system end, it prints `released: <system>`. That system lock is free
   at once.
6. The command prints a summary table. Each chosen system shows `ok` or
   `FAILED (<step name>)`. The rows of `windows-x64`, `macos-arm64` and `macos-x64` also show
   the result of their clean job. When a build passed, the command prints the draft release
   tag `build-<run number>`.
7. The command cancels the run when it still runs. It deletes the branch. It releases the
   locks.

Options:

- `--dry-run`: prints the systems, the branch and every command. It runs nothing and takes no
  lock.
- `--no-wait`: stops after step 4. It keeps the run and the branch, because the run needs the
  branch. Delete the branch with `git push origin --delete <branch>` when the run ends.

Exit status:

- 0: every chosen system and its clean job passed.
- 1: a job failed, or `gh` is missing or not logged in.
- 2: a wrong system name or a wrong option.
- 3: a chosen system is busy. Another run holds its lock.

The daemon takes the system locks. A system lock is not a heavy lock. Two runs with systems
that do not overlap can run at the same time.

A system is free again when its jobs end. Its build job and, for `windows-x64`, `macos-arm64`
and `macos-x64`, its clean job must end. When the build job fails, the system is free at once:
the controller does not wait for a clean job of that system, even when GitHub still runs it.
The other locks of the run stay held until their jobs end. To rerun one system while the
others still run, start `bysl gh-ci <system>` again. Linux has no clean job; its build job alone
frees its lock. If the controller ends before a system is released, the daemon frees the rest.

## See the state of the runners

`bysl daemon status` shows each of the five runners: `idle`, `polling`, `running`, `completed`
or `failed`. `polling` means that the system waits for a machine that GitHub has not given yet.
It takes the newest run of the CI workflow that covers the system. It asks GitHub, so it shows a
run of `bysl gh-ci`, of a plain `git push` and of another machine. A running or failed system also
shows its job (`build`, `continue`, `finish`, `clean` or `queued`) and the run number. `idle` means no run, or a cancelled run. When `gh` cannot answer, the output
says that the state is unknown.

## The build logs

`bysl pkg` writes a record of each finished build to
`dev/build-logs/v<version>-<release name>/baysol-<version>-<system>.LOG`. The job that ends a
build (`build`, `continue` or `finish`) saves that file as the artifact `build-log-<system>`. A
job that hands the build over to the next job saves nothing, so a handover pushes no log. When
the whole chain of the system has passed (`build`, `continue`, `finish`, and `clean` where the
system has one), the job `logs <system>` commits the file to `master` and replaces the file of
the same name. Each system pushes its own file as soon as it ends, so a system does not wait for
the others. A failed `logs` job fails `bysl gh-ci`. The commits come from the CI run itself:
pull before your next push.

## A system that gets no runner

GitHub has a limited number of macOS arm64 machines. A job that finds none in 15 minutes ends as
`cancelled` with no step and the note "not acquired by Runner of type hosted". That is not a
failure of the code, so `bysl gh-ci` does not count it. The controller checks the note of each
cancelled job that ran no step. Then it pushes the same snapshot to a new branch of that one
system and watches the new run, up to 24 tries. The other systems go on in the first run. The
daemon status shows `polling` for the system until a machine runs its job. The summary shows the
last try of each system and the run number of that try (and its draft release tag). After 24
tries without a machine the system counts as failed, and the output says so.

A job after the build (`continue`, `finish` or `clean`) that finds no machine does not start the
system again: the finished build would be lost. When the whole run has ended (GitHub allows a
rerun only then), the controller runs `gh run rerun <run> --job <job>` for that one job, in the
same run, and watches the run again. The other jobs of the run do not run again, so a real
failure of another system stays as it is. The same limit of 24 tries applies.

## Rerun only what failed

A full run takes hours. Rerun only the step or the fit that failed.

- `--only STEP,...` runs only the named steps of `bysl ci-run`. The steps `deps` and `packages`
  always run first. The names are the step names of "The runner command" below. Use `--fit`
  for the `fits` step. `build` also runs `report`, which packs a build that stopped for the
  second job.
- `--fit ID,...` runs `bysl fits run ID...` in a step named `fits`. This step needs no build.
  With `--fit` and no `--only`, a run has only `deps`, `packages` and `fits`.
- `--seeds S,...` runs each fit of `--fit` once for each seed, in the given order. Each run
  sets the variable `BAYSOL_FIT_SEED` to its seed. Use it to find a seed that converges.

Example: rerun two fits on Linux arm64.

```
bysl gh-ci linux-arm64 --fit SASDJ66,SASDX52
```

The branch is `gh-ci/<stamp>-linux-arm64__fit=SASDJ66,SASDX52`. The workflow runs
`bysl ci-run --fit SASDJ66,SASDX52` on the runner. The run makes no installer, so it has no
clean job and no release. The result of the fits is in the build column of the summary.

The rules:

- A fit ID starts with a letter or a digit. It has only letters, digits, `-` and `_`, and it
  does not contain `__`. The separator `__` of the branch name must stay unique.
- An unknown step name or a bad fit ID fails with status 2 before anything is pushed.
- A run with `build` in `--only` makes installers. Its clean jobs and release upload run as usual.
- `bysl ci-run --fit SASDJ66,SASDX52 --dry-run` on your machine prints the steps and runs none.
- `--seeds` needs `--fit`. Without it the command fails with status 2.
- `--seeds` takes 1 to 40 non-negative integers, separated by commas. A seed may appear twice.
- A failed seed does not stop the next seed. The fits step ends after the last seed.
- The fits step passes when one seed passed. It fails when no seed passed.

A seed search on one system, ten seeds for one fit:

```
bysl gh-ci linux-x64 --fit SASDJ66 --seeds 0,1,2,3,4,5,6,7,8,9
```

The branch is `gh-ci/<stamp>-linux-x64__fit=SASDJ66__seeds=0,1,2,3,4,5,6,7,8,9`. The log of
the fits step has a table: one row for each seed, with `ok` or `FAILED` and the seconds.

## The runner command: bysl ci-run

`bysl ci-run` is the one command that the build job runs. A developer can run the same command
on a developer's own machine. The steps run in this order:

1. **deps**: `bysl deps --yes` installs the missing required tools. It never runs a command that
   needs administrator rights.
2. **packages**: instantiates the Julia packages of `dev`, `test`, `docs`, `setup-wizard`
   and `tui/julia`. A fresh runner has none of them. A package that does not precompile
   fails this step at once (`Pkg.precompile()`), not hours later in the build.
3. **tool-tests**: `bysl test`.
4. **unit-tests**: `bysl unit`.
5. **tui-tests**: `npm test` in the folder `tui/`.
6. **wizard-tests**: instantiates the project `setup-wizard/`, then runs its tests.
7. **fits**: `bysl fits run ID...` for the fit IDs of `--fit`. It runs only with `--fit`.
8. **build**: `bysl pkg --out DIR`, a full cold build for this system. The build ends with its
   clean room on Linux. On Windows and macOS the build adds `--defer-cleanroom` (see below).
9. **report**: prints the path and the size in bytes of each installer file in `DIR`. It fails
   when `DIR` holds no installer of this system.

The run stops at the first failed step. The steps after it show `skipped`. The exit status is 0
only when every step passed. A summary table at the end lists each step with `ok`, `FAILED` or
`skipped`, and the seconds of each step.

Options:

- `--out DIR`: the folder of the installers. The default is `gh-ci-out` in the repository.
- `--skip-build`: runs steps 1 to 6 only. It is exclusive with `--only` and `--fit`.
- `--defer-cleanroom`: the build skips its clean room (`bysl pkg --defer-cleanroom`).
- `--only STEP,...`: runs only these steps; see "Rerun only what failed".
- `--fit ID,...`: runs the fits `bysl fits run ID...` in the fits step.
- `--seeds S,...`: with `--fit`, runs the fits once for each seed; see "Rerun only what failed".
- `--dry-run`: prints the steps and runs nothing.
- `--threads N`: the Julia threads, as in the other tools.

## The clean mode: bysl ci-run --clean DIR

The clean job runs `bysl ci-run --clean DIR`. The mode runs four steps:

1. **packages**: instantiates the Julia packages of `dev` and `test/fitting_tests`.
2. **workload**: runs the fit SASDMJ9 and exports its input files. The clean room runs this
   fit with the installed program. After a full build the job gives `--parts DIR`: the
   project then comes from the trace parts, and `packages` and `workload` do not run.
3. **cleanroom**: `bysl cleanroom --installer FILE --workload <folder>`. The folder DIR must hold
   exactly one installer of this system.
4. **marker**: writes `FILE.clean-ok` next to the installer. It runs only when every step
   before it passed. The file holds four lines: `system=<os>-<arch>`, `sha256=<hex of the
   installer>`, `utc=<time>` and `run=<GITHUB_RUN_ID, or none>`.

To run only the clean rooms of a draft release, push a branch
`gh-ci/<stamp>-<systems>__clean=build-<n>` by hand. `bysl gh-ci` has no option for this.

The `--clean` mode is exclusive with `--out`, `--skip-build` and `--defer-cleanroom`. `--dry-run`
prints the steps and runs nothing.

## The trace in four jobs

A full build stops before the stage `pytools` (`BAYSOL_CI_HANDOVER_AT` is `pytools` by default;
the stage `tui` runs before it) and packs its work folder. At the same time the job
`tools <system>` builds the frozen Python tools and, on Linux, the squashfuse programs
(`bysl ci-run --tools`: the stage `pytools` only, which needs no Julia package) and saves them
as the artifact `tools-<system>`. Then four jobs `trace <system> <k>` run at the same time. Each
one unpacks the build, adds the tools (`--tools-from DIR`) and runs its part of the trace units
with `BAYSOL_TRACE_PART=<k>/4`:

- A unit is a fit, a TUI test, a project run (`cli`/`tui`), the scaffold run or the output
  variants. `split_units` gives each unit to one part, by the expected seconds of the unit,
  and the result is the same in every job.
  The seconds are a table with one column for each system (`UNIT_SECONDS`).
- A run copies the project of its fit, so that fit runs in the same part first
  (`unit_need`). A fit of `WORKLOAD` thus runs only in the parts that need it. The first of
  these parts gives the exported project to the next jobs (`part_projects`).
- A part saves its traces and its markers (`trace-part.tar.zst`) as an artifact.

The job `continue <system>` waits for the four jobs, adds their files to the unpacked build
and the tools (`bysl ci-run --continue DIR --tools-from DIR --parts DIR`), and runs
`bysl pkg --resume`. The stage `trace` finds
every unit done and only merges the traces. A failed part fails the system and `continue` does
not run. A failed `tools` job fails the system too. The trace stage prints the seconds of each unit in
its job log. A run with its own `handover_at` has no `tools` and no trace jobs. The count of parts is `TRACE_PARTS`
(build tool) and `TRACE_JOBS` (controller); a test compares both with the workflow.

## A build that is longer than one job


GitHub ends a job after 6 hours. The `build` job gives its end time to `bysl pkg`
(`BAYSOL_CI_DEADLINE`). Before each stage and each trace fit, the build compares that time
with the expected time of the part (`dev/src/pkg/handover.jl`). When the part does not fit:

1. The build stops and keeps its work folder. A part that stopped is not marked as done.
2. `bysl ci-run` packs the work folder and the download store with `tar` and `zstd`.
3. The job saves the file as an artifact for one day. GitHub then deletes it.
4. The job `continue <system>` starts on a new runner. It runs
   `bysl ci-run --continue <folder>`, which runs `bysl pkg --resume`.

The job `continue` checks that the packed build is of its own commit, and that the branch did
not move. Do not commit while a CI build runs: `bysl precommit` fails in that time (step
`ci-builds`), whatever session or machine started the build. If `gh` cannot answer, a build
of your own session counts (`BYSL_SESSION`, else the Claude Code session). The job
`continue` runs only when the build stopped (the output `handed` of
the job `build`). A system whose build did not stop skips `continue` and `finish`: a job that
needs a machine only to find that it has nothing to do could lose its machine to the capacity
of GitHub, and then a finished build would be lost.

A slow runner can make the second job stop too. Then the job `finish <system>` goes on
in the same way on a third runner (it runs only when `continue` stopped). The third job never
stops.

To test the route, push a branch `gh-ci/<stamp>-<system>__handover=<part>` by hand. The part
is a stage (`pytools`, `tui`, `trace`, `julia`) or one trace fit (`fit.SASDAH5`).

## GitHub deletes each runner

GitHub deletes a runner when its job ends. Nothing on the runner survives the job. Only two
things survive: the caches that the workflow saves, and the files that the job uploads. This
is why the build job uploads the installer before it ends, and why the clean job uploads its
marker before it ends.

## The release route

Each build job uploads its installer to one draft release. The route works like this:

- Each build job uploads its installer with `gh release upload`. The release has the tag
  `build-<run number>`, for example `build-42`.
- The jobs use the built-in `GITHUB_TOKEN` with the `contents: write` permission. The workflow
  sets that permission for each job. No secret is added to the repository.
- Only people with write access to the repository can see a draft release. A draft is not
  public until someone publishes it.
- The tag starts with `build-`, not with `v`. The documentation workflow starts on the tags
  that begin with `v`, so a build tag does not start a documentation build.
- The release notes say the rule below.
- CI makes no `SHA256SUMS` file. Before the owner publishes a release, the owner adds one: the
  SHA-256 of each installer, in `sha256sum` format (not of the `.clean-ok` files). The update
  step of the setup wizard offers a release only when it has `SHA256SUMS`.
- The owner pulls the files with `gh release download`. The owner then uploads them to
  `gdrive:BAYSOL-<version>` with `rclone`. The Google Drive credentials stay on the owner's PC.

**The upload rule for the owner:** a Windows or macOS file counts only when a `.clean-ok` file of
the same name sits in the release. A Linux file needs no marker, because its clean room ran in
the build job. Upload to Drive only the files that meet this rule.

Several build jobs of one run create the same draft. The first job creates it. A job that finds
the draft already there uses it. If an upload fails, the job creates the draft if it is missing,
then tries the upload once more.

## The clean room on a runner

The clean room installs the shipped installer on a cold system. On a developer's Windows host,
it uses the Windows Sandbox. GitHub's Windows runners have no Windows Sandbox. On a GitHub
runner, `bysl cleanroom` uses these routes:

- **Windows:** the steps run in a new `servercore:ltsc2025` Docker container. When Docker does
  not answer, they run as a fresh user on the runner, which is a weaker clean system.
- **macOS:** the steps run as a new user (where `sudo -n` works), with an empty home folder, in
  `sandbox-exec`. The rules hide the builder home, `/opt`, `/usr/local`, `/Applications`, TeX and
  the Command Line Tools. The program `applesauce` of the runner is copied into the scratch
  folder, because `ditto` cannot compress `baysol`.

The route runs a silent install and a fit, and checks that the installer deleted itself. It
then installs again with `/KEEP` and checks that the installer file stays. A silent install does
not start the setup wizard, so the wizard exit codes 23, 22, 130 and 1 are not tested.

## Not verified

- A full `bysl gh-ci` of all five systems has not passed.
- The `macos-x64` build takes about 5.3 hours. The limit of a job is 6 hours.
- Some fits converge only on some processor models. GitHub gives a runner any model.
- When the controller process is killed, the daemon ends the run and deletes the branch
  (through a state file). This is not tested on a real run.
- The size limit of a release file is 2 GiB. The installer sizes are not checked against it.
- A draft release stays hidden on a public repository. The check was not made on this
  repository.
- Two build jobs of one run can race to create the draft. The retry covers the usual case only.
- A pull request from a fork gets a read-only token. Its build job cannot upload, and its clean
  job cannot upload a marker. The workflow has no pull request trigger, so this case does not
  start.
