# SPDX-License-Identifier: GPL-3.0-or-later

# The lock of the heavy tools in the daemon: the queue (`Jobs`), the sub processes that
# inherit it, and a real daemon on a socket with a fake launcher.
using Test
using Sockets
using Dev: Jobs, Server, Platform

@testset "jobs: lock, queue, inheritance" begin
    reg = Jobs.Registry()
    a = Jobs.Job("unit", "/r1")
    b = Jobs.Job("fits", "/r2")
    c = Jobs.Job("pkg", "/r3")
    @test Jobs.acquire!(reg, a)
    @test Jobs.inherits(reg, a.token)
    @test !Jobs.inherits(reg, b.token)
    @test !Jobs.inherits(reg, "")
    order = String[]
    places = Int[]
    tb = @async (
        Jobs.acquire!(reg, b; waiting = (_, p) -> push!(places, p));
        push!(order, "b"); Jobs.release!(reg, b)
    )
    sleep(0.1)
    tc = @async (
        Jobs.acquire!(reg, c; waiting = (_, p) -> push!(places, p));
        push!(order, "c"); Jobs.release!(reg, c)
    )
    sleep(0.1)
    @test length(Jobs.describe(reg)) == 3                 # running a, waiting b, c
    @test startswith(Jobs.describe(reg)[1], "running: unit (/r1)")
    @test Jobs.busy(reg)
    Jobs.release!(reg, a)                                 # the lock goes to b, then to c
    wait(tb)
    wait(tc)
    @test order == ["b", "c"]                             # first come, first served
    @test places == [1, 2]
    @test !Jobs.busy(reg)
    @test !Jobs.inherits(reg, a.token)                    # a finished token is not honoured
    # a client that goes away leaves the queue
    @test Jobs.acquire!(reg, a)
    t = @async Jobs.acquire!(reg, b)
    sleep(0.1)
    @test Jobs.cancel!(reg, b)
    @test !fetch(t)
    @test !Jobs.cancel!(reg, b)
    @test length(Jobs.describe(reg)) == 1
    Jobs.release!(reg, a)
    # the status shows the places and the seconds since the last output
    @test Jobs.acquire!(reg, a)
    t = @async Jobs.acquire!(reg, b)
    sleep(0.1)
    old = Jobs.describe(reg; now = a.started + 90)
    @test occursin("last output 90 s ago", old[1])
    Jobs.touch!(reg)
    @test occursin("last output 0 s ago", Jobs.describe(reg; now = a.activity[])[1])
    @test occursin("(place 1)", old[2])
    # a command is ended by its place: 0 is the running one, 1 and up wait
    @test Jobs.cancel_place!(reg, 2) === nothing
    @test Jobs.cancel_place!(reg, 1) === b
    @test !fetch(t)
    killed = Ref{Any}(nothing)
    a.proc[] = :proc
    @test Jobs.cancel_place!(reg, 0; kill = p -> killed[] = p) === a
    @test killed[] === :proc
    Jobs.release!(reg, a)
    @test Jobs.cancel_place!(reg, 0) === nothing
    Jobs.count_run!(reg, 1)
    @test Jobs.busy(reg)
    Jobs.count_run!(reg, -1)
    @test !Jobs.busy(reg)
end

@testset "jobs: system locks are all or none, refused at once, released at exit" begin
    reg = Jobs.Registry()
    a = Jobs.Job("gh-ci", "/x")
    b = Jobs.Job("gh-ci", "/y")
    Jobs.take_systems!(reg, a, ["windows-x64", "macos-arm64"])
    # a busy system refuses the whole set: linux-x64 is not taken either
    err = try
        Jobs.take_systems!(reg, b, ["linux-x64", "macos-arm64"])
        nothing
    catch e
        e
    end
    @test err isa Jobs.Busy && err.system == "macos-arm64" && err.job === a
    @test [s for (s, _) in reg.systems] == ["windows-x64", "macos-arm64"]
    # a disjoint set runs at the same time as the first
    Jobs.take_systems!(reg, b, ["linux-x64"])
    @test Jobs.busy(reg)
    lines = Jobs.describe(reg; now = a.started + 5)
    @test "gh-ci: windows-x64, macos-arm64 (of /x, 5 s)" in lines
    @test "gh-ci: linux-x64 (of /y, 5 s)" in lines
    # the heavy lock is separate from the system locks
    c = Jobs.Job("unit", "/z")
    @test Jobs.acquire!(reg, c)
    Jobs.release!(reg, c)
    # the locks end with their job
    Jobs.release_systems!(reg, a)
    @test [s for (s, _) in reg.systems] == ["linux-x64"]
    Jobs.release_systems!(reg, b)
    @test !Jobs.busy(reg) && isempty(Jobs.describe(reg))
    # a system tool is never on the heavy list, and the heavy list has ci-run
    @test "gh-ci" in Jobs.SYSTEM_TOOLS && !("gh-ci" in Jobs.HEAVY)
    @test "ci-run" in Jobs.HEAVY && !("ci-run" in Jobs.SYSTEM_TOOLS)
end

@testset "jobs: release_one! gives back one system; a second release does nothing" begin
    reg = Jobs.Registry()
    a = Jobs.Job("gh-ci", "/x")
    b = Jobs.Job("gh-ci", "/y")
    Jobs.take_systems!(reg, a, ["windows-x64", "macos-arm64"])
    Jobs.release_one!(reg, a, "windows-x64")
    @test [s for (s, _) in reg.systems] == ["macos-arm64"]
    # the released system is free for another job; the held one is still refused
    Jobs.take_systems!(reg, b, ["windows-x64"])
    err = try
        Jobs.take_systems!(reg, b, ["macos-arm64"])
        nothing
    catch e
        e
    end
    @test err isa Jobs.Busy && err.system == "macos-arm64" && err.job === a
    # a job releases only the systems it holds: a does not release windows-x64 of b
    Jobs.release_one!(reg, a, "windows-x64")
    owner = [j for (s, j) in reg.systems if s == "windows-x64"]
    @test owner == [b]
    Jobs.release_one!(reg, a, "macos-arm64")
    Jobs.release_one!(reg, a, "macos-arm64")                 # idempotent
    @test [s for (s, _) in reg.systems] == ["windows-x64"]
    lines = Jobs.describe(reg; now = b.started + 1)
    @test lines == ["gh-ci: windows-x64 (of /y, 1 s)"]
    Jobs.release_systems!(reg, b)
    @test !Jobs.busy(reg)
end

@testset "the launcher and the daemon agree on the heavy tools" begin
    text = read(joinpath(@__DIR__, "..", "bysl.jl"), String)
    m = match(r"const HEAVY = \(([^)]*)\)", text)
    @test m !== nothing
    names = Tuple(String.(strip.(replace.(split(m[1], ','), r"[\s\"]" => ""))))
    @test Set(filter(!isempty, collect(names))) == Set(Jobs.HEAVY)
    m = match(r"const SYSTEM_TOOLS = \(([^)]*)\)", text)
    @test m !== nothing
    tools = Tuple(String.(strip.(replace.(split(m[1], ','), r"[\s\"]" => ""))))
    @test Set(filter(!isempty, collect(tools))) == Set(Jobs.SYSTEM_TOOLS)
end

@testset "the launcher exits with a Windows status above typemax(Int32)" begin
    text = read(joinpath(@__DIR__, "..", "bysl.jl"), String)
    m = match(r"^exit_status\(.*$"m, text)
    @test m !== nothing
    exit_status = eval(Meta.parse(m.match))
    @test exit_status(0) == 0
    @test exit_status(3) == 3
    @test exit_status(0xC0000142 % Int) == reinterpret(Int32, 0xC0000142)
end

@testset "the client sends its PATH and the tool variables, never others" begin
    text = read(joinpath(@__DIR__, "..", "bysl.jl"), String)
    m = match(r"^function request_env\(.*?^end$"ms, text)
    @test m !== nothing
    env_of = eval(Meta.parse(m.match))
    caller = Dict(
        "Path" => "C:\\client\\bin",                 # Windows names the variable Path
        "BAYSOL_ROOT" => "/r", "BYSL_LOCK_TOKEN" => "tok", "BIOME" => "b",
        "NO_COLOR" => "1", "JULIA" => "/j", "JULIA_DEPOT_PATH" => "/d",
        "UV_CACHE_DIR" => "/u", "GITHUB_ACTIONS" => "true",
        "BAYSOL_BROKEN" => "a\nb", "HOME" => "/home/me", "PATHEXT" => ".EXE",
    )
    sent = Base.invokelatest(env_of, caller)
    @test "PATH=C:\\client\\bin" in sent
    @test "BAYSOL_ROOT=/r" in sent
    @test "BYSL_LOCK_TOKEN=tok" in sent
    @test "BIOME=b" in sent
    @test "NO_COLOR=1" in sent
    @test "JULIA=/j" in sent
    @test "JULIA_DEPOT_PATH=/d" in sent
    @test "UV_CACHE_DIR=/u" in sent
    @test "GITHUB_ACTIONS=true" in sent   # the clean room picks its runner mode by it
    @test !any(startswith("HOME="), sent)
    @test !any(startswith("PATHEXT="), sent)
    @test !any(startswith("Path="), sent)
    @test !any(startswith("BAYSOL_BROKEN="), sent)
    # a PATH with a newline is skipped: the daemon keeps its own
    newline = Base.invokelatest(env_of, Dict("PATH" => "a\nb"))
    @test isempty(filter(startswith("PATH="), newline))
    # the session of the caller is always sent, empty for a plain terminal
    @test "BYSL_SESSION=" in sent
    claude = Base.invokelatest(env_of, Dict("CLAUDE_CODE_SESSION_ID" => "s1"))
    @test "BYSL_SESSION=s1" in claude
    own = Base.invokelatest(env_of,
        Dict("BYSL_SESSION" => "mine", "CLAUDE_CODE_SESSION_ID" => "s1"))
    @test filter(startswith("BYSL_SESSION="), own) == ["BYSL_SESSION=mine"]
end

function process_alive(pid)
    Platform.iswindows() ?
    occursin(string(pid), read(ignorestatus(`tasklist /FI "PID eq $pid" /NH`), String)) :
    success(`kill -0 $pid`)
end

# One request the way `bysl.jl` makes it: (status, stdout, stderr).
function request(socket, state, args; env = String[])
    id = string("t", rand(1:(10^6)))
    err = Sockets.connect(socket)
    println(err, "ERR ", id)
    out = Sockets.connect(socket)
    io = IOBuffer()
    println(io, "bysl1\n", id, "\n", pwd(), "\n", length(env))
    foreach(l -> println(io, l), env)
    println(io, length(args))
    foreach(a -> println(io, a), args)
    write(out, take!(io))
    te = @async read(err, String)
    o = read(out, String)
    e = fetch(te)
    file = joinpath(state, "status.$id")
    status = isfile(file) ? parse(Int, strip(read(file, String))) : -1
    return status, o, e
end


# Prints the token it was given (the tool "unit" also writes it to `state/token`), the
# time it starts and ends, sleeps ARGS[2] seconds and exits with status ARGS[3].
fake_launcher(state) =
    (root, args, julia) -> begin
        code = """
            token = get(ENV, "BYSL_LOCK_TOKEN", "")
            println("token=", token)
        println("pid=", getpid())
        flush(stdout)
            ARGS[1] == "unit" && write(joinpath(ARGS[4], "token"), token)
            println("start=", time())
            sleep(parse(Float64, ARGS[2]))
            println("end=", time())
            exit(parse(Int, ARGS[3]))
            """
        `$(Base.julia_cmd()) --startup-file=no -e $code $args $state`
    end

# One line request of the daemon (`JOBS`, `CANCEL n`): its reply, without the last newline.
function ask_daemon(socket, message)
    s = Sockets.connect(socket)
    println(s, message)
    reply = read(s, String)
    close(s)
    return chomp(reply)
end

field(text, name) = parse(Float64, match(Regex("$name=(\\S*)"), text)[1])

@testset "daemon: one heavy command at a time, sub processes inherit" begin
    state = mktempdir()
    socket =
        Platform.iswindows() ? "\\\\.\\pipe\\bysl-test-$(rand(1:10^8))" :
        joinpath(state, "sock")
    srv = @async Server.serve(state, socket; idle = 0, launcher = fake_launcher(state))
    for _ in 1:100
        isfile(joinpath(state, "started")) && break
        sleep(0.1)
    end
    @test isfile(joinpath(state, "started"))
    @test split(read(joinpath(state, "started"), String), "\n")[2] == Server.OWN_ROOT
    cd(state) do
        # two heavy commands at once: the second waits for the first, and says so
        t1 = @async request(socket, state, ["unit", "2.0", "3"])
        sleep(1.0)
        t2 = @async request(socket, state, ["fits", "0.1", "0"])
        s1, o1, _ = fetch(t1)
        s2, o2, e2 = fetch(t2)
        @test s1 == 3                              # the status of the tool comes back
        @test s2 == 0
        @test occursin("waiting for `bysl unit`", e2)
        @test field(o2, "start") >= field(o1, "end")
        # a call with the token of the running command is its sub process: no waiting
        rm(joinpath(state, "token"); force = true)
        t3 = @async request(socket, state, ["unit", "4.0", "0"])
        for _ in 1:100
            isfile(joinpath(state, "token")) && filesize(joinpath(state, "token")) > 0 &&
                break
            sleep(0.1)
        end
        token = read(joinpath(state, "token"), String)
        @test !isempty(token)
        s4, o4, _ = request(socket, state, ["fits", "0.1", "0"];
            env = ["BYSL_LOCK_TOKEN=$token"])
        @test s4 == 0
        @test occursin("token=$token", o4)
        _, o3, _ = fetch(t3)
        @test field(o4, "end") < field(o3, "end")  # it ran while the holder ran
        # a light command of another checkout is a sub process and never waits
        s5, _, _ = request(socket, state, ["fmt", "0.0", "0"];
            env = ["BYSL_CHECKOUT=" * joinpath(state, "elsewhere")])
        @test s5 == 0
        # a client that goes away takes its command with it, and the lock goes free
        err = Sockets.connect(socket)
        println(err, "ERR gone")
        out = Sockets.connect(socket)
        write(out, "bysl1\ngone\n$(pwd())\n0\n3\nunit\n60\n0\n")
        readline(out)                                   # token=
        pid = parse(Int, split(readline(out), '=')[2])
        @test process_alive(pid)
        close(out)
        close(err)
        for _ in 1:100
            process_alive(pid) || break
            sleep(0.1)
        end
        if process_alive(pid)    # say what the process is: a zombie, or still running
            status = "/proc/$pid/status"
            println("daemon test: process $pid still alive after the client left: ",
                isfile(status) ?
                join(filter(l -> startswith(l, r"State|PPid|Name"),
                    readlines(status)), "; ") : "no /proc entry")
        end
        @test !process_alive(pid)
        s6, _, _ = request(socket, state, ["fits", "0.1", "0"])
        @test s6 == 0                                   # the lock is free again
        # `bysl daemon cancel` ends the running command and frees the lock
        t7 = @async request(socket, state, ["unit", "60", "0"])
        for _ in 1:100
            isfile(joinpath(state, "token")) && filesize(joinpath(state, "token")) > 0 &&
                break
            sleep(0.1)
        end
        sleep(1.0)
        jobs = ask_daemon(socket, "JOBS")
        @test occursin("running: unit", jobs) && occursin("last output", jobs)
        @test ask_daemon(socket, "CANCEL 0") == "cancelled `bysl unit`"
        s7, _, _ = fetch(t7)
        @test s7 != 0
        @test ask_daemon(socket, "CANCEL 0") == "none"
        s8, _, _ = request(socket, state, ["fits", "0.1", "0"])
        @test s8 == 0
    end
    s = Sockets.connect(socket)
    println(s, "STOP")
    close(s)
    for _ in 1:100
        istaskdone(srv) && break
        sleep(0.1)
    end
    @test istaskdone(srv)
end

@testset "daemon: a sub process gets the PATH and the tool variables of the client" begin
    state = mktempdir()
    socket =
        Platform.iswindows() ? "\\\\.\\pipe\\bysl-test-$(rand(1:10^8))" :
        joinpath(state, "sock")
    # prints what the sub process sees: the daemon's own PATH differs from the client's
    code = """
        println("path=", get(ENV, "PATH", ""))
        println("mark=", get(ENV, "BAYSOL_TEST_MARK", ""))
        """
    launcher = (root, args, julia) -> `$(Base.julia_cmd()) --startup-file=no -e $code`
    srv = @async Server.serve(state, socket; idle = 0, launcher)
    for _ in 1:100
        isfile(joinpath(state, "started")) && break
        sleep(0.1)
    end
    @test isfile(joinpath(state, "started"))
    client_path = joinpath(state, "client-bin")
    @test client_path != get(ENV, "PATH", "")
    cd(state) do
        s, o, _ = request(socket, state, ["fmt"];
            env = [
                "BYSL_CHECKOUT=" * joinpath(state, "elsewhere"),
                "PATH=" * client_path,
                "BAYSOL_TEST_MARK=client",
            ])
        @test s == 0
        @test occursin("path=$client_path\n", o)
        @test occursin("mark=client\n", o)
    end
    s = Sockets.connect(socket)
    println(s, "STOP")
    close(s)
    for _ in 1:100
        istaskdone(srv) && break
        sleep(0.1)
    end
    @test istaskdone(srv)
end

@testset "daemon: gh-ci takes the system locks, refuses busy ones, ends a left run" begin
    state = mktempdir()
    socket =
        Platform.iswindows() ? "\\\\.\\pipe\\bysl-test-$(rand(1:10^8))" :
        joinpath(state, "sock")
    # the child appends its arguments to `args.txt`; it sleeps BAYSOL_TEST_SLEEP seconds and
    # leaves the state file (BYSL_GHCI_STATE) when BAYSOL_TEST_LEAVE is 1
    code = """
        open(joinpath(ENV["BAYSOL_TEST_STATE"], "args.txt"), "a") do io
            println(io, join(ARGS, " | "))
        end
        sleep(parse(Float64, get(ENV, "BAYSOL_TEST_SLEEP", "0")))
        get(ENV, "BAYSOL_TEST_LEAVE", "") == "1" && write(ENV["BYSL_GHCI_STATE"], "{}")
        exit(0)
        """
    launcher = (root, args, julia) -> `$(Base.julia_cmd()) --startup-file=no -e $code $args`
    srv = @async Server.serve(state, socket; idle = 0, launcher)
    for _ in 1:100
        isfile(joinpath(state, "started")) && break
        sleep(0.1)
    end
    @test isfile(joinpath(state, "started"))
    base = ["BAYSOL_TEST_STATE=$state"]
    cd(state) do
        t1 = @async request(socket, state, ["gh-ci", "windows-x64", "macos-arm64"];
            env = [base; "BAYSOL_TEST_SLEEP=3"])
        sleep(1.0)
        # the status shows the system locks with their holder
        @test occursin("gh-ci: windows-x64, macos-arm64", ask_daemon(socket, "JOBS"))
        # a busy system refuses the call at once, with status 3, and names the system
        s2, o2, e2 = request(socket, state, ["gh-ci", "macos-arm64"]; env = base)
        @test s2 == 3
        @test occursin("system macos-arm64 is busy", o2 * e2)
        # a disjoint system runs while the first call runs
        s3, _, _ = request(socket, state, ["gh-ci", "linux-x64"]; env = base)
        @test s3 == 0
        s1, _, _ = fetch(t1)
        @test s1 == 0
        # the locks end with the call: the busy system is free again
        s4, _, _ = request(socket, state, ["gh-ci", "macos-arm64"]; env = base)
        @test s4 == 0
        # a run that its child left behind is ended by the daemon: `gh-ci --finish FILE`
        s5, _, _ = request(socket, state, ["gh-ci", "linux-x64"];
            env = [base; "BAYSOL_TEST_LEAVE=1"])
        @test s5 == 0
        lines = readlines(joinpath(state, "args.txt"))
        @test any(l -> startswith(l, "gh-ci | --finish | "), lines)
        # a dry run takes no lock: the busy system stays free for a real call
        s6, _, _ = request(socket, state, ["gh-ci", "--dry-run", "macos-arm64"]; env = base)
        @test s6 == 0
    end
    s = Sockets.connect(socket)
    println(s, "STOP")
    close(s)
    for _ in 1:100
        istaskdone(srv) && break
        sleep(0.1)
    end
    @test istaskdone(srv)
end

@testset "daemon: a released line gives back one system lock while the call runs" begin
    state = mktempdir()
    socket =
        Platform.iswindows() ? "\\\\.\\pipe\\bysl-test-$(rand(1:10^8))" :
        joinpath(state, "sock")
    # the child prints `released: <system>` for each system of BAYSOL_TEST_RELEASE, then
    # sleeps BAYSOL_TEST_SLEEP seconds, like the controller does when a system ends
    code = """
        open(joinpath(ENV["BAYSOL_TEST_STATE"], "args.txt"), "a") do io
            println(io, join(ARGS, " | "))
        end
        for s in split(get(ENV, "BAYSOL_TEST_RELEASE", ""))
            println("released: ", s, " (its jobs ended; the lock is free)")
        end
        flush(stdout)
        sleep(parse(Float64, get(ENV, "BAYSOL_TEST_SLEEP", "0")))
        exit(0)
        """
    launcher = (root, args, julia) -> `$(Base.julia_cmd()) --startup-file=no -e $code $args`
    srv = @async Server.serve(state, socket; idle = 0, launcher)
    for _ in 1:100
        isfile(joinpath(state, "started")) && break
        sleep(0.1)
    end
    @test isfile(joinpath(state, "started"))
    base = ["BAYSOL_TEST_STATE=$state"]
    cd(state) do
        t1 = @async request(socket, state, ["gh-ci", "windows-x64", "macos-arm64"];
            env = [base; "BAYSOL_TEST_RELEASE=windows-x64"; "BAYSOL_TEST_SLEEP=8"])
        # wait until the call holds both locks, then until the released line gives one back
        for _ in 1:300
            occursin("windows-x64", ask_daemon(socket, "JOBS")) && break
            sleep(0.1)
        end
        for _ in 1:300
            occursin("windows-x64", ask_daemon(socket, "JOBS")) || break
            sleep(0.1)
        end
        jobs = ask_daemon(socket, "JOBS")
        @test !occursin("windows-x64", jobs) && occursin("macos-arm64", jobs)
        # the released system is free for another call; the held one is still busy
        s2, _, _ = request(socket, state, ["gh-ci", "windows-x64"]; env = base)
        @test s2 == 0
        s3, o3, e3 = request(socket, state, ["gh-ci", "macos-arm64"]; env = base)
        @test s3 == 3
        @test occursin("system macos-arm64 is busy", o3 * e3)
        s1, o1, _ = fetch(t1)
        @test s1 == 0
        @test occursin("released: windows-x64 (its jobs ended; the lock is free)", o1)
    end
    s = Sockets.connect(socket)
    println(s, "STOP")
    close(s)
    for _ in 1:100
        istaskdone(srv) && break
        sleep(0.1)
    end
    @test istaskdone(srv)
end

# A process that ignores SIGTERM must still end: `kill_tree` sends SIGKILL after a grace.
# Julia itself ends on SIGTERM whatever its signal table says, so the process is a POSIX sh
# (on every system but Windows, where taskkill ends a tree).
@testset "kill_tree ends a process that ignores SIGTERM" begin
    sh = Platform.iswindows() ? nothing : Platform.which("sh")
    if Platform.iswindows()
        println("skipped: kill_tree with SIGTERM (taskkill ends a tree on Windows)")
    else
        sh === nothing && error("install sh: run `bysl deps`")
        script = "trap '' TERM; echo ready; while :; do sleep 1; done"
        out = Pipe()
        proc = run(pipeline(detach(`$sh -c $script`); stdout = out); wait = false)
        close(out.in)
        @test readline(out) == "ready"          # the trap is set from here on
        t0 = time()
        Server.kill_tree(proc)
        @test timedwait(() -> !process_running(proc), 10.0) == :ok
        @test time() - t0 >= Server.KILL_GRACE - 0.5   # it waited for SIGTERM first
        @test time() - t0 < Server.KILL_GRACE + 30
    end
end
