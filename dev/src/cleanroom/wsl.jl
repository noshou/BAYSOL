# SPDX-License-Identifier: LGPL-3.0-or-later

# The live WSL runs: the wsl command, the WSL cache, distributions, run_wsl.

# --- the live runs

"""
How a run reaches WSL: `prog` is the `wsl` program (`wsl` on Windows, the path of
`wsl.exe` on a WSL host) and `windows(path)` the Windows path of a path of this machine
(identity on Windows, `wslpath -w` on a WSL host).
"""
struct WslHost
    prog::String
    windows::Function
end

"The host of a Windows machine: `wsl` on the PATH, the paths are Windows paths already."
const WINDOWS_HOST = WslHost("wsl", identity)

"The Windows path of the WSL path `path` (`wslpath -w`)."
wslpath_windows(path::AbstractString)::String = strip(read(`wslpath -w $path`, String))

"The host of a WSL machine: the Windows `wsl.exe` at `exe`, the paths through `wslpath`."
wsl_host(exe::AbstractString) = WslHost(exe, wslpath_windows)

"""
    wsl_cmd(prog, args...; wslhost = Platform.iswsl()) -> Cmd

The `wsl` command line `prog args...` with `WSL_UTF8=1` (UTF-8 output). `WSLENV` lists the
variable, so a WSL host passes it to `wsl.exe` (the Windows side reads only what WSLENV
names). On a WSL host the command runs from `/mnt/c` (a Windows program started in the
Linux file system must translate the folder, "Failed to translate") and through `/init`
itself, as the kernel's `binfmt_misc` entry does (`/init exe exe args`): that entry of
Windows programs is shared by the VM and a clean distribution that runs systemd (Fedora)
removes it when it stops, after which a plain spawn fails with "Exec format error".
"""
function wsl_cmd(prog::AbstractString, args::AbstractString...;
    wslhost::Bool = Platform.iswsl())
    prior = filter(!isempty, split(get(ENV, "WSLENV", ""), ':'))
    wslenv = join(unique([prior; "WSL_UTF8"]), ":")
    words = wslhost ? ["/init", prog, prog, args...] : [prog, args...]
    cmd = wslhost ? Cmd(Cmd(words); dir = "/mnt/c") : Cmd(words)
    return addenv(cmd, "WSL_UTF8" => "1", "WSLENV" => wslenv)
end

"""
    wsl_cache(exe) -> String

The default clean-room cache of a WSL host, on the Windows side, as a `/mnt` path: the
`cleanroom` folder of the structure cache a Windows machine has (`Platform.cache_dir` is
`%LOCALAPPDATA%\baysol-cache`, its structures in `_structures`), so both kinds of host
share it. The folder comes from `cmd.exe`, run from `/mnt/c`.
"""
function wsl_cache(exe::AbstractString)::String
    out = IOBuffer()
    words = [joinpath(dirname(exe), "cmd.exe"), "/c", "echo %LOCALAPPDATA%"]
    cmd = Cmd(Cmd(words); dir = "/mnt/c")
    Base.run(pipeline(ignorestatus(cmd); stdout = out, stderr = devnull))
    local_app = strip(String(take!(out)))
    isempty(local_app) &&
        fail(WHO, "cmd.exe gives no %LOCALAPPDATA%: give --cache DIR on /mnt/<drive>")
    unix = strip(read(`wslpath -u $local_app`, String))
    return joinpath(unix, "baysol-cache", "_structures", "cleanroom")
end

"""
    default_cache(; wsl = Platform.iswsl()) -> String

The clean-room cache of this host (see [`wsl_cache`](@ref) on a WSL host, else the
`cleanroom` folder of the structure cache).
"""
function default_cache(; wsl::Bool = Platform.iswsl())::String
    wsl || return joinpath(cache_root(), "cleanroom")
    exe = Platform.wsl_exe()
    exe === nothing && fail(WHO, "wsl.exe is not reachable through interop")
    return wsl_cache(exe)
end

"The distributions WSL has now (UTF-8 output)."
function wsl_names(host::WslHost = WINDOWS_HOST)::Vector{String}
    out = IOBuffer()
    Base.run(
        pipeline(ignorestatus(wsl_cmd(host.prog, "-l", "-q"));
            stdout = out, stderr = devnull),
    )
    names = [
        strip(replace(l, '\0' => "", '\ufeff' => "", '\r' => ""))
        for l in split(String(take!(out)), '\n')
    ]
    return filter(!isempty, names)
end

"Runs `script` (sh, on stdin) in the distribution as `user`: exit code and output."
function wsl_exec(host::WslHost, name::AbstractString, user::AbstractString,
    script::AbstractString, work::AbstractString)::Tuple{Int,String}
    file = joinpath(work, "script.sh")
    write(file, script)
    out = joinpath(work, "out.txt")
    proc = Base.run(
        pipeline(
            ignorestatus(wsl_cmd(host.prog, "-d", name, "-u", user, "--", "sh", "-s"));
            stdin = file, stdout = out, stderr = out),
    )
    return proc.exitcode, read(out, String)
end

"""
    run_wsl(t, installer, work; workload, project, host, io) -> Bool

Imports a fresh distribution of the target, runs its steps and removes it (in a `finally`).
Fails before anything when a distribution of that name exists. `installer` and `workload`
are paths the Windows side sees (the host copies them, see `run`).
"""
function run_wsl(t, installer::AbstractString, work::AbstractString;
    workload = nothing, project::AbstractString = "SASDMJ9", host::WslHost = WINDOWS_HOST,
    io::IO = stdout)::Bool
    name = wsl_name(t)
    name in wsl_names(host) &&
        fail(WHO, "the distribution $name exists: `wsl --unregister $name` first")
    rootfs = ensure_rootfs(t, work)
    vhd = joinpath(work, "vhd-" * t.name)
    rm(vhd; recursive = true, force = true)
    mkpath(vhd)
    ok = false
    try
        Base.run(
            wsl_cmd(host.prog, "--import", name, host.windows(vhd),
                host.windows(rootfs), "--version", "2"),
        )
        exec = (user, script) -> wsl_exec(host, name, user, script, work)
        exec("root", "true")    # the first start, before the config is written
        exec("root", wsl_conf_script(; wslhost = host !== WINDOWS_HOST))
        Base.run(ignorestatus(wsl_cmd(host.prog, "--terminate", name)))
        steps = scenario(t; installer = wsl_path(installer),
            workload = workload === nothing ? nothing : wsl_path(workload),
            project)
        results = execute(steps, exec; io)
        ok = all(r -> r.status !== :fail, results) &&
             length(results) == length(steps)
    finally
        Base.run(ignorestatus(wsl_cmd(host.prog, "--unregister", name)))
        rm(vhd; recursive = true, force = true)
        println(io, "removed ", name, ": ",
            name in wsl_names(host) ? "STILL PRESENT" : "gone")
    end
    return ok
end
