# SPDX-License-Identifier: GPL-3.0-or-later

# The entry point: Sandbox launch and run, execute_plan, workload copies, dry run.

const SANDBOX_TASK = "baysol-cleanroom-sandbox"

"""
    sandbox_launch(config; session, exe, user) -> (; setup, teardown, wait)

The commands that start the Sandbox on `config`. It opens only on a desktop, and a
process of session 0 (a service, `ssh`, WMI: a detached build) has none: the Sandbox
is then started through a one-off task of `user` on the interactive logon (`schtasks
/IT`), and the task is deleted when the run is over. From a desktop session it is
started directly.
"""
function sandbox_launch(config::AbstractString;
    session = Platform.windows_session(), exe::AbstractString = sandbox_exe(),
    user::AbstractString = string(get(ENV, "USERDOMAIN", ""), "\\",
        get(ENV, "USERNAME", "")))
    if session === nothing || session != 0
        return (; setup = [`$exe $config`], teardown = Cmd[], wait = false)
    end
    task = SANDBOX_TASK
    program = "\"$exe\" \"$config\""
    return (;
        setup = [
            `schtasks /Create /TN $task /TR $program /SC ONCE /ST 00:00 /IT /RU $user /F`,
            `schtasks /Run /TN $task`,
        ],
        teardown = [`schtasks /Delete /TN $task /F`],
        wait = true,
    )
end

"""
    run_sandbox(installer, work; workload, project, io) -> Bool

Starts the Windows Sandbox with the configuration of [`sandbox_xml`](@ref) and waits (polls)
for the result file to end with `EXIT`. The plan has checked that the Sandbox is installed.
The fit runs only with a workload folder (as on Linux).
"""
function run_sandbox(installer::AbstractString, work::AbstractString;
    workload = nothing, project::AbstractString = "SASDMJ9", io::IO = stdout,
    timeout::Real = 3600)::Bool
    dir = joinpath(work, "sandbox")
    rm(dir; recursive = true, force = true)
    result = joinpath(dir, "result")
    mkpath(result)
    name = basename(installer)
    fit = workload !== nothing
    write(joinpath(result, "run.cmd"), sandbox_cmd(name, project; fit))
    config = joinpath(dir, "baysol-clean.wsb")
    write(
        config,
        sandbox_xml(; installer_dir = dirname(installer), result_dir = result,
            workload_dir = workload),
    )
    launch = sandbox_launch(config)
    for c in launch.setup
        Base.run(c; wait = launch.wait)
    end
    file = joinpath(result, "result.txt")
    done = () -> isfile(file) && occursin(r"(?m)^EXIT ", read(file, String))
    finished = timedwait(done, timeout; pollint = 2.0) === :ok
    for c in launch.teardown
        Base.run(ignorestatus(c))
    end
    finished ||
        (println(io, "FAIL    sandbox: no EXIT line in $timeout s"); return false)
    ok, detail = sandbox_result(read(file, String); fit)
    println(io, ok ? "ok      " : "FAIL    ", "sandbox: ", detail)
    report_size(io, result)
    return ok
end

"""
    run(argv) -> Int

The `bysl cleanroom` entry point. It probes the host (user namespaces, `wsl.exe` on an
x86-64 WSL host without them, the Windows Sandbox), plans the runs and prints the plan; a
dry run stops there. Otherwise it runs them: on a Linux host each target in a user
namespace. Returns 0 when every planned run passed, 1 when a run failed or was skipped (a
skip is a failure: the install was not tested here).
"""
function run(argv::Vector{String})::Int
    if any(a -> a in ("--help", "-h"), argv)
        usage(USAGE)
        return 0
    end
    args = split_args(WHO, ["--target", "--installer", "--workload", "--project",
        "--cache"], ["--dry-run", "--runner"], argv)
    isempty(args.specs) || fail(WHO, "unexpected argument $(first(args.specs))")
    o = Dict{String,Any}()
    for (k, v) in args.opts
        k == "--target" ? push!(get!(o, k, String[]), v) : (o[k] = v)
    end
    targets = get(o, "--target", nothing)
    dry = "--dry-run" in args.flags
    installer = get(o, "--installer", "")
    isempty(installer) && !dry &&
        fail(WHO, "give the shipped installer with --installer FILE")
    dry || isfile(installer) || fail(WHO, "no installer $installer")
    workload = get(o, "--workload", nothing)
    project = get(o, "--project", "SASDMJ9")
    system, arch = Platform.os(), Platform.arch()
    runner_flag = "--runner" in args.flags
    runner_flag && system !== :windows &&
        fail(WHO, "--runner is the Windows clean room: this host is $system")
    runner_flag && !isempty(installer) && lowercase(splitext(installer)[2]) != ".exe" &&
        fail(WHO, "--runner needs the .exe installer")
    runner = use_runner(system; flag = runner_flag, installer, env = ENV,
        sandbox = sandbox_installed())
    wsl_here = Platform.wsl_x64() && !userns_available()
    exe = wsl_here ? Platform.wsl_exe() : nothing
    wsl_here && exe === nothing &&
        fail(
            WHO,
            "wsl.exe is not reachable through interop " *
            "(/mnt/c/Windows/System32/wsl.exe): the WSL " *
            "runs need it",
        )
    userns = system === :linux && userns_available()
    runs = plan(system, arch; targets, installer, userns, wsl = wsl_here,
        sandbox = sandbox_installed(), runner)
    print_plan(stdout, runs)
    dry && return dry_run(runs, installer, workload, project)
    cache = get(o, "--cache", nothing)
    cache = cache === nothing ? default_cache(; wsl = wsl_here) : cache
    wsl_here && !startswith(cache, "/mnt/") &&
        fail(
            WHO,
            "on a WSL host --cache is a " *
            "folder on the Windows side " *
            "(/mnt/<drive>/...): $cache",
        )
    mkpath(cache)
    staged = joinpath(cache, "staged")
    try
        inst, wl = installer, workload
        if wsl_here && any(r -> r.kind in (:wsl, :musl) && isempty(r.skip), runs)
            # the distributions read the Windows drives only: the copies go there
            inst = windows_side(installer, staged)
            wl = workload === nothing ? nothing : workload_side(workload, project, staged)
        end
        host = wsl_here ? wsl_host(exe) : WINDOWS_HOST
        return execute_plan(runs, inst, cache; workload = wl, project, host)
    finally
        rm(staged; recursive = true, force = true)
    end
end

"""
    execute_plan(runs, installer, cache; workload, project, host, io, ...) -> Int

Runs the planned runs in order. The runs in user namespaces are independent (each has a
root file system of its own), so [`USERNS_JOBS`](@ref) of them run at the same time; each
one prints its lines together, in the order of the plan. A skipped run prints
`FAILED (skipped)` with its reason and counts as a failure, as does a run that fails.
Returns 0 when every run passed, else 1.
The runners are arguments, so the tests need no VM.
"""
function execute_plan(runs::Vector{Run}, installer::AbstractString, cache::AbstractString;
    workload = nothing, project::AbstractString = "SASDMJ9", host::WslHost = WINDOWS_HOST,
    io::IO = stdout, wsl_run = run_wsl, sandbox_run = run_sandbox,
    userns_run = run_userns, macos_run = run_macos, runner_run = run_runner)::Int
    failed = false
    guests = [r.target for r in runs if r.kind === :userns && isempty(r.skip)]
    passed = userns_results(guests, io) do name, out
        userns_run(target_named(name), installer, cache; workload, project, io = out)
    end
    for r in runs
        if !isempty(r.skip)
            println(io, "FAILED (skipped): ", r.target, ": ", r.skip)
            failed = true
        elseif r.kind === :wsl || r.kind === :musl
            failed |=
                !wsl_run(target_named(r.target), installer, cache;
                    workload, project, host, io)
        elseif r.kind === :userns
            failed |= !passed[r.target]
        elseif r.kind === :macos
            failed |= !macos_run(installer, cache; workload, project, io)
        elseif r.kind === :sandbox
            failed |= !sandbox_run(installer, cache; workload, project, io)
        elseif r.kind === :runner
            failed |= !runner_run(installer, cache; workload, project, io)
        else
            println(io, "FAILED: ", r.target, ": no runner for ", r.kind)
            failed = true
        end
    end
    return failed ? 1 : 0
end

"""
How many targets run in user namespaces at the same time. A target waits for the network
and a package manager most of the time, and its one fit takes about 2 GiB.
"""
const USERNS_JOBS = 4

"""
    userns_results(run, names, io; jobs = USERNS_JOBS) -> Dict{String,Bool}

Calls `run(name, out)` for each of `names`, at most `jobs` at once, and prints what each
wrote to `out` in the order of `names`. The value of a name is what `run` returned. A
`run` that throws does not stop the others; its error is thrown after all of them ended.
"""
function userns_results(run, names, io::IO; jobs::Integer = USERNS_JOBS)
    errors = Dict{String,Any}()
    texts = Dict(n => IOBuffer() for n in names)
    ended = asyncmap(names; ntasks = jobs) do name
        try
            run(name, texts[name]) === true
        catch e
            errors[name] = e
            false
        end
    end
    for n in names
        write(io, take!(texts[n]))
        haskey(errors, n) && println(io, "FAIL    ", n, ": ",
            sprint(showerror, errors[n]))
    end
    isempty(errors) || throw(first(values(errors)))
    return Dict{String,Bool}(zip(names, ended))
end

"""
    windows_side(path, dir) -> String

The path the Windows side sees of `path`: `path` itself when it is on the Windows drives
(`/mnt/<drive>/...`), else a copy in `dir` (a WSL host's distributions read the Windows
drives only).
"""
function windows_side(path::AbstractString, dir::AbstractString)::String
    startswith(path, "/mnt/") && return String(path)
    full = abspath(path)
    mkpath(dir)
    dest = joinpath(dir, basename(full))
    cp(full, dest; force = true)
    return dest
end

"""
    workload_side(workload, project, dir) -> String

The workload folder the Windows side sees, holding the project `project` (see
[`windows_side`](@ref)): a copy of that one project in `dir`, not the whole folder.
"""
function workload_side(workload::AbstractString, project::AbstractString,
    dir::AbstractString)::String
    startswith(workload, "/mnt/") && return String(workload)
    full = abspath(workload)
    dest = joinpath(dir, "workload")
    mkpath(dest)
    cp(joinpath(full, project), joinpath(dest, project); force = true)
    return dest
end

"Prints the commands of every run that would go, with no run (the dry run)."
function dry_run(runs::Vector{Run}, installer::AbstractString, workload, project)::Int
    if any(r -> r.kind === :macos && isempty(r.skip), runs)
        println("== macos in a sandbox")
        file = installer == "" ? "<installer>" : installer
        print(describe(macos_scenario("<temp>"; installer = file, workload, project)))
    end
    for r in runs
        r.kind === :runner && isempty(r.skip) || continue
        println("== runner: install, fit and remove on this machine (fresh user)")
    end
    for r in runs
        r.kind === :userns && isempty(r.skip) || continue
        t = for_arch(target_named(r.target))
        println("== ", r.target, " in a user namespace (", t.file, ")")
        print(
            describe(
                scenario(t;
                    installer = USERNS_HOST * "/" *
                                (installer == "" ? "<installer>" :
                                 basename(installer)),
                    workload = workload === nothing ? nothing : USERNS_WORKLOAD, project),
            ),
        )
    end
    for r in runs
        (r.kind === :wsl || r.kind === :musl) && isempty(r.skip) || continue
        t = target_named(r.target)
        println("== ", r.target, " in ", wsl_name(t))
        steps = scenario(t; installer = wsl_path(installer == "" ?
                                         "<installer>" : installer),
            workload = workload === nothing ? nothing : wsl_path(workload), project)
        print(describe(steps))
    end
    return 0
end
