# Continuous integration

This guide describes the CI workflow, the controller `bysl gh-ci`, the runner command
`bysl ci-run`, and how a built installer reaches the owner. The workflow file is
`.github/workflows/ci.yml`.

## Who can run the CI

The workflow has no `pull_request` trigger. Only a push to the branch `ci` or to a branch
`gh-ci/**` starts it. Only people with write access to the repository can push these branches.
A person without write access who wants the CI must fork the repository. The fork runs the
workflow on that person's own account and uses that person's minutes. The owner can also give
that person write access. The workflow uses no secret. The release is a draft. Only people
with write access can see a draft. A self-hosted runner is not used, because a fork pull
request could run code on it.

## The jobs

The workflow has three jobs: `plan`, `build` and `clean`. It starts on a push to `ci` or to a
branch `gh-ci/**`, and on a manual start. It does not run `bysl precommit`. That is a check before
a commit, and the developer runs it on the developer's own machine.

- **plan** runs on `ubuntu-24.04`. It reads the branch name. A branch `gh-ci/<stamp>-<systems>`
  names the systems: `all`, or the names joined with `+`. Any other branch means all five. It
  makes the matrix of the other two jobs. An unknown name fails the job. A part after `__`
  gives the options `only=<steps>`, `fit=<IDs>` and `seeds=<numbers>`; see "Rerun only what
  failed". The plan
  passes them to `bysl ci-run` in the build and clean jobs.
- **build** runs on a matrix of the chosen systems: `linux-x64`, `linux-arm64`, `windows-x64`,
  `macos-arm64` and `macos-x64`. Each runner runs `bysl ci-run --threads 4 --out gh-ci-out`.
  The Windows and macOS runners add `--defer-cleanroom`: their clean room does not run here.
  When the command passes, the job uploads the installer to a draft release.
- **clean** runs on a matrix of the chosen systems among `windows-x64`, `macos-arm64` and
  `macos-x64`. It starts after the build jobs, and it runs even when one of them failed. Each
  clean job downloads the installer of its own system from the draft release, runs
  `bysl ci-run --clean clean-in`, and uploads the marker file `FILE.clean-ok` to the same
  release. An empty matrix skips the job. A run with `--fit` and no `build` makes no installer,
  so the clean jobs and the release upload are skipped.

The runners do not stop each other: `fail-fast` is off. A failed runner does not cancel the
others. A new push to the same branch cancels the older run of that branch.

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

## Rerun only what failed

A full run takes hours. Rerun only the step or the fit that failed.

- `--only STEP,...` runs only the named steps of `bysl ci-run`. The steps `deps` and `packages`
  always run first. The names are the step names of "The runner command" below. Use `--fit`
  for the `fits` step.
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
   and `tui/julia`. A fresh runner has none of them.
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

1. **packages**: instantiates the Julia packages of `dev` only.
2. **audit**: not done. `bysl audit` reads a bundle folder. The installer is not a bundle folder,
   and the clean room installs it in a temporary folder. The summary table lists the step as
   `not done`. It does not fail the run.
3. **cleanroom**: `bysl cleanroom --installer FILE`. The folder DIR must hold exactly one
   installer of this system. On a GitHub runner the clean room uses the runner target.
4. **marker**: writes `FILE.clean-ok` next to the installer. It runs only when every step
   before it passed. The file holds four lines: `system=<os>-<arch>`, `sha256=<hex of the
   installer>`, `utc=<time>` and `run=<GITHUB_RUN_ID, or none>`.

The `--clean` mode is exclusive with `--out`, `--skip-build` and `--defer-cleanroom`. `--dry-run`
prints the steps and runs nothing.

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
runner without a Sandbox, `bysl cleanroom` uses the **runner target** instead. The runner target
runs on the machine itself:

- A fresh user runs the installer, the same way as the smoke test: no `JULIA_DEPOT_PATH`, and an
  empty home folder.
- The runner target runs a silent install and a fit. It checks that the installer deleted itself.
- It runs a second install with `/KEEP`. It checks that the installer file stays.
- It removes each test install: the folder, and the uninstall entry when that entry points to
  the scratch folder. It refuses to run when an uninstall entry of another install exists.

The runner target is selected by `--runner`, or on a GitHub runner (`GITHUB_ACTIONS=true`)
when the Sandbox is not installed. A developer can also run it with `bysl cleanroom --runner
--installer FILE` on a Windows host.

**The clean job is a weaker clean system than a bare machine.** The job runs on a fresh runner,
but the runner image is not bare. The image holds Visual Studio, Homebrew, Node and Git. The
macOS target hides the Homebrew trees, not the files on disk. The clean job also installs
Julia (for `bysl`) on the same runner. The silent install does not start the setup wizard, so
the wizard exit codes 23, 22, 130 and 1 are not tested by the runner target.

A stronger option is not built yet: a self-hosted Windows Sandbox gate. It would run the
clean room of the Windows installer in a Sandbox on the owner's machine. It is a later step.

## Not verified

The following points are not checked on GitHub. Check them before you rely on the CI route.

- The controller `bysl gh-ci` has not run against GitHub. Its fake runner tests pass.
- The `plan` job has not run on a GitHub runner. Its script was run locally with sample branch
  names.
- The workflow file has not run on GitHub after the rename to `bysl ci-run`.
- The options `--only` and `--fit` have not run on GitHub. Their branch names were checked
  only with the plan script run locally.
- When the controller process is killed, the daemon ends the run and deletes the branch
  (through a state file). This is not tested on a real run.
- The size limit of a release file is 2 GiB. The installer sizes are not checked against it.
- A draft release stays hidden on a public repository. The check was not made on this
  repository.
- The macOS runners have about 7 GB of memory and about 14 GB of disk. The `bysl pkg`
  preflight was not checked against these numbers.
- The runner target has not run on a GitHub Windows runner. Its install, fit and removal
  steps are tested only with an injected fake run.
- The `gh release download` of a draft release, with the patterns of the clean job, has not run
  on GitHub.
- The clean job runs no fit: it gives no workload folder to `bysl cleanroom`.
- Two build jobs of one run can race to create the draft. The retry covers the usual case only.
- A pull request from a fork gets a read-only token. Its build job cannot upload, and its clean
  job cannot upload a marker. The workflow has no pull request trigger, so this case does not
  start.
