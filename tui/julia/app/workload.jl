# SPDX-License-Identifier: GPL-3.0-or-later

# Build time only (`BAYSOL_WORKLOAD` names a folder of project folders, `bysl pkg` makes
# it): the fits of those projects run once, with the outputs thrown away, so that the code
# of a real fit (the structure side, the sampler, the figures, the workbook, the log) is
# compiled into the executable instead of at the first run of a user. The lines of
# `BAYSOL_STATEMENTS` (a file of `precompile(...)` statements from `--trace-compile`)
# cover code the projects do not reach.
#
# Every project runs once as the interface runs it. The projects of `BAYSOL_WORKLOAD_CLI`
# (names with commas between them; not set: every project) run once more through the
# command line: that pass differs only in how it prints and draws, and the slow fits have
# no code there that the statements do not name.
#
# The projects of `BAYSOL_WORKLOAD_SHORT` (SASDVA2, SASDMC6) run their first pass short:
# `SHORT_ADAPT` warm-up and `SHORT_DRAWS` draws, no retry. Their time is the sampler.
# The trace stage already ran the full fits: its statements cover the code that a long run
# reaches. The short run still reaches the check of the c1 kink (after 200 draws). A short
# run that fails runs again in full, and the build LOG says so.
#
# The lines `timing: <what> <seconds>` go to the build LOG. The first counts from
# `BAYSOL_BUILD_STARTED` (Unix seconds, the start of `juliac`).

# The build process is already past its exit hooks, and a fit registers some of its own
# (`atexit` puts a new hook at the FRONT of the list): allow that while the workload runs,
# and put the list back as it was afterwards. A closure of the workload's still in the list
# keeps what it captured (a run's state, its tasks) reachable, and the system image cannot
# hold a `Task` ("Task cannot be serialized").
import LinearAlgebra
const _HOOKS = copy(Base.atexit_hooks)
Core.eval(Base, :(global _atexit_hooks_finished = false))

# The build process skips the `__init__` of the library packages (`*_jll`: no library is
# opened, a BLAS or Fortran call jumps to a null pointer): run them, in loading order, then
# the one of LinearAlgebra that forwards BLAS.
for m in Base.loaded_modules_order
    endswith(string(nameof(m)), "_jll") && isdefined(m, :__init__) && m.__init__()
end
LinearAlgebra.__init__()

const SHORT_ADAPT = 100
const SHORT_DRAWS = 250

_timing(what, t0) =
    println(Core.stderr, "timing: ", what, " ", round(time() - t0; digits = 1), " s")

let t = tryparse(Float64, get(ENV, "BAYSOL_BUILD_STARTED", ""))
    t === nothing || _timing("packages loaded after", t)
end

try
    root = ENV["BAYSOL_WORKLOAD"]
    cli = split(get(ENV, "BAYSOL_WORKLOAD_CLI", ""), ','; keepempty = false)
    short = split(get(ENV, "BAYSOL_WORKLOAD_SHORT", ""), ','; keepempty = false)
    ENV["BAYSOL_CACHE"] = mktempdir()
    failed = String[]
    for name in sort(readdir(root))
        project = joinpath(root, name)
        isdir(project) || continue
        try
            t0 = time()
            run_dir() = mkpath(joinpath(mktempdir(), "run"))
            interface(; kw...) = BAYSOLRun.runProject(project; temperature = 20.0,
                ui = :tui, watchStdin = false, runDir = run_dir(), kw...)
            if name in short
                try
                    interface(; nAdapt = SHORT_ADAPT, nSamples = SHORT_ADAPT + SHORT_DRAWS,
                        retry = false)
                    _timing("$name (interface, short)", t0)
                catch e
                    println(Core.stderr, "timing: the short run of $name did not end, ",
                        "it runs in full (", first(split(sprint(showerror, e), '\n')), ")")
                    t0 = time()
                    interface()
                    _timing("$name (interface)", t0)
                end
            else
                interface()
                _timing("$name (interface)", t0)
            end
            isempty(cli) || name in cli || continue
            t0 = time()
            BAYSOLRun.runProjectCli([project, "--temperature", "20", "--run-dir",
                mkpath(joinpath(mktempdir(), "cli"))])
            _timing("$name (command line)", t0)
        catch e
            msg = sprint(showerror, e, catch_backtrace())
            push!(failed, "workload $name failed: $msg")
        end
    end
    foreach(f -> println(Core.stderr, f), failed)
    statements = get(ENV, "BAYSOL_STATEMENTS", "")
    if isfile(statements)
        # every statement names its types with the package they come from: bind each
        # loaded package by its name, and count what compiled and what did not
        scope = Module(:Statements)
        for (id, m) in Base.loaded_modules
            isdefined(scope, Symbol(id.name)) || Core.eval(scope,
                :(const $(Symbol(id.name)) = $m))
        end
        good = bad = 0
        t0 = time()
        for line in eachline(statements)
            startswith(line, "precompile(") || continue
            try
                Core.eval(scope, Meta.parse(line)) === true ? (good += 1) : (bad += 1)
            catch
                bad += 1
            end
        end
        println(Core.stderr, "statements: $good compiled, $bad not")
        _timing("statements", t0)
    end
catch e
    println(Core.stderr, "workload aborted: ", sprint(showerror, e, catch_backtrace()))
end

# The system image cannot hold a live `Task` ("Task cannot be serialized"), and a global
# reaches two: `Distributed` (a dependency of BAYSOLRun) starts a task at load that waits on
# `any_gc_flag`, and the shared downloader of `Downloads` keeps curl timer and socket tasks
# after the workload's downloads. Stop the first, drop the second.
let dist = get(Base.loaded_modules,
        Base.PkgId(Base.UUID("8ba89e20-285c-5b6f-9357-94700520ee1b"), "Distributed"),
        nothing),
    dl = get(Base.loaded_modules,
        Base.PkgId(Base.UUID("f43a241f-c20a-4ad4-852c-f6b1247861c6"), "Downloads"),
        nothing)

    dl === nothing || (dl.DOWNLOADER[] = nothing)
    if dist !== nothing
        cond = dist.any_gc_flag
        # `errormonitor` prints the task's death: keep that out of the build log
        redirect_stderr(devnull) do
            while (t = cond.waitq.head) !== nothing
                schedule(t, InterruptException(); error = true)
                yield()
                sleep(0.05)
                cond.waitq.head === t && break
            end
        end
    end
end

# The REPL's own precompile workload (`repl_workload`) leaves its finished backend task in
# the global `Base.active_repl_backend` when the REPL package is precompiled in this process
# (found by the task search of 2026-11-24); drop it.
Core.eval(Base, :(global active_repl_backend = nothing))

empty!(Base.atexit_hooks)
append!(Base.atexit_hooks, _HOOKS)
Core.eval(Base, :(global _atexit_hooks_finished = true))

# what follows is the compilation of the image and the link
let t = tryparse(Float64, get(ENV, "BAYSOL_BUILD_STARTED", ""))
    t === nothing || _timing("workload ended after", t)
end
