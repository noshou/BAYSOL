# SPDX-License-Identifier: GPL-3.0-or-later

# The constants of the tool: usage, trace entries, workload, versions and stage names.

const WHO = "bysl pkg"

const USAGE = """
Build the packaged app for this system: ONE archive with the three executables, the runtime
and the icons, one per system: `baysol-<semver>-linux-<arch>.run` (a self-extracting
script with a SquashFS image), `baysol-<semver>-windows-<arch>.exe` (an NSIS installer)
and `baysol-<semver>-macos-<arch>.dmg`.

    bysl pkg    [--out DIR] [--work DIR] [--workload DIR] [--stage NAME] [--resume]
                [--keep-work] [--defer-cleanroom] [--dry-run]
    bysl pkg log [NAME...] [--steps]
    bysl pkg size DIR [--archive FILE]
    bysl pkg memcheck                 a synthetic stage with known allocations, tracked

    --out DIR      the folder the archive is written to (default: the folder you run
                    this from)
    --work DIR      scratch folder (default `baysol-pkg-work` in the cache folder of
                    BAYSOL, `Platform.cache_dir()`); a build starts COLD: an earlier
                    folder is removed first, and the build uses its own Julia depot, uv,
                    Nuitka and fit caches inside it, never yours. Removed when the
                    archive is written, the caches even with --keep-work (a failed run
                    keeps all of it)
    --workload DIR  project folders the build fits once (default: exported by `bysl fits
                    export` from the entries of WORKLOAD)
    --stage NAME    run only this stage (pytools, tui, trace, julia, bundle); it
                    needs the earlier stages' folder, so it implies --resume
    --resume        continue the folder of a failed build (its caches included) instead
                    of starting cold; stages with a marker are skipped
    --keep-work     keep the scratch folder after the archive is written
    --defer-cleanroom  skip the clean-room step (the CI build of Windows and macOS: a
                    separate job runs `bysl ci-run --clean`); the preflight then needs
                    no clean-room prerequisite, and the report says `deferred`
    --dry-run       print the plan and the preflight, build nothing

    The last step of a full build is the clean-room install test of the archive (`bysl
    cleanroom --installer ARCHIVE`): a failure fails the build, the archive stays, and
    `--resume` writes it again. A skipped run fails it too. Its prerequisites are preflight
    rows: a Windows host needs the Windows Sandbox, wsl.exe and the cache folder; a Linux
    host, WSL included, needs the cache folder and user namespaces (unshare, newuidmap, a
    /etc/subuid range). macOS has no runner: its full build is refused before it starts,
    as is a Linux host without them. `--stage` builds no archive and runs no clean-room
    step.

    Nothing is packed: the executables are the ones the stages built. Linux: the `.run`
    holds a SquashFS image of the bundle (zstd), which the launcher mounts through FUSE
    (`squashfuse`) for each run; it needs `mksquashfs` and `squashfuse` at build time.
    Windows: the `.exe` is an NSIS installer that unpacks the folder, runs
    `baysol setup --installer`, deletes itself when that exits 0 (`--keep` keeps it,
    `/NOSETUP` skips the wizard), and compresses the installed files with `compact.exe`;
    it needs `makensis` at build time: `BAYSOL_MAKENSIS`, or on the PATH or in Program
    Files, else the pinned NSIS (`NSIS_VERSION`) is downloaded once and checked against
    its SHA-256 (`ensure_makensis`).
    macOS: the archive is an LZMA-compressed disk image (`baysol-<semver>-macos-<arch>.dmg`,
    `hdiutil create -format ULMO`, macOS 10.15 and later): it shrinks the download only;
    the user copies the folder `baysol` out of the mounted image (running from the image is
    slow, every read is decompressed) and it is an ordinary folder.

    Fixed for every build (no variable changes it): `--strip-metadata` and
    `--debug-info=0` for juliac, the numpy files left out of the frozen tools, the
    overwrite of the build's paths in the Julia image and the frozen tools, the scan for
    paths left (a warning). Environment: BAYSOL_JULIAC_THREADS=N  threads of the build
                    process (default: cores - 1, within the free RAM at 2 GiB a
                    thread; 1 under Rosetta)
                    Guards and limits (each a documented const of pkg/machine/):
                    BAYSOL_PKG_FIT_TIMEOUT_MIN=N (480) and BAYSOL_PKG_STEP_TIMEOUT_MIN=N
                    (360) end one trace fit or step after N minutes; BAYSOL_PKG_HANG_MIN=N
                    (30) ends a step with no output and no CPU for N minutes (0 turns a
                    limit off; the killed step fails, `--resume` runs it again; row
                    `timeouts`). BAYSOL_PKG_JOBS=N (1) runs the independent cold-depot
                    installs up to N at once when the memory allows (the first alone).

    size            where the bytes of a bundle folder are: per component and file kind,
                    the 30 largest files, Julia artifacts and packages, Python packages,
                    test/docs/example/licence folders, duplicates; --archive FILE adds the
                    compressed size
    log             read the build logs of `dev/build-logs/v<version>-<release name>/`
                    (those whose file name contains a NAME, else all) as a short view:
                    version, system, host, and the time and peak RAM and swap of each
                    stage; several logs end with one comparison row each; --steps adds
                    the steps inside a stage

The stages, in order: `pytools` (propka, pdb2pqr and the scaffold chain: tacoxDNA, oxDNA
through oxpy, OAT and OpenMM; one Nuitka program), `tui` (Node single
executable), `trace` (the fits of TRACE_ENTRIES and every synthetic fit, run on copies
under `<work>/trace/results` so the repository's LOGs, workbooks and plots stay as they
are; the TUI tests, a real command-line and interface run of every
WORKLOAD project and the output variants, all with Julia's --trace-compile, the statements
merged), `julia` (juliac: the WORKLOAD fits and the traced statements compiled into
`baysol`), `bundle` (the folder, the archive).
"""

"""
The fitting-test entries of the build, one row each: the `id`, what it is run for (`covers`)
and whether it is also a `workload` entry (compiled into `baysol` at build time and run
for real through the command line and the terminal interface). The trace stage runs every
row, then all the synthetic entries (`Common.synthetic_ids`). [`WORKLOAD`](@ref) and
[`TRACE_FITS`](@ref) are derived from it.
"""
const TRACE_ENTRIES = [
    (id = "SASDMJ9", covers = "protein; the output variants fit it", workload = true),
    (id = "SASDAN8", covers = "DNA", workload = true),
    (id = "SASDAH5", covers = "protein and DNA mixed", workload = true),
    (id = "SASDVA2", covers = "ligands; c1 kink", workload = true),
    (id = "SASDMC6", covers = "c1 kink", workload = true),
    (id = "SASDUX3", covers = "protein, 99 000 atoms", workload = false),
    (id = "SASDX52", covers = "protein, divergent", workload = false),
    (id = "SASDJ66", covers = "protein, marginal", workload = false),
    (id = "SASDP74", covers = "protein, small, divergent", workload = false),
    (id = "SASDG44", covers = "ladder class divergent", workload = false),
    (id = "SASDAP8", covers = "ladder class marginal", workload = false),
    (id = "SASDT65", covers = "ladder class step collapse", workload = false),
    (id = "SASDTV4", covers = "ladder class split chains", workload = false),
    (id = "SASDCE8", covers = "q blocking: built in two blocks", workload = false),
]

"""
    trace_failures(failed; saturated = String[]) -> (fatal, warned)

Splits the trace fits that failed (`failed`, ids) into those that fail the stage (`fatal`)
and the allowed ones (`warned`, in `saturated`). No fit may fail for another reason, on any
system (owner, 2026-12-11): the compile coverage of a fit is never given up. `saturated` are
the fits that ended with a saturated c1 (`C1SaturatedError`, see [`c1_saturated`](@ref)):
the model is bad, not the build, so it is a warning on every system. A fit of `WORKLOAD` is
never allowed to fail: the image is compiled from its trace and run for real.

# Returns
Two vectors of ids, in the order of `failed`.

# Exceptions
None.
"""
function trace_failures(failed; saturated = String[])
    ok(id) = id in saturated && !(id in WORKLOAD)
    return (filter(!ok, collect(failed)), filter(ok, collect(failed)))
end

"""
    c1_saturated(log) -> Union{Nothing,String}

The c1 of a fit that ended with a `C1SaturatedError`, read from its step log `log` (the
text after `c1 = `), or `nothing` for a log that is missing or holds another failure.
"""
function c1_saturated(log::AbstractString)
    isfile(log) || return nothing
    m = match(r"C1SaturatedError:.*?\(c1 = ([0-9.eE+-]+)", read(log, String))
    return m === nothing ? nothing : String(m.captures[1])
end

"The entries compiled into `baysol` at build time (the `workload` rows of `TRACE_ENTRIES`)."
const WORKLOAD = [e.id for e in TRACE_ENTRIES if e.workload]

"""
The `WORKLOAD` entries that the build process of the image runs a second time, through the
command line. SASDVA2 and SASDMC6 (the c1 kink) run there only as the interface runs them:
their second pass took 1286 of the 4355 s of the stage on linux-arm64. The trace stage still
runs every entry both ways, and the image compiles the statements of those runs.
"""
const WORKLOAD_CLI = ["SASDMJ9", "SASDAN8", "SASDAH5"]

"""
The `WORKLOAD` entries whose run in the build process of the image is short: 100 warm-up and
250 draws, with no retry (`tui/julia/app/workload.jl`). Their time is the sampler, not the
compiler, and SASDVA2 and SASDMC6 took 1268 of the 2257 s of the stage on linux-x64. The
code of the full fits is in the statements of the trace stage, which still fits them in
full. A short run that fails runs again in full.
"""
const WORKLOAD_SHORT = ["SASDVA2", "SASDMC6"]

"The entries the trace stage fits (every row of `TRACE_ENTRIES`), besides the synthetic."
const TRACE_FITS = [e.id for e in TRACE_ENTRIES]

# The program `trace_output_variants` runs with `--trace-compile` (arguments: project
# folder, temperature, whether to render). It fits one project folder (two models, so the
# combined comparison is drawn) five times through `runProject`, each time with other
# settings. This compiles the figure, table and retry code into the app too: terminal plots
# at all sizes with `.tex`, rendered figures in every format, the LaTeX default font, and,
# with too few samples to pass the gates, the two rungs no LOG reaches. Those are
# `structural` (sample c1) and `generic` (the next seed), which every failure class maps to.
const OUTPUT_DRIVER = raw"""
using BAYSOLRun, BAYSOL
project, temperature, compile = ARGS[1], parse(Float64, ARGS[2]), ARGS[3] == "true"
rung(overrides) = Dict(
    string(c) => [(name = "trace", overrides)] for c in BAYSOL.Pipeline.LADDER_CLASSES
)
few = (; nSamples = 60, nAdapt = 60, retryNAdapt = 60, retryNDraws = 60)
variants = [
    (; ui = :tui, watchStdin = false, tex = true, compile = false),
    (; ui = :cli, tex = true, compile, formats = [:pdf, :png, :svg]),
    (;
        ui = :cli,
        tex = true,
        compile,
        formats = [:pdf],
        style = BAYSOL.PlotStyle(font = nothing),
    ),
    (; ui = :cli, few..., ladder = rung((; SAMPLE_C1 = true))),
    (; ui = :cli, few..., ladder = rung((; RNG_SEED_STEP = 1))),
]
failed = 0
for (i, v) in enumerate(variants)
    try
        BAYSOLRun.runProject(
            project; temperature, runDir = mkpath(joinpath(project, "variant-$i")), v...,
        )
    catch e
        global failed += 1
        println(stderr, "variant $i failed: ", sprint(showerror, e))
    end
end
exit(failed == 0 ? 0 : 1)
"""

"Free swap (MiB) under which a build is stopped."
const MIN_FREE_SWAP_MIB = 500

"""
Free RAM plus free swap (MiB) a Linux build needs before juliac starts. The successful
Linux arm64 builds peaked at 20 000 to 23 000 MiB (RAM, page cache included, plus swap).
"""
const MIN_FREE_MEMORY_MIB = 20_000

"The pinned Node.js of the single executable (official build; the distro's is a shim)."
const NODE_VERSION = "26.13.1"

"The Python tools and their pins (`CondaPkg.toml`), the interpreter and the freezer."
const PY_PACKAGES = [
    "propka==3.5.1", "pdb2pqr==3.7.1", "openmm==8.6.1", "numpy==2.5.5",
    "zstandard==0.26.0", "scadnano==0.21.1", "nuitka==4.3.5", "patchelf",
]
const PY_VERSION = "3.12"

"The OpenMM of an Intel Mac: the 8.6.1 wheel for it does not load (a symbol is missing)."
const PY_OPENMM_MACOS_X64 = "openmm==8.6.0"

"""
    py_packages(os = Platform.os(); macosx64 = Platform.ismacosx64()) -> Vector{String}

The pins [`PY_PACKAGES`](@ref) installs into the build's venv. `patchelf` (which sets the
RUNPATH of the Julia executable, Linux only: [`set_runtime_rpath`](@ref)) is left out on
the other systems, where it has no wheel and pip would try to build it. An Intel Mac gets
[`PY_OPENMM_MACOS_X64`](@ref).
"""
function py_packages(os::Symbol = Platform.os(); macosx64::Bool = Platform.ismacosx64())
    packages = os === :linux ? copy(PY_PACKAGES) : filter(p -> p != "patchelf", PY_PACKAGES)
    macosx64 && replace!(p -> startswith(p, "openmm==") ? PY_OPENMM_MACOS_X64 : p, packages)
    return packages
end

# `pytools` follows `tui`: the CI job of the build stops before it, and another job builds
# `pytools` and the squashfuse programs beside the build (`bysl ci-run --tools`).
const STAGES = ["tui", "pytools", "trace", "julia", "bundle"]
