#!/usr/bin/env -S julia --startup-file=no -O0 --compile=min
# SPDX-License-Identifier: GPL-3.0-or-later

# The launcher of the dev tools, one script for Linux, macOS and Windows:

using Sockets

const HERE = dirname(abspath(@__FILE__))
const ROOT = dirname(HERE)

# The one module that detects the operating system (shared by relative path).
include(joinpath(ROOT, "platform", "platform.jl"))
const PKG = HERE
const JULIA_EXE = get(ENV, "JULIA", "julia")

# One daemon per user, for every checkout and
# worktree: it holds the lock of the heavy tools.
const USER = Platform.user_id()
const STATE_DIR =
    Platform.iswindows() ? joinpath(Platform.runtime_home(), "bysl") :
    joinpath(Platform.runtime_home(), "bysl-$USER")
const SOCKET =
    Platform.iswindows() ? "\\\\.\\pipe\\bysl-$USER" : joinpath(STATE_DIR, "sock")
const STARTED_FILE = joinpath(STATE_DIR, "started")
const LOG_FILE = joinpath(STATE_DIR, "log")

# The memory-heavy tools: the daemon runs one at a time (the list of `Jobs.HEAVY`).
const HEAVY = ("fits", "docs", "unit", "test", "precommit", "vis", "assets", "pkg",
    "cleanroom", "ci-run")

# The tools that hold a lock per system (`Jobs.SYSTEM_TOOLS`): a daemon command only.
const SYSTEM_TOOLS = ("gh-ci",)

# A Windows status such as 0xC0000142 is above `typemax(Int32)`: `exit` takes the bits.
exit_status(n::Integer) = n > typemax(Int32) ? reinterpret(Int32, UInt32(n)) : Int32(n)

# Runs the tool in a fresh Julia process, with this terminal, and exits with its status.
function run_direct(args)
    expr = "using Dev; exit(Dev.main(ARGS[1], ARGS[2:end]))"
    cmd = `$JULIA_EXE --startup-file=no --project=$PKG -e $expr $args`
    exit(exit_status(run(ignorestatus(cmd)).exitcode))
end

# The state of the five CI runners. This checkout's code asks GitHub, not the daemon.
function show_runners()
    flush(stdout)
    expr = "using Dev; Dev.CiStatus.print_status()"
    run(ignorestatus(`$JULIA_EXE --startup-file=no --project=$PKG -e $expr`))
    return nothing
end

# The daemon's reply to `message` (a line), or "" when it does not answer within `timeout`
# seconds.
function ask(message::String; timeout = 3.0)
    reply = Channel{String}(1)
    @async try
        s = Sockets.connect(SOCKET)
        println(s, message)
        put!(reply, readline(s))
        close(s)
    catch
        put!(reply, "")
    end
    timedwait(() -> isready(reply), timeout; pollint = 0.002) === :ok ? take!(reply) : ""
end

alive() = ask("PING") == "pong"

# The lines the daemon answers to `message`.
function ask_lines(message::String)
    s = Sockets.connect(SOCKET)
    println(s, message)
    lines = readlines(s)
    close(s)
    return lines
end

# Is a command running or waiting in the daemon? Then it is left alone.
busy() = ask("BUSY") != "no"

# Has a tool source of the checkout the daemon runs from changed since it started?
function stale()
    isfile(STARTED_FILE) || return false
    started = mtime(STARTED_FILE)
    lines = readlines(STARTED_FILE)
    pkg = length(lines) > 1 ? joinpath(lines[2], "dev") : PKG
    for target in (joinpath(pkg, "src"), joinpath(pkg, "Project.toml"))
        if isdir(target)
            for (dir, _, files) in walkdir(target), f in files
                mtime(joinpath(dir, f)) > started && return true
            end
        elseif isfile(target) && mtime(target) > started
            return true
        end
    end
    return false
end

function stop_daemon()
    alive() && ask("STOP"; timeout = 1.0)
    for _ in 1:50
        alive() || return true
        sleep(0.1)
    end
    return false
end

# Windows: a process started by this client inherits EVERY inheritable handle of the client,
# not only its stdin, stdout and stderr: the ends of the caller's pipes (`bysl ... | tail`)
# that the client itself inherited from its parents among them. The daemon lives for hours,
# so a pipe it inherited never ends and the caller waits for ever, long after this client
# has exited. Before the daemon is started no handle of this process stays inheritable (the
# client's own use of them is not affected, and the stdio that `run` gives the daemon is
# duplicated explicitly, not by inheritance).
function uninherit_handles()
    Platform.iswindows() || return nothing
    flags = Ref{UInt32}(0)
    for v in 4:4:16384
        h = Ptr{Cvoid}(v)
        ccall((:GetHandleInformation, "kernel32"), stdcall, Cint,
            (Ptr{Cvoid}, Ptr{UInt32}), h, flags) == 1 || continue
        flags[] & 0x1 == 0 && continue
        ccall((:SetHandleInformation, "kernel32"), stdcall, Cint,
            (Ptr{Cvoid}, UInt32, UInt32), h, 0x1, 0x0)    # HANDLE_FLAG_INHERIT off
    end
    return nothing
end

# The main checkout of this one: a linked worktree has a `.git` file that names
# `<main>/.git/worktrees/<name>`. The daemon always runs the code of the main checkout, so
# deleting a worktree never takes its code away.
function main_root()
    git = joinpath(ROOT, ".git")
    isfile(git) || return ROOT
    m = match(r"^gitdir:\s*(.+?)\s*$", readline(git))
    m === nothing && return ROOT
    dir = abspath(joinpath(ROOT, m[1]))
    main = dirname(dirname(dirname(dir)))
    return isdir(joinpath(main, "dev")) ? main : ROOT
end

# Windows: the daemon is created by the WMI service, so it is not a child of this terminal,
# of an ssh session or of a Claude session. A process that stays a child loses its console
# when the session ends and then every command it starts fails with status 0xC0000142.
# WMI gives the process the environment of the user, not that of this client: the code
# target and the Julia program go into the command line. Without them the daemon compiles
# the dev package again (2 min in each CI job).
function start_detached_windows(pkg, expr, idle)
    exe = get(ENV, "JULIA", joinpath(Sys.BINDIR, "julia.exe"))
    target = get(ENV, "JULIA_CPU_TARGET", "")
    set = isempty(target) ? "" : "set \"JULIA_CPU_TARGET=$target\"&& "
    line =
        "cmd.exe /c \"$set\"$exe\" --startup-file=no --project=\"$pkg\" -e \"$expr\" " *
        "\"$STATE_DIR\" \"$SOCKET\" $idle > \"$LOG_FILE\" 2>&1\""
    ps =
        "Invoke-CimMethod -ClassName Win32_Process -MethodName Create " *
        "-Arguments @{CommandLine=\$env:BYSL_LAUNCH} | Out-Null"
    cmd =
        addenv(`powershell -NoProfile -NonInteractive -Command $ps`, "BYSL_LAUNCH" => line)
    run(cmd)
    return nothing
end

function start_daemon()
    uninherit_handles()
    mkpath(STATE_DIR)
    Platform.iswindows() || chmod(STATE_DIR, 0o700)
    idle  = get(ENV, "BYSL_IDLE", "28800")
    expr1 = "using Dev;"
    expr2 = " Dev.Server.serve(ARGS[1], ARGS[2]; idle = parse(Int, ARGS[3]))"
    expr  = expr1 * expr2
    pkg   = joinpath(main_root(), "dev")
    if Platform.iswindows()
        start_detached_windows(pkg, expr, idle)
    else
        julia = `$JULIA_EXE --startup-file=no --project=$pkg`
        cmd = `$julia -e $expr $STATE_DIR $SOCKET $idle`
        log = open(LOG_FILE, "w")
        # `detach` puts the daemon in a process group of its own, so a ^c meant for a
        # command does not reach it and it outlives the terminal
        run(pipeline(detach(cmd); stdout = log, stderr = log); wait = false)
        close(log)
    end
    for _ in 1:3000   # a cold start compiles the dev package: up to 5 minutes
        alive() && return true
        sleep(0.1)
    end
    println(stderr, "bysl: the daemon did not start (see $LOG_FILE)")
    return false
end

# The variables of the caller that a command gets from the daemon: its PATH (Windows names
# it `Path`, sent as PATH) and the variables of the tools. A value with a newline is
# skipped, since the protocol sends one `k=v` per line.
function request_env(env::AbstractDict)
    names = ("BAYSOL_ROOT", "JULIA", "BIOME", "NO_COLOR", "BYSL_LOCK_TOKEN",
        "GITHUB_ACTIONS")
    prefixes = ("BAYSOL_", "BYSL_", "JULIA_", "UV_")
    out = String[]
    for (k, v) in env
        name = uppercase(k) == "PATH" ? "PATH" : k
        wanted = name == "PATH" || name in names || any(p -> startswith(k, p), prefixes)
        (wanted && !occursin('\n', v)) && push!(out, "$name=$v")
    end
    # the session of the caller (see ci-builds.jl). Always sent, so that a command never
    # takes the session of the shell that started the daemon
    haskey(env, "BYSL_SESSION") ||
        push!(out, "BYSL_SESSION=" * get(env, "CLAUDE_CODE_SESSION_ID", ""))
    return out
end

# Sends the command to the daemon, relays its output and returns its exit status.
function run_in_daemon(args)
    id = string(getpid(), ".", rand(1:32767))
    env = request_env(ENV)
    push!(env, "BYSL_CHECKOUT=$ROOT")
    # stderr travels on a connection of its own, stdout on the command's
    err = Sockets.connect(SOCKET)
    println(err, "ERR ", id)
    relay_err = @async try
        while !eof(err)
            write(stderr, readavailable(err))
        end
    catch e
        e isa Base.IOError || rethrow()
    end
    out = Sockets.connect(SOCKET)
    io = IOBuffer()
    println(io, "bysl1\n", id, "\n", pwd(), "\n", length(env))
    foreach(line -> println(io, line), env)
    println(io, length(args))
    foreach(a -> println(io, a), args)
    write(out, take!(io))
    # a reader that has gone away (`| head`) ends
    # the relay; the command finishes in the daemon
    try
        while !eof(out)
            write(stdout, readavailable(out))
        end
    catch e
        e isa Base.IOError || rethrow()
    end
    wait(relay_err)
    close(out)
    close(err)
    status_file = joinpath(STATE_DIR, "status.$id")
    isfile(status_file) || return 1
    status = parse(Int, strip(read(status_file, String)))
    rm(status_file; force = true)
    return status
end

const DAEMON_USAGE = """
usage: bysl daemon status|restart|cancel [place]

  status    the running and waiting commands, then each of the five CI runners:
            idle, polling, running, completed or failed. It asks GitHub (gh), so it
            also shows a run that a git push or another machine started.
  cancel N  end the running command (N = 0, the default) or take place N out
  restart   stop the daemon process and start it again (it starts by itself at the
            first command, and stops by itself after 8 hours without one)"""

function manage_daemon(sub)
    if sub == "restart"
        stop_daemon()
        start_daemon() && println("bysl: daemon running")
    elseif sub == "status"
        println(alive() ? "bysl: daemon running ($STATE_DIR)" : "bysl: no daemon")
        alive() && foreach(l -> println("  ", l), ask_lines("JOBS"))
        show_runners()
    elseif sub == "cancel"
        # place 0 (the default) is the running command, 1 and up are the waiting ones
        place = length(ARGS) >= 3 ? ARGS[3] : "0"
        reply = alive() ? ask("CANCEL $place") : "none"
        println(reply == "none" ? "bysl: no command at place $place" : "bysl: $reply")
        exit(reply == "none" ? 1 : 0)
    elseif sub in ("help", "--help", "-h")
        println(DAEMON_USAGE)
    else
        println(stderr, DAEMON_USAGE)
        exit(2)
    end
    exit(0)
end

function main(args)
    isempty(args) && (args = ["help"])
    args[1] == "daemon" && manage_daemon(get(args, 2, "status"))
    heavy = args[1] in HEAVY || args[1] in SYSTEM_TOOLS
    (haskey(ENV, "BYSL_DIRECT") && !heavy) && run_direct(args)
    for a in args
        if '\n' in a
            println(stderr, "bysl: an argument holds a newline")
            exit(2)
        end
    end
    # a heavy command never runs outside the daemon: its lock is what keeps two of them
    # from sharing the memory
    function fallback(why)
        heavy || run_direct(args)
        println(stderr, "bysl: $why; a heavy command needs the daemon ",
            "(bysl daemon restart)")
        exit(1)
    end
    if alive()
        if stale() && !busy()
            (stop_daemon() && start_daemon()) || fallback("the daemon did not restart")
        end
    else
        start_daemon() || fallback("the daemon did not start")
    end
    status = try
        run_in_daemon(args)
    catch
        fallback("the daemon went away")
    end
    exit(exit_status(status))
end

main(ARGS)
