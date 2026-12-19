# SPDX-License-Identifier: GPL-3.0-or-later

# The daemon behind the launcher `dev/bysl.jl`: a Julia process that stays alive with the
# tools compiled, so a command costs milliseconds instead of a start-up and a compile.
# One daemon serves every checkout and worktree of the user. A light command of its own
# checkout runs inside it; every other command runs as a sub process of the daemon, a heavy
# one (`Jobs.HEAVY`) only while it holds the lock of the daemon.
module Server

using Sockets

using ..Dev
using ..Platform: Platform
using ..Common: clear_cache!
using ..Jobs: Jobs

"The checkout this daemon was started from (its tools are the ones compiled in it)."
const OWN_ROOT = dirname(dirname(@__DIR__))

# The stderr connections waiting for their command, by id.
const ERR_SOCKETS = Dict{String,IO}()
const ERR_LOCK = ReentrantLock()
const WORK = ReentrantLock()

function read_request(sock)
    id = readline(sock)
    cwd = readline(sock)
    env = [readline(sock) for _ in 1:parse(Int, readline(sock))]
    args = [readline(sock) for _ in 1:parse(Int, readline(sock))]
    return id, cwd, env, args
end

function take_err(id)
    waited = timedwait(() -> lock(() -> haskey(ERR_SOCKETS, id), ERR_LOCK), 3.0)
    waited === :ok || return nothing
    return lock(() -> pop!(ERR_SOCKETS, id), ERR_LOCK)
end

same_root(a, b) =
    Platform.iswindows() ?
    lowercase(normpath(a)) == lowercase(normpath(b)) : normpath(a) == normpath(b)

"""
    launch_tool(root, args, julia) -> Cmd

The command that runs the tool `args` of the checkout `root` in a Julia process of its own.
"""
function launch_tool(root, args, julia)
    expr = "using Dev; exit(Dev.main(ARGS[1], ARGS[2:end]))"
    return `$julia --startup-file=no --project=$(joinpath(root, "dev")) -e $expr $args`
end

"The seconds that a process gets to end after SIGTERM before SIGKILL ends it."
const KILL_GRACE = 3.0

# Ends a process and everything it started.
function kill_tree(proc)
    pid = getpid(proc)
    if Platform.iswindows()
        run(
            pipeline(ignorestatus(`taskkill /PID $pid /T /F`); stdout = devnull,
                stderr = devnull),
        )
    else
        ccall(:kill, Cint, (Cint, Cint), -pid, 15)   # the group (`detach` made one)
        # A process that does not end on SIGTERM (Julia handles that signal on its own
        # event loop, so a blocked process can ignore it for long) is ended by SIGKILL.
        # The group is signalled in any case: a member can outlive its leader.
        deadline = time() + KILL_GRACE
        while process_running(proc) && time() < deadline
            sleep(0.05)
        end
        ccall(:kill, Cint, (Cint, Cint), -pid, 9)
        process_running(proc) && kill(proc, 9)
    end
    return nothing
end

# `on_line` (when given) gets each complete line of the output, without its line end.
function relay(from, to; touch = () -> nothing, on_line = nothing)
    pending = ""
    try
        while !eof(from)
            data = readavailable(from)
            write(to, data)
            touch()
            on_line === nothing && continue
            pending *= String(data)
            while (i = findfirst('\n', pending)) !== nothing
                on_line(pending[1:prevind(pending, i)])
                pending = pending[nextind(pending, i):end]
            end
            length(pending) > 65536 && (pending = "")   # a line that never ends
        end
    catch e
        e isa Union{Base.IOError,EOFError} || rethrow()
    end
end

# Runs the command as a sub process of the daemon. A heavy command first takes the lock
# (and queues behind the running one) unless it carries the token of the command that
# holds it: then it is a sub process of that command and inherits the lock.
# Runs a command and relays its output to `out`; returns its exit status.
function run_relayed(cmd, out)
    so = Pipe()
    se = Pipe()
    proc = run(pipeline(cmd; stdin = devnull, stdout = so, stderr = se); wait = false)
    close(so.in)
    close(se.in)
    relays = [@async(relay(so, out)), @async(relay(se, out))]
    wait(proc)
    foreach(wait, relays)
    return proc.termsignal == 0 ? proc.exitcode : 1
end

# Runs the command as a sub process of the daemon. A heavy command first takes the lock
# (and queues behind the running one) unless it carries the token of the command that
# holds it: then it is a sub process of that command and inherits the lock. A system tool
# (`Jobs.SYSTEM_TOOLS`) takes the lock of each system it names, all or none, and is
# refused at once when one is busy. Its state file (`state`) lets the daemon end its run
# when the client went away before the tool could end it itself.
function run_sub(sock, err, reg, launcher, root, cwd, env, args; heavy, state)
    out = something(err, sock)
    token = get(env, "BYSL_LOCK_TOKEN", "")
    job = nothing
    held = nothing
    systems =
        first(args) in Jobs.SYSTEM_TOOLS ?
        Dev.GhCi.lock_systems(args[2:end]) : String[]
    if !isempty(systems)
        held = Jobs.Job(first(args), root)
        try
            Jobs.take_systems!(reg, held, systems)
        catch e
            e isa Jobs.Busy || rethrow()
            println(out, "bysl: system ", e.system, " is busy: `bysl ", held.tool, "` of ",
                e.job.root, " holds it (see `bysl daemon status`)")
            return 3
        end
    end
    if !heavy
        token = ""
    elseif !Jobs.inherits(reg, token)    # else: a sub process of the running command
        job = Jobs.Job(first(args), root)
        token = job.token
        # a client that goes away while it waits leaves the queue
        @async begin
            try
                eof(sock)
            catch
            end
            Jobs.cancel!(reg, job)
        end
        got = Jobs.acquire!(
            reg,
            job;
            waiting = (holder, place) -> println(out, "bysl: waiting for ",
                holder === nothing ? "the lock" :
                "`bysl $(holder.tool)` of " * holder.root,
                " (place $place in the queue)"),
        )
        got || return 1
    end
    Jobs.count_run!(reg, 1)
    ghci = held === nothing ? nothing : joinpath(state, "gh-ci-$(held.token).json")
    julia = get(env, "JULIA", get(ENV, "JULIA", "julia"))
    pass = ["BYSL_CHECKOUT" => root, "BYSL_LOCK_TOKEN" => token]
    ghci === nothing || push!(pass, "BYSL_GHCI_STATE" => ghci)
    for (k, v) in env
        k in ("BYSL_CHECKOUT", "BYSL_LOCK_TOKEN", "BYSL_GHCI_STATE") || push!(pass, k => v)
    end
    try
        cmd = Cmd(addenv(launcher(root, args, julia), pass...); dir = cwd)
        Platform.iswindows() || (cmd = detach(cmd))
        so = Pipe()
        se = Pipe()
        proc = run(pipeline(cmd; stdin = devnull, stdout = so, stderr = se); wait = false)
        close(so.in)
        close(se.in)
        job === nothing || (job.proc[] = proc)
        touch = () -> Jobs.touch!(reg)
        # a `released: <system>` line of the controller gives back that system lock
        on_line =
            held === nothing ? nothing :
            line -> begin
                system = Dev.GhCi.released_system(line)
                system === nothing || Jobs.release_one!(reg, held, system)
            end
        relays = [@async(relay(so, sock; touch, on_line)), @async(relay(se, out; touch))]
        # a client that went away (^c) takes its command with it
        @async begin
            try
                eof(sock)
            catch
            end
            process_running(proc) && kill_tree(proc)
        end
        wait(proc)
        foreach(wait, relays)
        return proc.termsignal == 0 ? proc.exitcode : 1
    finally
        # the client went away before the tool ended its run: end the run here
        if ghci !== nothing && isfile(ghci)
            cleanup = Cmd(addenv(launcher(root, ["gh-ci", "--finish", ghci], julia),
                pass...); dir = root)
            run_relayed(cleanup, out)
        end
        held === nothing || Jobs.release_systems!(reg, held)
        Jobs.count_run!(reg, -1)
        job === nothing || Jobs.release!(reg, job)
    end
end

function run_inline(sock, err, cwd, env, args)
    status = 1
    lock(WORK) do
        pairs = [Pair(split(e, '='; limit = 2)...) for e in env]
        withenv(pairs...) do
            cd(cwd) do
                redirect_stdout(sock) do
                    redirect_stderr(something(err, sock)) do
                        status = try
                            Dev.main(first(args), args[2:end])
                        catch e
                            showerror(stderr, e, catch_backtrace())
                            println(stderr)
                            1
                        end
                    end
                end
            end
        end
    end
    return status
end

function run_command(sock, state, reg, launcher)
    id, cwd, env, args = read_request(sock)
    err = take_err(id)
    status = 1
    try
        envd = Dict{String,String}(
            k => v for (k, v) in (split(e, '='; limit = 2) for e in env)
        )
        root = get(envd, "BYSL_CHECKOUT", OWN_ROOT)
        heavy = first(args) in Jobs.HEAVY
        system = first(args) in Jobs.SYSTEM_TOOLS
        status = if heavy || system || !same_root(root, OWN_ROOT)
            run_sub(sock, err, reg, launcher, root, cwd, envd, args; heavy, state)
        else
            run_inline(sock, err, cwd, env, args)
        end
    catch e
        e isa Union{Base.IOError,EOFError} || @error "command failed" exception = e
    finally
        write(joinpath(state, "status.$id"), string(status))
        err === nothing || close(err)
        close(sock)
    end
end

"""
    serve(state, socket; idle = 8 * 3600, launcher = launch_tool)

Runs the daemon on `socket` (a socket path, or a pipe name on Windows), keeping its start
stamp `state/started` (its pid, then its checkout) and the status files of the commands in
the directory `state`; it stops on `STOP` (not while a command runs or waits) or after
`idle` seconds without a command (0: never; a dev session can be much longer than half an
hour, so the default is 8 hours). `launcher` builds the command of a sub process.
"""
function serve(state::AbstractString, socket::AbstractString; idle::Real = 8 * 3600,
    launcher = launch_tool)
    mkpath(state)
    Platform.iswindows() || rm(socket; force = true)
    server = listen(socket)
    Platform.iswindows() || chmod(socket, 0o600)
    write(joinpath(state, "started"), string(getpid(), "\n", OWN_ROOT))
    reg = Jobs.Registry()
    last = Ref(time())
    @async while isopen(server)
        sleep(5)
        (idle > 0 && time() - last[] > idle && !islocked(WORK) && !Jobs.busy(reg)) &&
            close(server)
    end
    try
        while true
            sock = accept(server)
            @async try
                last[] = time()
                head = readline(sock)
                if startswith(head, "ERR ")
                    lock(() -> ERR_SOCKETS[head[5:end]] = sock, ERR_LOCK)
                elseif head == "bysl1"
                    run_command(sock, state, reg, launcher)
                elseif head == "PING"
                    println(sock, "pong")
                    close(sock)
                elseif head == "BUSY"
                    println(sock, Jobs.busy(reg) ? "yes" : "no")
                    close(sock)
                elseif head == "JOBS"
                    foreach(l -> println(sock, l), Jobs.describe(reg))
                    close(sock)
                elseif startswith(head, "CANCEL ")
                    place = tryparse(Int, strip(head[8:end]))
                    job =
                        place === nothing ? nothing :
                        Jobs.cancel_place!(reg, place; kill = kill_tree)
                    println(sock, job === nothing ? "none" : "cancelled `bysl $(job.tool)`")
                    close(sock)
                elseif head == "STOP"
                    if Jobs.busy(reg)
                        println(sock, "busy")
                        close(sock)
                    else
                        close(sock)
                        close(server)
                    end
                else
                    close(sock)
                end
                last[] = time()
            catch e
                e isa Union{EOFError,Base.IOError} || @error "request failed" exception = e
                isopen(sock) && close(sock)
            end
        end
    catch e
        e isa Union{Base.IOError,EOFError} || rethrow()
    finally
        isopen(server) && close(server)
        Platform.iswindows() || rm(socket; force = true)
        rm(joinpath(state, "started"); force = true)
        # Removes the cache files the programs it ran made, except structures and
        # components (see `clear_cache!`).
        n = clear_cache!()
        println(stderr, "bysl daemon: cleared ", n, " cache files")
    end
    return nothing
end

end
