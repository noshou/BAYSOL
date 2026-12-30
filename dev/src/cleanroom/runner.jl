# SPDX-License-Identifier: GPL-3.0-or-later

# The runner target: the shipped .exe is installed on THIS Windows machine, not in a
# Sandbox.
# Used when the option --runner is given, or on a GitHub runner (GITHUB_ACTIONS=true) that
# has no Windows Sandbox. A fresh user runs it (no JULIA_DEPOT_PATH, an empty home), as the
# smoke test does. It is a weaker clean system than the Sandbox: the runner also holds the
# build tools (Julia, the depot, the compilers). The fresh user hides the depot and the PATH
# tools, not the files on disk.

"""
    runner_script(copy, install, result; keep, workload, project) -> String

The batch file a run executes: the copy of the installer (`copy`, which deletes itself
after a silent install) is run into the folder `install`, with `/KEEP` when `keep`. Each
step writes a `KEY status` line into `result\\result.txt`; the last line is `EXIT`. Without
`keep` the script checks the version, the TUI and, when `workload` is given, a short fit
of the project. The paths are plain Windows paths.
"""
function runner_script(copy::AbstractString, install::AbstractString,
    result::AbstractString; keep::Bool, workload = nothing,
    project::AbstractString = "SASDMJ9")::String
    res = joinpath(result, "result.txt")
    bin = joinpath(install, "baysol", "bin", "baysol.exe")
    tui = joinpath(install, "baysol", "baysol-tui.exe")
    proj = joinpath(install, "work", project)
    wait =
        "powershell -NoProfile -Command \"for (\$i = 0; \$i -lt 90 -and " *
        "(Test-Path -LiteralPath '" * copy * "'); \$i++) { Start-Sleep -Seconds 1 }\""
    lines = [
        "@echo off",
        "\"$copy\" /S " * (keep ? "/KEEP " : "") * "/D=$install",
        "echo INSTALL %errorlevel% >> \"$res\"",
    ]
    if keep
        push!(lines,
            "if exist \"$copy\" (echo KEPT 0 >> \"$res\") else (echo KEPT 1 >> \"$res\")")
    else
        append!(
            lines,
            [
                wait,
                "if exist \"$copy\" (echo SELFDELETE 1 >> \"$res\") " *
                "else (echo SELFDELETE 0 >> \"$res\")",
                "\"$bin\" version > \"$result\\version.txt\" 2>&1",
                "echo VERSION %errorlevel% >> \"$res\"",
                "\"$tui\" --help > \"$result\\tui.txt\" 2>&1",
                "echo TUI %errorlevel% >> \"$res\"",
                size_cmd(install, result),
            ],
        )
        if workload !== nothing
            append!(
                lines,
                [
                    "xcopy /E /I /Q \"" * joinpath(workload, project) * "\" \"$proj\" >nul",
                    "mkdir \"$result\\runs\"",
                    "\"$bin\" run \"$proj\" --temperature 20 --run-dir \"$result\\runs\"" *
                    " --n-adapt 100 --n-samples 300 --ladder off > " *
                    "\"$result\\fit.txt\" 2>&1",
                    "echo FIT %errorlevel% >> \"$res\"",
                ],
            )
        end
    end
    push!(lines, "echo EXIT %errorlevel% >> \"$res\"", "")
    return join(lines, "\r\n")
end

"""
    keep_result(text) -> (ok, detail)

The result of a `/KEEP` run: the install returned 0, the installer file is still there
(`KEPT 0`) and the file ends with `EXIT`.
"""
function keep_result(text::AbstractString)
    lines = filter(!isempty, strip.(split(text, r"\r?\n")))
    rows = [split(l) for l in lines]
    any(p -> length(p) != 2, rows) && return (false, "malformed result: $text")
    keys = Dict(p[1] => p[2] for p in rows)
    get(keys, "INSTALL", "") == "0" || return (false, "the install did not return 0")
    get(keys, "KEPT", "") == "0" || return (false, "the installer file was not kept")
    last(rows)[1] == "EXIT" || return (false, "the result does not end with EXIT")
    return (true, "the /KEEP install ran and kept the installer file")
end

"The `InstallLocation` of the BAYSOL uninstall entry of this user, or `nothing`."
installed_location() = Platform.registry_value(Platform.uninstall_key(),
    "InstallLocation")

"""
    remove_install(path; tries = 5)

Removes the folder `path` of a test install. The installer makes the
`baysol` folder read-only and system and its `desktop.ini` read-only, system
and hidden (the wizard clears these bits before an uninstall), and `rm`
fails on them with ENOTEMPTY. This function clears them first and tries
again a few times, as a program that has just ended can still hold a file.
"""
function remove_install(path::AbstractString; tries::Integer = 5)
    for n in 1:tries
        for item in (joinpath(path, "baysol", "desktop.ini"), joinpath(path, "baysol"))
            ispath(item) && Base.run(ignorestatus(`attrib -r -s -h $item`))
        end
        try
            rm(path; recursive = true, force = true)
            return nothing
        catch
            n == tries && rethrow()
            sleep(2)
        end
    end
    return nothing
end

"""
    runner_uninstall(install, loc, root) -> String

Removes the test install: its folder, and the uninstall entry of this user when its
`InstallLocation` `loc` lies in `root` (the scratch folder of the runner). Returns a line.
"""
function runner_uninstall(install::AbstractString, loc, root::AbstractString)::String
    remove_install(install)
    loc !== nothing && Platform.within(loc, root) &&
        Platform.registry_delete(Platform.uninstall_key())
    return "removed " * install * (isdir(install) ? " (STILL PRESENT)" : "")
end

"""
    run_runner(installer, cache; workload, project, io, exec) -> Bool

The runner target: two installs on this machine, one silent (the installer must delete
itself) and one with `/KEEP` (the file must stay). Each run is checked and then
removed. `exec(script, home)` runs the batch file: in a new container when `container`
is true (a GitHub runner with Docker), else as a fresh user (`fresh_user` of the smoke
test, an empty home). Refuses to run when a BAYSOL uninstall entry of another install
exists: the silent install would overwrite it. Returns true when both checks pass.
"""
function run_runner(installer::AbstractString, cache::AbstractString;
    workload = nothing, project::AbstractString = "SASDMJ9", io::IO = stdout,
    exec = nothing, location = installed_location,
    container = get(ENV, "GITHUB_ACTIONS", "") == "true" && container_ready(),
)::Bool
    root = joinpath(cache, "runner")
    if container
        exec === nothing && (exec = container_exec(root, workload))
        workload === nothing || (workload = CONTAINER_WORKLOAD)
        println(io, "runner: the steps run in a new container (", CONTAINER_IMAGE, ")")
    end
    exec === nothing && (exec = fresh_script)
    loc = location()
    if loc !== nothing && !Platform.within(loc, root)
        println(io, "FAILED: runner: a BAYSOL uninstall entry of another install is at ",
            loc, ": the silent install would overwrite it")
        return false
    end
    rm(root; recursive = true, force = true)
    mkpath(root)
    home = joinpath(root, "home")
    mkpath(home)
    ok = true
    try
        for (name, keep) in (("silent", false), ("keep", true))
            dir = joinpath(root, name)
            mkpath(dir)
            copy = joinpath(dir, basename(installer))
            cp(installer, copy)
            install = joinpath(dir, "install")
            result = joinpath(dir, "result")
            mkpath(result)
            script = joinpath(dir, "run.cmd")
            write(script, runner_script(copy, install, result; keep, workload, project))
            exec(script, home)
            text =
                isfile(joinpath(result, "result.txt")) ?
                read(joinpath(result, "result.txt"), String) : ""
            good, detail =
                keep ? keep_result(text) :
                sandbox_result(text; fit = workload !== nothing)
            println(io, good ? "ok      " : "FAIL    ", "runner: ", name, ": ", detail)
            report_size(io, result)
            ok &= good
            println(io, "runner: ", runner_uninstall(install, location(), root))
        end
    finally
        rm(root; recursive = true, force = true)
    end
    return ok
end

"The image of the container that runs the steps (it matches the Windows of the runner)."
const CONTAINER_IMAGE = "mcr.microsoft.com/windows/servercore:ltsc2025"

"""
Where a container sees the workload folder (a folder of another drive is not mounted there).
"""
const CONTAINER_WORKLOAD = "C:\\workload"

"The output of `cmd` without its line ends, or an empty text when it fails."
function docker_text(cmd::Cmd)::String
    try
        return strip(read(pipeline(cmd; stderr = devnull), String))
    catch
        return ""
    end
end

"""
    container_ready(; query, start) -> Bool

Whether Docker answers and runs Windows containers. The service of a runner is stopped at
first: `start()` starts it and the question is asked again. `query() -> String` and
`start()` are arguments for the tests.
"""
function container_ready(;
    query = () -> docker_text(`docker info --format "{{.OSType}}"`),
    start = () -> quiet_success(`net start docker`),
)::Bool
    query() == "windows" && return true
    start()
    return query() == "windows"
end

"""
    container_exec(root, workload) -> Function

The `exec(script, home)` of [`run_runner`](@ref) that runs the batch file in a new
container (`docker run --rm`). The folder `root` is mounted at the same path, so the paths
in the script stay true. The folder `workload` is mounted at `CONTAINER_WORKLOAD`.
"""
function container_exec(root::AbstractString, workload = nothing)
    return function (script::AbstractString, home::AbstractString)
        mounts = ["-v", "$root:$root"]
        workload === nothing || append!(mounts, ["-v", "$workload:$CONTAINER_WORKLOAD"])
        return Base.run(ignorestatus(`docker run --rm $mounts $CONTAINER_IMAGE
            cmd /c $script`))
    end
end

"Runs the batch file `script` as a fresh user (no depot, an empty `home`)."
fresh_script(script::AbstractString, home::AbstractString) =
    Base.run(ignorestatus(fresh_user(Cmd(["cmd", "/c", script]), home)))
