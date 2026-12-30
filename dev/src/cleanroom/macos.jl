# SPDX-License-Identifier: GPL-3.0-or-later

# The macOS runner: the shipped disk image installed under `sandbox-exec`, with an empty
# home, no inherited environment and the build machine's tools out of reach. It is the same
# macOS as the host, not a clean machine; an older macOS is not a target. Where `sudo` needs
# no password (a CI runner), the steps run as a new user of this Mac as well: a second wall
# next to the empty home and the hidden folders.

"The `PATH` of a macOS clean-room step: the system's own folders only."
const MACOS_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"

"The system's sandbox program."
const SANDBOX_EXEC = "/usr/bin/sandbox-exec"

"""
    macos_hidden(home) -> Vector{String}

The folders a step may neither read nor write: the builder's home (the Julia depot, the
checkout, the caches and the user's tools are all in it), the package-manager trees, the
installed applications and TeX.
"""
macos_hidden(home::AbstractString)::Vector{String} =
    [String(home), "/opt", "/usr/local", "/Applications", "/Library/TeX",
        "/Library/Developer/CommandLineTools"]

"The `sandbox-exec` profile that allows everything but the folders `hidden`."
function macos_profile(hidden)::String
    paths = join(["(subpath \"" * escape_string(p) * "\")" for p in hidden], " ")
    # without the last two a hidden program can still be seen to exist
    deny = "file-read* file-write* file-read-metadata file-test-existence"
    return "(version 1)\n(allow default)\n(deny $deny $paths)\n"
end

"""
    macos_command(script, root, profile; user = nothing) -> Cmd

`script` run by zsh in the sandbox of the file `profile`, with an empty environment whose
home and temporary folder are inside `root`. It starts in that home: the caller's folder
is hidden, and a program that asks for its working folder would fail there. With a `user`
(see [`macos_fresh_user`](@ref)) the command runs as that user, through `sudo`. The folder
`root/tools` is first on the `PATH` (see [`run_macos`](@ref)).
"""
function macos_command(script::AbstractString, root::AbstractString,
    profile::AbstractString; user = nothing)::Cmd
    path = root * "/tools:" * MACOS_PATH
    cmd = `/usr/bin/env -i HOME=$(root * "/home") TMPDIR=$(root * "/tmp") USER=tester
        PATH=$path $SANDBOX_EXEC -f $profile /bin/zsh -f -c $script`
    user === nothing || (cmd = `/usr/bin/sudo -n -u $user $cmd`)
    return Cmd(cmd; dir = root * "/home")
end

"The name of the user that the steps run as when `sudo` needs no password."
const MACOS_CLEAN_USER = "baysolclean"

"""
    macos_fresh_user(; sudo_free, create) -> Union{String,Nothing}

Creates a new user of this Mac (`sysadminctl -addUser`, no home folder: the steps use a home
folder inside the scratch folder) and returns its name, or `nothing` when `sudo` asks for a
password (a developer's Mac: the sandbox and the empty home are used alone). `sudo_free() ->
Bool` and `create(name) -> Bool` are arguments for the tests.
"""
function macos_fresh_user(; sudo_free = () -> quiet_success(`/usr/bin/sudo -n true`),
    create = name -> quiet_success(
        `/usr/bin/sudo -n /usr/sbin/sysadminctl -addUser $name -password clean-room-pw`,
    ),
)::Union{String,Nothing}
    sudo_free() || return nothing
    return create(MACOS_CLEAN_USER) ? MACOS_CLEAN_USER : nothing
end

"True when `cmd` ran and exited with 0; false when it failed or the program is missing."
function quiet_success(cmd::Cmd)::Bool
    try
        return Base.run(pipeline(ignorestatus(cmd); stdout = devnull,
            stderr = devnull)).exitcode == 0
    catch
        return false
    end
end

"Removes the user that [`macos_fresh_user`](@ref) made."
macos_drop_user(name::AbstractString) =
    Base.run(ignorestatus(`/usr/bin/sudo -n /usr/sbin/sysadminctl -deleteUser $name`))

"""
    macos_scenario(root; installer, workload, project, home) -> Vector{Step}

The steps on macOS. `root` holds the copies (`dl/<installer>`, `workload/<project>`) and
everything the steps write; `home` is the builder's home, which must be out of reach.
The setup wizard needs a terminal and is not run (`--no-setup`, as on Linux).
"""
function macos_scenario(root::AbstractString; installer::AbstractString,
    workload = nothing, project::AbstractString = "SASDMJ9",
    home::AbstractString = homedir())::Vector{Step}
    name = basename(installer)
    dl = root * "/dl/" * name
    dl2 = root * "/dl2/" * name
    mnt = root * "/mnt"
    mnt2 = root * "/mnt2"
    dest = root * "/home/Applications/baysol"
    script = mnt * "/Install BAYSOL.command"
    # every question of the installer is answered "no": nothing is installed on this Mac
    install(path, args) =
        "printf 'n\\nn\\nn\\nn\\n' | BAYSOL_SYSTEM_APPLICATIONS=" * sq(root * "/noapps") *
        " /bin/zsh " * sq(path) * " " * args
    mark(file) =
        "xattr -w com.apple.quarantine \"0081;\$(printf %x \$(date +%s));Safari;\" " *
        sq(file)
    attach(file, at) =
        "mkdir -p " * sq(at) * " && hdiutil attach -readonly -nobrowse -mountpoint " *
        sq(at) * " " * sq(file) * " >/dev/null"

    isolation = Step("the build machine is out of reach", "tester",
        join(
            [
                "[[ -e " * sq(home) * " ]] && echo \"REACH home\"",
                "[[ -e /opt/homebrew/bin/brew ]] && echo \"REACH homebrew\"",
                "for p in julia brew node npm uv; do",
                "  command -v \$p >/dev/null && echo \"REACH \$p\"",
                "done",
                "echo DONE",
            ], "\n"),
        function (c, text)
            occursin("REACH", text) && return (false, strip(replace(text, "DONE" => "")))
            return occursin("DONE", text) ? (true, "home and tools hidden") :
                   (false, "exit $c")
        end, "")
    gatekeeper = Step("Gatekeeper: a downloaded image", "tester",
        join(
            [
                mark(dl),
                "spctl --assess --type open --context context:primary-signature -v " *
                sq(dl) * " 2>&1 | head -n 2",
                attach(dl, mnt) * " || exit 1",
                "test -x " * sq(script) * " || echo NOT-EXECUTABLE",
                # the volume carries the flag; each file copied out of it gets the mark
                "ditto " * sq(mnt * "/baysol/baysol") * " " * sq(root * "/tmp/copied"),
                "xattr " * sq(root * "/tmp/copied") *
                " | grep -q com.apple.quarantine && echo MARKED",
            ], "\n"),
        function (c, text)
            occursin("NOT-EXECUTABLE", text) &&
                return (false, "Install BAYSOL.command is not executable")
            occursin("MARKED", text) ||
                return (false, "exit $c; a copy out of the image has no download mark")
            verdict =
                occursin(r"rejected"i, text) ?
                "rejected, as expected of an ad-hoc signature: the user must approve" :
                "not rejected"
            return (true, "marked; " * verdict)
        end, "")
    keep = Step("Install BAYSOL.command --keep --no-setup", "tester",
        join(
            [
                install(script, "--keep --no-setup") * "; echo \"RC \$?\"",
                "test -x " * sq(dest * "/baysol") * " && echo INSTALLED",
                "echo \"MARKS \$(xattr -r " * sq(dest) *
                " 2>/dev/null | grep -c com.apple.quarantine)\"",
                "xattr -r " * sq(dest) * " 2>/dev/null | grep com.apple.quarantine | " *
                "head -n 5 | sed 's/^/MARKED-FILE /'",
                "xattr -r " * sq(dest) * " 2>/dev/null | grep com.apple.quarantine | " *
                "head -n 3 | sed 's/: com.apple.quarantine\$//' | " *
                "while read -r f; do ls -ldO \"\$f\" | sed 's/^/MARKED-MODE /'; done",
                "test -e " * sq(dl) * " && test -e " * sq(script) * " && echo KEPT",
            ], "\n"),
        function (c, text)
            occursin("RC 0\n", text) || return (false, "the installer failed")
            occursin("INSTALLED", text) || return (false, "nothing was installed")
            if !occursin("MARKS 0\n", text)
                files = [
                    m[1] for m in
                    eachmatch(r"MARKED-FILE (.*): com\.apple\.quarantine", text)
                ]
                modes = [m[1] for m in eachmatch(r"MARKED-MODE (.*)", text)]
                detail = isempty(modes) ? "" : " (" * join(modes, "; ") * ")"
                msg = "the download mark stayed on: " * join(files, ", ")
                return (false, msg * detail)
            end
            # every executable must be compressed: the installer warns about a file that
            # ditto --hfsCompression and applesauce both left plain, and that fails here
            plain = [
                m[1] for m in eachmatch(r"warning: (\S+) is stored uncompressed", text)
            ]
            isempty(plain) ||
                return (false, "stored uncompressed: " * join(plain, ", "))
            occursin("KEPT", text) || return (false, "--keep did not keep the image")
            return (
                true,
                "installed, all executables compressed, mark cleared, image kept",
            )
        end, "")
    again = Step("a second install is refused", "tester",
        install(script, "--keep --no-setup") * "; echo \"RC \$?\"\nhdiutil detach " *
        sq(mnt) * " -force >/dev/null",
        function (c, text)
            ok = occursin("RC 4\n", text) && occursin("already exists", text)
            return ok ? (true, "refused, nothing overwritten") : (false, "not refused")
        end, "")
    eject = Step("without --keep the image is ejected and deleted", "tester",
        join(
            [
                mark(dl2),
                attach(dl2, mnt2) * " || exit 1",
                "BAYSOL_INSTALL_DIR=" * sq(root * "/home/second/baysol") * "; " *
                "export BAYSOL_INSTALL_DIR",
                install(mnt2 * "/Install BAYSOL.command", "--no-setup") *
                "; echo \"RC \$?\"",
                "for i in {1..150}; do [[ -e " * sq(dl2) * " ]] || break; sleep 0.2; done",
                "test -e " * sq(dl2) * " && echo STILL-THERE",
                "hdiutil info | grep -qF " * sq(mnt2) * " && echo MOUNTED",
                "rm -rf " * sq(root * "/home/second"),
            ], "\n"),
        function (c, text)
            occursin("RC 0\n", text) || return (false, "the installer failed")
            occursin("STILL-THERE", text) && return (false, "the .dmg was not deleted")
            occursin("MOUNTED", text) && return (false, "the image is still mounted")
            return (true, "ejected and deleted")
        end, "")
    # a build under Rosetta can pick up an arm64 tool, which would run there unnoticed
    arch = occursin("x64", name) ? "x86_64" : "arm64"
    signed = Step("every installed binary is signed and $arch", "tester",
        join(
            [
                "n=0",
                "find " * sq(dest) * " -type f | while read -r f; do",
                "  file -b \"\$f\" | grep -q Mach-O || continue",
                "  n=\$((n + 1))",
                "  codesign --verify --strict \"\$f\" 2>/dev/null || echo \"BAD \$f\"",
                "  file -b \"\$f\" | grep -q $arch || echo \"BAD arch \$f\"",
                "done",
                "echo \"CHECKED \$n\"",
            ], "\n"),
        function (c, text)
            occursin("BAD ", text) && return (false, strip(first(split(text, '\n'))))
            m = match(r"CHECKED (\d+)", text)
            m === nothing ||
                m.captures[1] == "0" && return (false, "no binary checked")
            return m === nothing ? (false, "exit $c") : (true, "$(m.captures[1]) binaries")
        end, "")
    # `du` counts the blocks a file takes (APFS
    # compression included); `-A` the logical bytes
    size = Step("installed size", "tester",
        "echo \"DISK \$(du -sk " * sq(dest) * " | cut -f1)\"\n" *
        "echo \"LOGICAL \$(du -skA " * sq(dest) * " | cut -f1)\"",
        function (c, text)
            note = size_note(text)
            return c == 0 && !isempty(note) ? (true, lstrip(note, [';', ' '])) :
                   (false, "the size was not measured")
        end, "")
    version = Step("baysol version in an empty home", "tester",
        "for i in first next; do " * sq(dest * "/baysol") *
        " version; echo \"RC \$?\"; done",
        function (c, text)
            ok = count("RC 0\n", text) == 2 && occursin(r"v\d", text)
            return ok ? (true, "ran twice") : (false, "a version run failed")
        end, "")
    tui = Step("baysol-tui --help", "tester",
        sq(dest * "/baysol-tui") * " --help </dev/null",
        function (c, text)
            ok = c == 0 && occursin(r"BAYSOL v\d", text) && occursin("Usage:", text)
            return ok ? (true, "the title and Usage") : (false, "exit $c, no title")
        end, "")
    fit_skip =
        workload === nothing ?
        "no workload folder given (--workload DIR): the short fit did not run" : ""
    runs = root * "/fit/runs"
    fit = Step("short fit (baysol run)", "tester",
        join(
            [
                "mkdir -p " * sq(runs) * " && cp -R " *
                sq(root * "/workload/" * project) *
                " " * sq(root * "/fit/" * project),
                sq(dest * "/baysol") * " run " * sq(root * "/fit/" * project) *
                " --temperature 20 --run-dir " * sq(runs) *
                " --n-adapt 100 --n-samples 300 --ladder off </dev/null; echo \"RUN \$?\"",
                "find " * sq(runs) * " -name '*.xlsx' | grep -q . && echo XLSX",
            ], "\n"),
        function (c, text)
            crash = match(SMOKE_CRASH, text)
            crash === nothing || return (false, "a crash signature: " * crash.match)
            ok = occursin("RUN 0\n", text) && occursin("XLSX", text)
            return ok ? (true, "the fit wrote its results") : (false, "no results written")
        end, fit_skip)
    remove = Step("remove the install", "tester",
        "rm -rf " * sq(dest) * " && test ! -e " * sq(dest), want(0), "")
    return [isolation, gatekeeper, keep, again, eject, signed, size, version, tui, fit,
        remove]
end

"""
    run_macos(installer, cache; workload, project, io, home, runner) -> Bool

Runs [`macos_scenario`](@ref) in a fresh temporary folder (not under `cache`,
which is in the hidden home), then detaches what is still mounted and removes
the folder. A failed step prints its output. `runner(cmd) -> (code, text)` is
an argument for the tests. `applesauce` is the path of the host's program (or
`nothing`), copied into the scratch folder for the installer.
"""
function run_macos(installer::AbstractString, cache::AbstractString; workload = nothing,
    project::AbstractString = "SASDMJ9", io::IO = stdout,
    home::AbstractString = homedir(), runner = captured, user = macos_fresh_user(),
    applesauce = Sys.which("applesauce"),
)::Bool
    # The temporary folder of this user is closed to every other one: with a new user the
    # scratch folder is in /private/tmp, which every user can enter.
    root = realpath(user === nothing ? mktempdir() : mktempdir("/private/tmp"))
    user === nothing || chmod(root, 0o755)
    ok = true
    try
        foreach(d -> mkpath(joinpath(root, d)), ("home", "tmp", "dl", "dl2", "noapps"))
        cp(installer, joinpath(root, "dl", basename(installer)))
        cp(installer, joinpath(root, "dl2", basename(installer)))
        # The installer installs applesauce by default (Homebrew),
        # as ditto leaves `baysol` uncompressed. Homebrew is hidden
        # here, so the host's applesauce is put on the PATH.
        mkpath(joinpath(root, "tools"))
        if applesauce === nothing
            println(io, "no applesauce on this Mac (brew install ",
                "Dr-Emann/homebrew-tap/applesauce): the compression check will fail")
        else
            cp(realpath(applesauce), joinpath(root, "tools", "applesauce"))
        end
        if workload !== nothing
            mkpath(joinpath(root, "workload"))
            cp(joinpath(workload, project), joinpath(root, "workload", project))
        end
        profile = joinpath(root, "profile.sb")
        write(profile, macos_profile(macos_hidden(realpath(home))))
        # the files belong to the new user, who must read and write all of them
        user === nothing ||
            Base.run(`/usr/bin/sudo -n /usr/sbin/chown -R $user $root`)
        for s in macos_scenario(root; installer, workload, project, home = realpath(home))
            if !isempty(s.skip)
                println(io, "FAILED (skipped): ", s.name, ": ", s.skip)
                ok = false
                continue
            end
            code, text = runner(macos_command(s.script, root, profile; user))
            good, detail = s.check(code, text)
            println(io, good ? "ok      " : "FAIL    ", "macos: ", s.name, ": ", detail)
            good || (println(io, text); ok = false)
        end
    finally
        if user !== nothing
            # the new user's mounts and files are not open to this one: detach and take
            # the files back before anything is looked at
            foreach(("mnt", "mnt2")) do m
                quiet_success(
                    `/usr/bin/sudo -n /usr/bin/hdiutil detach $(joinpath(root, m))
                    -force`,
                )
            end
            me = ENV["USER"]
            Base.run(ignorestatus(`/usr/bin/sudo -n /usr/sbin/chown -R $me $root`))
            macos_drop_user(user)
        end
        for m in ("mnt", "mnt2")
            at = joinpath(root, m)
            isdir(at) && !isempty(readdir(at)) &&
                Base.run(ignorestatus(`hdiutil detach $at -force`))
        end
        rm(root; recursive = true, force = true)
    end
    return ok
end

"Runs `cmd` and gives its exit code and its output (standard output and error)."
function captured(cmd::Cmd)::Tuple{Int,String}
    out = IOBuffer()
    p = Base.run(pipeline(ignorestatus(cmd); stdout = out, stderr = out))
    return (p.exitcode, String(take!(out)))
end
