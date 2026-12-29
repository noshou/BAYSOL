# SPDX-License-Identifier: GPL-3.0-or-later

# The preflight checks before a build: the programs needed and the cleanroom checks.

# --- the program

"""
    preflight_programs(os = Platform.os()) -> Vector{String}

The programs the preflight wants (found on the PATH, or in the folder of their
installer, see `Platform.find_tool`). `gcc` is the compiler that `juliac.jl` links
with. On Windows `juliac.jl` could take a MinGW-w64 artifact, but the `pytools`
stage builds oxpy (the Python binding of oxDNA) and the C extension of OAT with the
build machine's MinGW-w64 (`gcc`, `g++`, `mingw32-make`) and `cmake`; macOS needs
`cmake` for it. Linux builds the Python tools in a container. `tar` reads the
Node.js archive of Linux and macOS only (the zip of Windows goes through 7-Zip).
"""
function preflight_programs(os::Symbol = Platform.os())
    os === :windows && return ["uv", "curl", "npm", "gcc", "g++", "cmake", "mingw32-make"]
    os === :macos && return ["uv", "curl", "tar", "gcc", "npm", "cmake"]
    return ["uv", "curl", "tar", "gcc", "npm"]
end

"The clean-room module (`bysl cleanroom`): `Dev` includes it after this module."
cleanroom_module() = getfield(parentmodule(@__MODULE__), :Cleanroom)

"Whether `dir` can hold a file (the folder is created when missing)."
function dir_writable(dir::AbstractString)::Bool
    try
        mkpath(dir)
        probe = tempname(dir)
        write(probe, "")
        rm(probe)
        return true
    catch
        return false
    end
end

"""
    cleanroom_checks(os, arch; userns, sandbox, exe, cache_ok) -> rows

The rows (`(ok, what, detail)`) of the prerequisites of the build's last step on
this host (`bysl cleanroom --installer`). A Windows host needs the Windows Sandbox
(its enabling command when it is off), `wsl.exe`, the clean-room cache and an
x86-64 processor. A Linux host, WSL included, needs the cache and user namespaces
(`unshare`, `newuidmap`, a subuid range): the `wsl.exe` runs of a WSL host read the
installer from `/mnt/c`, which an image without `mount` cannot mount, so a build does
not use them. macOS needs `sandbox-exec`. The probes are arguments: `userns` (a user
namespace can be made), `sandbox` (WindowsSandbox.exe exists), `exe` (the path of
`wsl.exe`, or `nothing`), `cache_ok` (the cache folder is writable) and `sandbox_exec`
(`sandbox-exec` exists).
"""
function cleanroom_checks(os::Symbol = Platform.os(), arch::Symbol = Platform.arch();
    userns::Bool = false, sandbox::Bool = false, exe = nothing,
    cache_ok::Bool = false, sandbox_exec::Bool = false,
    on_runner::Bool = false)::Vector{Tuple{Bool,String,String}}
    cr = cleanroom_module()
    if os === :macos
        return [(sandbox_exec, "clean-room runner",
            sandbox_exec ? "sandbox-exec (this macOS, empty home, build tools hidden)" :
            "no clean-room runner for this host: $(cr.SANDBOX_EXEC) is missing")]
    end
    if os === :linux && userns
        return [
            (true, "clean-room runner", "user namespaces (unshare, newuidmap, subuid)"),
            (cache_ok, "clean-room cache writable",
                cache_ok ? "the cache folder" : "the cache folder cannot be written"),
        ]
    end
    if os !== :windows
        return [(false, "clean-room runner",
            "no clean-room runner for this host: " * cr.USERNS_SKIP)]
    end
    x64 = arch === :x86_64
    if on_runner
        # a GitHub runner without a Sandbox: the clean room runs on the runner itself
        return [
            (x64, "clean-room runner",
                x64 ? "this machine: a fresh user installs, fits and removes the .exe" :
                "needs an x86-64 host, this is $arch"),
            (cache_ok, "clean-room cache writable",
                cache_ok ? "the cache folder" : "the cache folder cannot be written"),
        ]
    end
    rows = Tuple{Bool,String,String}[]
    push!(
        rows,
        (sandbox, "Windows Sandbox",
            sandbox ? "WindowsSandbox.exe" :
            "not installed: enable it with `" *
            cr.SANDBOX_ENABLE * "` in an administrator " *
            "PowerShell, then reboot"),
    )
    push!(
        rows,
        (exe !== nothing, "program wsl.exe",
            something(exe, "not reachable through interop")),
    )
    push!(
        rows,
        (cache_ok, "clean-room cache writable",
            cache_ok ? "the cache folder" : "the cache folder cannot be written"),
    )
    push!(
        rows,
        (x64, "clean-room processor",
            x64 ? "x86-64" : "needs an x86-64 host, this is $arch"),
    )
    return rows
end

"The message of a failed clean-room step: the status, the fix, and that the archive stays."
function cleanroom_message(archive::AbstractString, status::Integer)::String
    return "the clean-room install of $(basename(archive)) failed (status $status): fix " *
           "it, then rerun `bysl pkg --resume` (the archive stays on disk until then)"
end

"""
`bysl cleanroom --installer ARCHIVE`, the last step of a build: its status (0: passed).
`workload` is the folder of the exported projects; the clean room then also runs a protein
fit, which is the only test of the Python tools on another system.
"""
default_cleanroom(archive::AbstractString; workload = nothing)::Int =
    Int(
        cleanroom_module().run(
            workload === nothing ? ["--installer", String(archive)] :
            ["--installer", String(archive), "--workload", String(workload)],
        ),
    )

"""
    preflight(archive; resume = false, cleanroom = true, juliac = true) -> rows

The preflight lines `(ok, what, detail)` for the options. `resume` lets an archive that is
on disk be written again (a rerun after a failed clean-room step); `cleanroom` adds the
rows of the clean-room prerequisites of this host (a full build only, not `--stage`);
`juliac` (the `julia` stage is going to run) adds the free memory row on Linux.
"""
function preflight(archive; resume::Bool = false, cleanroom::Bool = true,
    juliac::Bool = true)
    cs = Tuple{Bool,String,String}[(!ispath(archive) || resume,
        resume ? "archive (--resume writes it again)" : "archive is new", archive)]
    if Platform.islinux()
        info = parse_meminfo(read("/proc/meminfo", String))
        mib = (get(info, "MemTotal", 0) + get(info, "SwapTotal", 0)) ÷ 1024
        push!(
            cs,
            (mib >= 24_000, "RAM + swap >= 24 GiB (juliac peaks near 22 GiB)", "$mib MiB"),
        )
        juliac && push!(cs, free_memory_row(info, largest_process()))
    else
        row = memory_preflight(
            Platform.os();
            ram_mib = Int(Sys.total_memory()) ÷ 1024^2,
            free_disk_mib = free_disk_mib(swap_volume()),
        )
        row === nothing || push!(cs, row)
    end
    for p in preflight_programs()
        # a tool in its installer's folder counts: the pytools stage adds the folder
        w = Platform.find_tool(p)
        push!(cs, (w !== nothing, "program $p", something(w, "not found")))
    end
    # the strip tool is needed, not optional: a build of hours must not end unstripped
    strip = Platform.find_tool(STRIP_TOOL)
    push!(cs, (strip !== nothing, "program $STRIP_TOOL", something(strip, "not found")))
    push!(
        cs,
        (
            _icon_ready(icon_system(), joinpath(Common.root(), "icons")),
            "icon source",
            icon_system() === :macos ? "icons/$MAC_ICNS" : "icons/icon_NxN.png",
        ),
    )
    seven = find_7z()
    push!(cs, (seven !== nothing, "program 7-Zip", something(seven, "not found")))
    append!(cs, installer_checks())
    append!(cs, squash_checks())
    if Platform.islinux()
        xz = Platform.which("xz")
        push!(cs, (xz !== nothing, "program xz", something(xz, "not on PATH")))
    end
    push!(
        cs,
        (isdir(joinpath(Common.root(), "node_modules")), "npm packages (node_modules)",
            "root of the checkout"),
    )
    if cleanroom
        # the build's last step needs its runner here: a full build never fails at its end
        os = Platform.os()
        userns = os === :linux && cleanroom_module().userns_available()
        runner = os === :windows || userns
        cr = cleanroom_module()
        sandbox = os === :windows && cr.sandbox_installed()
        on_runner = cr.use_runner(os; flag = false, installer = archive, env = ENV, sandbox)
        cache_ok =
            (runner || on_runner) && dir_writable(cr.default_cache(; wsl = false))
        append!(
            cs,
            cleanroom_checks(
                os,
                Platform.arch();
                userns,
                sandbox,
                exe = runner ? Platform.wsl_exe() : nothing,
                cache_ok,
                sandbox_exec = os === :macos && isfile(cr.SANDBOX_EXEC),
                on_runner,
            ),
        )
    end
    return cs
end
