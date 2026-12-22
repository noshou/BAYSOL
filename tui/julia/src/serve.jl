# SPDX-License-Identifier: GPL-3.0-or-later

# `baysol serve`: the warm-up process of the terminal interface. The packaged executable
# takes a few seconds to start (its code is loaded at every start, and nothing of it can
# be kept for the next start), so the interface starts this process as soon as a
# project is opened. By the time the user presses `shift+r` it is loaded and waiting; the
# run is handed to it over its standard input instead of starting a new process.

"""
    serveProject(input::IO = stdin, out::IO = stdout; runner = runProject) -> Int

The warm-up process: prints `ready` (the line the interface waits for), then waits for ONE
line on `input`, a JSON object `{"project": ..., "temperature": ..., "runDir": ...,
"cache": ...}`, and runs it exactly as `baysol run-tui PROJECT TEMPERATURE RUNDIR` does
(`runner(project; temperature, ui = :tui, runDir, stdinIo = input)`).

`cache`, when given, becomes `BAYSOL_CACHE` before the run: the run's own cache folder is
only known once the interface has claimed the run, which is after this process started.

When `input` ends before that line arrives (the interface closed the project, quit or
crashed, so the operating system closed the pipe) the process returns 0 at once and runs
nothing: a waiting process never outlives whoever started it. Once the run has started,
`runProject`'s own end-of-input watch takes over (the run ends as aborted).

# Returns
The exit status: 0 for a run handed over and finished, or for an input that ended first;
2 for a line that is not the JSON object above (it is named on `stderr`).

# Exceptions
None of its own: what `runner` throws goes on.
"""
function serveProject(input::IO = stdin, out::IO = stdout; runner = runProject)::Int
    println(out, "ready")
    flush(out)
    eof(input) && return 0
    line = readline(input)
    spec = try
        JSON3.read(line)
    catch
        nothing
    end
    ok =
        spec isa JSON3.Object &&
        get(spec, :project, nothing) isa AbstractString &&
        get(spec, :temperature, nothing) isa Real &&
        get(spec, :runDir, nothing) isa AbstractString
    if !ok
        println(
            stderr,
            "baysol serve: expected one JSON line with project (text), temperature " *
            "(number) and runDir (text)",
        )
        return 2
    end
    cache = get(spec, :cache, nothing)
    cache isa AbstractString && !isempty(cache) && (ENV["BAYSOL_CACHE"] = String(cache))
    runner(
        String(spec.project);
        temperature = Float64(spec.temperature),
        ui = :tui,
        runDir = String(spec.runDir),
        stdinIo = input,
    )
    return 0
end
