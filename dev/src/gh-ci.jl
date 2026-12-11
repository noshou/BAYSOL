# SPDX-License-Identifier: LGPL-3.0-or-later

# `bysl gh-ci`: the one command a GitHub Actions job runs. The steps are the same on a
# runner and on a developer's machine: the tools, the tests, the build and its clean room,
# then the list of the installers.
module GhCi

using ..Common
using ..Platform: Platform

const WHO = "bysl gh-ci"

const USAGE = """
The CI run of one system: the developer tools, the tests, the packaged build (with its
clean room) and the list of the installers it made.

    bysl gh-ci [--out DIR] [--skip-build] [--dry-run] [--threads N]

Steps, in order. The run stops at the first failed step; the steps after it are skipped
and the exit status is 1:
    deps, packages, tool-tests, unit-tests, tui-tests, wizard-tests, build, report

    --out DIR     the folder of the installers (default: gh-ci-out in the repository)
    --skip-build  run the first five steps only (no build, no report)
    --dry-run     print the steps, run nothing
    --threads N   Julia threads (4, auto, 4,1); default one
"""

"The installer extension of a system: the file `bysl pkg` makes there."
function installer_extension(system::Symbol = Platform.os())
    system === :windows && return ".exe"
    system === :linux && return ".run"
    system === :macos && return ".dmg"
    return nothing
end

"""
One step of the run: `commands` run in order (a `bysl` command, or a program), `dir` is
the folder they run in (nothing: the tool's own), `report` marks the step that lists the
installers.
"""
struct Step
    name::String
    commands::Vector{Vector{String}}
    dir::Union{Nothing,String}
    report::Bool
end

"The Julia projects whose packages the steps need (folders under the repository)."
const PROJECTS = ((), ("dev",), ("test",), ("docs",), ("setup-wizard",), ("tui", "julia"))

"""
    steps(system = Platform.os(); out, threads = nothing, julia = "julia") -> Vector{Step}

The steps of the run on `system`, in order. A pure function: it runs nothing and reads no
environment. `threads` is the `--threads` value of the `bysl` steps (nothing: none given).
"""
function steps(system::Symbol = Platform.os(); out::AbstractString = "gh-ci-out",
    threads::Union{Nothing,AbstractString} = nothing, julia::AbstractString = "julia")
    npm = system === :windows ? "npm.cmd" : "npm"
    th = threads === nothing ? String[] : ["--threads", String(threads)]
    bysl(args...) = ["bysl", args..., th...]
    wizard = in_root("setup-wizard")
    inst(p) = [julia, "--startup-file=no", "--project=" * in_root(p...), "-e",
        "using Pkg; Pkg.instantiate()"]
    base = ["--startup-file=no", "--project=" * wizard]
    return [
        Step("deps", [bysl("deps", "--yes")], nothing, false),
        Step("packages", [inst(p) for p in PROJECTS], nothing, false),
        Step("tool-tests", [bysl("test")], nothing, false),
        Step("unit-tests", [bysl("unit")], nothing, false),
        Step("tui-tests", [[npm, "test"]], in_root("tui"), false),
        Step("wizard-tests",
            [
                [julia, base..., "-e", "using Pkg; Pkg.instantiate()"],
                [julia, base..., in_root("setup-wizard", "test", "runtests.jl")],
            ], nothing, false),
        Step("build", [bysl("pkg", "--out", String(out))], nothing, false),
        Step("report", Vector{String}[], nothing, true),
    ]
end

"The installer files of `system` in `out`, sorted by name (a file, not a folder)."
function installers(out::AbstractString, system::Symbol = Platform.os())
    ext = installer_extension(system)
    (ext === nothing || !isdir(out)) && return String[]
    names = sort(readdir(out))
    return [joinpath(out, n) for n in names if endswith(n, ext) && isfile(joinpath(out, n))]
end

"Prints one line per installer in `out`: its path and size in bytes. False when none."
function report(out::AbstractString, system::Symbol = Platform.os(); io::IO = stdout)::Bool
    files = installers(out, system)
    if isempty(files)
        println(io, "FAILED: no installer file of this system in ", out)
        return false
    end
    for f in files
        println(io, f, "  ", filesize(f), " bytes")
    end
    return true
end

"Runs one command of a step: a `bysl` tool in this process, a program with our terminal."
run_command(cmd::Vector{String}) = run_step(false, cmd)

"The summary table of the run: one line per step."
function print_summary(results)
    println("\n=== summary")
    for (name, state, secs) in results
        println("  ", rpad(name, 14), " ", rpad(state, 8), " ",
            state == "skipped" ? "" : fmt("%.1f", secs) * " s")
    end
end

"`bysl gh-ci`: the run; returns its exit status."
function run(argv::Vector{String})::Int
    if any(a -> a in ("--help", "-h"), argv)
        usage(USAGE)
        return 0
    end
    args = split_args(WHO, ["--out"], ["--skip-build", "--dry-run"], argv)
    isempty(args.specs) || fail(WHO, "unexpected argument $(first(args.specs))")
    out = abspath(get(Dict(args.opts), "--out", in_root("gh-ci-out")))
    threads = get(Common.EXTRA_ENV[], "JULIA_NUM_THREADS", nothing)
    dry = "--dry-run" in args.flags
    system = Platform.os()
    julia = dry ? "JULIA" : find_julia()
    all_steps = steps(system; out, threads, julia)
    if "--skip-build" in args.flags
        all_steps = filter(s -> !(s.name in ("build", "report")), all_steps)
    end
    if dry
        for s in all_steps
            println("\n=== ", s.name)
            s.report && println("(list the installers of this system in ", out, ")")
            for c in s.commands
                println("\$ ", join(c, " "))
            end
        end
        return 0
    end
    results = Tuple{String,String,Float64}[]
    failed = false
    for s in all_steps
        if failed
            push!(results, (s.name, "skipped", 0.0))
            continue
        end
        println("\n=== ", s.name)
        t0 = time()
        ok = if s.report
            report(out, system)
        else
            Common.with(Common.CMD_DIR => s.dir) do
                all(run_command, s.commands)
            end
        end
        push!(results, (s.name, ok ? "ok" : "FAILED", time() - t0))
        failed = !ok
    end
    print_summary(results)
    println(failed ? "NOT passed: a step failed" : "every step passed")
    return failed ? 1 : 0
end

end
