# SPDX-License-Identifier: LGPL-3.0-or-later

# `bysl pkg`: builds the packaged app, one bundle of three executables, for THIS system
# (juliac and Nuitka do not cross-compile). The scratch folder (`--work`) lives in the
# system cache home. The archive goes to the folder the tool runs from (`--out`). The
# scratch folder is removed afterwards unless `--keep-work` is given:
#
#   baysol          the Julia program (`tui/julia/app/baysol.jl`, built by juliac with the
#                   fits of the workload folder run at build time, so the code of a real
#                   fit is compiled in and the first fit has the JIT share of a warm one)
#   baysol-tui      the terminal interface: an esbuild bundle in a Node single executable
#   lib/pytools/baysol-pytools   propka3 and pdb2pqr frozen by Nuitka (one program)
#
# plus `julia/` (the runtime libraries), the system's icon and the launcher script, at the
# root. The data tables and the revision are inside `baysol`. The assets and the version
# are inside `baysol-tui`.
module PkgTool

using ..Common
using ..Platform: Platform
using Dates
using JSON3

const WHO = "bysl pkg"

const USAGE = """
Build the packaged app for this system: ONE archive with the three executables, the runtime
and the icons, one per system: `baysol-<semver>-linux-<arch>.run` (a self-extracting
script with a SquashFS image), `baysol-<semver>-windows-<arch>.exe` (an NSIS installer)
and `baysol-<semver>-macos-<arch>.dmg`.

    bysl pkg    [--out DIR] [--work DIR] [--workload DIR] [--stage NAME] [--resume]
                [--keep-work] [--dry-run]
    bysl pkg log [NAME...] [--steps]
    bysl pkg size DIR [--archive FILE] [--dry-run]
    bysl pkg probe DIR [--images] [--runs N] [--work DIR] [--applesauce PATH]
                [--afsctool PATH]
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
    --stage NAME    run only this stage (pytools, tui, trace, julia, bundle); it needs
                    the earlier stages' folder, so it implies --resume
    --resume        continue the folder of a failed build (its caches included) instead
                    of starting cold; stages with a marker are skipped
    --keep-work     keep the scratch folder after the archive is written
    --dry-run       print the plan and the preflight, build nothing

    The last step of a full build is the clean-room install test of the archive (`bysl
    cleanroom --installer ARCHIVE`): a failure fails the build, the archive stays, and
    `--resume` writes it again. A skipped run fails it too. Its prerequisites are preflight
    rows: a Windows host needs the Windows Sandbox, wsl.exe and the cache folder; a WSL host
    needs wsl.exe. macOS and a Linux host that is not WSL have no runner: their full build
    is refused before it starts. `--stage` builds no archive and runs no clean-room step.

    probe (macOS only) measures what transparent compression does to an UNPACKED bundle
    folder: it copies it plain and with `ditto --hfsCompression`, then reports allocated
    size, copy time, `baysol version` start time and `codesign --verify`; with --images it
    also builds ULFO (LZFSE) and ULMO (LZMA) images and times attach and a start from the
    mount. With `applesauce` / `afsctool` (on the PATH, or --applesauce / --afsctool PATH)
    it also compresses plain copies in place with each (LZFSE, ZLIB, LZVN) and reports the
    compress time and the `compressed` flag; every variant lists the allocated size of
    `baysol`, `baysol-tui` and `baysol-pytools`. It changes nothing in DIR and removes its
    scratch folder.

    Nothing is packed: the executables are the ones the stages built. Linux: the `.run`
    holds a SquashFS image of the bundle (zstd), which the launcher mounts through FUSE
    (`squashfuse`) for each run; it needs `mksquashfs` and `squashfuse` at build time.
    Windows: the `.exe` is an NSIS installer that unpacks the folder, runs
    `baysol setup --installer`, deletes itself when that exits 0 (`--keep` keeps it,
    `/NOSETUP` skips the wizard), and compresses the installed files with `compact.exe`;
    it needs `makensis` at build time: `BAYSOL_MAKENSIS`, or on the PATH or in Program
    Files.
    macOS: the archive is an LZMA-compressed disk image (`baysol-<semver>-macos-<arch>.dmg`,
    `hdiutil create -format ULMO`, macOS 10.15 and later): it shrinks the download only;
    the user copies the folder `baysol` out of the mounted image (running from the image is
    slow, every read is decompressed) and it is an ordinary folder.

    Fixed for every build (no variable changes it): `--strip-metadata` and
    `--debug-info=0` for juliac, the Python and Julia prunes (dev/pytools-prune.txt), the
    overwrite of the build's paths in the Julia image and the frozen tools, the scan for
    paths left (a warning). Environment: BAYSOL_JULIAC_THREADS=N  threads of the build
                    process (default: cores - 1, within the free RAM at 2 GiB a
                    thread; 1 under Rosetta)
                    Guards and limits (each a documented const of pkg-machine.jl):
                    BAYSOL_PKG_FIT_TIMEOUT_MIN=N (480) and BAYSOL_PKG_STEP_TIMEOUT_MIN=N
                    (360) end one trace fit or step after N minutes; BAYSOL_PKG_HANG_MIN=N
                    (30) ends a step with no output and no CPU for N minutes (0 turns a
                    limit off; the killed step fails, `--resume` runs it again; row
                    `timeouts`). BAYSOL_PKG_JOBS=N (1) runs the independent cold-depot
                    installs up to N at once when the memory allows (the first alone).

    size            where the bytes of a bundle folder are: per component and file kind,
                    the 30 largest files, Julia artifacts and packages, Python packages,
                    test/docs/example/licence folders, duplicates; --archive FILE adds the
                    compressed size, --dry-run what the three reductions would remove
                    (nothing is changed)
    log             read the build logs of `dev/build-logs/v<version>-<release name>/`
                    (those whose file name contains a NAME, else all) as a short view:
                    version, system, host, and the time and peak RAM and swap of each
                    stage; several logs end with one comparison row each; --steps adds
                    the steps inside a stage

The stages, in order: `pytools` (propka and pdb2pqr, Nuitka), `tui` (Node single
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
The trace fits that may fail without failing the stage: compile coverage only (`workload =
false`) and seed- or platform-sensitive at the strict gates (CLAUDE.md; SASDX52 failed on
Windows x64 and on Linux arm64 in the 0.5.1 builds). A failure of one of them is a warning
in the report; any other failed fit fails the stage ([`trace_failures`](@ref)).
"""
const TRACE_MAY_FAIL = ["SASDX52", "SASDAP8", "SASDP74"]

"""
    trace_tolerated() -> Vector{String}

The trace fits whose failure is only a warning on this system: [`TRACE_MAY_FAIL`](@ref)
everywhere except macOS, where none is tolerated (owner, 2026-12-03: no seed may fail
there; `common.jl` carries a seed per CPU, `ismacosarm64` and `ismacosx64`).
"""
trace_tolerated() = Platform.ismacos() ? String[] : TRACE_MAY_FAIL

"""
    trace_failures(failed; tolerated = trace_tolerated(), saturated = String[])
        -> (fatal, warned)

Splits the trace fits that failed (`failed`, ids) into those that fail the stage (`fatal`)
and the allowed ones (`warned`, in `tolerated` or in `saturated`). `saturated` are the fits
that ended with a saturated c1 (`C1SaturatedError`, see [`c1_saturated`](@ref)): the model
is bad, not the build, so it is a warning on every system. A fit of `WORKLOAD` is never
allowed to fail: the image is compiled from its trace and run for real.

# Returns
Two vectors of ids, in the order of `failed`.

# Exceptions
None.
"""
function trace_failures(failed; tolerated = trace_tolerated(), saturated = String[])
    ok(id) = (id in tolerated || id in saturated) && !(id in WORKLOAD)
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

"The pinned Node.js of the single executable (official build; the distro's is a shim)."
const NODE_VERSION = "26.13.1"

"The Python tools and their pins (`CondaPkg.toml`), the interpreter and the freezer."
const PY_PACKAGES = ["propka==3.5.1", "pdb2pqr==3.7.1", "nuitka==4.3.5", "patchelf"]
const PY_VERSION = "3.12"

"""
    py_packages(os = Platform.os()) -> Vector{String}

The pins [`PY_PACKAGES`](@ref) installs into the build's venv. `patchelf` (which sets the
RUNPATH of the Julia executable, Linux only: [`set_runtime_rpath`](@ref)) is left out on
the other systems, where it has no wheel and pip would try to build it.
"""
py_packages(os::Symbol = Platform.os()) =
    os === :linux ? copy(PY_PACKAGES) : filter(p -> p != "patchelf", PY_PACKAGES)

const STAGES = ["pytools", "tui", "trace", "julia", "bundle"]

# --- memory

"The `Key: value` lines of /proc/meminfo text as a Dict of kibibytes."
function parse_meminfo(text::AbstractString)::Dict{String,Int}
    d = Dict{String,Int}()
    for m in eachmatch(r"^(\w+):\s+(\d+)"m, text)
        d[m.captures[1]] = parse(Int, m.captures[2])
    end
    return d
end

"""
    swap_low(info; floor = MIN_FREE_SWAP_MIB) -> Bool

Whether the free swap of a [`parse_meminfo`](@ref) result is under `floor` MiB. A machine
without swap is never low (the watch has nothing to say).
"""
function swap_low(info; floor = MIN_FREE_SWAP_MIB)::Bool
    get(info, "SwapTotal", 0) > 0 || return false
    return get(info, "SwapFree", 0) ÷ 1024 < floor
end

"""
    descendants(parents, root; include_root = true) -> Vector{Int}

`root` (unless `include_root` is false) and every process below it, from a
`pid => parent pid` map.
"""
function descendants(
    parents::AbstractDict{Int,Int},
    root::Integer;
    include_root::Bool = true,
)::Vector{Int}
    found = [Int(root)]
    i = 1
    while i <= length(found)
        for (pid, ppid) in parents
            ppid == found[i] && pid ∉ found && push!(found, pid)
        end
        i += 1
    end
    return include_root ? found : found[2:end]
end

"""
    machine_memory() -> (ram, swap)

The total RAM and swap of the machine in MiB (`nothing` for a value the system does not
give: the swap of Windows). Linux reads `/proc/meminfo`, macOS `vm.swapusage`.
"""
function machine_memory()
    ram = Int(Sys.total_memory()) ÷ 1024^2
    swap = if Platform.islinux()
        get(parse_meminfo(read("/proc/meminfo", String)), "SwapTotal", 0) ÷ 1024
    else
        s = Platform.swap_usage()
        s === nothing ? nothing : s[1] ÷ 1024^2
    end
    return (ram = ram, swap = swap)
end

"""
    logical_cores(; os = Platform.os(), sysctl = _sysctl_logicalcpu) -> Int

The logical cores of the machine: on macOS `sysctl -n hw.logicalcpu` (asked of the system
itself, not of the Julia process), elsewhere `Sys.CPU_THREADS`; `Sys.CPU_THREADS` also when
the system does not answer a positive integer. `sysctl` is a function returning its text.
"""
function logical_cores(; os::Symbol = Platform.os(), sysctl = _sysctl_logicalcpu)::Int
    if os === :macos
        n = try
            tryparse(Int, strip(sysctl()))
        catch
            nothing
        end
        n !== nothing && n > 0 && return n
    end
    return Sys.CPU_THREADS
end

_sysctl_logicalcpu() = read(`sysctl -n hw.logicalcpu`, String)

"A MiB value for the report, `unknown` when the system does not give it."
mib_or_unknown(v) = v === nothing ? "unknown" : "$v MiB"

"""
    sleep_unless(running, seconds; slice = 0.05)

Sleeps `seconds` in slices of `slice`, returning early once `running[]` is false, so a
watcher ends within about one slice of the signal instead of after its whole period.
"""
function sleep_unless(running::Ref{Bool}, seconds::Real; slice::Real = 0.05)
    t0 = time()
    while running[] && time() - t0 < seconds
        sleep(min(slice, max(seconds - (time() - t0), 0.0)))
    end
    return nothing
end

"""
    guarded(cmd; env = Dict(), dir = pwd(), log = nothing) -> Bool

Runs `cmd` (output to the file `log` when given) and kills it, by PID, when the swap runs
low; true when it finished with status 0. The watch is Linux only (elsewhere: none).
"""
function guarded(cmd::Cmd; env = Dict{String,String}(), dir = pwd(), log = nothing)::Bool
    c = addenv(Cmd(cmd; dir, ignorestatus = true), env...)
    out = log === nothing ? stdout : open(log, "w")
    proc = spawn_active(c; io = out)
    stopped = Ref("")
    watch = @async begin
        while process_running(proc)
            why = current_guard_reason()   # Linux: swap; macOS, Windows: free disk
            if why !== nothing
                stopped[] = why
                kill_tree(getpid(); include_root = false)   # by PID, never pkill -f
                kill(proc)
            end
            sleep(2)
        end
    end
    wait(proc)
    wait(watch)
    log === nothing || close(out)
    isempty(stopped[]) || throw(ToolError("$WHO: stopped, $(stopped[])", 1))
    return success(proc)
end

# --- the report

"The terminal the tool was started with (`step` points `stdout` and `stderr` elsewhere)."
const REAL_OUT = Ref{IO}(stdout)

"The lines of the report file, in order: stages, steps, problems."
const REPORT = String[]

"""
The folder of the step logs (`<work>/logs`): the
whole output of each step, never the report.
"""
const LOG_DIR = Ref("")

"""
The steps run so far as `name => log path`, in the order they started: what the build log
([`write_build_log`](@ref)) is made from. Emptied at the start of a build.
"""
const STEP_LOGS = Pair{String,String}[]

"""
The file `<work>/history.tsv` that keeps the report lines (`R<TAB>line`) and steps
(`S<TAB>name<TAB>log`) of every run of one work folder, so that the build log of a resumed
build has the whole build and not only its last run. Empty outside a build.
"""
const HISTORY = Ref("")

"The report lines and steps of the earlier runs of this work folder (`--resume`)."
const PRIOR_REPORT = String[]
const PRIOR_STEPS = Pair{String,String}[]

"Appends one row to [`HISTORY`](@ref); never an error (the history is a record only)."
function remember(fields::AbstractString...)::Nothing
    isempty(HISTORY[]) && return nothing
    try
        open(io -> println(io, join(fields, '\t')), HISTORY[], "a")
    catch
    end
    return nothing
end

"Loads the rows of [`HISTORY`](@ref) into [`PRIOR_REPORT`](@ref) and [`PRIOR_STEPS`](@ref)."
function load_history()::Nothing
    empty!(PRIOR_REPORT)
    empty!(PRIOR_STEPS)
    isfile(HISTORY[]) || return nothing
    for l in eachline(HISTORY[])
        f = split(l, '\t')
        f[1] == "R" && length(f) >= 2 && push!(PRIOR_REPORT, join(f[2:end], '\t'))
        f[1] == "S" && length(f) == 3 && push!(PRIOR_STEPS, f[2] => f[3])
    end
    return nothing
end

"Lines of a step log that `problems` reports for a failed step."
const PROBLEM_LINE =
    r"Test Failed|Error During Test|Some tests did not pass|^ERROR|[Ee]xception|" *
    r"FAILED|failed:"

"""
    note(line; terminal = false)

Adds `line` to the report (and shows it on the terminal the tool was started with when
`terminal`).
"""
function note(line::AbstractString; terminal::Bool = false)
    push!(REPORT, line)
    remember("R", line)
    if terminal
        println(REAL_OUT[], line)
        flush(REAL_OUT[])
    end
    return nothing
end

"""
    problems(path, pattern = PROBLEM_LINE; limit = 12) -> Vector{String}

The lines of the log `path` that match `pattern`, trimmed to 160 characters, at most `limit`
(the last ones when there are more); the last 6 lines of the log when none matches, and
none when the file does not exist.
"""
function problems(path::AbstractString, pattern = PROBLEM_LINE; limit = 12)::Vector{String}
    isfile(path) || return String[]
    lines = [strip(l) for l in eachline(path)]
    cut(l) = length(l) > 160 ? first(l, 157) * "..." : String(l)
    hits = [cut(l) for l in lines if occursin(pattern, l)]
    isempty(hits) && return [cut(l) for l in lines[max(1, end-5):end] if !isempty(l)]
    return hits[max(1, end-limit+1):end]
end

"The log file of the step `name` (`<work>/logs/<name with odd characters as ->.log`)."
step_log(name::AbstractString) =
    joinpath(LOG_DIR[], replace(name, r"[^A-Za-z0-9._-]+" => "-") * ".log")

"""
    logged(f, path)

Calls `f()` with `stdout` and `stderr` (also those of the programs it starts) written to
the file `path`; returns what `f` returns.
"""
function logged(f, path::AbstractString)
    mkpath(dirname(path))
    return open(path, "w") do io
        redirect_stdio(f; stdout = io, stderr = io)
    end
end

"The figures of the steps finished inside each step still running (one list per level)."
const STEP_KIDS = Vector{Any}[]

"The number of steps begun by this driver (the `seq` of their [`begin_stage`](@ref))."
const STAGE_SEQ = Ref(0)

"""
    step(name, f; top = false, pattern = PROBLEM_LINE) -> Bool

Runs `f()` with its output in `<LOG_DIR>/<name>.log`, timing it, and adds one line to the
report: `name`, `ok` or `FAIL`, the wall time, and the memory of the processes `f` spawns
([`begin_stage`](@ref), read by [`finish_stage`](@ref) when `f` has returned: the OS
high-water marks, never a sample). A step fails when `f` returns `false` or throws; the
lines of its log that matter ([`problems`](@ref)) follow the report line, and a failure is
also shown on the terminal, as every `top` step (a stage) is. True when it did not fail.
"""
function step(name::AbstractString, f; top::Bool = false, pattern = PROBLEM_LINE)::Bool
    path = step_log(name)
    push!(STEP_LOGS, name => path)
    remember("S", name, path)
    t0 = time()
    STAGE_SEQ[] += 1
    acc = begin_stage(STAGE_SEQ[])
    push!(STAGE_ACCOUNTS, acc)
    push!(STEP_KIDS, Any[])
    mon = MONITOR[]
    mon === nothing || monitor_begin!(mon)
    ok = try
        logged(f, path) !== false
    catch e
        open(path, "a") do io
            println(io, "ERROR: ", sprint(showerror, e))
        end
        false
    finally
        pop!(STAGE_ACCOUNTS)
    end
    fig, mfig = finish_with_monitor(acc)
    fig = rollup(fig, pop!(STEP_KIDS))
    isempty(STEP_KIDS) || push!(last(STEP_KIDS), fig)
    mem = "   " * memory_line(fig)
    mfig === nothing || haskey(fig, :concurrent) || haskey(fig, :resident) ||
        (mem *= ", " * monitor_text(mfig, mon.period))
    line = string(top ? "" : "  ", rpad(name, top ? 10 : 36), ok ? " ok    " : " FAIL  ",
        lpad(round(time() - t0; digits = 1), 8), " s", mem)
    note(line; terminal = top || !ok)
    if !ok
        for l in problems(path, pattern)
            note("      " * l; terminal = true)
        end
        note("      log: $path"; terminal = true)
    end
    return ok
end

"""
    write_report(path, archive)

Writes the report file: the date, the revision, the machine, then [`REPORT`](@ref).
"""
function write_report(path::AbstractString, archive::AbstractString)
    m = machine_memory()
    open(path, "w") do io
        println(io, "bysl pkg   ", Dates.format(Dates.now(), "yyyy-mm-dd HH:MM"))
        println(io, "revision   ", build_revision())
        println(io, "machine    ", Platform.arch(), ", ", logical_cores(),
            " logical cores (build: ", juliac_threads(), " threads), RAM ",
            mib_or_unknown(m.ram), ", swap ", mib_or_unknown(m.swap))
        println(io, "archive    ", archive)
        println(
            io,
            "peaks      the child processes of the step only (RSS and swapped-out " *
            "memory; macOS: swap in use over its level at the start of the step, " *
            "machine-wide)",
        )
        println(io)
        foreach(l -> println(io, l), REPORT)
    end
    return nothing
end

# --- the build log (tracked in the repository)

"The folder of the build logs below the repository root."
const BUILD_LOG_DIR = ("dev", "build-logs")

"Lines of a step log kept at its start and at its end (the middle is progress output)."
const LOG_KEEP_HEAD = 40
const LOG_KEEP_TAIL = 120

"The longest line of a step log kept; a longer one is cut."
const LOG_LINE_MAX = 160

"""
A line of a terminal plot: Braille cells (the scatter plots), block characters (the
histograms) or the frame characters. Such lines are left out of the build log.
"""
const PLOT_CHARS = r"[\u2800-\u28ff\u2580-\u259f\u2502\u250c\u2510\u2514\u2518]"

"A terminal colour or cursor sequence."
const ANSI_SEQUENCE = r"\e\[[0-9;?]*[ -/]*[@-~]"

"""
    clean_log(text) -> Vector{String}

The lines of one step log worth keeping: no terminal colours, a progress bar redrawn with
`\\r` counts as its last drawing, terminal plots and their centred titles and labels are
left out ([`PLOT_CHARS`](@ref); a line indented 30 columns or more), trailing blanks and
runs of blank lines are removed, a line is cut at [`LOG_LINE_MAX`](@ref) characters and a
line repeated right after itself becomes one line with `(x N)`.
"""
function clean_log(text::AbstractString)::Vector{String}
    kept = String[]
    for raw in split(text, '\n')
        parts = filter(!isempty, split(raw, '\r'))
        line =
            rstrip(replace(isempty(parts) ? "" : String(parts[end]), ANSI_SEQUENCE => ""))
        (occursin(PLOT_CHARS, line) || occursin(r"^\s{30,}\S", line)) && continue
        isempty(line) && (isempty(kept) || isempty(last(kept))) && continue
        length(line) > LOG_LINE_MAX && (line = first(line, LOG_LINE_MAX - 3) * "...")
        push!(kept, line)
    end
    while !isempty(kept) && isempty(last(kept))
        pop!(kept)
    end
    out = String[]
    i = 1
    while i <= length(kept)
        n = 1
        while i + n <= length(kept) && kept[i+n] == kept[i] && !isempty(kept[i])
            n += 1
        end
        push!(out, n == 1 ? kept[i] : "$(kept[i])   (x $n)")
        i += n
    end
    return out
end

"""
    trim_log(lines; head = LOG_KEEP_HEAD, tail = LOG_KEEP_TAIL) -> Vector{String}

`lines` when there are at most `head + tail` of them, else the first `head`, one line that
says how many were left out, and the last `tail`.
"""
function trim_log(
    lines::Vector{String};
    head::Int = LOG_KEEP_HEAD,
    tail::Int = LOG_KEEP_TAIL,
)
    length(lines) <= head + tail && return lines
    gone = length(lines) - head - tail
    return vcat(lines[1:head], ["... $gone lines left out ..."], lines[(end-tail+1):end])
end

"""
The processor model: `Sys.cpu_info` when it knows it, else the `Model name` of `lscpu`
(Asahi reports `unknown` there), else `unknown`.
"""
function cpu_model()::String
    model = Sys.cpu_info()[1].model
    model == "unknown" || return model
    try
        m = match(r"^Model name:\s*(.+)$"m, read(`lscpu`, String))
        m === nothing || return String(strip(m[1]))
    catch
    end
    return model
end

"The pretty name of the operating system (Linux: `PRETTY_NAME` of `os-release`)."
function os_description()::String
    if Platform.islinux()
        m = match(r"^PRETTY_NAME=\"?([^\"\n]*)"m, Platform.read_osrelease())
        m === nothing || return String(m[1])
    end
    return string(Sys.KERNEL)
end

"""
    write_build_log(path, archive)

Writes the build log of a finished full build: flat `name<TAB>value` rows (version,
archive, revision, tools, machine), the stages as the report has them (time and peak memory
of each), the cleaned log of every step ([`clean_log`](@ref), [`trim_log`](@ref); a step
with nothing left is not listed) and the machine. It is the only record of a build kept
in the repository; the step logs themselves go with the scratch folder.
"""
function write_build_log(path::AbstractString, archive::AbstractString)
    m = machine_memory()
    os, arch = system_names()
    # Before the file is opened. This log is tracked, and rewriting it would make the
    # revision read `-dirty` on a build that started from a clean tree.
    revision = build_revision()
    mkpath(dirname(path))
    open(path, "w") do io
        row(k, v) = println(io, rpad(k, cld(length(k) + 1, 8) * 8), "\t", v)
        row(
            "datetime",
            string(Libc.strftime("%Y-%m-%d %H:%M:%S", time()), " ",
                Platform.utc_offset_text()),
        )
        row("version", version_line())
        row("archive", basename(archive))
        row("revision", revision)
        row("julia", VERSION)
        row("juliacStrip", juliac_strip())
        foreach(r -> row(r...), size_header_rows(archive))    # pkg-size.jl
        row("macosDeploymentTarget", something(macos_deployment_target(), "none"))
        row("node", NODE_VERSION)
        row("python", PY_VERSION)
        row("system", "$os-$arch, $(os_description())")
        foreach(r -> row(r...), machine_log_rows())    # pkg-machine.jl
        println(io, "\n--- stages ---")
        if !isempty(PRIOR_REPORT)
            println(io, "(the runs before the last one of this build, then the last run)")
            foreach(l -> println(io, l), PRIOR_REPORT)
            println(io, "--- last run ---")
        end
        foreach(l -> println(io, l), REPORT)
        # A step of an earlier run keeps its log in the work folder. A step run again keeps
        # only the log of its last run.
        again = Set(first.(STEP_LOGS))
        for (name, log) in vcat(filter(p -> !(first(p) in again), PRIOR_STEPS), STEP_LOGS)
            isfile(log) || continue
            lines = trim_log(clean_log(read(log, String)))
            isempty(lines) && continue
            println(io, "\n--- step: ", name, " ---")
            foreach(l -> println(io, l), lines)
        end
        foreach(l -> println(io, l), size_block_lines(archive))    # pkg-size.jl
        println(io, "\n--- machine ---")
        row("cpu", cpu_model())
        row("threads", logical_cores())
        row("buildThreads", juliac_threads())
        row("ram", mib_or_unknown(m.ram))
        row("swap", mib_or_unknown(m.swap))
    end
    return nothing
end

# --- the system

"The `(os, arch)` names Node and the notes use: `(\"linux\", \"arm64\")` and the like."
function system_names()
    os = Platform.islinux() ? "linux" : Platform.ismacos() ? "darwin" : "win"
    a = Platform.arch()
    arch = a === :aarch64 ? "arm64" : a === :x86_64 ? "x64" : string(a)
    return os, arch
end

"The URL and archive name of the official Node.js build for this system."
function node_download(version = NODE_VERSION)
    os, arch = system_names()
    ext = os == "win" ? "zip" : os == "darwin" ? "tar.gz" : "tar.xz"
    name = "node-v$version-$os-$arch"
    return "https://nodejs.org/dist/v$version/$name.$ext", name, ext
end

exe(name) = Platform.exe(name)

"""
The icon of the bundle on this system, at its root: `baysol.ico` (Windows), `baysol.icns`
(macOS) or the folder `icons` (Linux: `icons/hicolor/<size>/baysol.png`, which the setup
wizard copies into the user's `hicolor` theme). [`pack_icon`](@ref) writes it: on macOS it
is the hand-made `icons/icon.icns` verbatim, on Windows an `.ico` and on Linux the PNG
sizes of `icons/` as they are.
"""
icon_file(os::Symbol = Platform.os()) =
    os === :windows ? "baysol.ico" : os === :macos ? "baysol.icns" : "icons"

"""
    bundle_icon_problems(bundle, os = Platform.os()) -> Vector{String}

What is wrong with the icon entries at the root of the unpacked bundle folder `bundle` of
the system `os`: its own icon ([`icon_file`](@ref)) must exist and not be empty (Linux:
at least one `icons/hicolor/<size>/baysol.png`, every one non-empty), and the icon
entries of the other systems (`baysol.ico`, `baysol.icns`, `icons`) must be absent. Only
these root-level entries are looked at, never a folder inside the bundle (`julia/`,
`lib/pytools`), whose third-party files may carry any icon.

# Returns
One line per problem; empty when the bundle is right.
"""
function bundle_icon_problems(bundle::AbstractString,
    os::Symbol = Platform.os())::Vector{String}
    os in (:windows, :macos, :linux) || return ["no icon rule for the system $os"]
    problems = String[]
    own = icon_file(os)
    path = joinpath(bundle, own)
    if os === :linux
        pngs = String[]
        hicolor = joinpath(path, "hicolor")
        folders = isdir(hicolor) ? sort(readdir(hicolor)) : String[]
        for size in folders
            png = joinpath(hicolor, size, "baysol.png")
            isfile(png) && push!(pngs, png)
        end
        isempty(pngs) &&
            push!(problems, "the bundle has no icon: no $own/hicolor/<size>/baysol.png")
        for png in pngs
            filesize(png) > 0 || push!(problems, "the icon is empty: $png")
        end
    elseif !isfile(path)
        push!(problems, "the bundle has no icon: $path is missing")
    elseif filesize(path) == 0
        push!(problems, "the icon is empty: $path")
    end
    for other in (:windows, :macos, :linux)
        other === os && continue
        entry = icon_file(other)
        entry == own && continue
        ispath(joinpath(bundle, entry)) &&
            push!(problems, "the $os bundle carries the icon of $other: $entry")
    end
    return problems
end

"""
    check_bundle_icons(bundle, os = this_os()) -> Bool

Fails with every problem of [`bundle_icon_problems`](@ref) in the message.

# Exceptions
`ToolError` when the bundle is wrong.
"""
function check_bundle_icons(bundle::AbstractString, os::Symbol = this_os())::Bool
    problems = bundle_icon_problems(bundle, os)
    need(isempty(problems), "icon check of $bundle: " * join(problems, "; "))
    return true
end

"The largest side of an `.ico` entry (the directory byte is 0 for 256)."
const ICO_MAX = 256

"""
    icon_sizes(dir) -> Vector{Pair{Int,String}}

The hand-made PNG sizes in the root of `dir`, named `icon_NxN.png` (N pixels) or
`icon_NxN@2x.png` (2N pixels), as `pixels => path`, smallest first. Nothing is resized: a
size that has both names takes the plain one. The pixel size in the file name must match
the PNG header.

# Returns
The sizes found, empty if there are none.

# Exceptions
`ErrorException` for a file that is not a PNG of the size its name says.
"""
function icon_sizes(dir::AbstractString)::Vector{Pair{Int,String}}
    found = Dict{Int,String}()
    isdir(dir) || return Pair{Int,String}[]
    for f in sort(readdir(dir))
        m = match(r"^icon_(\d+)x\1(@2x)?\.png$", f)
        m === nothing && continue
        px = parse(Int, m[1]) * (m[2] === nothing ? 1 : 2)
        (haskey(found, px) && m[2] !== nothing) && continue
        path = joinpath(dir, f)
        png_pixels(read(path)) == px || error("icon: $f is not a $(px)x$(px) PNG")
        found[px] = path
    end
    return sort!(collect(found); by = first)
end

"The width of a PNG (and `0` if it is not square or not a PNG), from its header."
function png_pixels(bytes::AbstractVector{UInt8})::Int
    sig = UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
    (length(bytes) >= 24 && bytes[1:8] == sig) || return 0
    w = Int(ntoh(only(reinterpret(UInt32, bytes[17:20]))))
    h = Int(ntoh(only(reinterpret(UInt32, bytes[21:24]))))
    return w == h ? w : 0
end

_be32(n) = collect(reinterpret(UInt8, [hton(UInt32(n))]))
_le16(n) = collect(reinterpret(UInt8, [htol(UInt16(n))]))
_le32(n) = collect(reinterpret(UInt8, [htol(UInt32(n))]))

"""
    ico_bytes(sizes) -> Vector{UInt8}

An `.ico` file with a PNG entry for each size up to 256 pixels (PNG inside `.ico` is read
by Windows since Vista).

# Returns
The file's bytes.

# Exceptions
`ErrorException` if no size is small enough.
"""
function ico_bytes(sizes)::Vector{UInt8}
    use = [(px, read(path)) for (px, path) in sizes if px <= ICO_MAX]
    isempty(use) && error("icon: no size fits an .ico entry")
    out = UInt8[0, 0, 1, 0]
    append!(out, _le16(length(use)))
    offset = 6 + 16 * length(use)
    for (px, data) in use
        side = px == ICO_MAX ? 0 : px
        append!(out, UInt8[side, side, 0, 0], _le16(1), _le16(32),
            _le32(length(data)), _le32(offset))
        offset += length(data)
    end
    for (_, data) in use
        append!(out, data)
    end
    return out
end

"The hand-made macOS icon in the root of `icons/`, shipped as it is on macOS."
const MAC_ICNS = "icon.icns"

"""
    check_icns(path) -> String

Checks the hand-made `.icns` of macOS: the file exists, starts with `icns`, its length
field matches the file and it holds at least one entry (each entry has a four-letter type
and a length that fits).

# Returns
`path`.

# Exceptions
`ErrorException` naming the problem, for a missing or malformed file.
"""
function check_icns(path::AbstractString)::String
    isfile(path) || error("icon: the macOS icon $path is missing")
    d = read(path)
    (length(d) >= 16 && d[1:4] == codeunits("icns")) ||
        error("icon: $path is not an .icns file (no `icns` header)")
    be(at) = Int(ntoh(only(reinterpret(UInt32, d[at:(at+3)]))))
    be(5) == length(d) ||
        error("icon: $path says $(be(5)) bytes but has $(length(d))")
    entries, i = 0, 9
    while i <= length(d)
        (i + 7 <= length(d) && be(i + 4) >= 8 && i + be(i + 4) - 1 <= length(d)) ||
            error("icon: $path has a broken entry at byte $i")
        entries += 1
        i += be(i + 4)
    end
    entries > 0 || error("icon: $path has no entries")
    return path
end

"""
    icon_bytes(system, dir) -> Vector{UInt8}

The bytes of the icon file for `system` (`:macos`, `:windows` or `:linux`) from the root of
`dir`: on `:macos` the hand-made `icon.icns` of `dir`, checked ([`check_icns`](@ref)) and
otherwise untouched (never replaced by one built from the PNGs); on `:windows` an `.ico` of
the PNG sizes. Linux has no single file (its PNGs go in as they are, see
[`pack_icon`](@ref)).

# Returns
The file's bytes.

# Exceptions
`ErrorException` for a bad macOS icon, no usable PNG size, or a `system` that is not
`:macos` or `:windows`.
"""
function icon_bytes(system::Symbol, dir::AbstractString)::Vector{UInt8}
    system in (:macos, :windows) || error("icon: no single icon file for $system")
    system === :macos && return read(check_icns(joinpath(dir, MAC_ICNS)))
    sizes = icon_sizes(dir)
    isempty(sizes) && error("icon: no icon_NxN.png files in $dir")
    return ico_bytes(sizes)
end

"""
The folder of the `hicolor` theme for a pixel size (the `@2` of 512 is 1024 pixels),
the name the setup wizard looks for under `icons/hicolor` in the bundle.
"""
hicolor_folder(px::Integer) = px == 1024 ? "512x512@2" : "$(px)x$(px)"

"The icon system of this machine, as [`icon_bytes`](@ref) takes it."
icon_system() = Platform.iswindows() ? :windows : Platform.ismacos() ? :macos : :linux

"Whether the icon source of `system` in `dir` is usable (the preflight check)."
function _icon_ready(system::Symbol, dir::AbstractString)::Bool
    system === :macos && return try
        check_icns(joinpath(dir, MAC_ICNS))
        true
    catch
        false
    end
    return !isempty(icon_sizes(dir))
end

"""
    pack_icon(dest, dir; system) -> String

Writes the icon of `system` (default this one) to `dest`: on macOS the hand-made
`icons/icon.icns` of `dir` verbatim, on Windows an `.ico` built from the PNG sizes in the
root of `dir` ([`icon_bytes`](@ref)); on Linux `dest` is a folder that gets those PNGs as
they are, `dest/hicolor/<size>/baysol.png` ([`hicolor_folder`](@ref)).

# Returns
`dest`.

# Exceptions
`ErrorException` as [`icon_bytes`](@ref), and for no PNG size on Linux; nothing is
written then.
"""
function pack_icon(
    dest::AbstractString,
    dir::AbstractString;
    system::Symbol = icon_system(),
)::String
    if system === :linux
        sizes = icon_sizes(dir)
        isempty(sizes) && error("icon: no icon_NxN.png files in $dir")
        for (px, path) in sizes
            folder = mkpath(joinpath(dest, "hicolor", hicolor_folder(px)))
            cp(path, joinpath(folder, "baysol.png"); force = true)
        end
        return dest
    end
    write(dest, icon_bytes(system, dir))
    return dest
end

"The zsh text of the macOS launcher (`BAYSOL.command`), see [`launcher`](@ref)."
const MACOS_LAUNCHER = raw"""
#!/bin/zsh
cd "${0:A:h}" || exit 1
# The Terminal window this script runs in, empty in another terminal or with more tabs.
# Terminal reports stale ttys, so the window is found by a unique title this script sets
# on its own tab (an escape sequence), never by its tty.
window=""
if [[ $TERM_PROGRAM == Apple_Terminal && -t 1 ]]; then
    mark="baysol-launch-$$-$RANDOM"
    printf '\033]0;%s\007' "$mark"
    sleep 0.3
    window=$(/usr/bin/osascript - "$mark" 2>/dev/null <<'END'
on run argv
    tell application "Terminal"
        repeat with w in windows
            try
                if (count of tabs of w) is 1 and name of w contains (item 1 of argv) then
                    return id of w
                end if
            end try
        end repeat
    end tell
    return ""
end run
END
)
    printf '\033]0;BAYSOL\007'
fi
./baysol "$@"
code=$?
# Finder and BAYSOL.app open a window only for this: close it after a clean end, once its
# shell is gone (a shell the user works in stays, and so does its window)
if [[ $window == <-> && ( $code == 0 || $code == 130 || $code == 22 ) ]]; then
    (
        trap "" HUP
        for _ in {1..50}; do
            sleep 0.2
            kill -0 $PPID 2>/dev/null && continue
            sleep 0.5
            /usr/bin/osascript - "$window" <<'END'
on run argv
    tell application "Terminal"
        set w to window id ((item 1 of argv) as integer)
        if (count of tabs of w) is 1 then close w saving no
    end tell
end run
END
            break
        done
    ) </dev/null >/dev/null 2>&1 &!
fi
exit $code
"""

"""
    launcher() -> (file name, text)

The script of this system that starts `baysol` (it opens what the setup wizard
chose, TUI or CLI) from the unpacked folder (a double click on macOS, the menu
entry or a terminal elsewhere): a bash script on Linux, a zsh `.command` file
on macOS, a `.cmd` file on Windows (untested). The macOS one closes the Terminal window that
was opened for it after a clean end; an error, or a shell of the user, keeps it.
"""
function launcher()
    if Platform.iswindows()
        return "baysol.cmd", "@echo off\r\n\"%~dp0bin\\baysol.exe\" %*\r\n"
    elseif Platform.ismacos()
        return "BAYSOL.command", MACOS_LAUNCHER
    end
    return "baysol.sh", POSIX_LAUNCHER
end

"The launcher of Linux (`baysol.sh`): the folder of the script, then the program."
const POSIX_LAUNCHER = raw"""
    #!/usr/bin/env bash
    cd "$(dirname "$(readlink -f "$0")")" || exit 1
    exec ./baysol "$@"
    """

"The semantic version of the root `Project.toml` (`0.5.0`)."
function semver()
    toml = read(joinpath(Common.root(), "Project.toml"), String)
    return match(r"^version\s*=\s*\"([^\"]*)\""m, toml)[1]
end

"""
    archive_name(version, os, arch) -> String

The name of the archive: `baysol-<semver>-<os>-<architecture>.<ext>`, `os` one of `linux`,
`macos`, `windows` and `arch` one of `arm64`, `x64`. The extension is `run` on Linux (a
self-extracting shell script), `exe` on Windows (an NSIS installer) and `dmg` on macOS (an
LZMA-compressed disk image).
"""
archive_name(version, os, arch) =
    "baysol-$version-$os-$arch." * (os == "macos" ? "dmg" : os == "windows" ? "exe" : "run")

"The name of this system (`linux`, `macos` or `windows`) as the archives name it."
function archive_os()
    os, _ = system_names()
    return os == "darwin" ? "macos" : os == "win" ? "windows" : os
end

"The archive name of this system for the version in `Project.toml`."
function this_archive()
    _, arch = system_names()
    return archive_name(semver(), archive_os(), arch)
end

"""
The 7-Zip program that starts: `7zz`, `7z` or `7za` on the PATH first, then the `7za` of the
npm package `7zip-bin` ([`archiver_candidates`](@ref), [`pick_archiver`](@ref); each is
started once to see that it runs: the x64 one cannot start on Intel macOS under Rosetta 2).
The package ships `mac/x64/7za` without the execute bit (only `mac/arm64/7za` has it), so it
is made executable here. `nothing` when none starts; the choice is kept for the run and
logged as `archiver`.
"""
function find_7z()
    ARCHIVER_PATH[] === nothing || return ARCHIVER_PATH[]
    os, arch = system_names()
    bundled = joinpath(Common.root(), "node_modules", "7zip-bin",
        os == "win" ? "win" : os == "darwin" ? "mac" : "linux", arch, exe("7za"))
    if isfile(bundled) && !Platform.iswindows() && !Sys.isexecutable(bundled)
        try
            chmod(bundled, 0o755)
        catch
            # a read-only tree: it then fails the start probe and the chain goes on
        end
    end
    pick =
        pick_archiver(archiver_candidates(; bundled = isfile(bundled) ? bundled : nothing))
    ARCHIVER_PATH[] = pick
    ARCHIVER[] = pick === nothing ? nothing : "7-Zip $pick"
    return pick
end

"""
    find_makensis(; env = ENV, which = Platform.which, program_dirs = ...)
        -> Union{String,Nothing}

The NSIS compiler `makensis` the Windows installer is made with. In order: the file named
by the environment variable `BAYSOL_MAKENSIS` (when it exists), `makensis` on the PATH
(`which`), then the folders `program_dirs` (default: `NSIS` in `ProgramFiles(x86)` and
`ProgramFiles`; a portable unpacked NSIS can be named with the variable). `nothing` when
there is none, which the caller reports; there is no other fallback.
"""
function find_makensis(;
    env = ENV,
    which = Platform.which,
    program_dirs = _nsis_dirs(),
)::Union{String,Nothing}
    named = get(env, "BAYSOL_MAKENSIS", "")
    isempty(named) || isfile(named) && return String(named)
    p = which("makensis")
    p === nothing || return String(p)
    for d in program_dirs
        f = joinpath(d, "makensis.exe")
        isfile(f) && return f
    end
    return nothing
end

"The `NSIS` folders of `ProgramFiles(x86)` and `ProgramFiles` (those that are set)."
_nsis_dirs() = [
    joinpath(ENV[v], "NSIS") for
    v in ("ProgramFiles(x86)", "ProgramFiles") if haskey(ENV, v)
]

"""
    node_tool(name; modules = joinpath(Common.root(), "node_modules")) -> String

The program `name` of the npm packages (`node_modules/.bin/name`). On Windows `.bin/name`
is a shell script that cannot be spawned, and `name.cmd` is the shim that can, so that one
is taken when it exists (npm writes it only on Windows).
"""
function node_tool(name::AbstractString; modules = joinpath(Common.root(), "node_modules"))
    shim = joinpath(modules, ".bin", name * ".cmd")
    return isfile(shim) ? shim : joinpath(modules, ".bin", name)
end

"""
    node_program(node_dir) -> String

The `node` program of an unpacked official Node.js build: `node.exe` in the top folder on
Windows (the archive is a zip), `bin/node` elsewhere.
"""
node_program(node_dir::AbstractString) =
    Platform.iswindows() ? joinpath(node_dir, exe("node")) :
    joinpath(node_dir, "bin", exe("node"))

"""
    unpack_command(archive, dir) -> Union{Cmd,Nothing}

The command that unpacks the Node.js `archive` into `dir`: 7-Zip for a `.zip` (the `tar`
on a Windows PATH may be Git's GNU tar, which cannot read a zip), `tar` otherwise; `nothing`
for a zip when no 7-Zip is found.
"""
function unpack_command(archive::AbstractString, dir::AbstractString)
    if endswith(archive, ".zip")
        seven = find_7z()
        seven === nothing && return nothing
        return `$seven x -y $("-o" * dir) $archive`
    end
    return `tar -xf $archive -C $dir`
end

# --- stages

"Runs a command written as a backtick `Cmd` through the tools' runner."
rc(cmd::Cmd) = Common.track_cache(() -> success(spawn_active(Common.to_cmd(cmd.exec))))

"""
    unaccounted(cmd) -> Bool

Runs `cmd` as a plain child of this process, outside the cgroup of the running step (`rc`
puts it inside, and the cgroup is stopped, with every process in it, when the step ends).
For a command whose daemon must live on, the FUSE mount of the `squashfs` smoke test.
"""
unaccounted(cmd::Cmd) = success(Base.run(ignorestatus(Common.to_cmd(cmd.exec))))

marker(work, stage) = joinpath(work, stage * ".done")
done(work, stage) = isfile(marker(work, stage))
finish(work, stage) = write(marker(work, stage), string(time()))

function need(ok, what)
    ok || throw(ToolError("$WHO: $what", 1))
    return nothing
end

# The Python side of the packaged program, written to the scratch folder and compiled by
# Nuitka (stage `pytools`): propka3 and pdb2pqr are Python packages, so their entry point
# has to be Python.
const PYTOOLS_ENTRY = raw"""
# The Python tools of BAYSOL in one executable (compiled by `bysl pkg` with Nuitka):
#   baysol-pytools propka3 ARGS...    propka 3.5.1
#   baysol-pytools pdb2pqr ARGS...    pdb2pqr 3.7.1, its repair limit lifted
# The Julia side runs them as `<baysol-pytools> <tool> ARGS`; no Python is installed.
import sys

USAGE = "usage: baysol-pytools propka3|pdb2pqr ARGS...\n"


def main() -> int:
    tool = sys.argv.pop(1) if len(sys.argv) > 1 else ""
    if tool == "propka3":
        from propka.run import main as run
    elif tool == "pdb2pqr":
        import pdb2pqr.main as m

        # pdb2pqr repairs missing heavy atoms only while at most 10 % are missing; the limit
        # is a module constant without an option (`PDB2PQR_NO_REPAIR_LIMIT` of BAYSOL).
        m.REPAIR_LIMIT = float("inf")
        sys.argv[0] = "pdb2pqr"
        run = m.main
    else:
        sys.stderr.write(USAGE)
        return 2
    result = run()
    return result if isinstance(result, int) else 0


if __name__ == "__main__":
    sys.exit(main())
"""

"""
    numpy_noblas_command(py, venv; os) -> Union{Cmd,Nothing}

The `uv` command that replaces the numpy wheel of the build's venv with numpy built
from its source release without BLAS and LAPACK (`-Dblas=none -Dlapack=none`), or
`nothing` where that is not done. On Linux the wheel carries its own OpenBLAS
(`libscipy_openblas64_*.so`, 23 MiB, 40 % of `lib/pytools`); the source build has
none and falls back to numpy's own loops (`allow-noblas`). pdb2pqr uses numpy only
for 3-vector geometry (`array`, `inner`, `cross`, `linalg.norm`, `arccos`), so no
BLAS speed is lost. The macOS wheels use Accelerate (nothing bundled) and the
Windows build is not done (it needs MSVC for numpy), so only `os === :linux`. A venv
that still holds the wheel (`numpy.libs` exists) gets `--reinstall-package`. The
build needs a C compiler, which juliac needs anyway; `uv` fetches meson and ninja.

# Returns
The command, or `nothing` for another system or a numpy that is already the source build.

"""
function numpy_noblas_command(
    py::AbstractString,
    venv::AbstractString;
    os::Symbol = Platform.os(),
)
    os === :linux || return nothing
    site = joinpath(venv, "lib", "python$PY_VERSION", "site-packages")
    wheel = isdir(joinpath(site, "numpy.libs"))
    isdir(joinpath(site, "numpy")) && !wheel && return nothing
    settings = ["-Dblas=none", "-Dlapack=none", "-Dallow-noblas=true"]
    flags = ["--config-setting=setup-args=$s" for s in settings]
    wheel && push!(flags, "--reinstall-package", "numpy")
    return `uv pip install --python $py --no-binary numpy $flags numpy`
end

"Stage `pytools`: propka3 and pdb2pqr as one Nuitka standalone program."
function stage_pytools(work)
    Platform.which("uv") === nothing && need(false, "uv is needed for the Python tools")
    venv = joinpath(work, "pyvenv")
    py = joinpath(venv, Platform.iswindows() ? "Scripts" : "bin", exe("python"))
    ok = isdir(venv) || rc(`uv venv --python $PY_VERSION $venv`)
    ok &= rc(`uv pip install --python $py $(py_packages())`)
    need(ok, "the Python environment failed")
    cmd = numpy_noblas_command(py, venv)
    cmd === nothing || need(rc(cmd), "numpy without its BLAS failed to build")
    out = joinpath(work, "pytools")
    entry = joinpath(work, "baysol-pytools.py")
    write(entry, "# SPDX-License-Identifier: LGPL-3.0-or-later\n\n" * PYTOOLS_ENTRY)
    ok = guarded(
        `$py -m nuitka --standalone --include-package=pdb2pqr --include-package=propka
        --include-package-data=pdb2pqr --include-package-data=propka
        --python-flag=no_docstrings --noinclude-unittest-mode=nofollow
        --noinclude-setuptools-mode=nofollow --noinclude-pytest-mode=nofollow
        --noinclude-pydoc-mode=nofollow --assume-yes-for-downloads --output-dir=$out
       
        --output-filename=$(exe("baysol-pytools"))
        $entry`; log = joinpath(work, "pytools.log"),
        env = Dict("PATH" => dirname(py) * Platform.PATH_SEP * ENV["PATH"]))
    need(ok, "Nuitka failed (see $(joinpath(work, "pytools.log")))")
    finish(work, "pytools")
end

"""
    sea_config(assets) -> String

The Node single-executable configuration (JSON): the bundle `baysol-tui.mjs` as the main
script, and every file below `assets` as an asset keyed by its path below `assets` with
`/` separators, which is how `readAssetText` of the interface asks for it. The files go
into the executable, so the bundle has no `assets` folder.
"""
function sea_config(assets; extra = Dict{String,String}())
    files = Dict{String,String}(extra)
    for (dir, _, names) in walkdir(assets), n in names
        path = joinpath(dir, n)
        files[join(splitpath(relpath(path, assets)), "/")] = path
    end
    entries = join(
        ["$(repr(k)): $(repr(files[k]))" for k in sort!(collect(keys(files)))],
        ", ",
    )
    return """{"main": "baysol-tui.mjs", "output": "sea.blob", "mainFormat": "module", """ *
           """"disableExperimentalSEAWarning": true, "assets": {$entries}}"""
end

"""
    native_assets(modules; os, arch) -> Dict{String,String}

The native files the interface needs, as `asset key => file` for the SEA configuration: the
resvg addon (SVG figures), the pdf-raster addon and its PDFium library (PDF figures) and
the 7-Zip program (the run archive), each taken from the npm package of the system being
built on (`modules` is the `node_modules` folder). The program unpacks them into its cache
on first use (`tui/src/core/native-assets.ts`), because an executable cannot run a program
or load an addon from its own bytes. A missing file is an error naming it.
"""
function native_assets(modules; os = system_names()[1], arch = system_names()[2])
    node_os = os == "win" ? "win32" : os
    abi = os == "linux" ? "-gnu" : os == "win" ? "-msvc" : ""
    target = "$node_os-$arch$abi"
    pdfium =
        os == "win" ? "pdfium.dll" : os == "darwin" ? "libpdfium.dylib" : "libpdfium.so"
    zip_os = os == "darwin" ? "mac" : os
    zip = os == "win" ? "7za.exe" : "7za"
    files = [
        "native/resvg.node" =>
            joinpath(modules, "@resvg", "resvg-js-$target", "resvgjs.$target.node"),
        "native/pdf-raster.node" =>
            joinpath(modules, "pdf-raster-$target", "pdf-raster.$target.node"),
        "native/pdfium" => joinpath(modules, "pdf-raster-$target", pdfium),
        "native/$zip" => joinpath(modules, "7zip-bin", zip_os, arch, zip),
    ]
    for (key, file) in files
        isfile(file) || error("the native file for $key is missing: $file")
    end
    return Dict{String,String}(files)
end

"""
    compress_natives(node, files, dir) -> Dict{String,String}

Brotli-compresses each native file of `files` (`asset key => file`, as
[`native_assets`](@ref) returns it) into `dir` with `tui/dev/compress-native.ts`, run
by `node`, and returns the same keys with the compressed files. The program inflates them
on first use (`unpackNative` in `tui/src/core/native-assets.ts`).
"""
function compress_natives(node, files, dir)
    script = joinpath(Common.root(), "tui", "dev", "compress-native.ts")
    out = Dict{String,String}()
    for (key, file) in files
        target = joinpath(dir, replace(key, "/" => "_"))
        need(rc(`$node $script $file $target`), "compressing $key")
        out[key] = target
    end
    return out
end

"Stage `tui`: the esbuild bundle in the Node single executable (the natives are assets)."
function stage_tui(work)
    tui = joinpath(Common.root(), "tui")
    dir = mkpath(joinpath(work, "tui"))
    url, name, ext = node_download()
    node_dir = joinpath(dir, name)
    if !isdir(node_dir)
        archive = joinpath(dir, "node." * ext)
        isfile(archive) || need(rc(`curl -fL -o $archive $url`), "download of Node")
        unpack = unpack_command(archive, dir)
        need(unpack !== nothing && rc(unpack), "unpacking Node (a zip needs 7-Zip)")
    end
    node = node_program(node_dir)
    stub = joinpath(dir, "stub.mjs")
    write(
        stub,
        "export default {}; export const path7za = \"\"\n",
    )
    banner =
        "import{createRequire as __cr}from'node:module';" *
        "const require=__cr(import.meta.url);"
    bundle = joinpath(dir, "baysol-tui.mjs")
    esbuild = node_tool("esbuild")
    aliases = [
        "--alias:$m=$stub" for
        m in ("react-devtools-core", "7zip-bin")
    ]
    ok = rc(
        `$esbuild $(joinpath(tui, "src", "main.tsx")) --bundle --platform=node
        --main-fields=module,main --format=esm --target=node24 --minify
        --log-level=warning --outfile=$bundle --banner:js=$banner
        $aliases`,
    )
    need(ok, "esbuild failed")
    version_file = joinpath(dir, "VERSION")
    write(version_file, version_line() * "\n")
    write(
        joinpath(dir, "sea.json"),
        sea_config(
            joinpath(tui, "assets");
            extra = merge(
                Dict("VERSION" => version_file),
                compress_natives(
                    node,
                    native_assets(joinpath(Common.root(), "node_modules")),
                    mkpath(joinpath(dir, "native-br")),
                ),
            ),
        ),
    )
    cd(dir) do
        need(rc(`$node --experimental-sea-config sea.json`), "SEA blob")
        out = exe("baysol-tui")
        cp(node, out; force = true)
        # Strip before the blob goes in, never after. Not on Windows: the official
        # node.exe is built with MSVC (its symbols are in a PDB, so there is nothing
        # to strip) and has an Authenticode signature that a strip tool may refuse.
        Platform.iswindows() || strip_binary(out)
        # postject must not leave a stale signature behind the injected segment
        Platform.ismacos() && need(rc(`codesign --remove-signature $out`),
            "codesign --remove-signature failed")
        postject = node_tool("postject")
        fuse = "NODE_SEA_FUSE_fce680ab2cc467b6e072b8b5df1996b2"
        extra = Platform.ismacos() ? ["--macho-segment-name", "NODE_SEA"] : String[]
        need(rc(`$postject $out NODE_SEA_BLOB sea.blob --sentinel-fuse $fuse $extra`),
            "postject (is it installed? npm i -D postject at the repository root)")
        Platform.ismacos() && sign_macos([joinpath(dir, out)])
    end
    finish(work, "tui")
end

"The workload folder: `bysl fits export` of the entries of [`WORKLOAD`](@ref)."
function workload_folder(work, given)
    given === nothing || return given
    dir = joinpath(work, "workload")
    isdir(dir) ||
        need(
            run_step(
                false,
                ["bysl", "fits", "export", WORKLOAD..., "--out", dir,
                    "--from", joinpath(work, "trace", "results")],
            ),
            "export of the workload projects")
    return dir
end

"""
    app_modules() -> Set{String}

The names of the top-level modules the packaged program holds: `Base`, `Core` and every
package of the manifest of `tui/julia` (the app's own packages, their dependencies and the
standard libraries). A trace statement that names any other module (a test helper, JET, a
test-only package) cannot be compiled into `baysol`.

# Returns
The names, as a `Set{String}`.

# Exceptions
An error when `tui/julia/Manifest.toml` cannot be read.
"""
function app_modules()::Set{String}
    text = read(joinpath(Common.root(), "tui", "julia", "Manifest.toml"), String)
    names = [m.captures[1] for m in eachmatch(r"^\[\[deps\.([^\]]+)\]\]"m, text)]
    return Set(vcat(["Base", "Core"], names))
end

# `Char(0x67000000)` is how a trace file prints a `Char`. The constructor refuses it
# (`CodePointError`), but `reinterpret(Char, ...)` gives the same value. Every fit's Printf
# formats are written that way, so they are rewritten, not lost.
const _CHAR_LITERAL = r"\bChar\((0x[0-9a-fA-F]+)\)"

# The module a statement names: an identifier that starts with a capital letter and is
# followed by a dot, not itself part of a longer name (`Base.string`, `Printf.Spec`).
const _MODULE_NAME = r"(?<![\w.])([A-Z][A-Za-z0-9_]*)\."

"""
    merge_statements(lines; allowed = nothing) -> Vector{String}

The `precompile(...)` statements of the `--trace-compile` files (`lines`, all files
joined), first occurrence kept, in order. Statements that name code the packaged program
does not hold are dropped: `Main.`, `Test.`, `Dev.`, the test scripts' closures, and, when
`allowed` is a set of module names ([`app_modules`](@ref)), every module outside it (the
test helper modules of the unit suite, JET, Aqua and the like). A printed `Char(0x...)` is
rewritten to `reinterpret(Char, 0x...)` so that the statement can be evaluated.

# Returns
The statements, one `String` each.

# Exceptions
None.
"""
function merge_statements(lines; allowed = nothing)::Vector{String}
    seen = Set{String}()
    out = String[]
    for l in lines
        startswith(l, "precompile(") || continue
        occursin(r"\b(Main|Test|Dev|PkgTool)\.", l) && continue
        l = replace(l, _CHAR_LITERAL => s"reinterpret(Char, \1)")
        allowed === nothing ||
            all(m -> m.captures[1] in allowed, eachmatch(_MODULE_NAME, l)) || continue
        l in seen && continue
        push!(seen, l)
        push!(out, l)
    end
    return out
end

"The environment of every program the trace stage runs: the frozen Python tools, 4 threads.
The interface's
runs read `BAYSOL_THREADS` (their launcher passes `--threads=auto,1` otherwise, which
overrides `JULIA_NUM_THREADS`): with 8 threads two of five of them hung for ever under
Rosetta 2, and the fits and command-line runs at 4 threads never did."
function trace_env(work)
    return Dict(
        "BAYSOL_PYTOOLS" => joinpath(work, "pytools", "baysol-pytools.dist",
            exe("baysol-pytools")), "JULIA_NUM_THREADS" => "4",
        "BAYSOL_THREADS" => "4")
end

"Runs `cmd` with the environment `env`; true on status 0."
function run_env(cmd::Cmd, env)
    c = addenv(Cmd(cmd; dir = Common.root(), ignorestatus = true), env...)
    # a step past its time, or silent with no CPU, is ended by PID and fails (see `watched`)
    return watched(; name = current_step(), limit_min = step_timeout_min(),
        hang_minutes = hang_min()) do
        success(spawn_active(c))
    end
end

"""
    unpack_references(project) -> Int

Unpacks `<project>/reference-fit.7z` (what `bysl fits export` writes and the interface
reads) into `<project>/reference-fit/`, the folder the command line (`baysol run`) and
`runProject` read, so a traced run takes the reference path a user's run takes. A project
that has the folder, or no archive, is left alone.

# Returns
The number of files unpacked.

# Exceptions
A `ToolError` when no 7-Zip is found or the archive does not unpack.
"""
function unpack_references(project)::Int
    archive = joinpath(project, "reference-fit.7z")
    target = joinpath(project, "reference-fit")
    (isfile(archive) && !isdir(target)) || return 0
    sevenzip = find_7z()
    need(sevenzip !== nothing, "no 7-Zip found to unpack $archive")
    need(rc(`$sevenzip x -y -o$target $archive`), "unpacking $archive")
    return length(readdir(target))
end

"""
    check_no_skipped_reference(name)

Fails the build when the log of the step `name` says a reference fit was skipped: the
workload exists to compile that code, so a skip means it was not exercised.

# Exceptions
A `ToolError` naming the step, when its log has a "reference fit was skipped" line.
"""
function check_no_skipped_reference(name)
    path = step_log(name)
    isfile(path) || return nothing
    occursin("reference fit was skipped", read(path, String)) &&
        throw(ToolError("$WHO: $name skipped its reference fit (see $path)", 1))
    return nothing
end

"""
    trace_output_variants(work, dir, julia, env)

Fits a copy of the first `WORKLOAD` entry (under `<dir>/projects/outputs`), with a second
model so that the comparison is drawn, five times with other settings (`OUTPUT_DRIVER`),
under `--trace-compile`; the trace is `<dir>/outputs/outputs.jl`, and `outputs.done` marks
the step as finished. The rendered variants need `lualatex` and `pdftocairo`; without
them the figures are written as `.tex` only. A failed driver is reported and does not stop
the build.
"""
function trace_output_variants(work, dir, julia, env)
    out = mkpath(joinpath(dir, "outputs"))
    isfile(joinpath(out, "outputs.done")) && return nothing
    project = joinpath(mkpath(joinpath(dir, "projects")), "outputs")
    rm(project; recursive = true, force = true)
    cp(joinpath(workload_folder(work, nothing), first(WORKLOAD)), project)
    unpack_references(project)
    models = joinpath(project, "models")
    first_model = joinpath(models, only(filter(endswith(".pdb"), readdir(models))))
    cp(first_model, replace(first_model, r"\.pdb$" => "-2.pdb"))
    driver = joinpath(work, "output-driver.jl")
    write(driver, OUTPUT_DRIVER)
    compile =
        Platform.which("lualatex") !== nothing && Platform.which("pdftocairo") !== nothing
    label = "output variants $(first(WORKLOAD)) (rendered: $compile)"
    ok = step(label,
        () -> run_env(
            `$julia --startup-file=no --threads=4
            --trace-compile=$(joinpath(out, "outputs.jl"))
            --project=$(joinpath(Common.root(), "tui", "julia")) $driver $project 20
            $compile`,
            env))
    # a failed variant run is a build error, and a rerun must not skip it as done
    ok || throw(ToolError("$WHO: the output variants failed (see $(step_log(label)))", 1))
    check_no_skipped_reference(label)
    write(joinpath(out, "outputs.done"), "")
    return nothing
end

"""
    trace_project_runs(work, dir, julia, env)

Runs every project of [`WORKLOAD`](@ref) twice for real, each on its own copy under
`<dir>/projects`, one program at a time: through the command line (`runProjectCli`, what
`baysol run` calls) and through the code of the interface (`test/support/trace-run.ts`,
which starts the run as the run screen does, with `BAYSOL_TRACE_COMPILE` set so the Julia
child writes its trace). The traces go to `<dir>/runs`. `<name>.done` marks a run that
ended, so an interrupted build resumes at the run it was in.
"""
function trace_project_runs(work, dir, julia, env)
    root = Common.root()
    runs = mkpath(joinpath(dir, "runs"))
    projects = mkpath(joinpath(dir, "projects"))
    workload = workload_folder(work, nothing)
    node = Platform.which("node")
    need(node !== nothing, "node is needed to run the interface's run code")
    app = joinpath(root, "tui", "julia")
    cli = "using BAYSOLRun; exit(BAYSOLRun.runProjectCli(ARGS; io = stderr))"
    for id in WORKLOAD, how in ("cli", "tui")
        name = "$id-$how"
        isfile(joinpath(runs, name * ".done")) && continue
        copy = joinpath(projects, name)
        rm(copy; recursive = true, force = true)
        cp(joinpath(workload, id), copy)
        how == "cli" && unpack_references(copy)  # the interface reads the archive itself
        step("$how run $id",
            () -> if how == "cli"
                run_env(
                    `$julia --startup-file=no --threads=4
                    --trace-compile=$(joinpath(runs, name * ".jl")) --project=$app -e $cli
                    $copy --temperature 20`, env)
            else
                driver = joinpath(root, "tui", "test", "support", "trace-run.ts")
                run_env(`$node --import tsx $driver $copy 20`,
                    merge(env, Dict("BAYSOL_TRACE_COMPILE" => runs)))
            end)
        check_no_skipped_reference("$how run $id")
        write(joinpath(runs, name * ".done"), "")
    end
    return nothing
end

"""
    fit_pending(fits, results, id) -> Bool

Whether the trace fit `id` has to run: it has no `<ID>.done` marker in `fits`, or it has
one but no workbook (`*.xlsx`) in a folder named `id` below `results` (a marker left by an
interrupted or failed run, or a scratch folder that lost its results).
"""
function fit_pending(
    fits::AbstractString,
    results::AbstractString,
    id::AbstractString,
)::Bool
    isfile(joinpath(fits, id * ".done")) || return true
    for (d, _, fs) in walkdir(results)
        basename(d) == id && any(endswith(".xlsx"), fs) && return false
    end
    return true
end

"""
Stage `trace`: runs everything once with `--trace-compile` (one file per program
under `<work>/trace`), in this order, one program at a time: the fits of `TRACE_FITS`
and every synthetic fit (`bysl fits run --scratch <work>/trace/results`, so their
workbooks, LOGs and plots land in the scratch folder and the repository's stay
untouched), the Julia tests of the TUI, then every project of `WORKLOAD`
once through the command line and once through the interface's run code
(`trace_project_runs`), and the output variants (`trace_output_variants`). A fit that
fails is reported and does not stop the stage, but the stage ends in an error after
everything ran unless every failed fit is in `TRACE_MAY_FAIL` ([`trace_failures`](@ref),
a warning); one that finished before an interruption
(its `<ID>.done` marker) is not run again. The merged statements are
`<work>/statements.jl` (`merge_statements`, restricted to `app_modules`).
"""
function stage_trace(work)
    root = Common.root()
    julia = find_julia()
    env = trace_env(work)
    need(isfile(env["BAYSOL_PYTOOLS"]), "the trace stage needs the pytools stage first")
    dir = mkpath(joinpath(work, "trace"))
    fits = mkpath(joinpath(dir, "fits"))
    # Workbooks, run logs and plots of the fits go here, not in the repository. The folder
    # goes with the scratch folder (kept by `--keep-work`).
    results = mkpath(joinpath(dir, "results"))
    # One fit at a time. `<ID>.done` marks a fit that ended, well or not, so an interrupted
    # build resumes at the fit it was in, and its partial trace is overwritten.
    pending = filter(id -> fit_pending(fits, results, id),
        vcat(TRACE_FITS, Common.synthetic_ids()))
    note("  trace: $(length(pending)) fits to run")
    failed = String[]
    saturated = Dict{String,String}()
    for id in pending
        ok = step("fit $id",
            () -> watched(; name = "fit $id", limit_min = fit_timeout_min(),
                hang_minutes = hang_min()) do
                withenv(env...) do
                    Common.run_step(
                        false,
                        ["bysl", "fits", "run", id, "--trace-compile", fits,
                            "--scratch", results, "--threads", "4"],
                    )
                end
            end)
        # Only a fit that passed is done. A resume runs a failed one again.
        ok && write(joinpath(fits, id * ".done"), "")
        if !ok
            push!(failed, id)
            # A saturated c1 is deterministic (the same seed saturates again): done.
            c1 = c1_saturated(step_log("fit $id"))
            c1 === nothing || (saturated[id] = c1; write(joinpath(fits, id * ".done"), ""))
        end
    end
    tests = joinpath(dir, "tests")
    mkpath(tests)
    for f in sort(filter(endswith(".test.jl"), readdir(joinpath(root, "tui", "test"))))
        out = joinpath(tests, "tui-" * f)
        isfile(out) && continue
        step("tui test $f",
            () -> run_env(`$julia --startup-file=no --trace-compile=$out
                --project=$(joinpath(root, "test")) $(joinpath(root, "tui", "test", f))`,
                env))
    end
    trace_project_runs(work, dir, julia, env)
    trace_output_variants(work, dir, julia, env)
    lines = String[]
    for (d, _, fs) in walkdir(dir), f in fs
        endswith(f, ".jl") && append!(lines, eachline(joinpath(d, f)))
    end
    statements = merge_statements(lines; allowed = app_modules())
    write(joinpath(work, "statements.jl"), join(statements, "\n") * "\n")
    note("  trace: $(length(statements)) merged statements")
    fatal, warned = trace_failures(failed; saturated = collect(keys(saturated)))
    for id in warned
        haskey(saturated, id) && note(
            "  trace: WARNING, $id ended with c1 saturated (C1SaturatedError, c1 = " *
            "$(saturated[id])): the model is not to be trusted, the build goes on";
            terminal = true)
    end
    tolerated = filter(id -> !haskey(saturated, id), warned)
    isempty(tolerated) || note(
        "  trace: WARNING, tolerated failed fits (compile coverage only): " *
        join(tolerated, ", "); terminal = true)
    if !isempty(fatal)
        # the partial work is kept: a resume reruns only the fits without a marker
        throw(
            ToolError(
                "$WHO: trace fits failed: " * join(fatal, ", ") * " (logs: " *
                join([step_log("fit $id") for id in fatal], ", ") * ")", 1),
        )
    end
    finish(work, "trace")
end

"""
    link_wrapper(work) -> String

The compiler `juliac.jl` links with on Linux (`JULIA_CC`): `gcc` with `-lm` after the other
arguments. The link command of `juliac.jl` names `-ljulia -ljulia-internal` and no `-lm`,
and the linker of Ubuntu 24.04 (binutils 2.42) no longer takes `libm` from the libraries
that need it: the link failed with "undefined reference to symbol 'floorf@@GLIBC_2.2.5'
... DSO missing from command line" after a 4 hour run (the objects are in `<work>/tmp`,
so a link can be redone by hand with the failed command and `-lm`).

# Returns
The path of the script, in `work`.
"""
function link_wrapper(work::AbstractString)::String
    path = joinpath(work, "link-gcc.sh")
    write(path, "#!/bin/sh\nexec gcc \"\$@\" -lm\n")
    chmod(path, 0o755)
    return path
end

"""
The text of `juliac.jl` that fixes the threads of the process that builds the
image (and runs the workload fits of the build):
`addenv(cmd, "OPENBLAS_NUM_THREADS" => 1, "JULIA_NUM_THREADS" => 1)`. Neither the
environment nor `--threads` of `juliac.jl` changes it (measured: the build process
has 1 thread either way), so [`patched_juliac`](@ref) rewrites it in a copy.
"""
const JULIAC_THREADS_TEXT = "\"JULIA_NUM_THREADS\" => 1)"

"""
    juliac_threads() -> Int

The Julia threads of the process that builds the image: `BAYSOL_JULIAC_THREADS` if it is
a positive integer, else [`auto_juliac_threads`](@ref) of this machine. The workload
fits of the julia stage are the longest part of a build, and one thread makes them slow.
"""
function juliac_threads()::Int
    n = tryparse(Int, get(ENV, "BAYSOL_JULIAC_THREADS", ""))
    n !== nothing && n >= 1 && return n
    return auto_juliac_threads(
        Sys.CPU_THREADS,
        Platform.free_memory();
        rosetta = Platform.isrosetta(),
    )
end

"""
    build_cores(cores = Sys.CPU_THREADS) -> Int

The cores a build may use: all but one (the driver, the system and the user keep a core),
never below 1. It bounds the Julia threads of the build (within RAM,
[`auto_juliac_threads`](@ref)).
"""
build_cores(cores::Integer = Sys.CPU_THREADS)::Int = max(1, cores - 1)

"""
The memory one Julia thread of the build may need (a fit keeps its own chains): the free RAM
at the start of the build is divided by it to cap the threads. A rough, documented figure
from the peak RAM of the workload fits in the build LOGs, not a limit of the machine.
"""
const BUILD_THREAD_MEMORY_BYTES = 2 * 1024^3

"""
    auto_juliac_threads(cores, free_bytes; rosetta = false) -> Int

The dynamic default of the Julia threads of the build process: 1 under Rosetta 2 (more
threads risk its garbage-collector hang, see the README); else [`build_cores`](@ref), at
most one thread per [`BUILD_THREAD_MEMORY_BYTES`](@ref) of the RAM free at the start, never
below 1. A pure function, so the tests cover any machine.
"""
function auto_juliac_threads(
    cores::Integer,
    free_bytes::Integer;
    rosetta::Bool = false,
)::Int
    rosetta && return 1
    return max(1, min(build_cores(cores), fld(free_bytes, BUILD_THREAD_MEMORY_BYTES)))
end

"""
The text of `juliac.jl` where the strip flags of the compile command are collected
(`strip_args = String[]`, filled only under `--trim`). See [`patch_juliac_text`](@ref).
"""
const JULIAC_STRIP_TEXT = "strip_args = String[]"

"""
The strip modes `patch_juliac_text` knows; a build uses `metadata` ([`juliac_strip`](@ref)).
"""
const JULIAC_STRIP_MODES = ("none", "metadata", "ir")

"""
    juliac_strip() -> String

The strip mode of the juliac compile command: `metadata` (`--strip-metadata`: the
docstrings and source metadata of methods, nothing a run needs). Fixed: `none` (stock
behaviour) and `ir` (`--strip-metadata --strip-ir`, also the inference IR; code that must be
inferred at run time cannot be compiled without it) stay as arguments of
[`patch_juliac_text`](@ref) for its tests, but no build uses them.

# Returns
`"metadata"`.

# Exceptions
None.
"""
juliac_strip()::String = "metadata"

"""
    patch_juliac_text(text, strip = "none") -> String

The text of `juliac.jl` with the thread count of the build process read
from `BAYSOL_JULIAC_THREADS` (default: `auto_juliac_threads`, the cores
minus 1 within the free RAM, 1 under Rosetta) and, for `strip` `metadata`
or `ir`, the strip flags in `strip_args` (see [`juliac_strip`](@ref)).

# Returns
The patched text.

# Exceptions
A `ToolError` for an unknown `strip`, or when [`JULIAC_THREADS_TEXT`](@ref) or (for a
strip mode other than `none`) [`JULIAC_STRIP_TEXT`](@ref) is not in `text` exactly once.
"""
function patch_juliac_text(text::AbstractString, strip::AbstractString = "none")::String
    strip in JULIAC_STRIP_MODES ||
        throw(ToolError("$WHO: unknown juliac strip mode `$strip`", 1))
    count(JULIAC_THREADS_TEXT, text) == 1 || throw(
        ToolError(
            "$WHO: juliac.jl does not have exactly one `$JULIAC_THREADS_TEXT` " *
            "(a Julia other than 1.12 ?): the threads of the build cannot be set",
            1,
        ),
    )
    out = replace(
        text,
        JULIAC_THREADS_TEXT =>
            "\"JULIA_NUM_THREADS\" => " * "get(ENV, \"BAYSOL_JULIAC_THREADS\", \"1\"))",
    )
    strip == "none" && return out
    count(JULIAC_STRIP_TEXT, out) == 1 || throw(
        ToolError(
            "$WHO: juliac.jl does not have exactly one `$JULIAC_STRIP_TEXT` " *
            "(a Julia other than 1.12 ?): the strip flags cannot be set",
            1,
        ),
    )
    flags = strip == "ir" ? "\"--strip-metadata\", \"--strip-ir\"" : "\"--strip-metadata\""
    return replace(out, JULIAC_STRIP_TEXT => "strip_args = String[$flags]")
end

"""
    patched_juliac(work; bindir = Sys.BINDIR, strip = "none") -> String

A copy of the `juliac` folder of the Julia installation (with the `julia-config.jl` it
includes) under `<work>/juliac-threads`, patched by [`patch_juliac_text`](@ref): the thread
count of the build process is read from `BAYSOL_JULIAC_THREADS`
(default: `auto_juliac_threads`)
instead of being fixed at 1, and `strip` (`none`, `metadata`, `ir`) adds strip flags to the
compile command even without `--trim`. Everything else of `juliac.jl` is unchanged;
`OPENBLAS_NUM_THREADS` stays 1.

# Returns
The path of the patched `juliac.jl`.

# Exceptions
A `ToolError` when `juliac.jl` lacks the expected text exactly once (another Julia than the
one this was written for): the stage must not run unpatched unseen.
"""
function patched_juliac(
    work::AbstractString;
    bindir = Sys.BINDIR,
    strip::AbstractString = "none",
)::String
    share = normpath(joinpath(bindir, "..", "share", "julia"))
    src = joinpath(share, "juliac", "juliac.jl")
    patched_text = patch_juliac_text(read(src, String), strip)
    root = joinpath(work, "juliac-threads")
    ispath(root) && rm_tree(root)
    dest = mkpath(joinpath(root, "share", "julia"))
    cp(joinpath(share, "juliac"), joinpath(dest, "juliac"))
    cp(joinpath(share, "julia-config.jl"), joinpath(dest, "julia-config.jl"))
    patched = joinpath(dest, "juliac", "juliac.jl")
    write(patched, patched_text)
    return patched
end

"""
The CPU target of the compiled app. `generic` runs on every CPU of the architecture
(owner, 2026-11-23): juliac's default is `native`, which lets LLVM use the build machine's
own instructions (an Apple M2's, say) and crash with SIGILL elsewhere, and per-CPU variants
only add code for no measured gain on float64 NUTS loops.
"""
const CPU_TARGET = "generic"

"Stage `julia`: juliac builds `baysol` with the workload run at build time."
function stage_julia(work, workload)
    dir = mkpath(joinpath(work, "julia"))
    juliac = joinpath(Sys.BINDIR, "..", "share", "julia", "juliac", "juliac.jl")
    need(isfile(juliac), "juliac.jl not found: $juliac")
    # More than one thread only where it is safe (`juliac_threads`). Under Rosetta 2 the
    # stock `juliac.jl` runs, as before.
    threads = juliac_threads()
    strip = juliac_strip()
    (threads > 1 || strip != "none") && (juliac = patched_juliac(work; strip))
    entry = joinpath(Common.root(), "tui", "julia", "app", "baysol.jl")
    project = joinpath(Common.root(), "tui", "julia")
    # juliac and gcc write about 6 GB to the temp folder. A tmpfs /tmp is too small.
    pytools = joinpath(work, "pytools", "baysol-pytools.dist", exe("baysol-pytools"))
    need(isfile(pytools), "the workload fits need the pytools stage first")
    # the workload fits read their reference fits as a user's run does (`reference-fit/`)
    for p in readdir(workload; join = true)
        isdir(p) && unpack_references(p)
    end
    statements = joinpath(work, "statements.jl")
    # the JLL libraries of depot artifacts are opened by bare name (see `jll_libraries`)
    libs = jll_libraries(project)
    write(joinpath(dir, "jll-libraries.tsv"), join([join(l, '\t') for l in libs], '\n'))
    # The thread count of the build process. `juliac.jl` fixes it at 1 and overrides this
    # environment, so `patched_juliac` reads `BAYSOL_JULIAC_THREADS` instead (see
    # `juliac_threads`).
    env = Dict{String,Union{String,Nothing}}(
        "JULIA_CPU_TARGET" => CPU_TARGET, "BAYSOL_WORKLOAD" => workload,
        "BAYSOL_PYTOOLS" => pytools,
        "JULIA_LOAD_PATH" =>
            write_jll_preferences(joinpath(work, "jll-preferences"), libs),
        jll_search_env(joinpath(work, "jll-lib"), libs),
        "BAYSOL_STATEMENTS" => statements,
        "BAYSOL_BUILD_REVISION" => build_revision(),
        "TMPDIR" => mkpath(joinpath(work, "tmp")),
        # Windows takes its temp folder from TMP / TEMP, not TMPDIR
        "TMP" => joinpath(work, "tmp"), "TEMP" => joinpath(work, "tmp"))
    # nothing of the person or the machine (user, computer name, OneDrive) in the process
    for (k, v) in scrub_env_edits()
        env[k] = v
    end
    # `juliac.jl` splits `JULIA_CC` like a shell would: quote the path
    Platform.islinux() && (env["JULIA_CC"] = "\"" * link_wrapper(work) * "\"")
    threads > 1 && (env["BAYSOL_JULIAC_THREADS"] = string(threads))
    log = joinpath(work, "julia.log")
    ok = step("juliac (precompile, workload fits, compile, link)",
        () -> guarded(
            `$(find_julia()) --startup-file=no $(juliac_debug_args())
            --project=$project $juliac --output-exe $(exe("baysol"))
            $(juliac_flags()) $entry`;
            env, dir, log,
        ); pattern = r"^ERROR|Failed to|Exception")
    # what the build-time workload and the compiler said, from the juliac log
    if isfile(log)
        for l in eachline(log)
            occursin(r"^statements:", l) && note("  juliac: $l")
            occursin(r"model .* failed:|run cannot start", l) && note("  workload: $l")
        end
    end
    need(ok, "juliac failed (see $log)")
    # The image comes before the strip and the signing, so the signature stays valid.
    path_scrub_step([joinpath(dir, exe("baysol"))]; work)
    isfile(log) && occursin("reference fit was skipped", read(log, String)) &&
        throw(ToolError("$WHO: a workload fit skipped its reference fit (see $log)", 1))
    finish(work, "julia")
end

"""
    juliac_flags(os = Platform.os()) -> Vector{String}

The flags after the output name in the command of `juliac.jl`: `--relative-rpath` (the exe
looks for its libraries in an adjacent `julia/` folder) everywhere but on Windows, where
`juliac.jl` stops with "unimplemented" on it; a Windows exe finds its DLLs in its own
folder, so [`runtime_layout`](@ref) puts them there.
"""
juliac_flags(os::Symbol = Platform.os()) =
    os === :windows ? String[] : ["--relative-rpath"]

"""
    runtime_layout(out, os = Platform.os()) -> NamedTuple

Where the runtime libraries go in the bundle `out`: `libjulia` (the libraries beside
libjulia in Julia's `lib`) and `private` (those of `lib/julia`, and the JLL libraries). On
Linux and macOS they are `out/julia` and `out/julia/julia`, named by the RUNPATH of the
exe. Windows has no RUNPATH: the loader looks in the folder of the exe first (and Julia
opens the libraries it names without a path the same way), and Julia's own `bin` holds
every DLL, so both are `out/bin`, where the program is too ([`Platform.program`](@ref)).
"""
function runtime_layout(out::AbstractString, os::Symbol = Platform.os())
    if os === :windows
        bin = joinpath(out, "bin")
        return (; libjulia = bin, private = bin)
    end
    return (; libjulia = joinpath(out, "julia"), private = joinpath(out, "julia", "julia"))
end

"""
    copy_runtime(dest)

Copies the runtime libraries of the running Julia to `dest` (`runtime_layout(out).libjulia`,
`julia/` beside the exe on Linux and macOS, the folder of the exe on Windows),
laid out as Julia's own installation is: `lib/*` (libjulia) in `dest` and `lib/julia/*`
(libjulia-internal, LLVM, OpenBLAS, the JLLs) in `dest/julia`, because libjulia asks for
`julia/libopenlibm.so`, `julia/libstdc++.so.6` ... relative to itself. The exe's RUNPATH
must name both folders (`runtime_rpath`). The bare names `libopenlibm.so` and
`libopenblas64_.so` are dlopen'd by Julia and are shipped as real files under those names.
On Windows Julia's `bin` holds all the DLLs and has no `julia/` folder, so they all land
in `dest`.
"""
function copy_runtime(dest)
    lib = normpath(joinpath(Sys.BINDIR, "..", Platform.iswindows() ? "bin" : "lib"))
    for (d, to) in ((lib, dest), (joinpath(lib, "julia"), joinpath(dest, "julia")))
        isdir(d) || continue
        mkpath(to)
        for (name, from) in runtime_files(d)
            # a library Julia opens by its bare name is shipped under that name
            bare = bare_name(d, from)
            names = Platform.ismacos() ? macos_names(from, bare) : [something(bare, name)]
            for n in names
                # forced: macOS names two real files of OpenBLAS alike
                cp(from, joinpath(to, n); follow_symlinks = true, force = true)
            end
        end
    end
end

"""
    macos_names(file, bare; id = install_name(file)) -> Vector{String}

The names the library `file` is shipped under on macOS: its install name, which is what the
programs that link it ask for (`libz.1.dylib`, where the file is `libz.1.3.1.dylib`), and
the `bare` name Julia opens it by, if it has one. `libjulia-internal` and
`libjulia-codegen` have only the name libjulia opens ([`versioned_julia`](@ref)): a second
copy would be a second Julia runtime in the process.
"""
function macos_names(file, bare; id = install_name(file))::Vector{String}
    base = basename(something(id, file))
    return unique([versioned_julia(base); something(bare, String[])])
end

"The install name of the Mach-O library `file` (`otool -D`), `nothing` if it has none."
function install_name(file)::Union{String,Nothing}
    lines = split(readchomp(`otool -D $file`), '\n')
    return length(lines) > 1 ? String(lines[end]) : nothing
end

"""
`libjulia-internal.dylib` (the install name) as `libjulia-internal.1.12.dylib` (the name
libjulia opens), `libjulia-codegen` likewise; any other `name` as it is.
"""
function versioned_julia(name::AbstractString)::String
    m = match(r"^(libjulia-(?:internal|codegen))\.dylib$", name)
    return m === nothing ? String(name) :
           "$(m[1]).$(VERSION.major).$(VERSION.minor).dylib"
end

"""
    relink_macos(files; runner = rc)

Points the links of `files` to the install names that [`versioned_julia`](@ref) renames at
the new names. Invalidates the signatures: before [`sign_macos`](@ref).
"""
function relink_macos(files; runner = rc)
    edits = String[]
    for lib in ("libjulia-internal.dylib", "libjulia-codegen.dylib")
        append!(edits, ["-change", "@rpath/$lib", "@rpath/$(versioned_julia(lib))"])
    end
    for f in files
        base = basename(f)
        isfile(f) && chmod(f, filemode(f) | 0o200)      # artifact libraries are read-only
        id =
            startswith(base, r"libjulia-(internal|codegen)") ? ["-id", "@rpath/$base"] :
            String[]
        need(runner(`install_name_tool $edits $id $f`),
            "install_name_tool failed: $base")
    end
    return nothing
end

"""
The bare name (`libopenblas64_.so`) of a file of `dir` when it is one of
`BARE_RUNTIME_NAMES` (libraries that Julia opens without a version), else `nothing`.
"""
function bare_name(dir, file)
    for b in BARE_RUNTIME_NAMES
        link = joinpath(dir, b)
        ispath(link) && realpath(link) == realpath(file) && return b
    end
    return nothing
end

"""
Libraries that Julia dlopens by a name without a version, so the bundle needs that name
(with the extension of this system: `.so`, `.dylib`, `.dll`).
"""
const BARE_RUNTIME_NAMES =
    ["libopenlibm", "libopenblas64_", "libpcre2-8"] .*
    ("." * Base.BinaryPlatforms.platform_dlext())

"""
    baked_artifacts(file) -> Vector{String}

The artifact hashes whose `.../artifacts/<40 hex digits>` paths are baked into the
executable `file` (every JLL asks for its artifact by that hash at startup), sorted.
The file is read in chunks, a chunk overlapping the last by the length of one match.

# Returns
The distinct hashes.

# Exceptions
`SystemError` when the file cannot be read.
"""
function baked_artifacts(file::AbstractString)::Vector{String}
    # a Windows executable bakes `...\artifacts\<hash>` with backslashes
    needles = [Vector{UInt8}("/artifacts/"), Vector{UInt8}("\\artifacts\\")]
    tail = maximum(length, needles) + 40
    hashes = Set{String}()
    carry = UInt8[]
    open(file) do io
        while !eof(io)
            chunk = vcat(carry, read(io, 1 << 26))
            for needle in needles
                i = 1
                while (r = findnext(needle, chunk, i)) !== nothing
                    last(r) + 40 <= length(chunk) || break
                    h = String(chunk[(last(r)+1):(last(r)+40)])
                    occursin(r"^[0-9a-f]{40}$", h) && push!(hashes, h)
                    i = last(r) + 1
                end
            end
            carry = chunk[max(1, length(chunk)-tail+1):end]
        end
    end
    return sort!(collect(hashes))
end

"The script of `jll_libraries`: one tab-separated line per library of a non-stdlib JLL."
const JLL_LIBRARIES_SCRIPT = raw"""
using TOML
root = dirname(Sys.BINDIR)
manifest = joinpath(dirname(Base.active_project()), "Manifest.toml")
for (name, entries) in TOML.parsefile(manifest)["deps"]
    endswith(name, "_jll") || continue
    for e in entries
        M = Base.require(Base.PkgId(Base.UUID(e["uuid"]), name))
        for n in names(M; all = true)
            s = String(n)
            endswith(s, "_path") || continue
            isdefined(M, Symbol(s[1:(end - 5)] * "_handle")) || continue
            path = getfield(M, n)
            path isa String && occursin("artifacts", path) && !startswith(path, root) &&
                println(join((name, e["uuid"], s, path), "\t"))
        end
    end
end
"""

"""
    jll_libraries(project) -> Vector{NTuple{4,String}}

The libraries of the JLL packages of `project` that live in a depot artifact (not in
the Julia installation, not a system library): `(jll, uuid, preference, path)`. A
JLL bakes the absolute path of its library into a compiled executable, so the build
points each one at its bare file name with a preference (`write_jll_preferences`)
and the bundle ships the file beside the other runtime libraries.

# Returns
The tuples, sorted.

# Exceptions
`ErrorException` when the Julia subprocess fails.
"""
function jll_libraries(project::AbstractString)::Vector{NTuple{4,String}}
    out = read(
        `$(find_julia()) --startup-file=no --project=$project -e $JLL_LIBRARIES_SCRIPT`,
        String,
    )
    rows = [Tuple(split(l, '\t')) for l in split(out, '\n'; keepempty = false)]
    return sort!([NTuple{4,String}(r) for r in rows if length(r) == 4])
end

"""
    jll_search_env(dir, libs) -> Pair{String,String}

Copies the JLL libraries of `libs` into `dir` under their bare names and returns the
environment variable (`LD_LIBRARY_PATH`, `DYLD_FALLBACK_LIBRARY_PATH` or `PATH`) that
lets the loader find them there. The preferences of `write_jll_preferences` make every
JLL open its library by bare name, also while the packages precompile and while the
workload runs inside the build, so the build process needs those names to resolve (the
finished executable finds them beside itself).
"""
function jll_search_env(dir, libs)
    mkpath(dir)
    for (_, _, _, path) in libs
        cp(path, joinpath(dir, basename(path)); force = true, follow_symlinks = true)
    end
    var = Platform.library_path_variable()
    old = get(ENV, var, "")
    return var => isempty(old) ? dir : dir * Platform.PATH_SEP * old
end

"""
    write_jll_preferences(dir, libs) -> String

Writes an environment `dir` that sets the preference `<product>_path` of each JLL of
`libs` to the file name of its library. It is stacked on the load path of the build
(`JULIA_LOAD_PATH`, the returned value), so the checkout is not touched. A preference
counts only for packages the environment lists, hence the `[extras]`.
"""
function write_jll_preferences(dir, libs)
    mkpath(dir)
    extras = join(
        ["$j = \"$u\"" for (j, u) in unique(l -> l[1], libs) .|> l -> (l[1], l[2])],
        "\n",
    )
    write(joinpath(dir, "Project.toml"), "[extras]\n$extras\n")
    prefs = String[]
    for j in unique(first.(libs))
        push!(prefs, "[$j]")
        for (jj, _, key, path) in libs
            jj == j && push!(prefs, "$key = \"$(basename(path))\"")
        end
    end
    write(joinpath(dir, "LocalPreferences.toml"), join(prefs, "\n") * "\n")
    return "@" * Platform.PATH_SEP * dir * Platform.PATH_SEP *
           "@stdlib"
end

"""
    install_jll_libraries(exe_path, libs, dest)

Puts the libraries of `libs` into `dest/julia/julia` (where libjulia-internal looks for
what Julia opens by name; `dest` itself on Windows, see [`runtime_layout`](@ref)) and, for
every artifact hash baked into the executable, a folder
`dest/share/julia/artifacts/<hash>` with a marker file: every JLL still asks for its
artifact folder at startup (a juliac executable searches `<its folder>/share/julia` as a
depot), and only that the folder exists matters, because the libraries are opened by name.

# Returns
The hashes.

# Exceptions
`SystemError` when a file cannot be copied.
"""
function install_jll_libraries(exe_path, libs, dest)
    nested = mkpath(runtime_layout(dest).private)
    for (_, _, _, path) in libs
        cp(path, joinpath(nested, basename(path)); follow_symlinks = true, force = true)
    end
    hashes = baked_artifacts(exe_path)
    for h in hashes
        dir = mkpath(joinpath(dest, "share", "julia", "artifacts", h))
        write(joinpath(dir, "README"), "the library of this artifact is in julia/julia\n")
    end
    return hashes
end

"""
The RUNPATH of the exe on Linux: the folder of libjulia and its nested `julia/` folder
(`libjulia-internal` is needed by the exe itself, and sits in the nested one).
"""
const RUNTIME_RPATH = "\$ORIGIN/julia/julia:\$ORIGIN/julia"

"""
Points the exe's RUNPATH at the runtime folders: on Linux with `patchelf` of the build's
venv; on macOS the exe made by `juliac --relative-rpath` names `@loader_path/julia` and
`@loader_path` only, and `libjulia-internal` sits one folder deeper (`julia/julia`), so
that one is added with `install_name_tool` (untested; the signature it invalidates is the
reason for the ad-hoc `codesign` the first macOS build may need, see `dev/README.md`).
Windows has no RUNPATH ([`runtime_layout`](@ref)).
"""
function set_runtime_rpath(work, exe_path)
    if Platform.ismacos()
        rpath = "@loader_path/julia/julia"
        # juliac's rpath to the exe's own folder holds no library of the bundle. The header
        # has no room for it and the longer names of `relink_macos` both.
        need(
            rc(
                `install_name_tool -delete_rpath @loader_path/ -add_rpath $rpath
                $exe_path`,
            ),
            "install_name_tool failed",
        )
        return
    end
    Platform.islinux() || return
    patchelf = joinpath(work, "pyvenv", "bin", "patchelf")
    need(isfile(patchelf), "patchelf not found: $patchelf (stage pytools installs it)")
    need(rc(`$patchelf --set-rpath $RUNTIME_RPATH $exe_path`), "patchelf failed")
end

"""
Libraries of the Julia installation that the app never loads: its own test libraries
(`libccalltest`, `libccalllazy*`, `libllvmcalltest`), debug files and the linker script
`libgcc_s.so` (a text file for linking; the loader asks for `libgcc_s.so.1`), and the
default system image `sys.so` (traced with `LD_DEBUG=files`: a juliac executable never
loads it, it carries its own compiled code).
"""
const RUNTIME_SKIP = Regex(
    "^(libccalltest|libccalllazy|libllvmcalltest)|\\.debug\$|^libgcc_s\\.so\$|" *
    "^sys\\.(so|dylib|dll)\$|" *
    "^(libgit2|libuv|libdSFMT|libgmpxx)\\.(so|dylib|dll)",
)

"""
Files of the frozen Python tools that propka and pdb2pqr never load, as paths relative to
`lib/pytools`: `numpy/random` is imported lazily and neither tool imports it (checked on
1CRN with the propka titration, the result is byte-identical without it). The numpy BLAS
(`libscipy_openblas64_*`) is NOT here: `numpy/_core/_multiarray_umath.so` needs it, and
pdb2pqr fails to import numpy without it (checked). `numpy/_core/_*_tests` are numpy's own
test modules (0.3 MiB, only `numpy.testing` imports them; both tools ran without).
"""
const PYTOOLS_SKIP = r"^numpy/(random/[^/]+|_core/_[a-z]+_tests)\.(so|dylib|pyd)$"

"""
    prune_pytools(dir) -> Int

Removes the files of `dir` (the copy of the frozen tools in the bundle) that match
`PYTOOLS_SKIP`.

# Returns
The bytes freed.

# Exceptions
None.
"""
function prune_pytools(dir::AbstractString)::Int
    freed = 0
    for (d, _, files) in walkdir(dir), f in files
        path = joinpath(d, f)
        occursin(PYTOOLS_SKIP, replace(relpath(path, dir), '\\' => '/')) || continue
        freed += filesize(path)
        rm(path)
    end
    return freed
end

"""
    runtime_files(dir) -> Vector{Pair{String,String}}

The libraries of `dir` to ship, as `name => path`: ONE real file per library, no symlinks
(a zip does not carry them reliably: some extractors write the link's target as the text
of a file, and Windows has none). The libraries are chains of names (`libjulia.so`,
`libjulia.so.1.12`, `libjulia.so.1.12.7`); the shipped name is the shortest versioned one,
which is the SONAME the loader asks for (`libjulia.so.1.12`). The bare `libX.so` links are
for linking only and are left out, and so are the files of `RUNTIME_SKIP`.

# Returns
The pairs, sorted by name.

# Exceptions
None.
"""
function runtime_files(dir::AbstractString)::Vector{Pair{String,String}}
    groups = Dict{String,Vector{String}}()      # real file => the names that lead to it
    for n in sort(readdir(dir))
        path = joinpath(dir, n)
        occursin(r"\.(so|dylib|dll)", n) && isfile(path) || continue
        occursin(RUNTIME_SKIP, n) && continue
        bare = islink(path) && occursin(r"\.(so|dylib|dll)$", n)
        bare || push!(get!(groups, realpath(path), String[]), n)
    end
    out = Pair{String,String}[]
    for names in values(groups)
        keep = sort(names; by = n -> (length(n), n))[1]
        push!(out, keep => joinpath(dir, keep))
    end
    return sort!(out; by = first)
end

"""
The short git revision of the repository, with `-dirty` when tracked files have
uncommitted changes (what `_logRevision` of the package reports for a checkout).
"""
function build_revision()
    rev = strip(git_output("rev-parse", "--short", "HEAD"))
    dirty = !isempty(strip(git_output("status", "--porcelain", "--untracked-files=no")))
    return dirty ? rev * "-dirty" : rev
end

"""
    build_log_folder() -> String

The folder of `dev/build-logs/` that holds the logs of this release: `v<version>-<release
name>` of the root `Project.toml` (`v0.5.2-yãoonda`), one per release, whatever the system
and architecture of the build.
"""
function build_log_folder()
    toml = read(joinpath(Common.root(), "Project.toml"), String)
    field(k) = match(Regex("^$k\\s*=\\s*\"([^\"]*)\"", "m"), toml)[1]
    return "v" * field("version") * "-" * field("release_name")
end

"The version line of the root `Project.toml`: `v<version> <release_name>`."
function version_line()
    toml = read(joinpath(Common.root(), "Project.toml"), String)
    field(k) = match(Regex("^$k\\s*=\\s*\"([^\"]*)\"", "m"), toml)[1]
    return "v" * field("version") * " " * field("release_name")
end

# --- strip: the symbols of the bundle's own copies

"The one strip program, LLVM's: it reads ELF, Mach-O and PE, so no system needs another."
const STRIP_TOOL = "llvm-strip"

"Most files one `strip` command line takes (a long list is split, never one huge line)."
const STRIP_CHUNK = 100

"""
The names of the shared libraries to strip: `.so`, `.so.N...` with
any dotted suffix (Julia's LLVM is `libLLVM.so.18.1jl`, whose last
part is not a number: stripping it frees 15 MiB), `.dylib`, `.dll`.
"""
const STRIP_LIB_NAME = r"\.(so(\.[0-9A-Za-z_]+)*|dylib|dll)$"i

"The first bytes of the files strip can handle: ELF, Mach-O (thin and fat) and PE."
const BINARY_MAGIC = [
    UInt8[0x7f, 0x45, 0x4c, 0x46],
    UInt8[0xfe, 0xed, 0xfa, 0xce], UInt8[0xfe, 0xed, 0xfa, 0xcf],
    UInt8[0xce, 0xfa, 0xed, 0xfe], UInt8[0xcf, 0xfa, 0xed, 0xfe],
    UInt8[0xca, 0xfe, 0xba, 0xbe],
    UInt8[0x4d, 0x5a],  # PE (Windows): "MZ"
]

"""
    binary_file(path) -> Bool

True when `path` is a regular file (not a link) that starts with an ELF, Mach-O or PE magic
number, so that scripts and linker scripts named `.so` are left alone.

# Returns
`true` or `false`.

# Exceptions
None: an unreadable file is not a binary.
"""
function binary_file(path::AbstractString)::Bool
    (isfile(path) && !islink(path)) || return false
    head = try
        open(io -> read(io, 4), path)
    catch
        return false
    end
    return any(m -> length(head) >= length(m) && head[1:length(m)] == m, BINARY_MAGIC)
end

"""
    strip_targets(dir, exes) -> (libs, exes)

The files of `dir` to strip: every shared library (`.so`, `.so.N`,
`.dylib`, `.dll`) that is a binary, and the executables named in `exes`
(paths) that are binaries. Links are skipped, so a file is stripped once.

# Returns
Two sorted vectors of paths.

# Exceptions
Whatever `walkdir` throws for an unreadable folder.
"""
function strip_targets(dir::AbstractString, exes)
    libs = String[]
    for (d, _, names) in walkdir(dir), n in names
        occursin(STRIP_LIB_NAME, n) || continue
        path = joinpath(d, n)
        binary_file(path) && push!(libs, path)
    end
    return sort!(libs), sort!(String[e for e in exes if binary_file(e)])
end

"The `files` in lists of at most `STRIP_CHUNK`, each behind `head` (an argument vector)."
function strip_lines(head::Vector{String}, files)
    files = String.(files)
    return [
        vcat(head, files[i:min(i+STRIP_CHUNK-1, end)]) for
        i in 1:STRIP_CHUNK:length(files)
    ]
end

"""
    strip_linux(tool, libs, exes) -> Vector{Vector{String}}

The `llvm-strip` command lines: `--strip-all` on the libraries and on the executables
(measured on linux-aarch64: the Julia metadata, hence the stack-trace file:line, is not
DWARF and survives; 12 fit runs of each variant passed; llvm's `--strip-all` removes only
17 KB more than `--strip-unneeded`, which is free). Pure: nothing is run.

# Returns
Argument vectors, `tool` first.

# Exceptions
None.
"""
function strip_linux(tool::AbstractString, libs, exes)
    tool = String(tool)
    return vcat(
        strip_lines([tool, "--strip-all"], libs),
        strip_lines([tool, "--strip-all"], exes),
    )
end

"""
    strip_macos(tool, libs, exes) -> Vector{Vector{String}}

The macOS `llvm-strip` command lines: `-x` (local symbols) on the dylibs, `-S -x` (debug
and local symbols) on the executables. Pure. Best effort, untested until the owner builds
on a Mac (stripping also invalidates a code signature, so sign after it).

# Returns
Argument vectors, `tool` first.

# Exceptions
None.
"""
function strip_macos(tool::AbstractString, libs, exes)
    tool = String(tool)
    return vcat(strip_lines([tool, "-x"], libs), strip_lines([tool, "-S", "-x"], exes))
end

"""
    strip_windows(tool, libs, exes) -> Vector{Vector{String}}

The Windows `llvm-strip` command lines (it reads PE/COFF): `--strip-all` on the
DLLs and the executables. Pure. Best effort, untested until the owner builds on Windows.

# Returns
Argument vectors, `tool` first.

# Exceptions
None.
"""
function strip_windows(tool::AbstractString, libs, exes)
    tool = String(tool)
    return vcat(
        strip_lines([tool, "--strip-all"], libs),
        strip_lines([tool, "--strip-all"], exes),
    )
end

"""
    strip_command_lines(os, tool, libs, exes) -> Vector{Vector{String}}

The command lines for `os` (`:linux`, `:macos` or `:windows`); each platform has its own
function ([`strip_linux`](@ref), [`strip_macos`](@ref), [`strip_windows`](@ref)).

# Returns
Argument vectors.

# Exceptions
A `ToolError` for an unknown `os`.
"""
function strip_command_lines(os::Symbol, tool, libs, exes)
    os === :linux && return strip_linux(tool, libs, exes)
    os === :macos && return strip_macos(tool, libs, exes)
    os === :windows && return strip_windows(tool, libs, exes)
    throw(ToolError("$WHO: no strip for the system $os", 1))
end

"The system as [`strip_command_lines`](@ref) names it."
this_os() = Platform.os() === :other ? :linux : Platform.os()

"Total size in bytes of the files below `dir` (links not followed)."
function tree_bytes(dir::AbstractString)
    total = 0
    for (d, _, names) in walkdir(dir), n in names
        p = joinpath(d, n)
        islink(p) || (total += filesize(p))
    end
    return total
end

"Bytes as MiB with one decimal."
mib_text(bytes) = round(bytes / 2^20; digits = 1)

"""
    strip_binary(path; os = this_os(), tool = nothing) -> Bool

Strips one executable with the command of [`strip_command_lines`](@ref). The Node binary
of the terminal interface goes through here BEFORE `postject` injects the blob: any strip
of the finished `baysol-tui` moves the injected segment and the program prints nothing
(measured), while a stripped Node takes the blob and runs.

# Returns
`true` when stripped, `false` (with a warning in the report) when there is no `llvm-strip`.

# Exceptions
A `ToolError` when the strip command fails.
"""
function strip_binary(path::AbstractString; os::Symbol = this_os(), tool = nothing)
    tool === nothing && (tool = Platform.find_tool(STRIP_TOOL))
    if tool === nothing
        note("  strip: WARNING, $(basename(path)) left unstripped (no $STRIP_TOOL)";
            terminal = true)
        return false
    end
    for l in strip_command_lines(os, tool, String[], [path])
        need(rc(Cmd(l)), "strip failed: $(basename(path))")
    end
    return true
end

"""
    run_strip(lines, files; runner = l -> rc(Cmd(l))) -> Vector{String}

Runs the strip command lines of `strip_command_lines` (`files` are the files they name).
Stripping only saves space, so a file the tool refuses (a signed PE file, say) must not fail
a build that took hours: when a line fails, each of its files is retried alone (the tool
leaves a file it refuses as it was) and the refused files are returned.

# Returns
The refused files; empty when every command succeeded.

# Exceptions
None.
"""
function run_strip(lines, files; runner = l -> rc(Cmd(l)))::Vector{String}
    named = Set(String.(files))
    failed = String[]
    for l in lines
        runner(l) && continue
        mine = [f for f in l if f in named]
        head = l[1:(length(l)-length(mine))]
        for f in mine
            runner(vcat(head, [f])) || push!(failed, f)
        end
    end
    return failed
end

"""
    elf_load_ok(path) -> Bool

`false` when `path` is a 64-bit little-endian ELF file whose loadable segments the loader
would refuse: for each `PT_LOAD` segment the file offset and the virtual address must agree
modulo the alignment of the segment (`ld.so` stops with "ELF load command address/offset
not page-aligned" otherwise). `llvm-strip` 18.1.3 (Ubuntu 24.04) breaks `libunwind.so.8` of
Julia this way (measured: segment 3 moved from offset 0x7d000 to 0x285f8 at address
0x233000). `true` for everything else, so a file that is no ELF file is left alone.
"""
function elf_load_ok(path::AbstractString)::Bool
    return open(path) do io
        magic = read(io, 4)
        magic == UInt8[0x7f, 0x45, 0x4c, 0x46] || return true
        read(io, UInt8) == 2 || return true          # ELFCLASS64 only
        read(io, UInt8) == 1 || return true          # little endian only
        seek(io, 0x20)
        phoff = read(io, UInt64)
        seek(io, 0x36)
        phentsize = Int(read(io, UInt16))
        phnum = Int(read(io, UInt16))
        for i in 0:(phnum-1)
            seek(io, phoff + i * phentsize)
            ptype = read(io, UInt32)
            skip(io, 4)                              # p_flags
            offset = read(io, UInt64)
            vaddr = read(io, UInt64)
            skip(io, 8 + 8 + 8)                      # p_paddr, p_filesz, p_memsz
            align = read(io, UInt64)
            ptype == 1 && align > 1 && (vaddr % align != offset % align) && return false
        end
        return true
    end
end

"""
    strip_checked(lines, files; os, runner, fallback = nothing) -> NamedTuple

[`run_strip`](@ref), and on Linux a check of each stripped file with
[`elf_load_ok`](@ref): a file the strip tool left unloadable is put back as it
was (the copies made before stripping are removed afterwards), then given to the
`fallback` strip program (`strip --strip-all`) if there is one, and put back again if
that fails too. Every file is made writable first (the copies of JLL artifacts are
read-only). Stripping only saves space, so an unstripped library is better than one
that does not load.

# Returns
`(failed, restored)`: the files the tool refused, and the files that were put back.

# Exceptions
None.
"""
function strip_checked(
    lines,
    files;
    os::Symbol = this_os(),
    runner = l -> rc(Cmd(l)),
    fallback = nothing,
)
    check = os === :linux
    backup(f) = f * ".pre-strip"
    # The copies of JLL artifacts keep the artifact's read-only attribute, and the strip
    # tool answers "permission denied" on them (Windows).
    for f in files
        isfile(f) && !islink(f) && chmod(f, filemode(f) | 0o200)
    end
    check && for f in files
        isfile(f) && !islink(f) && cp(f, backup(f); force = true)
    end
    failed = run_strip(lines, files; runner)
    restored = String[]
    if check
        for f in files
            isfile(backup(f)) || continue
            if !elf_load_ok(f)
                mv(backup(f), f; force = true)
                # llvm-strip before 19 moves the last PT_LOAD segment off its page. The GNU
                # strip keeps it, so it gets the file once more.
                if fallback !== nothing
                    cp(f, backup(f); force = true)
                    if runner([fallback, "--strip-all", f]) && elf_load_ok(f)
                        rm(backup(f); force = true)
                        continue
                    end
                    mv(backup(f), f; force = true)
                end
                push!(restored, f)
            else
                rm(backup(f); force = true)
            end
        end
    end
    return (; failed, restored)
end

"""
    pe_drop_debug(path) -> Bool

Removes the DWARF sections (`.debug*`, and the `/N` names of long section names that
MinGW uses for them) and the COFF symbol table from the PE file `path`, in place, when
they are the LAST sections of the file in both the file and the image: the raw data is cut
off at the end of the last other section and the header fields (`NumberOfSections`,
symbol table pointer and count, `SizeOfImage`, `CheckSum`) are set to match. This is for the
DLLs `llvm-strip` refuses (`libstdc++-6.dll` of Julia: "invalid SymbolTableIndex", 21 MB of
DWARF). `false`, and the file untouched, for a file that is no PE file, has no such
sections, has them anywhere but at the end, or whose headers do not fit.

# Returns
`true` when the file was shortened.

# Exceptions
None.
"""
function pe_drop_debug(path::AbstractString)::Bool
    isfile(path) || return false
    d = read(path)
    n = length(d)
    n > 0x40 || return false
    u16(o) = o + 2 <= n ? Int(d[o+1]) | Int(d[o+2]) << 8 : -1
    u32(o) = o + 4 <= n ? u16(o) | u16(o + 2) << 16 : -1
    function put!(o, v, bytes)
        for i in 0:(bytes-1)
            d[o+i+1] = UInt8((v >> (8i)) & 0xff)
        end
    end
    pe = u32(0x3c)
    (pe > 0 && pe + 24 <= n && d[(pe+1):(pe+4)] == UInt8[0x50, 0x45, 0, 0]) || return false
    nsec = u16(pe + 6)
    opt = pe + 24
    secs = opt + u16(pe + 20)
    (nsec > 0 && secs + 40 * nsec <= n && opt + 68 <= n) || return false
    keep = Int[]
    drop = Int[]
    end_raw = 0
    img_end = 0
    for i in 0:(nsec-1)
        o = secs + 40i
        name = String(d[(o+1):(o+8)])
        isdebug = startswith(name, "/") || startswith(name, ".debug")
        if isdebug
            push!(drop, i)
        else
            push!(keep, i)
            end_raw = max(end_raw, u32(o + 20) + u32(o + 16))
            img_end = max(img_end, u32(o + 12) + u32(o + 8))
        end
    end
    isempty(drop) && return false
    keep == collect(0:(length(keep)-1)) || return false     # the dropped ones are last
    (0 < end_raw <= n) || return false
    align = u32(opt + 32)
    align > 0 || return false
    put!(pe + 6, length(keep), 2)
    put!(pe + 12, 0, 4)                                   # PointerToSymbolTable
    put!(pe + 16, 0, 4)                                   # NumberOfSymbols
    put!(opt + 56, cld(img_end, align) * align, 4)        # SizeOfImage
    put!(opt + 64, 0, 4)                                  # CheckSum
    for i in drop
        d[(secs+40i+1):(secs+40i+40)] .= 0x00
    end
    write(path, d[1:end_raw])
    return true
end

"""
    strip_bundle(out, exes; os = this_os(), tool = nothing) -> Bool

Strips the copies in the bundle folder `out` (never the Julia installation they came
from): every shared library and the executables `exes`, and adds the size before and
after to the report. Without a `strip` program, or on a system with none, it warns in the
report and on the terminal and leaves the files as they are.

# Returns
`true` when stripped, `false` when skipped.

# Exceptions
None: a file the strip tool refuses is reported (see [`run_strip`](@ref)) and left as it is.
"""
function strip_bundle(out::AbstractString, exes; os::Symbol = this_os(), tool = nothing)
    before = tree_bytes(out)
    libs, bins = strip_targets(out, exes)
    lines = try
        tool === nothing && (tool = Platform.find_tool(STRIP_TOOL))
        tool === nothing &&
            throw(
                ToolError(
                    "$WHO: no $STRIP_TOOL program on the PATH or in the usual install " *
                    "folders",
                    1,
                ),
            )
        strip_command_lines(os, tool, libs, bins)
    catch e
        e isa ToolError || rethrow()
        note(
            "  strip: WARNING, left unstripped ($(e.message)); " *
            "the bundle is $(mib_text(before)) MiB";
            terminal = true,
        )
        return false
    end
    # The GNU strip, where there is one, takes the libraries llvm-strip broke (Linux).
    fallback = os === :linux ? Platform.find_tool("strip") : nothing
    (; failed, restored) = strip_checked(lines, vcat(libs, bins); os, fallback)
    isempty(restored) || note(
        "  strip: WARNING, $(length(restored)) files put back unstripped (the strip tool " *
        "left them unloadable): " *
        join(basename.(first(restored, 8)), ", ") *
        (length(restored) > 8 ? ", ..." : "");
        terminal = true,
    )
    if os === :windows
        # A DLL that llvm-strip refuses can still lose its trailing DWARF sections.
        trimmed = [f for f in failed if endswith(lowercase(f), ".dll") && pe_drop_debug(f)]
        failed = setdiff(failed, trimmed)
        isempty(trimmed) || note(
            "  strip: $(length(trimmed)) DLLs the tool refused lost their debug " *
            "sections: " * join(basename.(first(trimmed, 8)), ", ");
            terminal = true,
        )
    end
    isempty(failed) || note(
        "  strip: WARNING, $(length(failed)) files left unstripped (the tool refused " *
        "them): " *
        join(basename.(first(failed, 8)), ", ") * (length(failed) > 8 ? ", ..." : "");
        terminal = true,
    )
    after = tree_bytes(out)
    note(
        "  strip: $(length(libs)) libraries, $(length(bins)) executables, " *
        "$(mib_text(before)) MiB -> $(mib_text(after)) MiB " *
        "(saved $(mib_text(before - after)) MiB)",
    )
    return true
end

"""
    macho_files(dir) -> Vector{String}

The Mach-O files (thin 64-bit or universal, by their first four bytes) below `dir`, links
left out: the libraries first, the files without a library extension (the executables) last.
"""
function macho_files(dir::AbstractString)::Vector{String}
    magics = ([0xcf, 0xfa, 0xed, 0xfe], [0xca, 0xfe, 0xba, 0xbe])
    found = String[]
    for (d, _, names) in walkdir(dir), n in names
        path = joinpath(d, n)
        (islink(path) || !isfile(path)) && continue
        open(io -> read(io, 4), path) in magics && push!(found, path)
    end
    return sort!(found; by = f -> (!occursin(r"\.(so|dylib)$", f), f))
end

"""
    sign_macos(files; runner = rc)

Signs each of `files` ad hoc (no certificate) and verifies it. Stripping, `postject` and
`install_name_tool` invalidate a signature, and Apple Silicon kills a program whose
signature is not valid. An ad-hoc signature does NOT satisfy Gatekeeper: a copy that was
downloaded needs `xattr -dr com.apple.quarantine`, or a Developer ID and notarization.
"""
function sign_macos(files; runner = rc)
    for f in files
        need(runner(`codesign --force --sign - $f`), "codesign failed: $(basename(f))")
        need(runner(`codesign --verify --strict $f`),
            "the signature is not valid: $(basename(f))")
    end
    return nothing
end

"Stage `bundle`: puts the parts together in `<work>/bundle/baysol`."
function stage_bundle(work)
    root = Common.root()
    out = joinpath(work, "bundle", "baysol")
    rm(dirname(out); recursive = true, force = true)    # our own folder, rebuilt each time
    mkpath(out)
    program = Platform.program(out)
    cp(
        joinpath(work, "julia", exe("baysol")),
        joinpath(mkpath(dirname(program)), exe("baysol")),
    )
    set_runtime_rpath(work, program)
    libs = [
        Tuple(split(l, '\t')) for
        l in eachline(joinpath(work, "julia", "jll-libraries.tsv"))
    ]
    install_jll_libraries(Platform.program(out), libs, out)
    mkpath(joinpath(out, "lib"))
    cp(joinpath(work, "tui", exe("baysol-tui")), joinpath(out, exe("baysol-tui")))
    cp(joinpath(work, "pytools", "baysol-pytools.dist"), joinpath(out, "lib", "pytools"))
    freed = prune_pytools(joinpath(out, "lib", "pytools"))
    note("  pytools: $(round(freed / 2^20; digits = 1)) MiB of unused numpy files left out")
    size_prune!(out)    # the Python and Julia prunes, always (pkg-size.jl)
    copy_runtime(runtime_layout(out).libjulia)
    # only the icon of this system, and the script that starts the terminal interface
    pack_icon(joinpath(out, icon_file()), joinpath(root, "icons"))
    name, text = launcher()
    write(joinpath(out, name), text)
    Platform.iswindows() || chmod(joinpath(out, name), 0o755)
    cp(joinpath(root, "LICENSE"), joinpath(out, "LICENSE"))
    julia_files(dir) = filter(!startswith(joinpath(dir, "lib")), macho_files(dir))
    Platform.ismacos() && relink_macos(
        filter(f -> basename(f) != exe("baysol-tui"), julia_files(out)),
    )
    # The frozen tools hold a build path of their own (the build's Python). The image was
    # scrubbed after juliac, always.
    path_scrub_step([joinpath(out, "lib", "pytools", exe("baysol-pytools"))]; work)
    # Last: every file is in place and patchelf is done. Only the bundle's copies are
    # touched, never the Julia installation they came from.
    strip_bundle(out,
        [
            Platform.program(out),
            joinpath(out, "lib", "pytools", exe("baysol-pytools")),
        ])
    # the dedupe row (never links in a build; pkg-size.jl)
    size_dedupe!(out,
        [
            Platform.program(out),
            joinpath(out, exe("baysol-tui")),
            joinpath(out, "lib", "pytools", exe("baysol-pytools")),
        ])
    # after everything that changes a binary
    Platform.ismacos() && sign_macos(macho_files(out))
    finish(work, "bundle")
end

"The volume name of the macOS disk image."
const DMG_VOLUME = "BAYSOL"

"The file name of the installer script at the top of the macOS disk image."
const MACOS_INSTALLER_NAME = "Install BAYSOL.command"

"""
The zsh text of [`MACOS_INSTALLER_NAME`](@ref): copies the folder `baysol` of the disk image
to `~/Applications/baysol` (or `BAYSOL_INSTALL_DIR`) and stores the copy compressed by APFS
(read in place; the signature and the bytes stay intact). It offers to install `applesauce`
(GPL, not shipped: Homebrew installs it on the user's Mac) to do it, with the codec of
`BAYSOL_CODEC` (default `zlib`, level 9; written in lowercase, as `applesauce` takes it; a
failed run of `applesauce` falls back to the plain `ditto --hfsCompression`); without it, or
when the user says no, the plain `ditto --hfsCompression` does it. It checks that the three
executables came out compressed, offers to remove `applesauce` again when it installed it
(default yes), and runs the copy's `BAYSOL.command setup --installer` as a child (the setup
wizard), waiting for it to exit. A folder that exists is never overwritten. It refuses to
run on anything but macOS. Order: `--keep` and `--no-setup` are parsed first; the free room
of the volume of the destination is compared with the folder size plus 10 percent (too
little: `ditto --hfsCompression` only, no question); Homebrew and `applesauce` are offered
(default yes) when missing, Homebrew with its official installer (`applesauce` comes from
Homebrew only, also on a Mac that has only MacPorts); each is offered for removal again only
when this run installed it (applesauce: default yes; Homebrew: default no, and not when
anything else lives in it). The starting state is recorded read-only; a Homebrew or
applesauce that was there is never removed. iTerm2 is offered (default yes, never removed; a
failure never fails the install, and a Homebrew that brought iTerm2 is not offered for
removal) through the preferred package manager: `BAYSOL_PACKAGE_MANAGER` (`brew` or `port`,
when installed; any other value is ignored with a note), else the first installed of
`Platform.MANAGERS[:macos]`; when its command fails the other manager is tried. MacPorts
runs with `sudo`: the exact command is shown before the question. The text `@MANAGERS@` is
generated by [`Platform.zsh_macos_managers`](@ref) (the order, the commands and the Homebrew
URL come from `platform.jl`). The image is ejected and its `.dmg` file deleted without
asking, by a detached job that waits until the script has exited (the script runs from the
image), only when the wizard exited with status 0 (setup accepted) or `--no-setup` skipped
it. The statuses 23 (cancelled), 22 (uninstalled), 130, 1, a crash or a signal keep the
image and the file, as does `--keep`; the script exits with the wizard's status. A failed
copy starts no wizard. Other arguments go on to `BAYSOL.command setup --installer`.
"""
const MACOS_INSTALLER_TEMPLATE = raw"""
#!/bin/zsh
if [[ $(uname) != Darwin ]]; then
    echo "This installer is for macOS only."
    exit 1
fi
# --keep: leave the disk image mounted and its file in place. --no-setup: do not start the
# setup wizard. Every other argument goes on to BAYSOL.command, in order.
keep=0
nosetup=0
args=()
for arg in "$@"; do
    case $arg in
        --keep) keep=1 ;;
        --no-setup) nosetup=1 ;;
        -h|--help)
            echo "usage: Install BAYSOL.command [--keep] [--no-setup] [arguments]"
            echo "  --keep      do not eject the disk image and do not delete the .dmg file"
            echo "  --no-setup  do not start the setup wizard after the install"
            echo "The wizard runs after the install; the image is ejected and its file"
            echo "deleted when it finishes with the setup accepted (or with --no-setup)."
            exit 0 ;;
        *) args+=("$arg") ;;
    esac
done
set -- "${args[@]}"
src="${0:A:h}/baysol"
dest="${BAYSOL_INSTALL_DIR:-$HOME/Applications/baysol}"
# applesauce takes the codec in lowercase only (lzfse, zlib, lzvn), whatever the user typed
codec="${${BAYSOL_CODEC:-zlib}:l}"
# ask NAME-OF-QUESTION DEFAULT(y|n): Enter takes the default
ask() {
    local prompt="$1" def="$2" reply
    print -rn -- "$prompt [$([[ $def == y ]] && echo Y/n || echo y/N)] "
    read -r reply
    [[ -t 0 ]] || print
    reply="${reply:l}"
    [[ -z $reply ]] && reply=$def
    [[ $reply == y || $reply == yes ]]
}
@MANAGERS@
# preference: BAYSOL_PACKAGE_MANAGER names one of pm_known, any other value is ignored
pm_pref=${BAYSOL_PACKAGE_MANAGER:-}
if [[ -n $pm_pref ]] && (( ! ${pm_known[(Ie)$pm_pref]} )); then
    echo "note: BAYSOL_PACKAGE_MANAGER=$pm_pref is not one of: $pm_known; ignored"
    pm_pref=
fi
# pm_refresh: pm_list holds the installed managers, the preferred one first, and
# brew_bin and port_bin their paths
pm_list=()
pm_refresh() {
    local m p
    pm_list=()
    for m in $pm_known; do
        p=$(pm_path $m) && { typeset -g ${m}_bin=$p; pm_list+=($m) }
    done
    if [[ -n $pm_pref ]]; then
        if (( ${pm_list[(Ie)$pm_pref]} )); then
            pm_list=($pm_pref ${pm_list:#$pm_pref})
        else
            echo "note: the package manager $pm_pref is not installed; ignored"
        fi
    fi
    return 0
}
# run_official SCRIPT: the official Homebrew script as brew.sh gives it, with its own
# prompts (the setup wizard runs the same URL); an empty download must not count as success
run_official() {
    local body
    body=$(curl -fsSL "$brew_url/$1") && [[ -n $body ]] && /bin/bash -c "$body"
}
# find_brew: the path of brew, on the PATH or in its usual homes
find_brew() { pm_path brew }
# The state before this script installs anything. applesauce and Homebrew are offered for
# removal again only when this run installed them; when a check is unsure the tool counts
# as already there. Both had_* are read-only; applesauce_here and brew_here start at 0
# here, whatever the environment holds, and are set only below, after a successful
# install of this run.
had_brew=0
had_applesauce=0
applesauce_here=0
brew_here=0
b0=$(find_brew) && had_brew=1
if command -v applesauce >/dev/null 2>&1 || [[ -e $HOME/.cargo/bin/applesauce ]]; then
    had_applesauce=1
elif [[ -n $b0 ]]; then
    listed=$("$b0" list --formula 2>/dev/null) || had_applesauce=1
    [[ $'\n'$listed$'\n' == *$'\n'applesauce$'\n'* ]] && had_applesauce=1
fi
typeset -r had_brew had_applesauce
# holds_only_applesauce BREW: no cask, no formula besides applesauce and its dependencies
holds_only_applesauce() {
    local formulae casks deps item
    formulae=$("$1" list --formula 2>/dev/null) || return 1
    casks=$("$1" list --cask 2>/dev/null) || return 1
    [[ -z $casks ]] || return 1
    deps=$("$1" deps --installed applesauce 2>/dev/null)
    for item in ${(f)formulae}; do
        [[ $item == applesauce ]] && continue
        print -r -- "$deps" | grep -qxF -- "$item" || return 1
    done
    return 0
}
if [[ -e $dest ]]; then
    echo "$dest already exists: run its setup (Uninstall) or remove it, then install again."
    exit 1
fi
mkdir -p "${dest:h}" || exit 1
# the applesauce route copies uncompressed first and compresses in place: it needs the
# room of the whole folder plus 10 percent; otherwise ditto compresses while it copies
inplace=1
need=$(du -sk "$src" 2>/dev/null | awk '{ print $1 }')
probe="$dest"
while [[ ! -d $probe && $probe != / ]]; do probe="${probe:h}"; done
free=$(df -k "$probe" 2>/dev/null | awk 'NR == 2 { print $4 }')
if [[ $need == <-> && $free == <-> ]] && (( free < need + need / 10 )); then
    inplace=0
    echo "Only $free KiB free for $need KiB: copying with ditto, compressed on the way."
fi
use_sauce=0
if (( inplace )); then
    brew_bin=$(find_brew)
    [[ -n $brew_bin ]] && eval "$("$brew_bin" shellenv)"
    [[ -x $HOME/.cargo/bin/applesauce ]] && path+=("$HOME/.cargo/bin")
    # a tool that was there at the start is used and never touched
    if ! command -v applesauce >/dev/null 2>&1 && (( ! had_applesauce )); then
        if (( ! had_brew )) && [[ -z $brew_bin ]] &&
            ask "Install Homebrew (to get applesauce)?" y; then
            echo "Installing Homebrew with its official installer (it asks for your"
            echo "password and may download the Command Line Tools) ..."
            # brew_here: Homebrew was absent, the installer ran and exited 0, brew now runs
            if run_official install.sh && nb=$(find_brew) &&
                "$nb" --version >/dev/null 2>&1; then
                brew_here=1
            fi
            brew_bin=$(find_brew)
        fi
        if [[ -n $brew_bin ]]; then
            eval "$("$brew_bin" shellenv)"
            if ask "Install applesauce (GPL-3.0, via Homebrew) to compress BAYSOL better?" y
            then
                # applesauce_here: absent at the start, brew install exited 0, it now runs
                if pm_command brew applesauce && "${pm_cmd[@]}" &&
                    applesauce --version >/dev/null 2>&1; then
                    applesauce_here=1
                fi
            fi
        fi
    fi
    command -v applesauce >/dev/null 2>&1 && use_sauce=1
fi
echo "Installing BAYSOL into $dest (stored compressed on disk) ..."
copy_status=1
if (( use_sauce )); then
    levelflag=()
    [[ $codec == zlib ]] && levelflag=(-l 9)
    ditto "$src" "$dest" && applesauce compress -c "$codec" $levelflag "$dest"
    copy_status=$?
    if (( copy_status != 0 )); then
        # a refused option or a failed run of applesauce must not end the install: the
        # plain copy by ditto compresses as well, only a little less
        echo "applesauce failed (status $copy_status);" \
            "storing the copy with ditto --hfsCompression."
        rm -rf "$dest"
        ditto --hfsCompression "$src" "$dest"
        copy_status=$?
    fi
else
    ditto --hfsCompression "$src" "$dest"
    copy_status=$?
fi
if (( copy_status != 0 )); then
    echo "Copying failed (is there enough room on the volume of $dest?); removing the copy."
    rm -rf "$dest"
    exit 1
fi
# the three executables must carry the APFS `compressed` flag
for f in baysol baysol-tui lib/pytools/baysol-pytools; do
    /bin/ls -lO "$dest/$f" | grep -q compressed ||
        echo "note: $f is stored uncompressed (the volume may not support APFS compression)"
done
# Only what this run installed is offered for removal, each tool on its own, applesauce
# first (it needs brew): applesauce with default yes, Homebrew with default no (Enter
# keeps it). A tool that was there before is never mentioned. `--keep` does not matter
# here, it is about the disk image.
sauce_kept=0
if (( applesauce_here )); then
    if ask "Remove applesauce again (this installer installed it)?" y; then
        echo "Removing applesauce with: brew uninstall applesauce"
        "$brew_bin" uninstall applesauce
    else
        sauce_kept=1
        echo "applesauce stays. Remove it later with: brew uninstall applesauce"
    fi
fi
# install_iterm: iTerm2 through the managers of pm_list in order (the preferred one first),
# the next one when a command fails; a command with sudo after the first is shown and
# asked. iterm_via names the manager that installed it.
iterm_via=
install_iterm() {
    local m first=1
    for m in $pm_list; do
        pm_command $m iterm2 || continue
        if (( ! first )); then
            echo "iTerm2 with $m instead: ${pm_cmd[*]}"
            if [[ $pm_cmd[1] == sudo ]]; then
                ask "Run it (sudo asks for your password)?" y || continue
            fi
        fi
        first=0
        "${pm_cmd[@]}" && { iterm_via=$m; return 0 }
        echo "note: iTerm2 was not installed with $m."
    done
    return 1
}
# iTerm2 shows BAYSOL's figures inside the terminal. It comes through the preferred
# package manager (a command with sudo is shown before the question: the password prompt
# is expected) and is never removed again. A failure or a no never fails this install.
sysapps=${BAYSOL_SYSTEM_APPLICATIONS:-/Applications}
if [[ -d $sysapps/iTerm.app || -d $HOME/Applications/iTerm.app ]]; then
    :
elif (( inplace )) && pm_refresh && (( $#pm_list )); then
    for m in $pm_list; do pm_command $m iterm2 && break; done
    echo "iTerm2 is installed with: ${pm_cmd[*]}"
    [[ $pm_cmd[1] == sudo ]] && echo "(sudo asks for your password.)"
    if ask "Install iTerm2 (shows BAYSOL's figures inside the terminal)?" y; then
        install_iterm ||
            echo "note: iTerm2 was not installed; the setup wizard offers it later."
    fi
else
    echo "iTerm2 needs room and Homebrew or MacPorts; the setup wizard offers it later."
fi
if (( brew_here )); then
    prefix=$("$brew_bin" --prefix 2>/dev/null)
    if [[ $iterm_via == brew ]]; then
        echo "Homebrew stays (iTerm2 was installed through it)."
    elif (( sauce_kept )); then
        echo "Homebrew stays (applesauce is installed in it)."
    elif ask "Remove Homebrew again (this installer installed it)?" n; then
        if holds_only_applesauce "$brew_bin"; then
            echo "Removing Homebrew from ${prefix:-its folder} with its uninstaller."
            run_official uninstall.sh
        else
            echo "Homebrew stays: something else is installed in it now."
        fi
    else
        echo "Homebrew stays. Remove it later with the official uninstaller at"
        echo "  $brew_url/uninstall.sh"
    fi
fi
# the copy of a downloaded image carries the quarantine mark: the user chose to install
xattr -dr com.apple.quarantine "$dest" 2>/dev/null
# The image is found from its mount point (the folder of this script): the block of
# `hdiutil info` with a `/dev/diskNsM ... <mount point>` line ending in it names the file
# in its `image-path : <file>` line (either order, spaces allowed). A script that was
# copied out of the image finds none and asks nothing.
mount="${0:A:h}"
img=$(hdiutil info 2>/dev/null | M="$mount" awk '
    function flush() {
        if (hit && p != "" && !done) { print p; done = 1 }
        hit = 0; p = ""
    }
    /^=+[ \t]*$/ { flush(); next }
    /^image-path[ \t]*:/ { p = $0; sub(/^image-path[ \t]*:[ \t]*/, "", p) }
    /^\/dev\// {
        m = ENVIRON["M"]; k = length($0) - length(m)
        if (k > 0 && substr($0, k + 1) == m && substr($0, k, 1) ~ /[ \t]/) hit = 1
    }
    END { flush() }')
# The setup wizard runs as a child of this script; this script goes on when it has exited.
# Its status 0 means the setup was accepted. The image is ejected and its file deleted only
# then (or when --no-setup skipped the wizard), never with --keep. This script runs from the
# image, so the eject is left to a detached job that waits until this process has exited.
rc=0
if (( ! nosetup )); then
    "$dest/BAYSOL.command" setup --installer "$@"
    rc=$?
    (( rc == 0 )) || echo "The setup did not finish (status $rc): image and file stay."
fi
if (( rc == 0 && ! keep )); then
    if [[ -n $img && -e $img ]]; then
        echo "Ejecting the BAYSOL image and deleting $img ..."
        me=$$
        log="$HOME/baysol-install.log"
        ( cd /; while kill -0 $me 2>/dev/null; do sleep 0.2; done
          hdiutil detach "$mount" -force >> "$log" 2>&1
          rm -f "$img" && echo "deleted $img" >> "$log" ||
              echo "could not delete $img: delete it by hand" >> "$log" ) \
              >/dev/null 2>&1 &!
    else
        echo "The disk image file was not found: delete the .dmg by hand."
    fi
fi
exit $rc
"""

"The tools of the package table that the macOS installer installs."
const MACOS_INSTALLER_TOOLS = ["applesauce", "iterm2"]

"""
The installer script of the macOS disk image: [`MACOS_INSTALLER_TEMPLATE`](@ref) filled in.
"""
const MACOS_INSTALLER = replace(MACOS_INSTALLER_TEMPLATE,
    "@MANAGERS@" => Platform.zsh_macos_managers(MACOS_INSTALLER_TOOLS))

"""
    dmg_create_command(archive, bundle) -> Cmd

The command that writes the macOS disk image `archive` from the folder `bundle`
(`<work>/bundle`, which holds `baysol`, so the folder `baysol` is at the top of the volume):
`hdiutil create ... -format ULMO`, an LZMA-compressed image (macOS 10.15 and later).
"""
dmg_create_command(
    archive,
    bundle,
) = `hdiutil create -volname $DMG_VOLUME -srcfolder $bundle -format ULMO -ov $archive`

"""
    dmg_attach_command(archive, mountpoint) -> Cmd

The command that mounts the disk image `archive` read-only at the folder `mountpoint`,
without a Finder window.
"""
dmg_attach_command(
    archive,
    mountpoint,
) = `hdiutil attach -readonly -nobrowse -mountpoint $mountpoint $archive`

"""
    macos_package_tools() -> Vector{String}

The programs the macOS package route needs on the build machine: `hdiutil` writes, mounts
and unmounts the disk image, `ditto` copies the folder out of a mounted image. The route
([`make_archive`](@ref), [`unpack_shipped`](@ref)) is taken only for `os === :macos`.
"""
macos_package_tools() = ["hdiutil", "ditto"]

"""
    dmg_detach_command(mountpoint; force = false) -> Cmd

The command that unmounts the image at `mountpoint` (`-force` when something still holds
it).
"""
dmg_detach_command(mountpoint; force::Bool = false) =
    force ? `hdiutil detach -force $mountpoint` : `hdiutil detach $mountpoint`

"""
The programs the header of the Linux `.run` needs besides `sh`: `tar` unpacks the payload (a
plain tar archive: the image is zstd-compressed already), `tail` skips the header, and
`fuse3` (`Platform.TOOL_PROGRAMS`: `fusermount3`) is what the launcher's `squashfuse`
mounts the image with. A missing one is offered for install.
"""
const RUN_TOOLS = ["tar", "tail", "gzip", "fuse3", "libatomic"]

"The reason the header gives when a tool is missing."
const RUN_NEEDS = "the .run needs tar, tail, gzip, FUSE (fusermount3, libfuse3), libatomic"

"""
    fuse_device_check(device = "/dev/fuse") -> String

The check of the header that the FUSE device is there and writable. No package fixes a
missing device (a container, a kernel without the module), so it stops before any install
is offered. `device` is quoted for the `sh` text.
"""
function fuse_device_check(device::AbstractString = "/dev/fuse")::String
    quoted = "'" * replace(device, "'" => "'\''") * "'"
    return replace(FUSE_DEVICE_TEMPLATE, "@DEVICE@" => quoted)
end

const FUSE_DEVICE_TEMPLATE = raw"""
    if [ ! -e @DEVICE@ ] || [ ! -w @DEVICE@ ]; then
        echo "baysol: /dev/fuse is missing or cannot be written by this user." >&2
        echo "BAYSOL mounts its program through FUSE. A container or a kernel without" >&2
        echo "FUSE cannot run it, and no package installs that: nothing was unpacked." >&2
        return 1
    fi"""

"""
The part of the `.run` header that stops before anything is unpacked on a musl system
(Alpine): the program is a glibc program, and the bundle has no musl build.
"""
const LINUX_LIBC_CHECK = raw"""
if ldd --version 2>&1 | grep -qi musl; then
    echo "BAYSOL needs a glibc system; this one is musl (Alpine). Nothing was unpacked." >&2
    exit 1
fi
"""

"""
The text a Linux `.run` file starts with: a POSIX `sh` script, then the tar archive of the
SquashFS image follows as binary data. `@SKIP@` stands for the byte length of the script
itself ([`linux_run_header`](@ref)); the script ends with `exit`, so `sh` never reads the
payload. It needs `sh` and the programs of [`RUN_TOOLS`](@ref) (`tar`, `tail`, FUSE);
before anything is unpacked the script checks the FUSE device ([`fuse_device_check`](@ref))
and the programs (`Platform.sh_missing_tools`, generated into `@MISSING_TOOLS@`): a missing
one is named with the install command of the package manager of the machine, offered at a
terminal, and the script stops (status 1) when it is still missing. After a successful
unpack it runs
`<dir>/baysol/baysol setup --installer` in the foreground (the setup wizard, in the terminal
the script has), waits for it to exit and removes the file only when it exited with status 0
(setup accepted). `--no-setup` skips the wizard and removes the file at once; `--keep`
never removes it. A failed unpack starts no wizard and keeps the file; so do the statuses
23 (cancelled), 22 (uninstalled), 130, 1, a crash or a signal of the wizard.
"""

const LINUX_RUN_HEADER = raw"""
#!/bin/sh
# BAYSOL self-extracting package: this script, then @PAYLOAD@.
# Usage: sh FILE [--keep] [--no-setup] [DIR]     (needs @NEEDS@)
# Started without a terminal (a file manager) in a graphical session, it opens the
# default terminal ($TERMINAL, xdg-terminal-exec, x-terminal-emulator, gio launch) and
# runs itself there; BAYSOL_IN_TERMINAL stops a second relaunch.
skip=@SKIP@
self=$0
[ -f "$self" ] || { echo "cannot find $self; start it as: sh FILE" >&2; exit 1; }
@LIBC_CHECK@

# a string as a .desktop Exec argument: quoted, with % and the Exec and file escapes
dq() { printf '"%s"' "$(printf '%s' "$1" | sed -e 's/%/%%/g' \
    -e 's/[\\"`$]/\\&/g' -e 's/\\/\\\\/g')"; }

launch() {
    BAYSOL_IN_TERMINAL=1; export BAYSOL_IN_TERMINAL
    if [ -n "$TERMINAL" ] && command -v "$TERMINAL" >/dev/null 2>&1; then
        "$TERMINAL" -e env BAYSOL_RUN_WAIT=1 sh "$self" "$@" && return 0
    fi
    if command -v xdg-terminal-exec >/dev/null 2>&1; then
        xdg-terminal-exec env BAYSOL_RUN_WAIT=1 sh "$self" "$@" && return 0
    fi
    if command -v x-terminal-emulator >/dev/null 2>&1; then
        x-terminal-emulator -e env BAYSOL_RUN_WAIT=1 sh "$self" "$@" && return 0
    fi
    if command -v gio >/dev/null 2>&1 && tmpd=$(mktemp -d); then
        desk=$tmpd/baysol-install.desktop
        exec_line="env BAYSOL_IN_TERMINAL=1 BAYSOL_RUN_WAIT=1 sh $(dq "$self")"
        for a in "$@"; do exec_line="$exec_line $(dq "$a")"; done
        printf '%s\n' '[Desktop Entry]' 'Type=Application' 'Name=BAYSOL install' \
            'Terminal=true' "Exec=$exec_line" > "$desk"
        chmod +x "$desk"
        gio launch "$desk"; st=$?
        rm -rf "$tmpd"
        [ "$st" = 0 ] && return 0
    fi
    return 1
}

if [ ! -t 0 ] && [ ! -t 1 ] && [ -z "$BAYSOL_IN_TERMINAL" ] &&
    { [ -n "$DISPLAY" ] || [ -n "$WAYLAND_DISPLAY" ]; }; then
    case $self in /*) ;; *) self=$PWD/$self ;; esac
    if launch "$@"; then exit 0; fi
    msg="no terminal could be opened for $self; run it in a terminal: sh $self"
    echo "$msg" >> "${HOME:-.}/baysol-install.log"
    echo "$msg" >&2
    exit 1
fi

unpack() {
    keep=0
    nosetup=0
    dir=.
    while [ $# -gt 0 ]; do
        case $1 in
            -h|--help)
                echo "usage: sh $self [--keep] [--no-setup] [DIR]"
                echo "Unpacks the folder baysol into DIR (default: the current folder),"
                echo "then runs the BAYSOL setup; the file removes itself when the setup"
                echo "was accepted. --no-setup skips the setup and removes the file at"
                echo "once; --keep never removes it."
                echo "By hand: tail -c +$((skip+1)) $self | tar @TARX@"
                return 0 ;;
            --keep) keep=1 ;;
            --no-setup) nosetup=1 ;;
            *) dir=$1 ;;
        esac
        shift
    done
@FUSE_DEVICE@
@MISSING_TOOLS@
    mkdir -p -- "$dir" || return 1
    if ! tail -c +$((skip+1)) "$self" | tar @TARXF@ - -C "$dir"; then
        echo "unpacking failed; $self is kept" >&2
        return 1
    fi
    echo "unpacked into $dir/baysol"
    if [ "$nosetup" != 1 ]; then
        "$dir/baysol/baysol" setup --installer; st=$?
        if [ "$st" != 0 ]; then
            echo "the setup did not finish (status $st); $self is kept" >&2
            return "$st"
        fi
    fi
    if [ "$keep" = 1 ]; then
        echo "kept $self"
    elif rm -f -- "$self"; then
        echo "removed $self"
    else
        echo "could not remove $self (its folder is read-only?): delete it by hand" >&2
    fi
    echo "start BAYSOL with: $dir/baysol/baysol"
    return 0
}

unpack "$@"; rc=$?
# relaunched in a terminal by the code above: keep the window until the user has read it
if [ -n "$BAYSOL_RUN_WAIT" ]; then
    printf 'Press Enter to close this window. '; read _; rc=0
fi
exit $rc
"""

"""
    linux_run_header(template = LINUX_RUN_HEADER) -> String

`template` with `@SKIP@` replaced by the decimal byte length of the result (a fixed point:
the number is part of the length; no zero padding, which `sh` would read as octal). The
payload is a plain tar archive of the folder `baysol` (the SquashFS image is compressed
already) with the mount launcher (needs `tar`, `tail` and FUSE). `device` is the FUSE
device the header checks (a test uses a file for it).

# Exceptions
`ToolError` when `template` has no `@SKIP@` or the length does not settle.
"""
function linux_run_header(
    template::AbstractString = LINUX_RUN_HEADER;
    device::AbstractString = "/dev/fuse",
)::String
    need(occursin("@SKIP@", template), "the .run header has no @SKIP@ placeholder")
    template = replace(
        template,
        "@LIBC_CHECK@" => LINUX_LIBC_CHECK,
        "@FUSE_DEVICE@" => fuse_device_check(device),
        "@MISSING_TOOLS@" =>
            Platform.sh_missing_tools(
                RUN_TOOLS;
                leave = "return 1",
                offer = true,
                needs = RUN_NEEDS,
            ),
        "@PAYLOAD@" => "a gzipped tar archive of the SquashFS image and its launcher",
        "@NEEDS@" => "sh, tail, tar, gzip and FUSE",
        "@TARX@" => "-xz",
        "@TARXF@" => "-xzf",
    )
    n = 0
    for _ in 1:10
        text = replace(template, "@SKIP@" => string(n))
        m = ncodeunits(text)
        m == n && return text
        n = m
    end
    need(false, "the length of the .run header does not settle")
end

"""
    write_run(run_file, payload)

Writes the self-extracting `run_file`: [`linux_run_header`](@ref) followed by the bytes of
the tar archive `payload`, mode 755.
"""
function write_run(
    run_file::AbstractString,
    payload::AbstractString;
    device::AbstractString = "/dev/fuse",
)
    header = linux_run_header(; device)
    open(run_file, "w") do io
        write(io, header)
        open(p -> write(io, p), payload)
    end
    chmod(run_file, 0o755)
    return
end

"""
The launcher of the `squashfs` `.run`, installed as `<dir>/baysol/baysol` next to
`baysol.sqsh` (the SquashFS image of the program) and `squashfuse`. The program is not
unpacked: for the length of a run the image is mounted through FUSE (`squashfuse`, no root)
on a folder `m.<pid>` of the user's runtime folder and unmounted at exit (also after a
signal). Before it mounts, it looks for stale mounts of runs that are gone (their process
has ended, or the mount is broken and cannot be read) and unmounts them. The program writes
nothing into its own folder. `BAYSOL_LAUNCHER_DIR` tells the setup wizard where the
launcher lives, so that menu entries and links name it and not the temporary mount.
"""
const LINUX_SQUASH_LAUNCHER = raw"""
#!/bin/sh
# BAYSOL launcher: mounts the SquashFS image of the program for this run, unmounts at exit.
here=$(cd "$(dirname "$0")" && pwd -P) || exit 1
img=$here/baysol.sqsh
fuse=$here/squashfuse
fuse4=$here/squashfuse-fuse4
root=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/baysol-$(id -u)

# unmounts $1: the plain way first, then a lazy detach (something still holds it)
unmount() {
    for flags in "-u" "-u -z"; do
        for tool in fusermount3 fusermount; do
            command -v "$tool" >/dev/null 2>&1 || continue
            # shellcheck disable=SC2086
            "$tool" $flags -- "$1" 2>/dev/null && return 0
        done
    done
    return 1
}

# the mounts of runs that are gone (killed, crashed): the folder m.<pid> of a process that
# ended, or whose mount is broken (it cannot be read: "Transport endpoint is not connected")
clean_stale() {
    [ -d "$root" ] || return 0
    for d in "$root"/m.*; do
        [ -d "$d" ] || continue
        pid=${d##*/m.}
        if kill -0 "$pid" 2>/dev/null && ls "$d" >/dev/null 2>&1; then
            continue
        fi
        unmount "$d"
        rmdir "$d" 2>/dev/null
    done
}

[ -f "$img" ] && [ -x "$fuse" ] || { echo "baysol: $img or $fuse is missing" >&2; exit 1; }
# two builds, one per major version of libfuse3 (.so.3, .so.4): the first that loads
# (a program that cannot run ends with 126 or 127; its usage text with any other status,
# squashfuse's is 254) mounts the image
mounter=
for cand in "$fuse" "$fuse4"; do
    [ -x "$cand" ] || continue
    "$cand" -h >/dev/null 2>&1
    rc=$?
    [ "$rc" -ne 126 ] && [ "$rc" -ne 127 ] && { mounter=$cand; break; }
done
mkdir -p "$root" && chmod 700 "$root" || { echo "baysol: cannot make $root" >&2; exit 1; }
clean_stale
mnt=$root/m.$$
mkdir "$mnt" || { echo "baysol: cannot make $mnt" >&2; exit 1; }

cleanup() {
    trap - EXIT
    n=0
    while [ "$n" -lt 20 ]; do
        unmount "$mnt" && break
        n=$((n + 1))
        sleep 0.1
    done
    rmdir "$mnt" 2>/dev/null
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

if [ -z "$mounter" ] || ! "$mounter" -o ro "$img" "$mnt"; then
    echo "baysol: cannot mount $img (FUSE is needed: install fuse3, fusermount3)" >&2
    exit 1
fi
BAYSOL_LAUNCHER_DIR=$here "$mnt/baysol" "$@"
exit $?
"""

"""
    squashfs_create_command(image, source) -> Cmd

The `mksquashfs` command that writes the SquashFS `image` of the folder `source`: zstd
level 19, 1 MiB blocks, owner root (the files keep their modes), no progress bar.
"""
function squashfs_create_command(image, source)
    flags = ["-comp", "zstd", "-Xcompression-level", "19", "-b", "1M", "-noappend",
        "-all-root", "-quiet", "-no-progress"]
    return `mksquashfs $source $image $flags`
end

"""
    find_squash_tools(; which = Sys.which, env = ENV) -> NamedTuple

The two programs of the `squashfs` `.run`: `mksquashfs` (squashfs-tools) and `squashfuse`
(`BAYSOL_SQUASHFUSE` first: it is shipped in the `.run`, so a static build runs on more
systems), each a path or `nothing`.
"""
function find_squash_tools(; which = Sys.which, env = ENV)
    named = strip(get(env, "BAYSOL_SQUASHFUSE", ""))
    named4 = strip(get(env, "BAYSOL_SQUASHFUSE_FUSE4", ""))
    return (;
        mksquashfs = which("mksquashfs"),
        squashfuse = isempty(named) ? which("squashfuse") :
                     (isfile(named) ? named : nothing),
        squashfuse4 = isfile(named4) ? named4 : nothing,
    )
end

"""
    squash_checks(os = Platform.os(); find = find_squash_tools) -> Vector

The preflight rows `(ok, name, detail)` of the programs of the `squashfs` `.run`
([`find_squash_tools`](@ref)) on `:linux`, none on any other system.
"""
function squash_checks(
    os::Symbol = Platform.os();
    find = find_squash_tools,
    x64::Bool = Platform.isx64(),
)
    os === :linux || return Tuple{Bool,String,String}[]
    t = find()
    fuse4 = hasproperty(t, :squashfuse4) ? t.squashfuse4 : nothing
    return [
        (
            t.mksquashfs !== nothing,
            "program mksquashfs",
            something(t.mksquashfs, "not found (squashfs-tools)"),
        ),
        (t.squashfuse !== nothing, "program squashfuse",
            something(
                t.squashfuse,
                "not found (install squashfuse or set BAYSOL_SQUASHFUSE)",
            )),
        (
            fuse4 !== nothing || !x64,
            "program squashfuse (libfuse3.so.4)",
            something(
                fuse4,
                x64 ?
                "not set (BAYSOL_SQUASHFUSE_FUSE4: the build for distributions " *
                "with libfuse 3.17 or newer)" : "not used on this processor",
            ),
        ),
    ]
end

"""
The oldest glibc the `squashfs` `.run` is built for: [`dynamic_libraries_problems`](@ref)
refuses a squashfuse whose highest `GLIBC_` symbol version is newer. The squashfuse of
`dev/README.md` is built on Ubuntu 20.04 (glibc 2.31). Nothing else in the tree states a
glibc floor (`audit.jl` checks the libraries, not their versions).
"""
const SQUASH_GLIBC_FLOOR = v"2.31"

"""
    squash_library_allowed(name) -> Bool

Whether a squashfuse may need the shared library `name`: the glibc family, the dynamic
loader and libfuse3 (the system's, installed by the guided `fuse3` install).
"""
function squash_library_allowed(name::AbstractString)::Bool
    prefixes = (
        "libc.so.", "libm.so.", "libpthread.so.", "libdl.so.", "ld-linux",
        "libfuse3.so.",
    )
    return any(p -> startswith(name, p), prefixes)
end

"The output of a command as text; an empty text when the command cannot run."
squash_output(cmd::Cmd) =
    try
        read(ignorestatus(cmd), String)
    catch
        ""
    end

"""
    dynamic_libraries_problems(path; run = squash_output) -> Vector{String}

What makes the ELF file `path` need more than the system has: each `DT_NEEDED` library
that [`squash_library_allowed`](@ref) refuses, and the highest `GLIBC_` symbol version
when it is above [`SQUASH_GLIBC_FLOOR`](@ref). `run` takes the commands
`readelf -d` and `readelf -W --version-info` and returns their output. An empty list is
a file that needs only the allowed libraries; a file `readelf` cannot read is a problem.
"""
function dynamic_libraries_problems(path::AbstractString; run = squash_output)
    needed = run(`readelf -d $path`)
    if !occursin("Dynamic section", needed) && !occursin("no dynamic section", needed)
        return ["not an ELF file that readelf can read"]
    end
    versions = run(`readelf -W --version-info $path`)
    problems = String[]
    for m in eachmatch(r"Shared library: \[([^\]]+)\]", needed)
        squash_library_allowed(m.captures[1]) || push!(problems, m.captures[1])
    end
    glibc = [
        VersionNumber(m.captures[1]) for m in eachmatch(r"GLIBC_(\d+(?:\.\d+)+)", versions)
    ]
    if !isempty(glibc) && maximum(glibc) > SQUASH_GLIBC_FLOOR
        push!(problems, "GLIBC_$(maximum(glibc)) (above the floor $SQUASH_GLIBC_FLOOR)")
    end
    return problems
end

"""
The files of `licenses/` in the payload: the notices of the two linked programs, the
notice of what is not in the file, and the sources with the recipe that built it.
"""
const SQUASH_LICENSES = [
    "squashfuse.txt" => raw"""
squashfuse 0.6.5 (BSD-2-Clause), from https://github.com/vasi/squashfuse

The squashfuse distribution as a whole is copyright Dave
Vasilevsky and is subject to the copyright notice reproduced at
the bottom of this file.

The file squashfs_fs.h is copyright Phillip Lougher and, with his permission,
subject to the same license.


Copyright (c) 2012 Dave Vasilevsky <dave@vasilevsky.ca>
                   Phillip Lougher <phillip@squashfs.org.uk>
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:
1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE AUTHOR(S) ``AS IS'' AND ANY EXPRESS OR
IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES
OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.
IN NO EVENT SHALL THE AUTHOR(S) BE LIABLE FOR ANY DIRECT, INDIRECT,
INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
""",
    "zstd.txt" => raw"""
zstd 1.4.4 (libzstd, linked statically), BSD License, from
https://github.com/facebook/zstd
Dual licensed by its authors as BSD-3-Clause or GPL-2.0; BAYSOL takes the BSD licence.

BSD License

For Zstandard software

Copyright (c) 2016-present, Facebook, Inc. All rights reserved.

Redistribution and use in source and binary forms, with or without modification,
are permitted provided that the following conditions are met:

 * Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

 * Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

 * Neither the name Facebook nor the names of its contributors may be used to
   endorse or promote products derived from this software without specific
   prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR
ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
""",
    "NOTICE.txt" => raw"""
The file squashfuse in this folder's parent is squashfuse 0.6.5 with libzstd 1.4.4
linked into it. It is NOT linked with lzo, lz4, xz or zlib: no GPL code is in it.

There are two builds of squashfuse in this folder, one for each major version of libfuse3:
squashfuse (libfuse3.so.3) and squashfuse-fuse4 (libfuse3.so.4, libfuse 3.17 or newer);
the launcher uses the first that loads.

libfuse3 is not in this package. squashfuse loads the libfuse3 that the system
provides (the guided `fuse3` install of BAYSOL puts it there). libfuse3 is licensed
under the GNU LGPL version 2.1; its text is on the system (on Debian and Ubuntu:
/usr/share/doc/libfuse3-3/copyright) and at https://github.com/libfuse/libfuse.
The fusermount3 that unprivileged mounts use is a system program, not in this package.

Whether this dynamic use of libfuse3 meets LGPL-2.1 for this package is to be checked
by the owner.
""",
    "SOURCES.txt" => raw"""
Sources and build of the squashfuse in this package

squashfuse 0.6.5 (BSD-2-Clause)
  source (sha256 9ec44b8ee6309e09bdcdeba422edc745e876db16136acacb74ecc7e7131e5763):
  https://github.com/vasi/squashfuse/releases/download/0.6.5/squashfuse-0.6.5.tar.gz

libzstd 1.4.4 (BSD-3-Clause, or GPL-2.0 at the user's option; BAYSOL takes BSD)
  upstream source (sha256 59ef70ebb757ffe74a7b3fe9c305e2ba3350021a918d168a046c6300aeea9315):
  https://github.com/facebook/zstd/releases/download/v1.4.4/zstd-1.4.4.tar.gz
  the library: Ubuntu 20.04 libzstd-dev 1.4.4+dfsg-3ubuntu0.1 (libzstd.a)

libfuse3: not in this package (the system's, linked dynamically). The file squashfuse is
built against libfuse3.so.3 (Ubuntu 20.04 libfuse3-dev); the file squashfuse-fuse4 against
libfuse3.so.4 from libfuse 3.18.3 (LGPL-2.1, shared library):
  source (sha256 bcd19582c5e30f7fe45dd86a5540e998590aa01903afc7ebcbeea6c8ac5421ee):
  https://github.com/libfuse/libfuse/releases/download/fuse-3.18.3/fuse-3.18.3.tar.gz
  built with: meson setup build --prefix=PREFIX --libdir=lib --buildtype=release
    -Dutils=false -Dexamples=false -Dtests=false -Duseroot=false -Denable-io-uring=false
  then squashfuse as below with PKG_CONFIG_PATH=PREFIX/lib/pkgconfig. Replacing the
  system's libfuse3 by another build of the same version is all that relinking needs.

Build (Ubuntu 20.04.5 amd64 base rootfs, glibc 2.31):
1. Install the packages: build-essential pkg-config libfuse3-dev libzstd-dev.
2. Download squashfuse-0.6.5.tar.gz from the source above and check its sha256.
3. tar xzf squashfuse-0.6.5.tar.gz; cd squashfuse-0.6.5
4. ./configure --without-xz --without-lzo --without-lz4 --without-zlib
     pkgconfig_ZSTD_LIBS=/usr/lib/x86_64-linux-gnu/libzstd.a pkgconfig_ZSTD_CFLAGS=" "
5. make
6. strip --strip-all squashfuse
7. Check: readelf -d squashfuse (NEEDED: libfuse3.so.3 or .so.4, libpthread.so.0, libc.so.6)
   and objdump -T squashfuse (highest GLIBC_ version 2.31 or lower).
""",
]

"""
    stage_squash_payload(bundle, dir; run = rc, tools = find_squash_tools(),
        needed = dynamic_libraries_problems, env = ENV) -> String

Builds the payload folder of the `squashfs` `.run` in `dir`: `dir/baysol/` with the
launcher (`baysol`), `baysol.sqsh` (the image of the folder `bundle/baysol`),
`squashfuse` and `licenses/` ([`SQUASH_LICENSES`](@ref)). The squashfuse must pass
`needed` (a list of problems, empty for a file that needs only the system's allowed
libraries); `BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE=1` in `env` lets a developer use another one.
Returns `dir` (what the tar archive is made from).
"""
function stage_squash_payload(
    bundle,
    dir;
    run = rc,
    tools = find_squash_tools(),
    needed = dynamic_libraries_problems,
    env = ENV,
)
    need(tools.mksquashfs !== nothing, "no mksquashfs found (squashfs-tools)")
    need(
        tools.squashfuse !== nothing,
        "no squashfuse found (install it, or set BAYSOL_SQUASHFUSE to a squashfuse " *
        "built as in dev/README.md)",
    )
    problems = needed(tools.squashfuse)
    need(
        isempty(problems) || get(env, "BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE", "") == "1",
        "the squashfuse needs " * join(problems, ", ") *
        " (set BAYSOL_SQUASHFUSE to a squashfuse built as in dev/README.md)",
    )
    out = mkpath(joinpath(dir, "baysol"))
    image = joinpath(out, "baysol.sqsh")
    need(
        run(squashfs_create_command(image, joinpath(bundle, "baysol"))),
        "mksquashfs did not write the image",
    )
    need(isfile(image), "mksquashfs wrote no image")
    cp(tools.squashfuse, joinpath(out, "squashfuse"); force = true)
    chmod(joinpath(out, "squashfuse"), 0o755)
    fuse4 = hasproperty(tools, :squashfuse4) ? tools.squashfuse4 : nothing
    if fuse4 !== nothing
        problems = needed(fuse4)
        need(
            isempty(problems) || get(env, "BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE", "") == "1",
            "the squashfuse for libfuse3.so.4 needs " * join(problems, ", "),
        )
        cp(fuse4, joinpath(out, "squashfuse-fuse4"); force = true)
        chmod(joinpath(out, "squashfuse-fuse4"), 0o755)
    end
    licenses = mkpath(joinpath(out, "licenses"))
    for (name, text) in SQUASH_LICENSES
        write(joinpath(licenses, name), text)
    end
    launcher = joinpath(out, "baysol")
    write(launcher, LINUX_SQUASH_LAUNCHER)
    chmod(launcher, 0o755)
    return dir
end

"""
The NSIS script of the Windows installer, a template: `@SOURCE@` is the folder `baysol` to
pack, `@OUT@` the installer file, `@VERSION@` the version, `@BS@` a backslash. One file
(no zip); no uninstaller, no registry, no shortcuts (the setup wizard owns those). Default
folder: the folder of the `.exe`, changeable on the directory page or with `/D=`; the
installer makes `baysol` in it. `/S` is silent. After the files are installed, unless `/S`
or `/NOSETUP` (any position), it runs `<dir>aysolaysol.exe setup --installer` with
`ExecWait` (a console program in its own window) and keeps the file unless the exit status
is 0 (setup accepted: 23 cancelled, 22 uninstalled, 130, 1, a crash and a program that
cannot start all keep it). The finish page has no checkbox: the switch is the option. A
successful install then deletes the installer file without asking: a hidden `cmd` retries
`del /F /Q` on it up to 60 times, 1 s apart, until it is gone (a running file cannot be
deleted, so the delete succeeds when the installer has ended; the order comes from the
file lock, the second is only the pace of the retries). `--keep` or `/KEEP` (any position)
never deletes. A failure, also a `/D=` folder NSIS would silently replace by the default
one, exits with status 2 and keeps the file. BAYSOL needs an NTFS volume (`compact.exe`
compresses the files in place): the directory page does not accept a folder on another
volume (its Next explains why), and a silent install into one exits with status 3 before
anything is written. A folder that already holds `baysol` is never installed into: the
directory page does not accept it (its Next explains why), and a silent install into one
exits with status 4 before anything is written or deleted, so the earlier install is left
alone (uninstall it with its setup wizard first). A `compact.exe` that cannot run or fails
also exits with status 3,
after the folder `baysol` that this run made is removed; the installer file is kept.
Compression is a hard requirement: BAYSOL is never left installed uncompressed.
"""
const NSIS_TEMPLATE = raw"""
Unicode true
ManifestDPIAware true
RequestExecutionLevel user
SetCompressor /SOLID lzma
SetCompressorDictSize 64
Name "BAYSOL @VERSION@"
Caption "BAYSOL @VERSION@ setup"
OutFile "@OUT@"
InstallDir "$LOCALAPPDATA@BS@Programs"
AllowRootDirInstall true
ShowInstDetails show
BrandingText " "
!define DIR_TEXT_1 "BAYSOL needs an NTFS drive."
!define DIR_TEXT_2 "Creates the folder baysol, runs the setup, then deletes this file."
DirText "${DIR_TEXT_1}$\n${DIR_TEXT_2}"

!include "LogicLib.nsh"
!include "WordFunc.nsh"
!include "FileFunc.nsh"
!insertmacro GetParameters
!insertmacro WordFind

Page directory
Page instfiles

Var Keep
Var NoSetup
Var Delete
Var Made

Function .onInit
  ${GetParameters} $0
  StrCpy $Keep 0
  StrCpy $NoSetup 0
  StrCpy $Delete 1
  ClearErrors
  ${WordFind} $0 " " "#" $2
  ${If} ${Errors}
    StrCpy $2 1
  ${EndIf}
  StrCpy $3 1
  ${While} $3 <= $2
    ${WordFind} $0 " " "+$3" $4
    ${If} $4 == "--keep"
    ${OrIf} $4 == "/KEEP"
      StrCpy $Keep 1
    ${EndIf}
    ${If} $4 == "/NOSETUP"
      StrCpy $NoSetup 1
    ${EndIf}
    IntOp $3 $3 + 1
  ${EndWhile}
  ; NSIS drops a /D= folder it cannot use and takes the default: refuse instead
  System::Call 'kernel32::GetCommandLineW()w.r6'
  ClearErrors
  ${WordFind} $6 "/D=" "E+1}" $7
  ${IfNot} ${Errors}
    StrCpy $8 $7 1 -1
    ${While} $8 == " "
      StrCpy $7 $7 -1
      StrCpy $8 $7 1 -1
    ${EndWhile}
    ${If} $8 == "@BS@"
      StrCpy $7 $7 -1
    ${EndIf}
    StrCpy $8 $INSTDIR 1 -1
    ${If} $8 == "@BS@"
      StrCpy $9 $INSTDIR -1
    ${Else}
      StrCpy $9 $INSTDIR
    ${EndIf}
    ${If} $7 != $9
      SetErrorLevel 2
      IfSilent +2
      MessageBox MB_OK|MB_ICONSTOP "Cannot use the folder $7"
      Abort
    ${EndIf}
  ${EndIf}
  ; a silent install into a folder that is not on NTFS stops here, before anything is made
  ${If} ${Silent}
    StrCpy $0 $INSTDIR
    Call VolumeFs
    ${If} $1 != "NTFS"
      SetErrorLevel 3
      Abort
    ${EndIf}
  ${EndIf}
  ; a silent install into a folder that already holds baysol stops here too: the earlier
  ; install is left alone, nothing is written or deleted
  ${If} ${Silent}
    ${If} ${FileExists} "$INSTDIR@BS@baysol"
      SetErrorLevel 4
      Abort
    ${EndIf}
  ${EndIf}
FunctionEnd

; The folder chosen on the directory page must be on an NTFS volume (compact.exe) and must
; not hold an earlier install of BAYSOL
Function .onVerifyInstDir
  StrCpy $0 $INSTDIR
  Call VolumeFs
  ${If} $1 != "NTFS"
    MessageBox MB_OK|MB_ICONSTOP "BAYSOL needs NTFS: $INSTDIR is on $1, not NTFS."
    Abort
  ${EndIf}
  ${If} ${FileExists} "$INSTDIR@BS@baysol"
    StrCpy $0 "BAYSOL is already installed in $INSTDIR.$\r$\n"
    StrCpy $0 "$0Uninstall it with its setup wizard or choose another folder."
    MessageBox MB_OK|MB_ICONSTOP $0
    Abort
  ${EndIf}
FunctionEnd

; VolumeFs: $0 in, a folder (it may not exist yet); $1 out, the file system of its volume,
; "unknown" when Windows cannot tell
!define VOL_ROOT_ARGS "w r0, w .r2, i 1024"
!define VOL_INFO_ARGS "w r2, i 0, i 0, i 0, i 0, i 0, w .r4, i 1024"
Function VolumeFs
  StrCpy $1 "unknown"
  System::Call 'kernel32::GetVolumePathNameW(${VOL_ROOT_ARGS}) i .r3'
  ${If} $3 <> 0
    System::Call 'kernel32::GetVolumeInformationW(${VOL_INFO_ARGS}) i .r3'
    ${If} $3 <> 0
      StrCpy $1 $4
    ${EndIf}
  ${EndIf}
FunctionEnd

Section
  ClearErrors
  ${IfNot} ${FileExists} "$INSTDIR@BS@baysol"
    StrCpy $Made 1
  ${EndIf}
  CreateDirectory "$INSTDIR@BS@baysol"
  ${If} ${Errors}
  ${OrIfNot} ${FileExists} "$INSTDIR@BS@baysol@BS@*.*"
    SetErrorLevel 2
    Abort
  ${EndIf}
  SetOutPath "$INSTDIR@BS@baysol"
  SetOverwrite on
  ClearErrors
  File /r "@SOURCE@@BS@*.*"
  ${If} ${Errors}
    SetErrorLevel 2
    Abort
  ${EndIf}
@COMPRESS@  ${IfNot} ${Silent}
  ${AndIf} $NoSetup = 0
    DetailPrint "Starting the BAYSOL setup"
    ExecWait '"$INSTDIR@BS@baysol@BS@bin@BS@baysol.exe" setup --installer' $5
    ${If} $5 != "0"
      StrCpy $Delete 0
      DetailPrint "The setup did not finish ($5): this file is kept"
    ${EndIf}
  ${EndIf}
SectionEnd

Function .onInstSuccess
  ${If} $Keep = 0
  ${AndIf} $Delete = 1
    SetOutPath "$WINDIR"
    StrCpy $0 'for /L %i in (1,1,60) do if exist "$EXEPATH"'
    StrCpy $1 ' (del /F /Q "$EXEPATH" 2>nul & ping -n 2 127.0.0.1 >nul)'
    StrCpy $0 '/S /C "$0$1"'
    ExecShell "" "$SYSDIR@BS@cmd.exe" $0 SW_HIDE
  ${EndIf}
FunctionEnd
"""

"""
    installer_checks(os = Platform.os(); find = find_makensis) -> Vector

The preflight rows `(ok, name, detail)` of the Windows installer's tools
([`windows_installer_tools`](@ref)): `program makensis` on `:windows`, no row on any other
system.
"""
function installer_checks(os::Symbol = Platform.os(); find = find_makensis)
    os === :windows || return Tuple{Bool,String,String}[]
    found = find()
    return [(found !== nothing, "program makensis", something(found, "not found"))]
end

"""
The NSIS lines of the installer, after the files are installed: `compact.exe`
(part of Windows) compresses the installed folder in place with the transparent NTFS
compression of executables (LZX, the most compact; Windows decompresses what is read, once
per read, with no unpack at the start of the program). A `compact.exe` that cannot run or
exits with a status other than 0 fails the install: the reason is printed (and shown,
unless silent), the folder `baysol` this run made is removed, the status is 3 and the
installer file is kept. Nothing is left installed uncompressed.
"""
const NSIS_COMPRESS = raw"""
  DetailPrint "Compressing the installed files (NTFS, LZX)"
  nsExec::ExecToLog '"$SYSDIR@BS@compact.exe" /C /EXE:LZX /S:"$INSTDIR@BS@baysol" /I /Q'
  Pop $R0
  ${If} $R0 != "0"
    DetailPrint "compact.exe failed ($R0): BAYSOL is not installed, the installer is kept"
    ${IfNot} ${Silent}
      MessageBox MB_OK|MB_ICONSTOP "compact.exe failed (status $R0).$\nNot installed."
    ${EndIf}
    ${If} $Made = 1
      SetOutPath "$INSTDIR"
      RMDir /r "$INSTDIR@BS@baysol"
    ${EndIf}
    SetErrorLevel 3
    Abort
  ${EndIf}
"""

"""
    nsis_script(source, out; version = "") -> String

The NSIS script ([`NSIS_TEMPLATE`](@ref)) that packs the folder `source` into the
installer `out`; the installer compresses the installed files ([`NSIS_COMPRESS`](@ref)).
"""
function nsis_script(
    source,
    out;
    version::AbstractString = "",
)::String
    s = replace(NSIS_TEMPLATE, "@COMPRESS@" => NSIS_COMPRESS)
    s = replace(s, "@SOURCE@" => rstrip(String(source), ['/', '\\']))
    s = replace(s, "@OUT@" => String(out), "@VERSION@" => String(version))
    return replace(s, "@BS@" => "\\")
end

"The command that compiles the NSIS `script` (quiet: errors and warnings only)."
nsis_create_command(makensis, script) = `$makensis -V2 $script`

"""
    windows_installer_tools() -> Vector{String}

The programs the Windows installer is built with, by name (the list is the same on every
system; only a Windows build needs them).
"""
windows_installer_tools() = ["makensis"]

"""
    nsis_run_command(exe, dest; keep = true, nosetup = true, cwd = pwd()) -> Cmd

The installer `exe` started silently into the folder `dest` from the folder `cwd`:
`exe /S [--keep] [/NOSETUP] /D=dest`. The command line is verbatim (NSIS wants `/D=`
last and unquoted, spaces in `dest` included).
"""
function nsis_run_command(exe, dest; keep::Bool = true, nosetup::Bool = true, cwd = pwd())
    args = String[exe, "/S"]
    keep && push!(args, "--keep")
    nosetup && push!(args, "/NOSETUP")
    push!(args, "/D=" * dest)
    return Cmd(Cmd(args); windows_verbatim = true, dir = cwd)
end

"""
    tree_sizes(root) -> Dict{String,Int}

Every file below `root` as a path relative to it (with `/`) and its size in bytes.
"""
function tree_sizes(root::AbstractString)::Dict{String,Int}
    d = Dict{String,Int}()
    isdir(root) || return d
    for (dir, _, files) in walkdir(root), f in files
        p = joinpath(dir, f)
        d[replace(relpath(p, root), '\\' => '/')] = filesize(p)
    end
    return d
end

"""
    nsis_smoke(exe, bundle; timeout = 900, wait_gone = 30, run = smoke_run)
        -> (ok, message)

Runs copies of the finished installer `exe` silently from another working directory into
folders with spaces in their names. The first copy (`/S /D=...`) must unpack a folder
`baysol` with the same files and sizes as `bundle` and then be gone within `wait_gone`
seconds; the second (`/S --keep /D=...`) must unpack the same and stay. The original `exe`
is never run.

# Returns
`ok` and a text that says what failed (or what was seen).

# Exceptions
None: a failure is `ok = false`.
"""
function nsis_smoke(
    exe,
    bundle;
    timeout::Real = 900,
    wait_gone::Real = 30,
    run = smoke_run,
)
    want = tree_sizes(bundle)
    mktempdir(dirname(abspath(exe))) do scratch
        cwd = mkpath(joinpath(scratch, "other cwd"))
        for keep in (false, true)
            tag = keep ? "keep" : "delete"
            inst = joinpath(scratch, "setup copy $tag.exe")
            dest = joinpath(scratch, "dest folder $tag")
            cp(exe, inst)
            ok, out, code = run(nsis_run_command(inst, dest; keep, cwd); timeout)
            ok || return (false, "the installer ended with status $code: $out")
            got = tree_sizes(joinpath(dest, "baysol"))
            if got != want
                miss = length(setdiff(keys(want), keys(got)))
                return (
                    false,
                    "the installed folder differs: $miss files missing " *
                    "or sizes differ ($(length(got)) of $(length(want)))",
                )
            end
            t0 = time()
            while !keep && isfile(inst) && time() - t0 < wait_gone
                sleep(0.25)
            end
            keep && sleep(min(wait_gone, 6))   # long enough for a delete to show
            if keep != isfile(inst)
                return (
                    false,
                    keep ? "the installer deleted itself despite --keep" :
                    "the installer did not delete itself in $wait_gone s",
                )
            end
        end
        return (
            true,
            "installed the same $(length(want)) files, deleted itself, " *
            "kept itself with --keep",
        )
    end
end

"""
    make_archive(work, archive; os = this_os(), run = rc,
        makensis = find_makensis, smoke = nsis_smoke, squash_tools = find_squash_tools)

Packs `<work>/bundle/baysol` into `archive`, the folder `baysol` at its top. Linux: a
self-extracting `.run` (an `sh` header, [`LINUX_RUN_HEADER`](@ref), then a tar archive of
a SquashFS image, `squashfuse` and the launcher, see [`stage_squash_payload`](@ref) and
[`LINUX_SQUASH_LAUNCHER`](@ref)). Windows: an NSIS installer `.exe`
([`nsis_script`](@ref); the installer compresses the installed files with `compact.exe`)
compiled by the `makensis` that `makensis()` finds, see [`find_makensis`](@ref)): it
deletes itself after a successful install, `--keep` leaves it; `smoke(archive, folder)`
runs copies of it, see [`nsis_smoke`](@ref). macOS: an LZMA-compressed disk image
written by `hdiutil` ([`dmg_create_command`](@ref)); the image shrinks the download
only, the user copies the folder out and it is an ordinary folder.

# Returns
`nothing`.

# Exceptions
`ToolError` when a tool is missing (no `makensis` on Windows), fails, fails its smoke
test or writes no file.
"""
function make_archive(
    work,
    archive;
    os::Symbol = this_os(),
    run = rc,
    makensis = find_makensis,
    smoke = nsis_smoke,
    squash_tools = find_squash_tools,
)
    bundle = joinpath(work, "bundle")
    need(isdir(bundle), "no folder $bundle (run the stage bundle first)")
    if os === :macos
        ARCHIVER[] = "hdiutil (ULMO)"
        installer = joinpath(bundle, MACOS_INSTALLER_NAME)
        write(installer, MACOS_INSTALLER)
        chmod(installer, 0o755)
        need(run(dmg_create_command(archive, bundle)), "hdiutil did not write the image")
    elseif os === :windows
        compiler = makensis()
        need(
            compiler !== nothing,
            "no makensis found (winget install NSIS.NSIS, or set BAYSOL_MAKENSIS to the " *
            "makensis.exe of a portable NSIS)",
        )
        ARCHIVER[] = "NSIS (solid LZMA) $compiler"
        folder = joinpath(bundle, "baysol")
        version = something(match(r"^baysol-(.+)-windows-", basename(archive)), [""])[1]
        script = joinpath(work, "installer.nsi")
        rm(archive; force = true)
        write(script, nsis_script(abspath(folder), abspath(archive); version))
        need(
            run(nsis_create_command(compiler, script)),
            "makensis did not write the installer",
        )
        need(isfile(archive), "the installer was not written")
        ok, why = smoke(archive, folder)
        need(ok, "the installer fails its test: $why")
    else
        ARCHIVER[] = "SquashFS (zstd) and squashfuse in a self-extracting .run"
        payload = archive * ".payload"
        stage = joinpath(work, "squash-payload")
        rm(stage; recursive = true, force = true)
        try
            stage_squash_payload(bundle, stage; run, tools = squash_tools())
            need(
                run(`tar -cf $payload --use-compress-program="gzip -1" -C $stage baysol`),
                "tar did not write the archive",
            )
            need(isfile(payload), "tar wrote no archive")
            write_run(archive, payload)
        finally
            rm(payload; force = true)
            rm(stage; recursive = true, force = true)
        end
    end
    need(isfile(archive), "the archive was not written")
    return
end

"""
    smoke_run(cmd; timeout = 60) -> (ok, output, code)

Runs `cmd` and waits at most `timeout` seconds; it is killed after that.

# Returns
`ok` is true when it exited with status 0 in time; `output` is its stdout and stderr (a
timeout adds a line saying so); `code` is the exit status, `128 + signal` for a process a
signal ended (a trap is 133), and `-1` for one that did not start or timed out.

# Exceptions
None: a program that cannot start is `ok = false` with the error as `output`.
"""
function smoke_run(cmd::Cmd; timeout::Real = 60)
    file = tempname()
    try
        proc = try
            spawn_active(ignorestatus(cmd); io = file)
        catch e
            return (false, "cannot start: " * sprint(showerror, e), -1)
        end
        t0 = time()
        while process_running(proc) && time() - t0 < timeout
            sleep(0.05)
        end
        timed_out = process_running(proc)
        timed_out && kill(proc)
        wait(proc)
        text = read(file, String)
        timed_out && return (false, text * "\nno answer within $timeout s", -1)
        code = proc.termsignal != 0 ? 128 + proc.termsignal : proc.exitcode
        return (success(proc), text, code)
    finally
        rm(file; force = true)
    end
end

"""
    fresh_user(cmd, home) -> Cmd

`cmd` as a user who never built BAYSOL runs it: no `JULIA_DEPOT_PATH` and `home` (an empty
folder) as the home folder, so Julia finds no depot with artifacts. A bundle that needs
a depot of the build machine (an artifact folder it asks for at startup) fails here, not
only on the machine of a user.
"""
fresh_user(cmd::Cmd, home::AbstractString) =
    addenv(cmd, "JULIA_DEPOT_PATH" => nothing, "HOME" => home, "USERPROFILE" => home)

"""
    smoke_test(bundle; timeout = 60) -> Bool

Starts the built `baysol` of the bundle folder with `version` (the lightest entry that
proves the executable, its runtime libraries and its launcher code load) and checks that
it answers a `v<version>` line.

# Returns
True when it did.

# Exceptions
A `ToolError` naming the program and what it printed when it cannot start, fails or does
not answer in time.
"""
function smoke_test(bundle::AbstractString; timeout::Real = 60)::Bool
    program = Platform.program(bundle)
    need(isfile(program), "the built program is missing: $program")
    ok, text = mktempdir() do home
        smoke_run(fresh_user(`$program version`, home); timeout)
    end
    need(
        ok && occursin(r"v\d", text),
        "the built baysol does not start (`$program version`): $(strip(text))",
    )
    println(text)
    return true
end

"""
    tui_help_ok(text) -> Bool

Whether `text` is what `baysol-tui --help` prints: the `BAYSOL v<version>` title line and
the `Usage:` heading (`tui/src/core/cli-help.ts`).
"""
tui_help_ok(text::AbstractString)::Bool =
    occursin(r"BAYSOL v\d", text) && occursin("Usage:", text)

"""
    smoke_tui(bundle; timeout = 60, run = smoke_run) -> Bool

Starts the built `baysol-tui` of the bundle folder with `--help`, which prints without a
terminal: it proves the Node single executable (its injected blob, a stripped file) starts,
which `baysol version` does not.

# Returns
True when it printed the help text.

# Exceptions
A `ToolError` naming the program and what it printed when it is missing, cannot start,
fails or prints something else.
"""
function smoke_tui(bundle::AbstractString; timeout::Real = 60, run = smoke_run)::Bool
    program = joinpath(bundle, exe("baysol-tui"))
    need(isfile(program), "the built interface is missing: $program")
    ok, text = run(`$program --help`; timeout)
    need(
        ok && tui_help_ok(text),
        "the built baysol-tui does not start (`$program --help`): $(strip(text))",
    )
    return true
end

# --- the shipped archive: unpacked and started like a user does it

"""
    unpack_shipped(archive, work; os = this_os(), run = rc) -> String

Unpacks the finished `archive` into a fresh `<work>/shipped` and returns the folder `baysol`
in it: on Linux the `.run` file is copied into `<work>/shipped-run` and started with `sh`
(it must exit 0, remove its copy and write `baysol`; a second copy with `--keep` must stay),
7-Zip on Windows (it opens the self-extracting `.exe` without
running it). On macOS the disk image is mounted read-only at `<work>/shipped-mount`, the
folder `baysol` is copied out with `ditto` (what a user does by dragging it) and the image
is unmounted again (forced when it must be), also after a failure. The files of the result
are new files, as the user's are; a check of the bundle folder in place is not the same (on
Windows the system refused to start files that Julia had just written into the bundle, with
"Access is denied", while the same bytes in an unpacked copy ran).

# Returns
The path of the unpacked `baysol` folder.

# Exceptions
`ToolError` when the unpacking fails or the archive holds no program.
"""
function unpack_shipped(
    archive::AbstractString,
    work::AbstractString;
    os::Symbol = this_os(),
    run = rc,
)::String
    dir = joinpath(work, "shipped")
    rm(dir; recursive = true, force = true)
    mkpath(dir)
    out = joinpath(dir, "baysol")
    if os === :macos
        mount = joinpath(work, "shipped-mount")
        rm(mount; recursive = true, force = true)
        mkpath(mount)
        need(run(dmg_attach_command(archive, mount)), "mounting the disk image failed")
        try
            need(
                run(`ditto $(joinpath(mount, "baysol")) $out`),
                "copying the folder out of the disk image failed",
            )
        finally
            run(dmg_detach_command(mount)) || run(dmg_detach_command(mount; force = true))
            rm(mount; recursive = true, force = true)
        end
    elseif os === :windows
        # the installer itself, silently, keeping the shipped file
        need(
            run(nsis_run_command(archive, dir; keep = true)),
            "the installer failed",
        )
    else
        scratch = joinpath(work, "shipped-run")
        rm(scratch; recursive = true, force = true)
        mkpath(scratch)
        copy = joinpath(scratch, basename(archive))
        cp(archive, copy)
        # the guard variable: the build must never open a terminal window
        # (`env`, not addenv: `rc` runs only the words of the command)
        need(
            run(`env BAYSOL_IN_TERMINAL=1 sh $copy --no-setup $dir`),
            "unpacking the .run file failed",
        )
        need(!ispath(copy), "the .run file did not remove itself after unpacking")
        kept = joinpath(scratch, "keep-" * basename(archive))
        cp(archive, kept)
        keep_dest = joinpath(scratch, "keep-dest")
        need(
            run(`env BAYSOL_IN_TERMINAL=1 sh $kept --keep --no-setup $keep_dest`),
            "unpacking the .run file with --keep failed",
        )
        need(isfile(kept), "the .run file did not stay with --keep")
        rm(scratch; recursive = true, force = true)
        # the program is the mounted image (read-only, as for a user: it must run
        # without writing into its own folder); the launcher is smoked on its own
        mount = joinpath(work, "shipped-mount")
        rm(mount; recursive = true, force = true)
        mkpath(mount)
        fuse, image = joinpath(out, "squashfuse"), joinpath(out, "baysol.sqsh")
        # the FUSE daemon must outlive this step: `rc` starts it in the cgroup of the
        # step, which is stopped when the step ends, and the mount was gone for the
        # smoke steps (`release_shipped` unmounts it at the end)
        mounter = run === rc ? unaccounted : run
        need(
            mounter(`$fuse -o ro $image $mount`),
            "mounting the SquashFS image failed (FUSE is needed)",
        )
        out = mount
    end
    need(isfile(Platform.program(out, os)), "the archive has no baysol program")
    return out
end

"""
    release_shipped(shipped; os = this_os(), run = rc)

Unmounts the SquashFS image `unpack_shipped` mounted on Linux and removes the mount folder
(nothing on macOS and Windows, where `shipped` is an ordinary folder).
"""
function release_shipped(shipped::AbstractString; os::Symbol = this_os(), run = rc)
    os === :linux || return nothing
    for tool in ("fusermount3", "fusermount"), flags in (["-u"], ["-u", "-z"])
        Platform.which(tool) === nothing && continue
        run(`$tool $flags -- $shipped`) && break
    end
    rm(shipped; recursive = true, force = true)
    return nothing
end

"""
    smoke_launcher(dir, work; run = smoke_run) -> Bool

Tests the launcher of the `squashfs` `.run` as a user runs it: `dir/baysol/baysol version`
prints the version and leaves no mount behind, a stale mount folder of a process that is
gone is removed on the next start, and the folder of the program holds no new file after a
run. `dir` is the folder the `.run` unpacked into (`<work>/shipped`).
"""
function smoke_launcher(dir::AbstractString, work::AbstractString; run = smoke_run)::Bool
    launcher = joinpath(dir, "baysol", "baysol")
    runtime = mkpath(joinpath(work, "launcher-runtime"))
    root =
        joinpath(runtime, "baysol-$(Sys.isunix() ? read(`id -u`, String) |> strip : "0")")
    stale = joinpath(root, "m.99999999")
    mkpath(stale)
    before = sort(readdir(joinpath(dir, "baysol")))
    cmd = addenv(`$launcher version`, "XDG_RUNTIME_DIR" => runtime)
    ok, out, code = run(cmd; timeout = 120)
    ok || (
        note("  launcher: baysol version failed ($code): $out"; terminal = true);
        return false
    )
    left = filter(startswith("m."), readdir(root))
    isempty(left) || (
        note("  launcher: mounts left behind: $(join(left, ", "))"; terminal = true);
        return false
    )
    sort(readdir(joinpath(dir, "baysol"))) == before ||
        (
            note("  launcher: the program folder changed during the run"; terminal = true);
            return false
        )
    note("  launcher: ok ($(strip(out)))")
    rm(runtime; recursive = true, force = true)
    return true
end

# --- smoke fits: real runs of the finished bundle

"The settings every fast smoke case starts from: 100 warm-up draws, 300 in all, no retries."
const SMOKE_FAST = ["--n-adapt", "100", "--n-samples", "300", "--ladder", "off"]

"""
The fits the smoke test runs from the finished bundle (`smoke_fits`): `(name, id, buffer,
flags)`. `id` is the `WORKLOAD` project the case starts from, `buffer` is `nothing` (its
own buffer), `("recipe", NAME)` (a recipe of `test/fixtures/buffer/recipes.json`, the
templates of the interface's buffer screen) or `("custom",)` (the custom solutes of
[`smoke_custom_rows`](@ref)); `flags` go to `baysol run`. They are small (few draws) and
aim at code the traced fits may not reach, since the IR of the compiled code is stripped
and a specialization that is missing from the image can then fail instead of compiling.
"""
const SMOKE_CASES = [
    (name = "protein", id = "SASDMJ9", buffer = nothing,
        flags = SMOKE_FAST),
    (name = "dna", id = "SASDAN8", buffer = nothing,
        flags = SMOKE_FAST),
    (name = "protein-dna", id = "SASDAH5", buffer = nothing,
        flags = SMOKE_FAST),
    (name = "recipe-sec", id = "SASDMJ9", buffer = ("recipe", "SEC buffer"),
        flags = SMOKE_FAST),
    (name = "recipe-everything", id = "SASDMJ9", buffer = ("recipe", "Everything"),
        flags = SMOKE_FAST),
    (name = "recipe-customs", id = "SASDAN8", buffer = ("recipe", "Customs"),
        flags = SMOKE_FAST),
    (name = "custom-solutes", id = "SASDAH5", buffer = ("custom",),
        flags = SMOKE_FAST),
    (name = "sigma-1", id = "SASDMJ9", buffer = nothing,
        flags = vcat(SMOKE_FAST, ["--sigma", "1"])),
    (name = "sigma-3-seed-fresh", id = "SASDMJ9", buffer = nothing,
        flags = vcat(SMOKE_FAST, ["--sigma", "3", "--rngSeed", "null"])),
    (name = "chains-thickness", id = "SASDAN8", buffer = nothing,
        flags = vcat(SMOKE_FAST, ["--nChains", "2", "--thickness", "3.2"])),
    (name = "retry-ladder", id = "SASDMJ9", buffer = nothing,
        flags = ["--n-adapt", "30", "--n-samples", "60"]),
    (name = "plots-tex-sizes", id = "SASDMJ9", buffer = nothing,
        flags = vcat(SMOKE_FAST, ["--tex", "true"])),
]

"What in the output of a run means the code failed (not a fit that missed its gates)."
const SMOKE_CRASH = Regex(
    "MethodError|UndefVarError|LoadError|BoundsError|StackOverflow|world age|" *
    "no method matching|could not compile|Internal error|unsupported dynamic|TypeError|" *
    "MissingCodeError|fatal: error thrown|no exception handler",
)

"""
    smoke_custom_rows() -> Vector{Dict{String,Any}}

The solute rows of the `custom` smoke case: a custom non-biological solute with and
without a volume uncertainty and a custom polymer of one and of two units, as the buffer
file of a project holds them (`kind` `custom-nonbio` and `custom-polymer`).

# Returns
The rows, ready to be the `solutes` of a `buffer.json`.

# Exceptions
None.
"""
function smoke_custom_rows()::Vector{Dict{String,Any}}
    unit(label, formula, z, slope) = Dict{String,Any}(
        "label" => label, "formula" => formula, "z" => z, "slope" => slope,
        "sigma" => nothing)
    return [
        Dict{String,Any}("kind" => "custom-nonbio", "name" => "NACET",
            "custom" => "N-acetylcysteine ethyl ester", "z" => 102, "pmv" => 118.4,
            "sigmaPmv" => 4, "mM" => 5, "sigmaMm" => 0.1),
        Dict{String,Any}("kind" => "custom-nonbio", "name" => "ammonium nitrate",
            "custom" => "ammonium nitrate", "z" => 32, "pmv" => 46.7,
            "sigmaPmv" => nothing, "mM" => 10, "sigmaMm" => 0.2),
        Dict{String,Any}("kind" => "custom-polymer", "name" => "one-unit chain",
            "custom" => "chain-1", "units" => [unit("A", "C2H4O", 24, 36.73)],
            "zEnds" => 10, "pmvEnds" => 19.24, "sigmaEnds" => nothing,
            "counts" => [22], "mM" => 0.01, "sigmaMm" => 0.0001),
        Dict{String,Any}("kind" => "custom-polymer", "name" => "two-unit chain",
            "custom" => "chain-2",
            "units" => [unit("A", "C2H4O", 10, 1.0), unit("B", "C3H6O", 18, 2.0)],
            "zEnds" => 10, "pmvEnds" => 19.24, "sigmaEnds" => nothing,
            "counts" => [10, 5], "mM" => 0.01, "sigmaMm" => 0.0001),
    ]
end

"""
    smoke_buffer(project, kind, recipes) -> Nothing

Rewrites `<project>/buffer.json` for a smoke case: `kind` is `("recipe", NAME)` (the
solutes of that recipe in `recipes`, the parsed `recipes.json`) or `("custom",)`
(`smoke_custom_rows`). The pH and its uncertainty of the file stay.

# Returns
`nothing`.

# Exceptions
A `ToolError` when the recipe is not in `recipes` or the project has no buffer file.
"""
function smoke_buffer(project, kind, recipes)
    file = joinpath(project, "buffer.json")
    need(isfile(file), "smoke: $project has no buffer.json")
    buffer = Dict{String,Any}(
        string(k) => v for (k, v) in JSON3.read(read(file, String))
    )
    if kind[1] == "recipe"
        hit = filter(r -> r.name == kind[2], collect(recipes.recipes))
        need(length(hit) == 1, "smoke: no recipe named $(kind[2])")
        buffer["solutes"] = JSON3.read(JSON3.write(only(hit).solutes), Vector{Any})
    else
        buffer["solutes"] = smoke_custom_rows()
    end
    write(file, JSON3.write(buffer))
    return nothing
end

"""
    smoke_fits(bundle, work; timeout = 3600) -> Bool

Runs every case of [`SMOKE_CASES`](@ref) with the built `baysol` of `bundle` (`baysol run
PROJECT --temperature 20 --run-dir ...` on a copy of the project, under `<work>/smoke`)
and checks that none of them shows a crash signature ([`SMOKE_CRASH`](@ref)) and that each
wrote a workbook. A fit that misses its gates is not a failure here; the code failing is.
The stripped image has no IR to compile from, so this is the check that it still works.

# Returns
True when all cases passed.

# Exceptions
A `ToolError` listing the failed cases (after all of them ran) with the end of their output.
"""
function smoke_fits(bundle::AbstractString, work::AbstractString; timeout::Real = 3600)
    program = Platform.program(bundle)
    need(isfile(program), "the built program is missing: $program")
    projects = workload_folder(work, nothing)
    recipes = JSON3.read(
        read(joinpath(Common.root(), "test", "fixtures", "buffer", "recipes.json"), String),
    )
    dir = mkpath(joinpath(work, "smoke"))
    failed = String[]
    for c in SMOKE_CASES
        project = joinpath(dir, c.name)
        rm(project; recursive = true, force = true)
        cp(joinpath(projects, c.id), project)
        unpack_references(project)
        c.buffer === nothing || smoke_buffer(project, c.buffer, recipes)
        runs = mkpath(joinpath(project, "smoke-run"))    # the run folder must exist
        t0 = time()
        _, text, code = smoke_run(
            `$program run $project --temperature 20 --run-dir $runs $(c.flags)`; timeout,
        )
        wrote =
            isdir(runs) && any(
                endswith(".xlsx"), (f for (_, _, fs) in walkdir(runs) for f in fs))
        crash = match(SMOKE_CRASH, text)
        # a fit that misses its gates exits with 1 or 2; a signal or a timeout is a crash
        died = code < 0 || code >= 128
        good = wrote && crash === nothing && !died
        secs = round(time() - t0; digits = 1)
        note("  smoke $(c.name): $(good ? "ok" : "FAILED") ($secs s)")
        good || push!(failed,
            "$(c.name): $(crash === nothing ? "no workbook written" : crash.match) " *
            "(exit $code)\n" *
            join(last(split(text, '\n'), 12), '\n'))
    end
    need(isempty(failed), "smoke fits failed:\n" * join(failed, "\n---\n"))
    return true
end

# --- cold caches

"The caches inside the scratch folder (names of folders there) that are always deleted."
const COLD_CACHES = ["depot", "uv-cache", "nuitka-cache", "fit-cache"]

"""
    cold_env(work) -> Dict{String,String}

The environment of every program of a build: a Julia depot of its own (`JULIA_DEPOT_PATH`:
compiled caches, artifacts and scratch spaces; `JULIAUP_DEPOT_PATH` keeps the `julia`
launcher finding the user's installation), and uv, Nuitka and the fit structures cache
(`BAYSOL_CACHE`) inside `work`, so nothing is taken from a warm cache of the user.

# Returns
The variables, `name => value`.

# Exceptions
None.
"""
function cold_env(work::AbstractString)::Dict{String,String}
    juliaup = get(ENV, "JULIAUP_DEPOT_PATH") do
        first(Base.DEPOT_PATH)
    end
    env = Dict(
        "JULIA_DEPOT_PATH" => joinpath(work, "depot"),
        "JULIAUP_DEPOT_PATH" => juliaup,
        "UV_CACHE_DIR" => joinpath(work, "uv-cache"),
        "NUITKA_CACHE_DIR" => joinpath(work, "nuitka-cache"),
        "BAYSOL_CACHE" => joinpath(work, "fit-cache"),
    )
    # the compilers and linkers (juliac, Nuitka) target this macOS version at the least
    target = macos_deployment_target()
    target === nothing || (env["MACOSX_DEPLOYMENT_TARGET"] = target)
    return env
end

"The default `MACOSX_DEPLOYMENT_TARGET` of the macOS build."
const DEFAULT_MACOS_DEPLOYMENT_TARGET = "14.0"

"""
    macos_deployment_target(os = Platform.os()) -> Union{String,Nothing}

The `MACOSX_DEPLOYMENT_TARGET` of the build steps that compile or link: the variable of
that name if it is set (so it can be overridden), else
[`DEFAULT_MACOS_DEPLOYMENT_TARGET`](@ref); `nothing` off macOS.
"""
function macos_deployment_target(os::Symbol = Platform.os())::Union{String,Nothing}
    os === :macos || return nothing
    v = strip(get(ENV, "MACOSX_DEPLOYMENT_TARGET", ""))
    return isempty(v) ? DEFAULT_MACOS_DEPLOYMENT_TARGET : String(v)
end

"""
    looks_like_work(work) -> Bool

Whether `work` is a scratch folder of this tool: named `baysol-pkg-work*` and holding a
stage marker or the `logs` folder, so a folder of anything else is never removed.
"""
function looks_like_work(work::AbstractString)::Bool
    startswith(basename(rstrip(work, Platform.DIR_SEPARATORS)), "baysol-pkg-work") ||
        return false
    isdir(work) || return false
    return isdir(joinpath(work, "logs")) || any(s -> done(work, s), STAGES)
end

"""
The extended-length prefix of Windows (backslash, backslash, question
mark, backslash): it lifts the 260 character limit of a path.
"""
const LONG_PATH_PREFIX = "\\\\?\\"

"""
    rm_tree(path)

Removes the folder `path` with everything in it. On Windows a path of more than 260
characters cannot be removed by its plain name (`rm` then stops with "directory not
empty": the file inside is out of reach), and the MinGW-w64 artifact of the build's depot
has such paths (270 characters, measured); the extended-length prefix (`LONG_PATH_PREFIX`)
lifts the limit, so the folder is removed by its prefixed full name there.
"""
function rm_tree(path::AbstractString)
    p = String(path)
    if Platform.iswindows() && !startswith(p, LONG_PATH_PREFIX)
        p = LONG_PATH_PREFIX * abspath(p)
    end
    rm(p; recursive = true, force = true)
end

"""
    remove_caches(work) -> Int

Deletes the cold caches of `COLD_CACHES` below `work` (never anything else there).

# Returns
How many folders were removed.

# Exceptions
A `ToolError` when `work` is not a scratch folder of this tool.
"""
function remove_caches(work::AbstractString)::Int
    looks_like_work(work) || throw(ToolError("$WHO: refusing to clean $work", 1))
    n = 0
    for c in COLD_CACHES
        p = joinpath(work, c)
        isdir(p) || continue
        rm_tree(p)
        n += 1
    end
    return n
end

"""
    ensure_depot(work, julia)

Installs the packages of the projects the build's Julia programs use (the app, the unit
suite and the fitting tests) into the build's own depot, once (`depot.done`), so the
first program does not fail on an empty depot. Needs the network.

# Exceptions
A `ToolError` when an install fails.
"""
function ensure_depot(work::AbstractString, julia::AbstractString)
    done(work, "depot") && return nothing
    jobs = pkg_jobs()
    if jobs > 1
        projects = [
            rel => joinpath(Common.root(), split(rel, '/')...) for rel in
            ("tui/julia", "test", "test/fitting_tests")
        ]
        parallel_depot(julia, projects, jobs;
            peaks = earlier_peaks(joinpath(Common.root(), BUILD_LOG_DIR...))) ||
            throw(ToolError("$WHO: packages could not be installed", 1))
        finish(work, "depot")
        return nothing
    end
    for rel in ("tui/julia", "test", "test/fitting_tests")
        project = joinpath(Common.root(), split(rel, '/')...)
        step("julia packages $rel (cold depot)",
            () -> run_env(
                `$julia --startup-file=no --project=$project
                -e "using Pkg; Pkg.instantiate()"`,
                Dict{String,String}()); top = true) ||
            throw(ToolError("$WHO: packages of $rel could not be installed", 1))
    end
    finish(work, "depot")
    return nothing
end

"""
    remove_work(work)

Removes the scratch folder of a finished build. Only a folder that is named
`baysol-pkg-work*` and holds the tool's `pytools.done` or `bundle.done` marker is removed.
"""
function remove_work(work)
    startswith(basename(rstrip(work, Platform.DIR_SEPARATORS)), "baysol-pkg-work") ||
        throw(ToolError("$WHO: refusing to remove $work", 1))
    (done(work, "bundle") || done(work, "pytools")) ||
        throw(ToolError("$WHO: $work does not look like this tool's folder", 1))
    rm_tree(work)
end

# --- the program

"""
    preflight_programs(os = Platform.os()) -> Vector{String}

The programs the preflight wants on the PATH. A C compiler (`gcc`, which `juliac.jl` links
with) is one on Linux and macOS only: on Windows `juliac.jl` takes the `gcc.exe` of a
MinGW-w64 artifact it downloads into the Julia depot (the network is needed once per cold
depot), unless `JULIA_CC` names another compiler. `tar` reads the Node.js archive of
Linux and macOS only (the zip of Windows goes through 7-Zip).
"""
function preflight_programs(os::Symbol = Platform.os())
    os === :windows && return ["uv", "curl", "npm"]
    return ["uv", "curl", "tar", "gcc", "npm"]
end

"The clean-room module (`bysl cleanroom`): `Dev` includes it after this module."
cleanroom_module() = getfield(parentmodule(@__MODULE__), :Cleanroom)

"Whether `dir` can hold a file (the folder is created when missing)."
function dir_writable(dir::AbstractString)::Bool
    try
        mkpath(dir)
        probe = tempname(dir)
        write(probe, "")
        rm(probe)
        return true
    catch
        return false
    end
end

"""
    cleanroom_checks(os, arch; wsl, sandbox, exe, cache_ok) -> rows

The rows (`(ok, what, detail)`) of the prerequisites of the build's last step on
this host (`bysl cleanroom --installer`). A Windows host needs the Windows Sandbox
(its enabling command when it is off), `wsl.exe`, the clean-room cache and an
x86-64 processor; a WSL host needs `wsl.exe`, the cache and x86-64. Every other
host has no runner (macOS, a Linux host that is not WSL): its row fails with the
reason. The probes are arguments: `sandbox` (WindowsSandbox.exe exists), `exe` (the
path of `wsl.exe`, or `nothing`) and `cache_ok` (the cache folder is writable).
"""
function cleanroom_checks(os::Symbol = Platform.os(), arch::Symbol = Platform.arch();
    wsl::Bool = false, sandbox::Bool = false, exe = nothing,
    cache_ok::Bool = false)::Vector{Tuple{Bool,String,String}}
    cr = cleanroom_module()
    if os === :macos
        return [(false, "clean-room runner",
            "no clean-room runner for this host: " * cr.MACOS_SKIP)]
    end
    if !(os === :windows || wsl)
        return [(
            false,
            "clean-room runner",
            "no clean-room runner for this host: build " *
            "on a Windows host or write the Linux runner",
        )]
    end
    x64 = arch === :x86_64
    rows = Tuple{Bool,String,String}[]
    if os === :windows
        push!(
            rows,
            (sandbox, "Windows Sandbox",
                sandbox ? "WindowsSandbox.exe" :
                "not installed: enable it with `" *
                cr.SANDBOX_ENABLE * "` in an administrator " *
                "PowerShell, then reboot"),
        )
    end
    push!(
        rows,
        (exe !== nothing, "program wsl.exe",
            something(exe, "not reachable through interop")),
    )
    push!(
        rows,
        (cache_ok, "clean-room cache writable",
            cache_ok ? "the cache folder" : "the cache folder cannot be written"),
    )
    push!(
        rows,
        (x64, "clean-room processor",
            x64 ? "x86-64" : "needs an x86-64 host, this is $arch"),
    )
    return rows
end

"The message of a failed clean-room step: the status, the fix, and that the archive stays."
function cleanroom_message(archive::AbstractString, status::Integer)::String
    return "the clean-room install of $(basename(archive)) failed (status $status): fix " *
           "it, then rerun `bysl pkg --resume` (the archive stays on disk until then)"
end

"`bysl cleanroom --installer ARCHIVE`, the last step of a build: its status (0: passed)."
default_cleanroom(archive::AbstractString)::Int =
    Int(cleanroom_module().run(["--installer", String(archive)]))

"""
    preflight(archive; resume = false, cleanroom = true) -> rows

The preflight lines `(ok, what, detail)` for the options. `resume` lets an archive that is
on disk be written again (a rerun after a failed clean-room step); `cleanroom` adds the
rows of the clean-room prerequisites of this host (a full build only, not `--stage`).
"""
function preflight(archive; resume::Bool = false, cleanroom::Bool = true)
    cs = Tuple{Bool,String,String}[(!ispath(archive) || resume,
        resume ? "archive (--resume writes it again)" : "archive is new", archive)]
    if Platform.islinux()
        info = parse_meminfo(read("/proc/meminfo", String))
        mib = (get(info, "MemTotal", 0) + get(info, "SwapTotal", 0)) ÷ 1024
        push!(
            cs,
            (mib >= 24_000, "RAM + swap >= 24 GiB (juliac peaks near 22 GiB)", "$mib MiB"),
        )
    else
        row = memory_preflight(
            Platform.os();
            ram_mib = Int(Sys.total_memory()) ÷ 1024^2,
            free_disk_mib = free_disk_mib(swap_volume()),
        )
        row === nothing || push!(cs, row)
    end
    for p in preflight_programs()
        w = Platform.which(p)
        push!(cs, (w !== nothing, "program $p", something(w, "not on PATH")))
    end
    # the strip tool is needed, not optional: a build of hours must not end unstripped
    strip = Platform.find_tool(STRIP_TOOL)
    push!(cs, (strip !== nothing, "program $STRIP_TOOL", something(strip, "not found")))
    push!(
        cs,
        (
            _icon_ready(icon_system(), joinpath(Common.root(), "icons")),
            "icon source",
            icon_system() === :macos ? "icons/$MAC_ICNS" : "icons/icon_NxN.png",
        ),
    )
    seven = find_7z()
    push!(cs, (seven !== nothing, "program 7-Zip", something(seven, "not found")))
    append!(cs, installer_checks())
    append!(cs, squash_checks())
    if Platform.islinux()
        xz = Platform.which("xz")
        push!(cs, (xz !== nothing, "program xz", something(xz, "not on PATH")))
    end
    push!(
        cs,
        (isdir(joinpath(Common.root(), "node_modules")), "npm packages (node_modules)",
            "root of the checkout"),
    )
    if cleanroom
        # the build's last step needs its runner here: a full build never fails at its end
        os = Platform.os()
        wsl = Platform.iswsl(os)
        runner = os === :windows || wsl
        cache_ok = runner && dir_writable(cleanroom_module().default_cache(; wsl))
        append!(
            cs,
            cleanroom_checks(
                os,
                Platform.arch();
                wsl,
                sandbox = os === :windows && cleanroom_module().sandbox_installed(),
                exe = runner ? Platform.wsl_exe() : nothing,
                cache_ok,
            ),
        )
    end
    return cs
end

# --- `bysl pkg memcheck`: a synthetic stage with known allocations, through the tracker

"The megabytes each synthetic child allocates and touches (`bysl pkg memcheck`)."
const MEMCHECK_MIB = 400

"The lowest share of a known allocation a figure may show and still pass."
const MEMCHECK_TOLERANCE = 0.9

"""
    memcheck_checks(os, tree, spike) -> Vector{NamedTuple}

The checks of `bysl pkg memcheck` on the figures `tree` (two sequential children and a
grandchild of 400, 200 and 300 MiB: the tree holds 500 MiB at its concurrent peak and 900
MiB summed over its processes) and `spike` (one child of 400 MiB for 150 ms). A check
passes when the figure is at least [`MEMCHECK_TOLERANCE`](@ref) of the known value (a
lower bound: the runtime of each Julia process adds to every figure, never subtracts).
Linux checks the cgroup RAM peak, Windows the job commit peak and the summed working sets
(the owner's rule), macOS none (never run there). A missing figure fails its check.
"""
function memcheck_checks(os::Symbol, tree, spike; tree_mon = nothing, spike_mon = nothing)
    ok(v, bound) = v !== nothing && v >= MEMCHECK_TOLERANCE * bound
    m = MEMCHECK_MIB
    checks = NamedTuple[]
    if os === :linux
        push!(
            checks,
            (stage = "tree", figure = "peak RAM", value = tree.ram,
                known = 500, pass = ok(tree.ram, 500)),
        )
        push!(
            checks,
            (stage = "spike", figure = "peak RAM", value = spike.ram,
                known = m, pass = ok(spike.ram, m)),
        )
    elseif os === :windows
        push!(
            checks,
            (stage = "tree", figure = "commit", value = tree.commit,
                known = 500, pass = ok(tree.commit, 500)),
        )
        push!(
            checks,
            (stage = "tree", figure = "processes tracked",
                value = tree.processes, known = 3, unit = "processes",
                pass = tree.processes !== nothing && tree.processes >= 3),
        )
        push!(
            checks,
            (stage = "tree", figure = "sum of per-process peaks",
                value = tree.ram, known = 900, pass = ok(tree.ram, 900)),
        )
        push!(
            checks,
            (stage = "spike", figure = "commit", value = spike.commit,
                known = m, pass = ok(spike.commit, m)),
        )
        # the sampled concurrent figures: the 10 ms sampler must see the 150 ms spike
        tree_mon === nothing || push!(
            checks,
            (stage = "tree",
                figure = "concurrent, sampled", value = tree_mon.peak, known = 500,
                pass = ok(tree_mon.peak, 500)),
        )
        spike_mon === nothing || push!(
            checks,
            (stage = "spike",
                figure = "concurrent, sampled", value = spike_mon.peak, known = m,
                pass = ok(spike_mon.peak, m)),
        )
        # the pagefile gauge: it must answer (a level, in MiB; how much swap the machine
        # uses is not ours to know, so the check is that there is a figure at all)
        tree_mon !== nothing && hasproperty(tree_mon, :swap_peak) &&
            push!(
                checks,
                (stage = "tree", figure = "swap gauge readable", value = tree_mon.swap_peak,
                    known = 0,
                    pass = tree_mon.swap_peak !== nothing && tree_mon.swap_peak >= 0),
            )
    elseif os === :macos
        # the footprint is RAM plus compressed memory, summed over the processes' lifetime
        # peaks (the owner's rule); the resident size is the concurrent sample
        push!(
            checks,
            (stage = "tree", figure = "footprint (RAM+compressed) sum",
                value = tree.footprint, known = 900,
                pass = ok(tree.footprint, 900)),
        )
        push!(
            checks,
            (stage = "tree", figure = "processes tracked",
                value = tree.processes, known = 3, unit = "processes",
                pass = tree.processes !== nothing && tree.processes >= 3),
        )
        push!(
            checks,
            (stage = "tree", figure = "resident, sampled",
                value = tree.resident, known = 500, pass = ok(tree.resident, 500)),
        )
        push!(
            checks,
            (stage = "spike", figure = "resident, sampled",
                value = spike.resident, known = m, pass = ok(spike.resident, m)),
        )
    end
    return checks
end

"""
    memcheck_command(argv) -> Int

`bysl pkg memcheck`: runs the synthetic stages of [`memcheck_checks`](@ref) through the
tracker of this system, prints each figure against its known value, and returns 1 when a
check fails (0 when all pass; 0 with a note on macOS, where nothing is checked).
"""
function memcheck_command(argv::Vector{String})::Int
    isempty(argv) || fail(WHO, "unexpected argument $(first(argv))")
    os = Platform.os()
    dir = mktempdir()
    REAL_OUT[] = stdout
    open_build_monitor()   # the same monitor a build opens: once, before the first stage
    try
        touch =
            "x = zeros(UInt8, $(MEMCHECK_MIB)*2^20); x .= 0x01; " *
            "println(sum(x[1:4096:end]) > 0)"
        julia = Base.julia_cmd()
        write(joinpath(dir, "touch.jl"), touch)
        write(joinpath(dir, "grand.jl"),
            "x = zeros(UInt8, 300*2^20); x .= 0x03; sleep(1); println(x[1])")
        # the grandchild's command as an argument vector with forward slashes: a `Cmd`
        # interpolated into a string brings its own backticks, and a Windows path in a
        # command literal loses its backslashes; either way the grandchild would not start
        slash(p) = replace(p, '\\' => '/')
        exe = slash(joinpath(Sys.BINDIR, Base.julia_exename()))
        grand = slash(joinpath(dir, "grand.jl"))
        write(joinpath(dir, "mid.jl"),
            "g = run(Cmd([\"$exe\", \"--startup-file=no\", \"$grand\"]); wait = false); " *
            "y = zeros(UInt8, 200*2^20); y .= 0x02; wait(g); println(y[1])")
        write(joinpath(dir, "spike.jl"),
            "x = zeros(UInt8, $(MEMCHECK_MIB)*2^20); x .= 0x04; x = nothing; " *
            "GC.gc(); sleep(0.15); println(\"spike\")")
        child(file) = `$julia --startup-file=no $file`
        tree = memcheck_stage(
            () -> begin
                spawned = [child(joinpath(dir, "touch.jl")), child(joinpath(dir, "mid.jl"))]
                return spawned
            end,
        )
        spike = memcheck_stage(() -> [child(joinpath(dir, "spike.jl"))])
        println(
            "memcheck on $os: tree = two sequential children (400 and 200 MiB) " *
            "and a grandchild (300 MiB)",
        )
        println("  tree   ", memory_line(tree.fig),
            tree.mon === nothing || haskey(tree.fig, :concurrent) ? "" :
            ", " * monitor_text(tree.mon))
        println("  spike  ", memory_line(spike.fig),
            spike.mon === nothing || haskey(spike.fig, :concurrent) ? "" :
            ", " * monitor_text(spike.mon))
        checks = memcheck_checks(os, tree.fig, spike.fig;
            tree_mon = tree.mon, spike_mon = spike.mon)
        failed = 0
        for c in checks
            unit = haskey(c, :unit) ? c.unit : "MiB"
            shown = c.value === nothing ? "n/a" : "$(c.value) $unit"
            need = haskey(c, :unit) ? c.known : round(Int, MEMCHECK_TOLERANCE * c.known)
            println(rpad("  check $(c.stage) $(c.figure)", 46), rpad(shown, 16),
                "known $(c.known) $unit, needs >= $need $unit",
                c.pass ? "  ok" : "  OUT OF TOLERANCE")
            c.pass || (failed += 1)
        end
        return failed == 0 ? 0 : 1
    finally
        close_build_monitor()
        rm(dir; recursive = true, force = true)
    end
end

"""
    memcheck_stage(spawn) -> NamedTuple

Runs the commands `spawn()` returns one after another in one stage (a fresh account of the
system's tracker), and returns the stage's figures in `fig`.
"""
function memcheck_stage(spawn)
    acc = begin_stage(next_stage_seq())
    mon = MONITOR[]
    mon === nothing || monitor_begin!(mon)
    for c in spawn()
        p = spawn_stage(acc, c; io = devnull)
        wait(p)
    end
    fig, mfig = finish_with_monitor(acc)
    return (fig = fig, mon = mfig)
end

next_stage_seq() = (STAGE_SEQ[] += 1)

"The tool's main program for the argument list `argv`; returns the exit status."
function run(argv::Vector{String}; cleanroom = default_cleanroom)::Int
    if any(a -> a in ("--help", "-h"), argv)
        usage(USAGE)
        return 0
    end
    isempty(argv) || argv[1] != "log" || return log_command(argv[2:end])
    isempty(argv) || argv[1] != "size" || return size_command(argv[2:end])
    isempty(argv) || argv[1] != "probe" || return probe_command(argv[2:end])
    isempty(argv) || argv[1] != "memcheck" || return memcheck_command(argv[2:end])
    a = split_args(WHO, ["--out", "--work", "--workload", "--stage"],
        ["--dry-run", "--keep-work", "--resume"], argv)
    isempty(a.specs) || fail(WHO, "unexpected argument $(first(a.specs))")
    opts = Dict(a.opts)
    outdir = abspath(get(opts, "--out", pwd()))
    archive = joinpath(outdir, this_archive())
    work = abspath(
        get(opts, "--work", joinpath(Platform.cache_dir(), "baysol-pkg-work")),
    )
    only = get(opts, "--stage", nothing)
    only === nothing || only in STAGES || fail(WHO, "unknown stage $only")
    resume = "--resume" in a.flags || only !== nothing
    cs = preflight(archive; resume, cleanroom = only === nothing)
    for (ok, what, detail) in cs
        println(ok ? "ok  " : "FAIL", " ", rpad(what, 48), detail)
    end
    println("stages: ", join(STAGES, " > "), "   archive: ", archive, "   work: ", work)
    "--dry-run" in a.flags && return all(first, cs) ? 0 : 1
    all(first, cs) || return 1
    # the report and the archive go there; `--out` may not exist yet
    mkpath(dirname(archive))
    if !resume && ispath(work)
        looks_like_work(work) ||
            fail(WHO, "$work exists and is not this tool's folder (remove it yourself)")
        rm_tree(work)  # cold: nothing of an earlier build
    end
    mkpath(work)
    workload = get(opts, "--workload", nothing)
    REAL_OUT[] = stdout
    empty!(REPORT)
    empty!(STEP_LOGS)
    reset_machine_state()   # pkg-machine.jl (the daemon keeps the module between runs)
    open_build_monitor()    # pkg-monitor.jl: opened once; the build goes on when it answers
    LOG_DIR[] = mkpath(joinpath(work, "logs"))
    HISTORY[] = joinpath(work, "history.tsv")
    load_history()   # nothing on a cold build (the folder was emptied above)
    report = joinpath(dirname(archive), "baysol-pkg-report.txt")
    t_all = time()
    failed = false
    clean = Ref(0)   # the status of the clean-room step (0 when it passed or did not run)
    cold = cold_env(work)
    for (k, v) in cold
        k == "JULIAUP_DEPOT_PATH" || mkpath(v)
    end
    # every child program (and this process's own `withenv` users) sees the cold caches
    withenv(cold...) do
        try
            ensure_depot(work, find_julia())
        catch e
            e isa ToolError || rethrow()
            note("depot: $(e.message)"; terminal = true)
            failed = true
        end
        for s in STAGES
            failed && break
            only !== nothing && s != only && continue
            if done(work, s) && only === nothing && resume
                note(rpad(s, 10) * " skipped (done before)"; terminal = true)
                continue
            end
            ok = step("stage $s",
                () -> if s == "pytools"
                    stage_pytools(work)
                elseif s == "tui"
                    stage_tui(work)
                elseif s == "trace"
                    stage_trace(work)
                elseif s == "julia"
                    stage_julia(work, workload_folder(work, workload))
                else
                    stage_bundle(work)
                    true    # a `false` would count as a failed stage
                end; top = true)
            write_report(report, archive)
            ok || (failed = true; break)
        end
    end
    if !failed && (only === nothing || only == "bundle")
        # the size of the bundle (for the build log)
        failed || size_steps(work) || (failed = true)
        # build paths (home folder, work folder, repository) left in the bundle
        failed ||
            step("build paths",
                () -> path_scan_step(joinpath(work, "bundle", "baysol"); work); top = true,
            ) ||
            (failed = true)
    end
    # a full run always ends with the archive, also when `--resume` found every stage done;
    # it is unpacked into new files like a user does it (on macOS the disk image is mounted
    # and the folder copied out; on Linux the SquashFS image is mounted) and the program,
    # the interface, the frozen tools and real fits run from that copy (a stripped image
    # must still run every path)
    if !failed && only === nothing
        failed ||
            step("archive", () -> begin
                rm(archive; force = true)   # a resumed build writes it again
                make_archive(work, archive)
            end; top = true) ||
            (failed = true)
        shipped = Ref("")
        failed ||
            step("unpack (shipped archive)",
                () -> (shipped[] = unpack_shipped(archive, work); true); top = true) ||
            (failed = true)
        try
            failed ||
                step("smoke (baysol version)",
                    () -> begin
                        (archive_os() == "linux" || check_bundle_icons(shipped[])) &&
                            smoke_test(shipped[]) && smoke_tui(shipped[])
                    end; top = true) ||
                (failed = true)
            failed ||
                step("smoke fits", () -> smoke_fits(shipped[], work); top = true) ||
                (failed = true)
            failed ||
                step("smoke (frozen tools)", () -> smoke_pytools(shipped[]); top = true) ||
                (failed = true)
        finally
            release_shipped(shipped[])
        end
        failed || archive_os() != "linux" ||
            step("smoke (launcher)",
                () -> smoke_launcher(joinpath(work, "shipped"), work); top = true) ||
            (failed = true)
        # the last step: the shipped archive installed on a cold system (`bysl cleanroom`);
        # a skipped run fails it, and so does a run that throws (status 1)
        failed ||
            step("cleanroom", () -> begin
                clean[] = 1
                clean[] = Int(cleanroom(archive))
                clean[] == 0
            end; top = true, pattern = r"FAIL|skipped") ||
            (failed = true)
    end
    close_build_monitor()
    note("total      $(round((time() - t_all) / 60; digits = 1)) min"; terminal = true)
    write_report(report, archive)
    println("report: ", report)
    clean[] == 0 || fail(WHO, cleanroom_message(archive, clean[]))
    failed && return 1
    if only === nothing
        # the one record kept of a build (the step logs go with the scratch folder below)
        build_log = joinpath(
            Common.root(),
            BUILD_LOG_DIR...,
            build_log_folder(),
            replace(basename(archive), r"\.(run|exe|dmg)$" => ".LOG"),
        )
        try
            write_build_log(build_log, archive)
            println("build log: ", build_log)
        catch e
            println("build log not written: ", sprint(showerror, e))
        end
        # the archive is written: a folder that cannot be removed must not fail the build
        try
            remove_caches(work)  # always: the depot and the other caches are never kept
            "--keep-work" in a.flags || remove_work(work)
        catch e
            println("cleanup incomplete (remove $work yourself): ", sprint(showerror, e))
        end
        println("archive: ", archive)
    end
    return 0
end

include("pkg-size.jl")
include("pkg-probe.jl")
include("pkg-log.jl")
include("pkg-machine.jl")
include("pkg-monitor.jl")
include("pkg-monitor-macos.jl")

end
