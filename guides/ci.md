# Continuous integration

This guide describes the CI workflow, the commands it runs, and how a built installer reaches
the owner. The workflow file is `.github/workflows/ci.yml`.

## The jobs

The workflow has two jobs. It starts on a push to `master` or `ci`, on a pull request, and
on a manual start. It does not run `bysl precommit`: that is a check before a commit, and the
developer runs it on the developer's own machine.

- **build** runs on a matrix of five runners: `linux-x64`, `linux-arm64`, `windows-x64`,
  `macos-arm64` and `macos-x64`. Each runner runs `bysl gh-ci --threads 4 --out gh-ci-out`.
  The Windows and macOS runners add `--defer-cleanroom`: their clean room does not run here.
  When the command passes, the job uploads the installer to a draft release.
- **clean** runs on a matrix of three fresh runners: `windows-x64`, `macos-arm64` and
  `macos-x64`. It starts after the build jobs, and it runs even when one of them failed. Each
  clean job downloads the installer of its own system from the draft release, runs
  `bysl gh-ci --clean clean-in`, and uploads the marker file `FILE.clean-ok` to the same release.

The runners do not stop each other: `fail-fast` is off. A failed runner does not cancel the others.
A new push to the same branch cancels the older run of that branch.

## The command: bysl gh-ci

`bysl gh-ci` is the one command that the build job runs. A developer runs the same command on
a developer's own machine. The steps run in this order:

1. **deps**: `bysl deps --yes` installs the missing required tools. It never runs a command that
   needs administrator rights.
2. **packages**: instantiates the Julia packages of `dev`, `test`, `docs`, `setup-wizard`
   and `tui/julia`. A fresh runner has none of them.
3. **tool-tests**: `bysl test`.
4. **unit-tests**: `bysl unit`.
5. **tui-tests**: `npm test` in the folder `tui/`.
6. **wizard-tests**: instantiates the project `setup-wizard/`, then runs its tests.
7. **build**: `bysl pkg --out DIR`, a full cold build for this system. The build ends with its
   clean room on Linux. On Windows and macOS the build adds `--defer-cleanroom` (see below).
8. **report**: prints the path and the size in bytes of each installer file in `DIR`. It fails
   when `DIR` holds no installer of this system.

The run stops at the first failed step. The steps after it show `skipped`. The exit status is 0
only when every step passed. A summary table at the end lists each step with `ok`, `FAILED` or
`skipped`, and the seconds of each step.

Options:

- `--out DIR`: the folder of the installers. The default is `gh-ci-out` in the repository.
- `--skip-build`: runs steps 1 to 6 only.
- `--defer-cleanroom`: the build skips its clean room (`bysl pkg --defer-cleanroom`).
- `--dry-run`: prints the steps and runs nothing.
- `--threads N`: the Julia threads, as in the other tools.

## The clean mode: bysl gh-ci --clean DIR

The clean job runs `bysl gh-ci --clean DIR`. The mode runs four steps:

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
  job cannot upload a marker.
