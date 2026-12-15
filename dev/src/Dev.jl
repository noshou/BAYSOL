# SPDX-License-Identifier: LGPL-3.0-or-later

# The dev tools. Each tool is a module with a `run(args)::Int` entry point. The registry
# maps a tool's name (`bysl fmt`) to it. A tool with subcommands (`bysl harvest solutes`)
# dispatches to nested modules.
module Dev

# The only module that detects the operating system (platform/, by relative path).
include(joinpath(@__DIR__, "..", "..", "platform", "platform.jl"))

include("common.jl")
include("report.jl")
include("fmt/fmt.jl")
include("harvest.jl")
include("results/results.jl")
include("cache.jl")
include("fixtures/fixtures.jl")
include("fits/fits.jl")
include("pkg/pkg.jl")
include("cleanroom/cleanroom.jl")
include("pmv/pmv.jl")
include("extract.jl")
include("plots.jl")
include("vis.jl")
include("assets.jl")
include("audit.jl")
include("deps/deps.jl")
include("ci-builds.jl")
include("checks.jl")
include("test.jl")
include("ci-run.jl")
include("gh-ci.jl")
include("ci-status.jl")
include("jobs.jl")
include("server.jl")


"""
The tasks: name => (module, one-line description), in the order `bysl help` lists them.
"""
const TASKS = [
    "fmt" =>
        (Fmt, "Format the code, re-wrap prose, check the layout (--check, --lines)"),
    "harvest" =>
        (Harvest, "Regenerate the harvested files: defaults, solutes, residues, pmv-mean"),
    "results" => (Results, "Run-log results: table, compare"),
    "precommit" =>
        (Checks.Precommit, "Every check before a commit (--quick: only the fast ones)"),
    "unit" => (
        Checks.Unit,
        "The Julia unit suite (names pick the files: bysl unit shannon wls)",
    ),
    "docs" => (Checks.Docs, "Build the documentation site (strict, about a minute)"),
    "cache" => (Cache, "The cache of the programs the tools start: list, clear"),
    "fits" => (Fits, "The fitting tests: run, list, diagnose, profile"),
    "pkg" =>
        (PkgTool, "Build the packaged app: three executables, data, icons (this OS)"),
    "cleanroom" => (
        Cleanroom,
        "Install the shipped installer on cold systems (WSL, Sandbox): fit, uninstall",
    ),
    "audit" => (
        Audit,
        "Audit a built bundle: the libraries its binaries need, found or missing",
    ),
    "deps" =>
        (Deps, "The developer toolchain: what is installed, how to install the rest"),
    "fixtures" =>
        (Fixtures, "Fixture archive sets as .7z archives: list, pack, unpack, clean"),
    "extract" => (Extract, "Regenerate bundled data: formfactor, components, pmv"),
    "plots" => (Plots, "LaTeX figures: render, fonts"),
    "vis" => (Vis, "The visual checks of the geometry code"),
    "assets" => (Assets, "Preview the logos and other assets in the terminal"),
    "test" =>
        (TestTool, "The tests of the dev tools (names pick the files: bysl test fmt)"),
    "ci-run" => (
        CiRun,
        "The CI run on a runner: tools, tests, the build, the clean room",
    ),
    "gh-ci" => (
        GhCi,
        "Run the CI on GitHub for chosen systems (all five by default) and wait",
    ),
]

"""
    main(task, args) -> Int

Runs the tool `task` with the argument list `args` and returns its exit status; a
[`Common.ToolError`](@ref) is printed as a message on stderr with its own status.
"""
function main(task::AbstractString, args::AbstractVector{<:AbstractString})::Int
    table = Dict(TASKS)
    if task in ("help", "--help", "-h", "")
        for (name, (_, doc)) in TASKS
            println(rpad(name, 20), " ", doc)
        end
        # the launcher handles it (dev/bysl.jl): it is not a task of this table
        println(rpad("daemon", 20),
            " status (with the five CI runners), start, stop, restart, cancel")
        return 0
    end
    try
        haskey(table, task) ||
            Common.fail("bysl", "unknown task $task (bysl help lists them)")
        tool, _ = table[task]
        rest, env = Common.take_threads(String.(args))
        # merged, not replaced: a `ci-run` seed sets a variable for its nested `fits` call
        return Common.with(Common.EXTRA_ENV => merge(Common.EXTRA_ENV[], env)) do
            something(tool.run(rest), 0)
        end
    catch err
        # a reader that closed the pipe (`| head`) ends the command quietly
        err isa Base.IOError && err.code == Base.UV_EPIPE && return 0
        err isa Common.ToolError || rethrow()
        isempty(err.message) || println(stderr, err.message)
        return err.status
    finally
        flush(stdout)
        flush(stderr)
    end
end


include("precompile.jl")

end
