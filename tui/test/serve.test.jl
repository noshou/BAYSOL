# SPDX-License-Identifier: GPL-3.0-or-later

# Exercises tui/julia/src/serve.jl: `serveProject`, the warm-up process of the interface.
# It says `ready`, waits for ONE JSON line (project, temperature, run folder, cache) and
# runs it like `baysol run-tui`; when its input ends first (the interface closed the
# project, quit or crashed) it returns at once and runs nothing, so it never outlives
# whoever started it. The fit itself is replaced by a recorder (`runner`).
include(joinpath(@__DIR__, "julia-setup.jl"))

using Main.BAYSOLRun: serveProject

@testset "serve: the handoff" begin
    seen = Ref{Any}(nothing)
    runner = (project; kw...) -> (seen[] = (project, kw))
    input = IOBuffer(
        """{"project":"/p","temperature":25.5,"runDir":"/r","cache":"/c"}\n""",
    )
    out = IOBuffer()
    withenv("BAYSOL_CACHE" => nothing) do
        @test serveProject(input, out; runner) == 0
        # the run's own cache folder is `BAYSOL_CACHE` while the run goes
        @test ENV["BAYSOL_CACHE"] == "/c"
    end
    @test String(take!(out)) == "ready\n"
    project, kw = seen[]
    @test project == "/p"
    @test kw[:temperature] === 25.5
    @test kw[:ui] === :tui
    @test kw[:runDir] == "/r"
    # the run's end-of-input watch reads the same stream the line came from
    @test kw[:stdinIo] === input
end

@testset "serve: the cache is optional" begin
    seen = Ref{Any}(nothing)
    runner = (project; kw...) -> (seen[] = project)
    withenv("BAYSOL_CACHE" => "/shared") do
        input = IOBuffer("""{"project":"/p","temperature":20,"runDir":"/r"}\n""")
        @test serveProject(input, IOBuffer(); runner) == 0
        @test ENV["BAYSOL_CACHE"] == "/shared"
    end
    @test seen[] == "/p"
end

@testset "serve: the input ends first" begin
    # closed before the line: nothing runs, status 0, `ready` was still said
    ran = Ref(false)
    runner = (project; kw...) -> (ran[] = true)
    out = IOBuffer()
    @test serveProject(IOBuffer(""), out; runner) == 0
    @test !ran[]
    @test String(take!(out)) == "ready\n"

    # a pipe closed while the process waits (the interface crashed): it returns by itself
    pipe = Base.BufferStream()
    task = @async serveProject(pipe, IOBuffer(); runner)
    sleep(0.2)
    @test !istaskdone(task)          # waiting, as long as the pipe is open
    close(pipe)
    timedwait(() -> istaskdone(task), 10.0)
    @test istaskdone(task)
    @test fetch(task) == 0
    @test !ran[]
end

@testset "serve: a line that is not a run" begin
    ran = Ref(false)
    runner = (project; kw...) -> (ran[] = true)
    for bad in (
        "not json\n",
        "{}\n",
        """{"project":"/p"}\n""",
        "[1,2]\n",
        # the keys are there, the values are of the wrong type
        """{"project":5,"temperature":20,"runDir":"/r"}\n""",
        """{"project":"/p","temperature":"hot","runDir":"/r"}\n""",
        """{"project":"/p","temperature":20,"runDir":null}\n""",
    )

        status = redirect_stderr(devnull) do
            serveProject(IOBuffer(bad), IOBuffer(); runner)
        end
        @test status == 2
    end
    @test !ran[]
end

@testset "serve: a real process ends when its stdin does" begin
    # the operating system's own end of file: a child Julia that runs only `serveProject`
    # (with a recorder as the run), its stdin a pipe this test closes, as the kernel does
    # for a crashed interface
    code =
        "using BAYSOL.BulkElectronDensity: JSON3; " *
        "runProject(a...; k...) = (println(\"RAN\"); nothing); " *
        "include(ARGS[1]); exit(serveProject())"
    serve = joinpath(@__DIR__, "..", "julia", "src", "serve.jl")
    project = Base.active_project()
    cmd = `$(Base.julia_cmd()) --startup-file=no --project=$project -e $code $serve`
    file = tempname()
    proc = open(pipeline(cmd; stdout = file, stderr = devnull), "w")
    timedwait(() -> isfile(file) && occursin("ready", read(file, String)), 120.0)
    @test process_running(proc)         # loaded and waiting
    close(proc.in)                      # what a crash of the parent does to the pipe
    timedwait(() -> !process_running(proc), 30.0)
    @test !process_running(proc)
    wait(proc)
    @test proc.exitcode == 0
    @test !occursin("RAN", read(file, String))
    rm(file; force = true)
end
