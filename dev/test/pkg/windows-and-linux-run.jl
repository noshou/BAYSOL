# SPDX-License-Identifier: LGPL-3.0-or-later

# Windows installer, the shipped archive, the Linux .run file.

@testset "the pinned NSIS: found, downloaded, checked, never run unchecked" begin
    # the download is injected: a local file stands for the server, nothing is fetched
    none() = nothing
    never(_...) = error("the network or unpacking is never reached here")
    text_error(f) =
        try
            f()
            "no error"
        catch e
            sprint(showerror, e)
        end
    @test P.NSIS_VERSION == "3.13" && startswith(P.NSIS_URL, "https://")
    @test occursin(P.NSIS_ARCHIVE, P.NSIS_URL) && length(P.NSIS_SHA256) == 64
    mktempdir() do d
        bytes = Vector{UInt8}("a pinned archive, for the test only")
        known = joinpath(d, "known.zip")
        write(known, bytes)
        digest = P.nsis_file_sha256(known)
        calls = Ref(0)
        unpacks = Ref(0)
        fetch = (url, dest) -> (calls[] += 1; write(dest, bytes))
        function unpack(zip, dest)
            unpacks[] += 1
            mkpath(dirname(joinpath(dest, P.NSIS_PROGRAM)))
            write(joinpath(dest, P.NSIS_PROGRAM), "compiler")
            return dest
        end
        store = joinpath(d, "store")
        # match: fetched, checked, unpacked, the compiler returned
        program = joinpath(store, "unpacked", P.NSIS_PROGRAM)
        @test P.ensure_makensis(:windows; find = none, store, fetch, unpack,
            expected = digest) == program
        @test isfile(program) && calls[] == 1 && unpacks[] == 1
        # kept: a second run checks the archive again and fetches nothing
        @test P.ensure_makensis(:windows; find = none, store, fetch = never,
            unpack = never, expected = digest) == program
        # an existing makensis wins: no fetch, no unpack
        @test P.ensure_makensis(:windows; find = () -> "/n/makensis", store,
            fetch = never, unpack = never, expected = digest) == "/n/makensis"
        # other systems never download
        @test P.ensure_makensis(:linux; find = none, store, fetch = never,
            unpack = never, expected = digest) === nothing
        # mismatch: the download is removed, nothing is unpacked, an error says so
        bad = joinpath(d, "bad")
        tampered = (url, dest) -> write(dest, "tampered bytes")
        msg = text_error(
            () -> P.ensure_makensis(:windows; find = none, store = bad,
                fetch = tampered, unpack = never, expected = digest),
        )
        @test occursin("SHA-256", msg) && occursin(digest, msg)
        @test !isfile(joinpath(bad, P.NSIS_ARCHIVE)) &&
              !isfile(joinpath(bad, P.NSIS_ARCHIVE * ".part")) &&
              !ispath(joinpath(bad, "unpacked"))
        # no network: the error names the fallbacks, and nothing is left behind
        offline = joinpath(d, "offline")
        down(url, dest) = error("no route to host")
        msg = text_error(
            () -> P.ensure_makensis(:windows; find = none, store = offline,
                fetch = down, unpack = never, expected = digest),
        )
        @test occursin("cannot download NSIS", msg) && occursin("BAYSOL_MAKENSIS", msg)
        @test isempty(readdir(offline))
    end
end

@testset "the Windows installer: makensis, the script and the commands" begin
    withenv("BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE" => "1") do
        mktempdir() do d
            none = Dict{String,String}()
            nowhere(_) = nothing
            @test P.find_makensis(; env = none, which = nowhere, program_dirs = [d]) ===
                  nothing
            # in a Program Files folder
            nsis = joinpath(mkpath(joinpath(d, "NSIS")), "makensis.exe")
            write(nsis, "x")
            @test P.find_makensis(;
                env = none, which = nowhere, program_dirs = [dirname(nsis)],
            ) == nsis
            # on the PATH wins over the folders
            @test P.find_makensis(;
                env = none, which = n -> n == "makensis" ? "/p/makensis" : nothing,
                program_dirs = [dirname(nsis)],
            ) == "/p/makensis"
            # the environment variable wins; a name that is no file is ignored
            mine = joinpath(d, "mine.exe")
            write(mine, "x")
            @test P.find_makensis(;
                env = Dict("BAYSOL_MAKENSIS" => mine), which = n -> "/p/makensis",
                program_dirs = [],
            ) == mine
            @test P.find_makensis(;
                env = Dict("BAYSOL_MAKENSIS" => joinpath(d, "nope")), which = nowhere,
                program_dirs = [],
            ) === nothing
        end
        verbatim(c) = c.flags & Base.UV_PROCESS_WINDOWS_VERBATIM_ARGUMENTS != 0
        @test P.windows_installer_tools() == ["makensis"]
        # the script: filled in, the settings and the rules of the installer
        s = P.nsis_script("C:\\w\\bundle\\baysol\\", "C:\\o\\baysol-1.2.3-windows-x64.exe";
            version = "1.2.3")
        # the installed files are compressed in place (compact.exe, LZX) after the copy
        @test occursin("compact.exe", s) && occursin("/EXE:LZX", s)
        for part in ("SetCompressor /SOLID lzma", "SetCompressorDictSize 64",
            "RequestExecutionLevel user", "InstallDir \"\$LOCALAPPDATA\\Programs\"",
            "Page directory",
            "OutFile \"C:\\o\\baysol-1.2.3-windows-x64.exe\"",
            "File /r \"C:\\w\\bundle\\baysol\\*.*\"", "Name \"BAYSOL 1.2.3\"",
            "\"--keep\"", "\"/KEEP\"", "SetErrorLevel 2", "SetErrorLevel 3", "Abort",
            "GetCommandLineW", "Function .onVerifyInstDir", "kernel32::GetVolumePathNameW",
            "kernel32::GetVolumeInformationW", "BAYSOL needs an NTFS drive.",
            "ExecShell \"\" \"\$SYSDIR\\cmd.exe\" \$0 SW_HIDE", "del /F /Q \"\$EXEPATH\"",
            "Function .onInstSuccess")
            @test occursin(part, s)
        end
        @test !occursin(r"@(SOURCE|OUT|VERSION|BS|MEASURE|MEASURE_FN|COMPRESS)@", s)
        # the folder tooltip: measured after compact.exe, written, then the attributes
        for part in ("Function BaysolMeasure", "kernel32::GetCompressedFileSizeW",
            "!insertmacro Locate", "\${GetSize}", "[.ShellClassInfo]", "InfoTip=",
            "Stored compressed: ", "HIDDEN|SYSTEM", "READONLY|SYSTEM")
            @test occursin(part, s)
        end
        @test findfirst("/EXE:LZX", s)[1] < findfirst("\${Locate}", s)[1] <
              findfirst("desktop.ini", s)[1]
        # no uninstaller, registry, shortcuts or prompt of its own on the success path
        for bad in ("WriteUninstaller", "WriteReg", "CreateShortCut", "MessageBox MB_YESNO")
            @test !occursin(bad, s)
        end
        # the delete is only in .onInstSuccess, behind the keep switch
        ok_part = split(s, "Function .onInstSuccess")[2]
        @test occursin("\$Keep = 0", ok_part) && occursin("del /F", ok_part)
        @test !occursin("del /F", split(s, "Function .onInstSuccess")[1])
        c = string(P.nsis_create_command("makensis", "/w/installer.nsi"))
        @test occursin("makensis -V2 /w/installer.nsi", c)
        # the silent run: verbatim, /D= last and unquoted, another working directory
        cmd = P.nsis_run_command("C:\\a b\\i.exe", "C:\\c d\\x"; keep = true, cwd = "/tmp")
        @test cmd.exec == ["C:\\a b\\i.exe", "/S", "--keep", "/NOSETUP", "/D=C:\\c d\\x"]
        @test verbatim(cmd) && cmd.dir == "/tmp"
        @test P.nsis_run_command("i", "d"; keep = false).exec ==
              ["i", "/S", "/NOSETUP", "/D=d"]
        @test P.nsis_run_command("i", "d"; keep = false, nosetup = false).exec ==
              ["i", "/S", "/D=d"]
        # the autolaunch: the wizard runs after the files, as a
        # waited console child, unless /S or /NOSETUP; the delete
        # is scheduled only when it exited with 0, never with /KEEP
        for part in ("\"/NOSETUP\"", "Var NoSetup", "Var Delete")
            @test occursin(part, s)
        end
        files_at = first(findfirst("File /r", s))
        child = "ExecWait '\"\$INSTDIR\\baysol\\bin\\baysol.exe\" setup --installer' \$5"
        wait_at = first(findfirst(child, s))
        fail_at = first(findfirst("StrCpy \$Delete 0", s))
        done_at = first(findfirst("SectionEnd", s))
        success_at = first(findfirst("Function .onInstSuccess", s))
        sched_at = first(findfirst("ExecShell", s))
        @test files_at < wait_at < fail_at < done_at < success_at < sched_at
        section = s[files_at:done_at]
        @test occursin("\${IfNot} \${Silent}\n  \${AndIf} \$NoSetup = 0", section)
        # "error" (no start) is not 0 either
        @test occursin("\${If} \$5 != \"0\"", section)
        @test occursin("\${If} \$Keep = 0\n  \${AndIf} \$Delete = 1", ok_part)
        # no fixed delay in front of the delete
        @test !occursin(r"ping -n [3-9]|Sleep", s)
        @test !occursin("MessageBox", split(s, "Function .onInstSuccess")[2])
        # no checkbox
        @test !occursin(r"Page (custom|finish)|CheckBox|MUI_FINISHPAGE_RUN", s)
        @test all(length(l) <= 92 for l in split(s, '\n'))
        # NTFS: the directory page refuses another volume; a silent install into one stops
        # in .onInit with status 3 before the section, which is where the folder is made
        oninit = split(split(s, "Function .onInit")[2], "FunctionEnd")[1]
        @test occursin("Call VolumeFs", oninit) && occursin("SetErrorLevel 3", oninit)
        @test occursin("\${If} \${Silent}", oninit)
        @test occursin("Call VolumeFs", split(s, "Function .onVerifyInstDir")[2])
        @test findfirst("Call VolumeFs", s)[1] < findfirst("\nSection\n", s)[1]
        # a folder that holds baysol: a silent install stops in .onInit with status 4
        # before the section; the directory page does not accept it (its Next explains why)
        @test occursin("SetErrorLevel 4", oninit)
        @test occursin("\${FileExists} \"\$INSTDIR\\baysol\"", oninit)
        @test findfirst("SetErrorLevel 4", s)[1] < findfirst("\nSection\n", s)[1]
        verify = split(split(s, "Function .onVerifyInstDir")[2], "FunctionEnd")[1]
        @test occursin("\${FileExists} \"\$INSTDIR\\baysol\"", verify)
        @test occursin("already installed in \$INSTDIR", verify) &&
              occursin("Abort", verify)
        # the folder this run makes is recorded before it is made
        @test findfirst("StrCpy \$Made 1", s)[1] < findfirst("CreateDirectory", s)[1]
        # the hidden delete helper, run for real on Windows against
        # a locked file: it retries until the file is really gone,
        # which happens when the program that holds it has ended
        helper = match(r"StrCpy \$0 '(for /L .*?)'\n    StrCpy \$1 '(.*?)'\n"s, s)
        @test helper !== nothing
        Platform.iswindows() ||
            skipped("the hidden delete helper of the Windows installer",
                "runs cmd.exe against a locked executable: Windows only")
        if helper !== nothing && Platform.iswindows()
            mktempdir() do d
                locked = joinpath(d, "locked copy.exe")
                ping =
                    joinpath(get(ENV, "SystemRoot", "C:\\Windows"), "System32", "ping.exe")
                cp(ping, locked)
                line = replace(helper[1] * helper[2], "\$EXEPATH" => locked)
                holder =
                    run(pipeline(`$locked -n 4 127.0.0.1`; stdout = devnull); wait = false)
                sleep(0.5)
                @test process_running(holder) && isfile(locked)   # a running file cannot go
                t0 = time()
                hidden = run(
                    Cmd(Cmd(["cmd.exe", "/S", "/C", "\"" * line * "\""]);
                        windows_verbatim = true); wait = false)
                sleep(1.5)
                @test isfile(locked) && process_running(holder)   # still held: still there
                wait(holder)
                wait(hidden)
                @test !isfile(locked)                                # gone once released
                @test success(hidden) && time() - t0 < 30            # bounded
                # a file that is already gone: nothing to do, the helper ends at once
                line2 =
                    replace(helper[1] * helper[2], "\$EXEPATH" => joinpath(d, "none.exe"))
                t1 = time()
                @test success(
                    Cmd(Cmd(["cmd.exe", "/S", "/C", "\"" * line2 * "\""]);
                        windows_verbatim = true),
                )
                @test time() - t1 < 10
            end
        end
        # the sizes of a tree
        mktempdir() do d
            mkpath(joinpath(d, "a", "b"))
            write(joinpath(d, "a", "b", "f"), "123")
            write(joinpath(d, "g"), "12")
            @test P.tree_sizes(d) == Dict("a/b/f" => 3, "g" => 2)
            @test isempty(P.tree_sizes(joinpath(d, "nope")))
        end
        # the smoke test of the finished installer: a canned runner that behaves, or not
        mktempdir() do d
            bundle = mkpath(joinpath(d, "baysol"))
            write(joinpath(bundle, "baysol.exe"), "exe")
            write(joinpath(mkpath(joinpath(bundle, "lib")), "x.dll"), "dll")
            exe = joinpath(d, "a.exe")
            write(exe, "x")
            function runner(; unpack = true, delete = true, ok = true, small = false,
                keeps = true, tip = true)
                return function (cmd; timeout = 0)
                    args = cmd.exec
                    dest = args[end][4:end]
                    @test args[2] == "/S" && startswith(args[end], "/D=") && verbatim(cmd)
                    @test occursin(' ', args[1]) && occursin(' ', dest)
                    @test cmd.dir != d && isdir(cmd.dir)
                    if unpack
                        mkpath(dest)
                        cp(bundle, joinpath(dest, "baysol"))
                        small && write(joinpath(dest, "baysol", "lib", "x.dll"), "d")
                        tip && write(joinpath(dest, "baysol", "desktop.ini"),
                            "[.ShellClassInfo]\r\nInfoTip=test\r\n")
                    end
                    keep = "--keep" in args
                    (delete && !keep || !keeps && keep) && rm(args[1])
                    return (ok, "out", ok ? 0 : 2)
                end
            end
            # the attributes the installer sets on the tooltip (a made-up file system)
            tip_attrs(p) = endswith(p, "desktop.ini") ? 0x06 : 0x05
            smoke(; kw...) = P.nsis_smoke(exe, bundle; wait_gone = 1,
                attributes = tip_attrs, kw...)
            @test smoke(run = runner())[1]
            @test !smoke(run = runner(delete = false))[1]            # stayed
            @test !smoke(run = runner(keeps = false))[1]             # --keep deleted it
            @test !smoke(run = runner(unpack = false))[1]            # nothing written
            @test !smoke(run = runner(small = true))[1]              # a size differs
            @test !smoke(run = runner(tip = false))[1]               # no folder tooltip
            @test !smoke(run = runner(ok = false))[1]                # status 2
            @test isfile(exe)   # only the copies are ever run or deleted
        end
        # the folder tooltip: its file and the Windows attributes (made up, any system)
        mktempdir() do d
            @test P.folder_tip_problems(d) == ["no desktop.ini in $d"]
            ini = joinpath(d, "desktop.ini")
            write(ini, "[.ShellClassInfo]\r\nInfoTip=1.0 GB\r\n")
            @test isempty(P.folder_tip_problems(d; os = :linux))
            write(ini, "[.ShellClassInfo]\r\n")
            @test P.folder_tip_problems(d; os = :linux) ==
                  ["the desktop.ini has no InfoTip"]
            write(ini, "[.ShellClassInfo]\r\nInfoTip=1.0 GB\r\n")
            # hidden+system for the file, read-only+system for the folder
            right = p -> endswith(p, "desktop.ini") ? 0x06 : 0x05
            @test isempty(P.folder_tip_problems(d; os = :windows, attributes = right))
            @test length(P.folder_tip_problems(d; os = :windows, attributes = _ -> 0)) == 2
        end
        # the gates: the preflight rows and make_archive reach the installer on Windows only
        @test [r[2] for r in P.installer_checks(:windows; find = () -> "/n/makensis")] ==
              ["program makensis"]
        @test P.installer_checks(:windows; find = () -> "/n/makensis")[1][1]
        @test !P.installer_checks(:windows; find = () -> nothing,
            ensure = (_; find) -> nothing)[1][1]
        # a download that fails makes the row fail (the preflight message, not a crash)
        failing(_; find) = throw(Dev.Common.ToolError("bysl pkg: cannot download NSIS", 1))
        @test !P.installer_checks(:windows; find = () -> nothing,
            ensure = failing)[1][1]
        for os in (:linux, :macos)
            @test isempty(P.installer_checks(os; find = () -> error("never reached")))
        end
        # make_archive per system, with canned runners
        mktempdir() do d
            asked = String[]
            archive = joinpath(d, "a.run")
            mkpath(joinpath(d, "bundle", "baysol"))
            # the stand-in tools write their outputs:
            # the image (the 4th word) and the archive
            ok(cmd) = (push!(asked, string(cmd)); write(cmd.exec[3], "x"); true)
            fuse = joinpath(d, "squashfuse")
            write(fuse, "#!/bin/sh\n")
            tools = (; mksquashfs = "/x/mksquashfs", squashfuse = fuse)
            never(_...) = error("the Windows installer is never reached on Linux")
            P.make_archive(d, archive; os = :linux, run = ok, makensis = never,
                smoke = never,
                squash_tools = () -> tools)
            @test length(asked) == 2 && startswith(asked[1], "`mksquashfs ") &&
                  startswith(asked[2], "`tar ") && !occursin("xz", asked[2])
            @test startswith(read(archive, String), P.linux_run_header()) &&
                  endswith(read(archive, String), "x") && !isfile(archive * ".payload")
            rm(archive)
            @test_throws Dev.Common.ToolError P.make_archive(
                d, archive; os = :linux, run = _ -> true, makensis = never, smoke = never,
                squash_tools = () -> tools,
            )
            @test_throws Dev.Common.ToolError P.make_archive(
                d, archive; os = :linux, run = _ -> false, makensis = never, smoke = never,
                squash_tools = () -> tools,
            )
            # Windows: compile, then test the installer;
            # no makensis is an error, nothing is run
            exe_path = joinpath(d, "baysol-1.2.3-windows-x64.exe")
            folder = mkpath(joinpath(d, "bundle", "baysol"))
            write(joinpath(folder, "baysol.exe"), "x")
            asked = String[]
            okw(cmd) = (push!(asked, string(cmd)); write(exe_path, "x"); true)
            smoked = []
            smoke_ok(f, b) = (push!(smoked, (f, b)); (true, ""))
            P.make_archive(
                d, exe_path; os = :windows, run = okw, makensis = _ -> "/n/makensis",
                smoke = smoke_ok,
            )
            @test length(asked) == 1 && occursin("/n/makensis -V2", asked[1]) &&
                  occursin("installer.nsi", asked[1])
            @test smoked == [(exe_path, folder)]
            script = read(joinpath(d, "installer.nsi"), String)
            @test occursin("Name \"BAYSOL 1.2.3\"", script) &&
                  occursin(abspath(folder), script) && occursin(abspath(exe_path), script)
            asked = String[]
            @test_throws Dev.Common.ToolError P.make_archive(
                d, exe_path; os = :windows, run = okw, makensis = _ -> nothing,
                smoke = smoke_ok,
            )
            @test isempty(asked)
            # makensis fails, or writes no file: an error
            @test_throws Dev.Common.ToolError P.make_archive(
                d, exe_path; os = :windows, run = _ -> false, makensis = _ -> "/n/m",
                smoke = smoke_ok,
            )
            @test_throws Dev.Common.ToolError P.make_archive(
                d, exe_path; os = :windows, run = _ -> true, makensis = _ -> "/n/m",
                smoke = smoke_ok,
            )
            # the smoke test of the installer fails: an error
            @test_throws Dev.Common.ToolError P.make_archive(
                d, exe_path; os = :windows, run = okw, makensis = _ -> "/n/m",
                smoke = (_, _) -> (false, "it stayed"),
            )
        end
        # live, with a real makensis when there is one (a tiny bundle):
        # the installer unpacks the same files, deletes itself, and
        # keeps itself with --keep (the smoke test does it)
        real = P.Platform.iswindows() ? P.find_makensis() : nothing
        P.Platform.iswindows() && real === nothing &&
            error("install makensis: run `bysl deps`")
        P.Platform.iswindows() ||
            skipped("the real NSIS installer", "makensis builds it on Windows")
        if real !== nothing
            mktempdir() do d
                work = joinpath(d, "work dir")
                mkpath(joinpath(work, "bundle", "baysol", "sub"))
                mkpath(joinpath(work, "bundle", "baysol", "bin"))
                write(joinpath(work, "bundle", "baysol", "bin", "baysol.exe"), "x")
                write(joinpath(work, "bundle", "baysol", "sub", "a.txt"), "y")
                exe = joinpath(work, "baysol-0.0.1-windows-x64.exe")
                P.make_archive(work, exe; os = :windows)   # includes the smoke test
                @test isfile(exe) && filesize(exe) > 10_000
                # a /D= folder NSIS cannot use is refused:
                # status 2, the file stays, no folder
                blocker = joinpath(d, "blocker")
                write(blocker, "x")
                inst = joinpath(d, "bad copy.exe")
                cp(exe, inst)
                ok, _, code = P.smoke_run(
                    P.nsis_run_command(inst, joinpath(blocker, "sub"); keep = false);
                    timeout = 120,
                )
                sleep(1)
                @test !ok && code == 2 && isfile(inst) && !ispath(joinpath(blocker, "sub"))
                # an install into a folder that holds baysol: the first one
                # installs (exit 0), the second is refused with status 4
                # and writes or deletes nothing (sizes and times of every
                # entry are compared before and after), the file stays
                listing(root) = begin
                    out = Tuple{String,Int,Float64}[]
                    for (dir, subs, files) in walkdir(root)
                        for f in vcat(subs, files)
                            p = joinpath(dir, f)
                            size = isdir(p) ? -1 : filesize(p)
                            push!(out, (relpath(p, root), size, mtime(p)))
                        end
                    end
                    sort!(out)
                end
                twice = joinpath(d, "twice folder")
                inst2 = joinpath(d, "twice copy.exe")
                cp(exe, inst2)
                ok1, _, code1 = P.smoke_run(
                    P.nsis_run_command(inst2, twice; keep = true);
                    timeout = 120,
                )
                exe_there = joinpath(twice, "baysol", "bin", "baysol.exe")
                @test ok1 && code1 == 0 && isfile(exe_there)
                before = listing(twice)
                ok2, _, code2 = P.smoke_run(
                    P.nsis_run_command(inst2, twice; keep = true);
                    timeout = 120,
                )
                @test !ok2 && code2 == 4 && isfile(inst2)
                @test listing(twice) == before && length(before) > 3
            end
        end
        # unpack_shipped per system: the command it runs
        mktempdir() do d
            work = mkpath(joinpath(d, "work"))
            src = joinpath(d, "a.run")
            write(src, "x")
            sh_word = "`env BAYSOL_IN_TERMINAL=1 sh "
            # Linux: the canned `.run` twice (the copy, then --keep), then the FUSE mount
            for (os, word, n) in ((:linux, sh_word, 3), (:windows, " /S --keep ", 1))
                log = String[]
                run_(cmd) = begin
                    push!(log, string(cmd))
                    if os === :linux && !startswith(string(cmd), sh_word)
                        # the mount: the program of the image appears at the mount point
                        program = Platform.program(cmd.exec[end], :linux)
                        mkpath(dirname(program))
                        write(program, "b")
                        return true
                    end
                    # a canned `.run`: removes its copy unless --keep
                    if os === :linux && !("--keep" in cmd.exec)
                        rm(cmd.exec[4])
                    end
                    out = mkpath(joinpath(work, "shipped", "baysol"))
                    if os === :linux    # what the mount needs
                        foreach(
                            f -> write(joinpath(out, f), "x"),
                            ("squashfuse", "baysol.sqsh"),
                        )
                    end
                    write(
                        joinpath(mkpath(dirname(Platform.program(out, os))),
                            basename(Platform.program(out, os))),
                        "b",
                    )    # a Windows one is in bin
                    true
                end
                P.unpack_shipped(src, work; os, run = run_)
                @test length(log) == n && occursin(word, log[1])
                @test_throws Dev.Common.ToolError P.unpack_shipped(
                    src, work; os, run = _ -> false,
                )
            end
            # Linux: a copy that is still there after the run is an error
            @test_throws Dev.Common.ToolError P.unpack_shipped(
                src, work; os = :linux, run = _ -> true,
            )
        end

    end
end

# The live Windows installer: its program is a second NSIS build that exits with the
# status in BAYSOL_TEST_EXIT. Silent (`/S`) runs skip the wizard, so only the delete and
# `--keep` are checked here; the wizard's statuses need the GUI path (done by hand).
const FAKE_EXIT_NSI = raw"""
Unicode true
RequestExecutionLevel user
SilentInstall silent
OutFile "@OUT@"
Section
SectionEnd
Function .onInit
  ReadEnvStr $0 BAYSOL_TEST_EXIT
  SetErrorLevel $0
  Quit
FunctionEnd
"""

@testset "the Windows installer deletes itself: a live silent run" begin
    if !Platform.iswindows()
        skipped("the live Windows installer run", "NSIS and a Windows program")
    else
        nsis = P.find_makensis()
        nsis === nothing && error("install makensis: run `bysl deps`")
        mktempdir() do d
            bundle = mkpath(joinpath(d, "bundle", "baysol"))
            exe = joinpath(mkpath(joinpath(bundle, "bin")), "baysol.exe")
            fake = joinpath(d, "fake.nsi")
            write(fake, replace(FAKE_EXIT_NSI, "@OUT@" => exe))
            run(P.nsis_create_command(nsis, fake))
            cp(exe, joinpath(bundle, "baysol-tui.exe"))
            write(joinpath(mkpath(joinpath(bundle, "lib")), "x.dll"), "dll")
            installer = joinpath(d, "baysol-test-windows-x64.exe")
            script = joinpath(d, "installer.nsi")
            write(script, P.nsis_script(bundle, installer; version = "0.0.1"))
            run(P.nsis_create_command(nsis, script))
            @test isfile(installer)
            # one run of a copy of the installer, then a bounded wait for its file
            function live(; keep::Bool = false, nosetup::Bool = false)
                copy = joinpath(mkpath(joinpath(d, "run-$(rand(UInt32))")), "inst.exe")
                cp(installer, copy)
                dest = joinpath(d, "dest $(rand(UInt32))")    # a folder with a space
                cmd = P.nsis_run_command(copy, dest; keep, nosetup, cwd = d)
                ok = success(cmd)
                t0 = time()
                while isfile(copy) && time() - t0 < 60
                    sleep(0.5)
                end
                return (ok, copy, dest)
            end
            ok, copy, dest = live()
            @test ok && !isfile(copy)                  # /S: installed and deleted
            @test isfile(joinpath(dest, "baysol", "bin", "baysol.exe"))
            ok, copy, _ = live(nosetup = true)
            @test ok && !isfile(copy)                  # /NOSETUP: deleted at once
            ok, copy, _ = live(keep = true)
            @test ok && isfile(copy)                   # --keep: never deleted
        end
    end
end

# the payload of a `.run`: a plain tar archive of the folder `baysol` in `dir`
function tar_payload(payload, dir)
    force = Platform.iswindows() ? ["--force-local"] : String[]    # GNU tar of Windows
    return P.rc(`tar $force -czf $payload -C $dir baysol`)
end

@testset "the shipped archive is unpacked like a user does it" begin
    withenv("BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE" => "1") do
        if !Platform.islinux()
            skipped("the shipped .run is unpacked and its image mounted",
                "Linux only: the SquashFS image is mounted through FUSE")
            return
        end
        foreach(need_tool, ("sh", "tar", "tail", "mksquashfs", "squashfuse"))
        old_path = tools_on_path!()
        mktempdir() do d
            work = mkpath(joinpath(d, "work"))
            # a real .run made like make_archive makes it
            begin
                bundle = mkpath(joinpath(d, "bundle"))
                mkpath(joinpath(bundle, "baysol"))
                write(Platform.program(joinpath(bundle, "baysol"), :linux), "x")
                archive = joinpath(d, "a.run")
                P.make_archive(d, archive; os = :linux)
                @test isfile(archive)
                out = P.unpack_shipped(archive, work; os = :linux)
                # Linux runs the program from the mounted image, as a user does
                @test out == joinpath(work, "shipped-mount") &&
                      isfile(Platform.program(out, :linux))
                @test isfile(joinpath(work, "shipped", "baysol", "baysol.sqsh"))
                # a mount left by a killed build does not stop the next unpack
                @test P.unpack_shipped(archive, work; os = :linux) == out
                P.release_shipped(out; os = :linux)
                @test !ispath(out)
                # no program at all
                empty = mkpath(joinpath(d, "bundle2", "baysol"))
                write(joinpath(empty, "README"), "x")
                archive2 = joinpath(d, "empty.run")
                payload2 = joinpath(d, "empty.payload")
                @test tar_payload(payload2, joinpath(d, "bundle2"))
                P.write_run(archive2, payload2)
                @test_throws Dev.Common.ToolError P.unpack_shipped(
                    archive2, work; os = :linux,
                )
                @test !ispath(out)     # and nothing stays mounted
            end
        end
        restore_path!(old_path)

    end
end

@testset "the Linux .run file: header, build and a real run" begin
    # the header's skip is its own length (a fixed point), written without zero padding
    header = P.linux_run_header()
    @test !occursin("@SKIP@", header) && startswith(header, "#!/bin/sh\n")
    skip = parse(Int, match(r"^skip=(\d+)$"m, header)[1])
    @test skip == ncodeunits(header) && isascii(header) && endswith(header, "exit \$rc\n")
    @test !occursin(r"^skip=0\d"m, header)
    @test P.linux_run_header("a @SKIP@ b") == "a 5 b"
    @test_throws Dev.Common.ToolError P.linux_run_header("no placeholder")
    old_in_terminal = get(ENV, "BAYSOL_IN_TERMINAL", nothing)
    # the real runs below never relaunch (WSLg sets DISPLAY)
    ENV["BAYSOL_IN_TERMINAL"] = "1"
    # a tiny .run from a tiny payload: header, then the payload bytes, mode 755
    mktempdir() do d
        payload = joinpath(d, "p.tar")
        bytes = UInt8[0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00, 0x00, 0xff, 0x0a]
        write(payload, bytes)
        run_file = joinpath(d, "a.run")
        P.write_run(run_file, payload)
        blob = read(run_file)
        @test blob[1:skip] == Vector{UInt8}(codeunits(header)) &&
              blob[(skip+1):end] == bytes
        if Platform.iswindows()
            skipped("the mode 755 of the .run file", "Windows files carry no Unix mode")
        else
            @test filemode(run_file) & 0o777 == 0o755
        end
    end
    sh = need_tool("sh")
    foreach(need_tool, ("tar", "tail"))
    sp = Platform.posix_path
    shcmd(f, args...) = Cmd([sh, sp(f), String[sp(a) for a in args]...])
    old_path = tools_on_path!()
    # a file stands for /dev/fuse and a stand-in fusermount3 is on the PATH: the header
    # checks both, and the machine that runs the tests may have neither
    fuse_root = mktempdir()
    devfile = joinpath(fuse_root, "fuse-device")
    write(devfile, "")
    fshims = Shims(joinpath(fuse_root, "shims"); log = joinpath(fuse_root, "shim.log"))
    fake!(fshims, joinpath(fuse_root, "fbin"), "fusermount3", [rule(["log"])])
    # the libraries the header looks for (`ldconfig -p`)
    fake!(fshims, joinpath(fuse_root, "fbin"), "ldconfig",
        [rule([
            "print",
            "libfuse3.so.4 (libc6,x86-64) => /usr/lib64/libfuse3.so.4
libatomic.so.1 (libc6,x86-64) => /usr/lib64/libatomic.so.1
",
        ])])
    ENV["PATH"] = tools_path(joinpath(fuse_root, "fbin"))
    write_fuse_run(f, p) = P.write_run(f, p; device = devfile, loader = RUN_LOADER)
    skip_dev =
        ncodeunits(P.linux_run_header(; device = devfile, loader = RUN_LOADER))
    begin
        mktempdir() do d
            bundle = mkpath(joinpath(d, "bundle", "baysol"))
            # the header checks the program can run: mode 755 on Unix, the `#!` line for
            # the `sh` of Git on Windows, which has no mode
            program = "#!/bin/sh\nexit 0\n"
            write(joinpath(bundle, "baysol"), program)
            chmod(joinpath(bundle, "baysol"), 0o755)
            payload = joinpath(d, "p.tar")
            @test tar_payload(payload, joinpath(d, "bundle"))
            good = joinpath(d, "good.run")
            write_fuse_run(good, payload)
            fresh(name) = (f = joinpath(d, name); cp(good, f); f)
            read_ok(cmd) = success(pipeline(cmd; stdout = devnull, stderr = devnull))
            # unpack into DIR, then the file is gone
            f = fresh("one.run")
            dest = joinpath(d, "dest one")      # a folder name with a space
            @test read_ok(shcmd(f, "--no-setup", dest))
            @test read(joinpath(dest, "baysol", "baysol"), String) == program
            # a program that cannot run (as on a noexec file system): said, file kept
            noexec = joinpath(d, "noexec")
            write(joinpath(bundle, "baysol"), "program")
            chmod(joinpath(bundle, "baysol"), 0o644)
            flat = joinpath(d, "flat.tar")
            @test tar_payload(flat, joinpath(d, "bundle"))
            write_fuse_run(noexec * ".run", flat)
            said = IOBuffer()
            p = run(
                pipeline(ignorestatus(shcmd(noexec * ".run", "--no-setup", noexec));
                    stdout = devnull, stderr = said),
            )
            @test p.exitcode == 1 && isfile(noexec * ".run")
            @test occursin("programs cannot be run from", String(take!(said)))
            @test !ispath(f)
            # a folder that already holds baysol: status 4, nothing is written there
            # (its file is not replaced), the file stays
            f = fresh("held.run")
            held = mkpath(joinpath(d, "held"))
            mkpath(joinpath(held, "baysol"))
            write(joinpath(held, "baysol", "mine.txt"), "m")
            said = IOBuffer()
            p = run(
                pipeline(ignorestatus(shcmd(f, "--no-setup", held));
                    stdout = devnull, stderr = said),
            )
            @test p.exitcode == 4 && isfile(f)
            @test occursin("already exists", String(take!(said)))
            @test read(joinpath(held, "baysol", "mine.txt"), String) == "m"
            @test !ispath(joinpath(held, "baysol", "baysol"))
            # --keep: the file stays
            f = fresh("two.run")
            dest = joinpath(d, "dest-two")
            @test read_ok(shcmd(f, "--keep", "--no-setup", dest))
            @test isfile(joinpath(dest, "baysol", "baysol")) && isfile(f)
            # --keep after DIR is a switch, not the DIR
            f = fresh("two-b.run")
            dest = joinpath(d, "dest-two-b")
            @test read_ok(shcmd(f, dest, "--no-setup", "--keep"))
            @test isfile(joinpath(dest, "baysol", "baysol")) && isfile(f)
            @test !ispath(joinpath(d, "--keep"))
            # DIR defaults to the current folder (the file is run by its relative name)
            f = fresh("three.run")
            here = mkpath(joinpath(d, "here"))
            @test read_ok(Cmd(shcmd("../three.run", "--no-setup"); dir = here))
            @test isfile(joinpath(here, "baysol", "baysol")) && !ispath(f)
            # --help prints the usage and touches nothing
            f = fresh("four.run")
            out = read(shcmd(f, "--help"), String)
            @test occursin("usage:", out) && occursin("tar -x", out) && isfile(f)
            # a corrupt payload: exit 1, the file stays
            f = joinpath(d, "bad.run")
            write_fuse_run(f, payload)
            data = read(f)
            damage!(data)  # the unpack fails
            write(f, data)
            err = joinpath(d, "err.txt")
            bad = run(
                pipeline(ignorestatus(shcmd(f, joinpath(d, "dest-bad")));
                    stdout = devnull, stderr = err),
            )
            @test bad.exitcode == 1
            @test isfile(f) && occursin("kept", read(err, String))

            # --- the wizard as a child: the file goes only after it exited with 0
            # the fake `baysol` is a Julia shim behind an sh launcher: it logs, checks that
            # the .run file is still there, and ends as the rules of each run say
            fake_root = mkpath(joinpath(d, "fake-bundle"))
            wiz = Shims(joinpath(d, "wizard-shim"))
            fake!(wiz, joinpath(fake_root, "baysol"), "baysol")
            fake_payload = joinpath(d, "fake.tar")
            @test tar_payload(fake_payload, fake_root)
            fake_good = joinpath(d, "fake-good.run")
            write_fuse_run(fake_good, fake_payload)
            fake_n = Ref(0)
            function with_child(args...; rc = 0, signal = "", good = fake_good)
                fake_n[] += 1
                f = joinpath(d, "fake-$(fake_n[]).run")
                cp(good, f)
                dest = joinpath(d, "fake-dest-$(fake_n[])")
                wiz.log = joinpath(d, "fake-$(fake_n[]).log")
                rules!(
                    wiz,
                    "baysol",
                    [
                        rule(["log", "child-start {args}"],
                            ["log_exists", f, "child-run-present", "child-run-gone"],
                            (
                                isempty(signal) ? Any[] : Any[["kill", parse(Int, signal)]]
                            )...,
                            ["sleep", 0.3], ["log", "child-end"]; rc),
                    ],
                )
                p = run(
                    pipeline(ignorestatus(shcmd(f, args..., dest));
                        stdout = devnull, stderr = devnull),
                )
                return (; code = p.exitcode, kept = isfile(f), dest,
                    log = shim_log(wiz))
            end
            started = "child-start setup --installer"
            r = with_child()
            @test r.code == 0 && !r.kept && isdir(joinpath(r.dest, "baysol"))
            # the file was there while the wizard ran, and is gone after it ended
            @test r.log == [started, "child-run-present", "child-end"]
            for rc in (23, 22, 130, 1)
                r = with_child(; rc)
                @test r.code == rc && r.kept && last(r.log) == "child-end"
            end
            for sig in ("9", "6")   # killed, aborted: the file stays
                r = with_child(; signal = sig)
                @test r.code != 0 && r.kept && r.log == [started, "child-run-present"]
            end
            r = with_child("--keep")
            @test r.code == 0 && r.kept && last(r.log) == "child-end"
            r = with_child("--keep"; rc = 23)
            @test r.code == 23 && r.kept
            r = with_child("--no-setup")
            @test r.code == 0 && !r.kept && isempty(r.log)
            @test isdir(joinpath(r.dest, "baysol"))
            r = with_child("--no-setup", "--keep")
            @test r.code == 0 && r.kept && isempty(r.log)
            # a failed unpack starts no wizard and keeps the file
            fake_bad = joinpath(d, "fake-bad.run")
            write_fuse_run(fake_bad, fake_payload)
            data = read(fake_bad)
            damage!(data)  # the unpack fails
            write(fake_bad, data)
            r = with_child(; good = fake_bad)
            @test r.code == 1 && r.kept && isempty(r.log)
            # a wizard that cannot start (no execute bit) keeps the file
            fake_dead = joinpath(d, "dead-bundle")
            dead_exe = joinpath(mkpath(joinpath(fake_dead, "baysol")), "baysol")
            write(dead_exe, "#!/bin/sh\n")
            chmod(dead_exe, 0o644)
            dead_payload = joinpath(d, "dead.tar")
            @test tar_payload(dead_payload, fake_dead)
            dead_run = joinpath(d, "dead.run")
            write_fuse_run(dead_run, dead_payload)
            if Platform.iswindows()
                skipped("a wizard without the execute bit keeps the file",
                    "Git Bash starts any file that begins with #!; there is no mode bit")
            else
                r = with_child(; good = dead_run)
                @test r.code != 0 && r.kept && isempty(r.log)
            end
            # the usage names the switch; the script arms no timer or scheduler
            @test occursin("--no-setup", read(shcmd(fake_good, "--help"), String))
            @test !occursin(r"\b(sleep|cron|systemd|nohup)\b", header)

            # --- relaunch in a terminal: PATH shims stand in for the mechanisms
            tool_dirs = isolated_tools(joinpath(d, "tools"),
                ("sh", "env", "tail", "tar", "gzip", "mktemp", "sed", "rm", "chmod",
                    "mkdir", "cat", "grep"))
            logf = joinpath(d, "launch.log")
            # a launcher that records itself and its arguments, then runs the command
            function shim(dir, name; fail = false, exec = Any[["exec_args", false]])
                s = Shims(joinpath(d, "shims", basename(dir), name); log = logf)
                body = Any[["log", "launcher:$name"], ["log_args", "arg:"]]
                fake!(s, dir, name, [fail ? rule(body...; rc = 1) : rule(body..., exec...)])
            end
            # the stand-in for the -e style launchers: drop the -e, run the rest
            dash_e = Any[["exec_args", true]]
            # gio launch FILE: log the desktop file, then run its Exec line as a desktop
            # does (undo the file-level escapes, then the shell reads the quoted words)
            gio_exec = Any[["gio_exec"]]
            enter = joinpath(d, "enter.txt")
            write(enter, "\n")
            function relaunch(f, args...; shims, term = nothing, display = ":0",
                wayland = nothing, guard = nothing, wait = nothing, home = d,
                setup = false)
                rm(logf; force = true)
                out = joinpath(d, "out.txt")
                extra = setup ? String[] : ["--no-setup"]
                cmd = addenv(shcmd(f, args..., extra...),
                    "PATH" => join(
                        [tool_dirs; shims; [joinpath(fuse_root, "fbin")]],
                        Platform.PATH_SEP,
                    ),
                    "HOME" => home,
                    "TERMINAL" => term, "DISPLAY" => display,
                    "WAYLAND_DISPLAY" => wayland, "BAYSOL_IN_TERMINAL" => guard,
                    "BAYSOL_RUN_WAIT" => wait)
                p = run(
                    pipeline(ignorestatus(cmd); stdin = enter, stdout = out,
                        stderr = out),
                )
                log = isfile(logf) ? readlines(logf) : String[]
                return p.exitcode, read(out, String), log
            end
            all_shims = joinpath(d, "all")
            shim(all_shims, "myterm"; exec = dash_e)
            shim(all_shims, "xdg-terminal-exec")
            shim(all_shims, "x-terminal-emulator"; exec = dash_e)
            shim(all_shims, "gio"; exec = gio_exec)
            weird = joinpath(d, "my dir")
            mkpath(weird)
            # a double quote cannot be in a Windows file name
            q = Platform.iswindows() ? "" : "\"q\" "
            Platform.iswindows() && skipped("a double quote in the .run file name",
                "Windows file names cannot hold it")
            name = joinpath(weird, "we ird $(q)\$x's.run")
            dest = joinpath(d, "de st $(q)\$y")
            fresh_at(path) = (rm(dest; recursive = true, force = true);
                cp(good, path; force = true); path)

            # 1. $TERMINAL first; arguments and the path with spaces arrive unchanged
            f = fresh_at(name)
            code, out, log = relaunch(f, "--keep", dest; shims = [all_shims],
                term = "myterm")
            @test code == 0 && log[1] == "launcher:myterm" &&
                  count(startswith("launcher:"), log) == 1
            @test "arg:env" in log && "arg:sh" in log && "arg:$(slash(f))" in log &&
                  "arg:--keep" in log && "arg:$(slash(dest))" in log
            @test isfile(joinpath(dest, "baysol", "baysol")) && isfile(f)
            @test occursin("Press Enter to close this window.", out) &&
                  occursin("kept $(slash(f))", out)
            # without --keep the relaunched run removes the file and still waits
            f = fresh_at(name)
            code, out, log = relaunch(f, dest; shims = [all_shims], term = "myterm")
            @test code == 0 && !ispath(f) && occursin("Press Enter", out) &&
                  occursin("removed $(slash(f))", out)
            # $TERMINAL set but not found: the next mechanism (xdg-terminal-exec)
            f = fresh_at(name)
            code, out, log = relaunch(f, "--keep", dest; shims = [all_shims],
                term = "no-such-terminal")
            @test log[1] == "launcher:xdg-terminal-exec" && code == 0
            # a launcher that fails: the next one is tried
            only_x = joinpath(d, "failing")
            shim(only_x, "xdg-terminal-exec"; fail = true)
            shim(only_x, "x-terminal-emulator"; exec = dash_e)
            rm(dest; recursive = true, force = true)
            code, out, log = relaunch(f, "--keep", dest; shims = [only_x])
            @test "launcher:xdg-terminal-exec" in log &&
                  "launcher:x-terminal-emulator" in log
            # 3. x-terminal-emulator alone (and WAYLAND_DISPLAY instead of DISPLAY)
            only_xte = joinpath(d, "xte")
            shim(only_xte, "x-terminal-emulator"; exec = dash_e)
            rm(dest; recursive = true, force = true)
            code, out, log = relaunch(f, "--keep", dest; shims = [only_xte],
                display = nothing, wayland = "wayland-0")
            @test log[1] == "launcher:x-terminal-emulator" && "arg:-e" in log && code == 0
            # 4. gio launch of a temporary .desktop file, quoted for any path
            only_gio = joinpath(d, "giodir")
            shim(only_gio, "gio"; exec = gio_exec)
            f = fresh_at(name)
            code, out, log = relaunch(f, dest; shims = [only_gio])
            @test log[1] == "launcher:gio" && "arg:launch" in log
            @test "Terminal=true" in log && "Type=Application" in log &&
                  any(startswith("Exec=env BAYSOL_IN_TERMINAL=1"), log)
            desktop = only(filter(startswith("desktop:"), log))[9:end]
            @test !ispath(desktop) && !ispath(dirname(desktop))
            @test code == 0 && !ispath(f) && isfile(joinpath(dest, "baysol", "baysol"))
            @test occursin("Press Enter", out)
            # the loop guard: a set BAYSOL_IN_TERMINAL never relaunches (no waiting either)
            f = fresh_at(name)
            code, out, log = relaunch(f, "--keep", dest; shims = [all_shims],
                term = "myterm", guard = "1")
            @test code == 0 && isempty(log) && !occursin("Press Enter", out) && isfile(f)
            # no graphical session: no relaunch
            rm(dest; recursive = true, force = true)
            code, out, log = relaunch(f, "--keep", dest; shims = [all_shims],
                term = "myterm", display = nothing)
            @test code == 0 && isempty(log) && !occursin("Press Enter", out)
            # nothing available: exit 1, the file stays, one line in the log
            f = fresh_at(name)
            home = mkpath(joinpath(d, "home"))
            code, out, log = relaunch(f, dest; shims = String[], home)
            @test code == 1 && isfile(f) && isempty(log)
            lines = readlines(joinpath(home, "baysol-install.log"))
            @test length(lines) == 1 && occursin("no terminal could be opened", lines[1])
            @test occursin("no terminal could be opened", out)
            # the relaunched run waits also after a failure, and keeps the file
            code, out, log = relaunch(joinpath(d, "bad.run"), joinpath(d, "dest-bad2");
                shims = String[], guard = "1", wait = "1")
            @test occursin("kept", out) && occursin("Press Enter", out) &&
                  isfile(joinpath(d, "bad.run"))
        end
    end
    restore_path!(old_path)
    rm(fuse_root; recursive = true, force = true)
    old_in_terminal === nothing ? delete!(ENV, "BAYSOL_IN_TERMINAL") :
    (ENV["BAYSOL_IN_TERMINAL"] = old_in_terminal)
end
