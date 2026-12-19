# SPDX-License-Identifier: GPL-3.0-or-later

# The tests of the dev tools: `julia --project=dev dev/test/runtests.jl [NAME ...]` (or
# `bysl test [NAME ...]`).
using Test
using Dev: Platform

include("helpers.jl")

names = ARGS
# The test files: test-*.jl in this folder, and test-<name>.jl in the folder <name> (a tool
# with several test files). Their paths are relative to this folder; sorted by file name.
rootFiles = filter(f -> startswith(f, "test-") && endswith(f, ".jl"), readdir(@__DIR__))
folderFiles = [
    joinpath(d, "test-$d.jl") for d in readdir(@__DIR__)
    if isfile(joinpath(@__DIR__, d, "test-$d.jl"))
]
files = sort(vcat(rootFiles, folderFiles); by = basename)
files = filter(f -> isempty(names) || any(n -> occursin(n, f), names), files)
isempty(files) && (println(stderr, "bysl test: no test file matches"); exit(2))

# Test files that are skipped on Windows, with the reason (the skip is printed).
const WINDOWS_SKIPS = Dict("test-pmv.jl" => "Pmv does not work on Windows yet")

# A test file that does not end within this many minutes is a hang:
# the run prints the stacks of all tasks (they show where it waits)
# and ends with status 1. Without this, a hang of one test used up
# the whole time of a CI job (6 h, on linux-arm64) before it failed.
const FILE_LIMIT_MINUTES = 40

function with_limit(f, name)
    watchdog = Timer(FILE_LIMIT_MINUTES * 60) do _
        println(stderr, "\nFAILED: $name did not end within $FILE_LIMIT_MINUTES minutes")
        try
            ccall(:jl_print_task_backtraces, Cvoid, (Cint,), 0)
        catch e
            println(stderr, "no task stacks: ", e)
        end
        flush(stderr)
        exit(1)
    end
    try
        f()
    finally
        close(watchdog)
    end
end

@testset "dev tools" begin
    for f in files
        if Platform.iswindows() && haskey(WINDOWS_SKIPS, f)
            Helpers.skipped(f, WINDOWS_SKIPS[f])
            continue
        end
        with_limit(f) do
            @testset "$f" include(joinpath(@__DIR__, f))
        end
    end
end
