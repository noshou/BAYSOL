# SPDX-License-Identifier: GPL-3.0-or-later

# Smoke tests of the built program, macOS disk image and installer commands.

@testset "smoke test of the built program" begin
    julia = joinpath(Sys.BINDIR, Base.julia_exename())
    ok, text = P.smoke_run(`$julia --startup-file=no -e "println(\"v1.2 hello\")"`)
    @test ok && occursin("v1.2", text)
    ok, text = P.smoke_run(`$julia --startup-file=no -e "exit(1)"`)
    @test !ok
    ok, text = P.smoke_run(Cmd(["/nonexistent/baysol-xyz"]))
    @test !ok && occursin("cannot start", text)
    t = @elapsed (r = P.smoke_run(`$julia --startup-file=no -e "sleep(8)"`; timeout = 0.3))
    @test !r[1] && t < 6 && occursin("no answer", r[2])
    mktempdir() do d
        @test_throws Dev.Common.ToolError P.smoke_test(d)       # no program there
    end
end

@testset "smoke of baysol-tui --help" begin
    help = "BAYSOL v0.5.1 name: Bayesian CRYSOL, terminal interface

Usage:
    baysol-tui

fuzzy matcher: ready
"
    @test P.tui_help_ok(help)
    @test !P.tui_help_ok(replace(help, "ready" => "not available (no file)"))
    @test !P.tui_help_ok("")
    @test !P.tui_help_ok("Usage: only")
    @test !P.tui_help_ok("BAYSOL v0.5.1 and no heading")
    @test !P.tui_help_ok("error: the blob is missing")
    mktempdir() do d
        @test_throws Dev.Common.ToolError P.smoke_tui(d)        # no interface there
        write(joinpath(d, Dev.PkgTool.exe("baysol-tui")), "x")
        # the program is run by a stand-in: nothing is spawned here
        asked = Ref("")
        say(text, ok = true) =
            (cmd; timeout) -> (asked[] = join(cmd.exec, " "); (ok, text, 0))
        @test P.smoke_tui(d; run = say(help))
        @test endswith(asked[], "--help")
        for (text, ok) in ((help, false), ("", true), ("error: no blob", true))
            err = try
                P.smoke_tui(d; run = say(text, ok))
                nothing
            catch e
                e
            end
            @test err isa Dev.Common.ToolError &&
                  occursin("baysol-tui does not start", err.message)
        end
    end
end

@testset "the macOS disk image commands" begin
    c = string(P.dmg_create_command("/o/a.dmg", "/w/bundle"))
    @test occursin("hdiutil create", c) && occursin("-format ULMO", c) &&
          occursin("-srcfolder /w/bundle", c) && occursin("-ov /o/a.dmg", c)
    a = string(P.dmg_attach_command("/o/a.dmg", "/m"))
    @test occursin("hdiutil attach -readonly -nobrowse -mountpoint /m", a)
    @test !occursin("-force", string(P.dmg_detach_command("/m")))
    @test occursin("-force", string(P.dmg_detach_command("/m"; force = true)))
    # make_archive on macOS runs hdiutil and needs the image to exist
    mktempdir() do d
        asked = String[]
        archive = joinpath(d, "a.dmg")
        ok(cmd) = (push!(asked, string(cmd)); write(archive, "x"); true)
        mkpath(joinpath(d, "bundle"))
        P.make_archive(d, archive; os = :macos, run = ok)
        @test length(asked) == 1 && startswith(asked[1], "`hdiutil create")
        # the image carries the installer: compressed copy, the three executables, setup
        inst = joinpath(d, "bundle", P.MACOS_INSTALLER_NAME)
        @test isfile(inst) && Sys.isexecutable(inst)
        text = read(inst, String)
        @test startswith(text, "#!/bin/zsh") && occursin("applesauce compress", text) &&
              occursin("ditto --hfsCompression", text)
        @test all(
            occursin(n, text) for
            n in ("baysol-tui", "lib/pytools/baysol-pytools", "BAYSOL.command")
        )
        rm(archive)
        @test_throws Dev.Common.ToolError P.make_archive(
            d, archive; os = :macos, run = _ -> true,
        )
        @test_throws Dev.Common.ToolError P.make_archive(
            d, archive; os = :macos, run = _ -> false,
        )
    end
    # unpack_shipped on macOS: mount, copy the folder out, unmount (also after a failure)
    mktempdir() do d
        work = mkpath(joinpath(d, "work"))
        log = String[]
        copy_ok(cmd) = begin
            s = string(cmd)
            push!(log, s)
            if startswith(s, "`ditto")
                out = joinpath(work, "shipped", "baysol")
                mkpath(out)
                write(Platform.program(out, :macos), "b")
            end
            true
        end
        out = P.unpack_shipped("/o/a.dmg", work; os = :macos, run = copy_ok)
        @test out == joinpath(work, "shipped", "baysol") &&
              isfile(Platform.program(out, :macos))
        @test occursin("hdiutil attach", log[1]) && occursin("ditto", log[2]) &&
              occursin("hdiutil detach", log[3]) && length(log) == 3
        # a failed copy still unmounts, then reports
        log2 = String[]
        failing(cmd) = (push!(log2, string(cmd)); !startswith(string(cmd), "`ditto"))
        @test_throws Dev.Common.ToolError P.unpack_shipped(
            "/o/a.dmg", work; os = :macos, run = failing,
        )
        @test any(occursin("hdiutil detach", x) for x in log2)
        # a failed mount is an error and nothing is copied
        @test_throws Dev.Common.ToolError P.unpack_shipped(
            "/o/a.dmg", work; os = :macos, run = _ -> false,
        )
        # an image without the program
        empty_ok(cmd) = begin
            startswith(string(cmd), "`ditto") && mkpath(joinpath(work, "shipped", "baysol"))
            true
        end
        @test_throws Dev.Common.ToolError P.unpack_shipped(
            "/o/a.dmg", work; os = :macos, run = empty_ok,
        )
    end
end

@testset "the macOS package route is taken only for :macos" begin
    # make_archive and unpack_shipped never run hdiutil or ditto for another system
    for os in (:linux, :windows)
        asked = String[]
        rec(cmd) = (push!(asked, string(cmd)); true)
        mktempdir() do d
            mkpath(joinpath(d, "bundle"))
            try
                P.make_archive(
                    d, joinpath(d, "a.pkg"); os, run = rec, makensis = () -> nothing,
                )
            catch
            end
            try
                P.unpack_shipped(joinpath(d, "a.pkg"), d; os, run = rec)
            catch
            end
        end
        @test !any(occursin(t, c) for c in asked for t in ("hdiutil", "ditto"))
    end
    asked = String[]
    mktempdir() do d
        mkpath(joinpath(d, "bundle"))
        try
            P.make_archive(
                d, joinpath(d, "a.dmg"); os = :macos,
                run = c -> (push!(asked, string(c)); true),
            )
        catch
        end
    end
    @test any(occursin("hdiutil", c) for c in asked)
end

@testset "macOS installer: the Homebrew URL is the one of the setup wizard" begin
    wizard = join(Platform.bootstrap(:macos).command, " ")
    m = match(r"(https://\S+/Homebrew/install/HEAD)/install\.sh", wizard)
    @test m !== nothing
    m === nothing || @test occursin("brew_url=\"$(m.captures[1])\"", P.MACOS_INSTALLER)
    @test occursin("run_official install.sh", P.MACOS_INSTALLER)
    @test !occursin("NONINTERACTIVE", P.MACOS_INSTALLER)
    # iTerm2: the same Homebrew route as the wizard's
    @test Dev.Platform.install_command("iterm2", :brew) ==
          ["brew", "install", "--cask", "iterm2"]
    @test occursin("\"\$brew_bin\" install --cask iterm2", P.MACOS_INSTALLER)
end

@testset "macOS installer: the commands are generated from the package table" begin
    text = P.MACOS_INSTALLER
    @test occursin("@MANAGERS@", P.MACOS_INSTALLER_TEMPLATE)
    @test !occursin("@MANAGERS@", text)
    @test occursin(Dev.Platform.zsh_macos_managers(P.MACOS_INSTALLER_TOOLS), text)
    @test occursin("pm_known=(brew port)", text)
    @test Dev.Platform.homebrew_scripts_url() ==
          match(r"https://\S+/Homebrew/install/HEAD", text).match
    # every macOS command of the rows used here is in the text, once, and nowhere typed
    # by hand: the template has none of them
    for tool in P.MACOS_INSTALLER_TOOLS, m in Dev.Platform.MANAGERS[:macos]
        cmd = Dev.Platform.install_command(tool, m)
        cmd === nothing && continue
        words = join(cmd[2:end], " ")
        @test count(words, text) == 1
        @test !occursin(words, P.MACOS_INSTALLER_TEMPLATE)
        @test occursin(
            "$m:$tool) pm_cmd=(" *
            (m in Dev.Platform.ADMIN_MANAGERS ? "sudo " : "") *
            "\"\$$(m)_bin\" $words)", text)
    end
    # applesauce is Homebrew only; MacPorts has no package of it
    @test Dev.Platform.install_command("applesauce", :port) === nothing
    @test !occursin("port:applesauce", text) && occursin("brew:applesauce", text)
    # the order of the managers is the table's
    @test Dev.Platform.MANAGERS[:macos] == [:brew, :port]
end

@testset "macOS installer: the eject of the image and the delete of the .dmg" begin
    text = P.MACOS_INSTALLER
    exec_at = findfirst("rc=0\nif (( ! nosetup ))", text)
    start_at = findfirst("# The image is found from its mount point", text)
    @test exec_at !== nothing && start_at !== nothing
    @test !occursin("exec \"\$dest", text)   # a child, never a hand-over
    block = text[start_at.start:(exec_at.start-1)]
    # the pieces, in order: after the copy, the wizard as a child, then the eject
    pieces = [
        "[[ \$(uname) != Darwin ]]",
        "keep=0\nnosetup=0\nargs=()",
        "--keep) keep=1",
        "--no-setup) nosetup=1",
        "set -- \"\${args[@]}\"",
        "src=\"\${0:A:h}/baysol\"",
        "had_brew=0\nhad_applesauce=0\napplesauce_here=0",
        "typeset -r had_brew had_applesauce",
        "du -sk",
        "df -k",
        "ask \"Install Homebrew",
        "ask \"Install applesauce",
        "ditto --hfsCompression",
        "ask \"Remove applesauce again",
        "ask \"Install iTerm2",
        "ask \"Remove Homebrew again",
        "xattr -dr com.apple.quarantine",
        "mount=\"\${0:A:h}\"",
        "hdiutil info 2>/dev/null",
        "ENVIRON[\"M\"]",
        "rc=0\nif (( ! nosetup ))",
        "\"\$dest/BAYSOL.command\" setup --installer \"\$@\"\n    rc=\$?",
        "if (( rc == 0 && ! keep ))",
        "if [[ -n \$img && -e \$img ]]",
        "echo \"Ejecting the BAYSOL image and deleting \$img ...\"",
        "while kill -0 \$me",
        "hdiutil detach \"\$mount\" -force",
        "rm -f \"\$img\"",
        "The disk image file was not found",
        "fi\nexit \$rc",
    ]
    at = [first(findfirst(p, text)) for p in pieces]
    @test issorted(at) && allunique(at)
    @test endswith(strip(text), "fi\nexit \$rc")
    # no fixed delay orders the eject: the job waits until this process has exited
    @test !occursin("sleep 3", text) && occursin("kill -0 \$me", text)
    @test all(length(l) <= 92 for l in split(text, '\n'))

    info(img, mount; first = true, decoy = true) = begin
        dev = "/dev/disk4s2        \tApple_HFS                      \t"
        real = [
            "image-path      : $img",
            "image-alias     : $img",
            "shadow-path     : <none>",
            "image-type      : read-only disk image",
            "writeable       : FALSE",
            "/dev/disk4          \tApple_partition_scheme         \t",
            "/dev/disk4s1        \tApple_partition_map            \t",
            dev * mount,
        ]
        first || (real = [real[(end-2):end]; real[1:(end-3)]])
        other = [
            "image-path      : /Users/x/Downloads/other.dmg",
            "image-type      : read-only disk image",
            "/dev/disk5s1        \tApple_HFS                      \t" * mount * " 1",
        ]
        sep = "================================================"
        head = ["framework       : 654.60.1", "driver          : 10.0.0", "images"]
        blocks = decoy ? [other, real] : [real]
        join([head; vcat([[sep; b] for b in blocks]...)], "\n") * "\n"
    end
    # the awk program alone
    awk_text = match(r"awk '\n(.*?)'\)\n"s, block).captures[1]
    awk = need_tool("awk")
    mktempdir() do d
        prog = joinpath(d, "p.awk")
        write(prog, awk_text)
        run_awk(inf, mount) = begin
            f = joinpath(d, "info.txt")
            write(f, inf)
            cmd = addenv(`$awk -f $prog`, "M" => mount, "MSYS2_ENV_CONV_EXCL" => "M")
            chomp(read(pipeline(cmd; stdin = f), String))
        end
        img = "/Users/x/Down loads/baysol 0.5.2 macos.dmg"
        for m in ("/Volumes/BAYSOL", "/Volumes/BAYSOL 1", "/Volumes/a b/BAYSOL")
            for first in (true, false), decoy in (true, false)
                @test run_awk(info(img, m; first, decoy), m) == img
            end
        end
        # no match: another mount point, a longer one, a shorter one, nothing at all
        @test run_awk(info(img, "/Volumes/BAYSOL 1"), "/Volumes/BAYSOL") == ""
        @test run_awk(
            info(img, "/Volumes/BAYSOL"; decoy = false), "/Volumes/BAYSOL 1",
        ) == ""
        @test run_awk(info(img, "/Volumes/X/BAYSOL"), "/Volumes/BAYSOL") == ""
        @test run_awk("", "/Volumes/BAYSOL") == ""
        # a mount point with regex characters is compared as text
        @test run_awk(info(img, "/Volumes/B.YSOL"), "/Volumes/BAYSOL") == ""
    end
    # the script run for real by zsh, with fake programs (Julia shims, see shell-tools.jl)
    # for the tools that only macOS (or Homebrew) has; all log into one file
    zsh = need_tool("zsh")
    mktempdir() do d0
        d = realpath(d0)
        installer = joinpath(d, "Install BAYSOL.command")
        write(installer, text)
        @test success(`$zsh -n $(Platform.posix_path(installer))`)
        # one case: the installer runs from a folder that stands for the mounted image
        n = Ref(0)
        run_case(;
            args = String[], answers = "", listed = true, present = true,
            free = 1_000_000, need = 1000, sauce = false, brew = :present,
            ditto_fail = false, dest_exists = false, formulae = "", casks = "",
            deps = "", port = false, port_fail = false,
            sauce_fail = false, uname = "Darwin", iterm_app = true, cask_fail = false,
            child_rc = 0, child_signal = false, env = Pair{String,String}[],
            ditto_plain = false, sauce_compress_fail = false,
        ) = begin
            n[] += 1
            case = mkpath(joinpath(d, "case$(n[])"))
            mount = slash(mkpath(joinpath(case, "Volumes", "BAYSOL 1")))
            folder = mkpath(joinpath(mount, "baysol"))
            dest = slash(joinpath(case, "Apps", "baysol"))
            dest_exists && (mkpath(dest); write(joinpath(dest, "mine.txt"), "m"))
            iterm_app && mkpath(joinpath(case, "Applications", "iTerm.app"))
            img = slash(joinpath(mkpath(joinpath(case, "Down loads")), "baysol 0.5.2.dmg"))
            present && write(img, "x")
            inf = joinpath(case, "info.txt")
            # hdiutil lists the mount point as the script (the zsh of the system) writes it
            listed_at = listed ? mount : joinpath(case, "elsewhere")
            write(inf, info(img, Platform.posix_path(listed_at)))
            fake = mkpath(joinpath(case, "fakebin"))
            sauce_dir = mkpath(joinpath(case, "sauce"))
            logfile = joinpath(case, "log.txt")
            sh = Shims(joinpath(case, "shim"); log = logfile)
            lines(text, rest...) =
                isempty(text) ? Any[rest...] : Any[["print", text * "\n"], rest...]
            # brew: the answers of the queries (no log), then what it is asked to do
            brew_rules = [
                rule(; args = ["--version"]),
                rule(["print", "true\n"]; args = ["shellenv"]),
                rule(["print", "/opt/fakebrew\n"]; args = ["--prefix"]),
                rule(
                    lines(formulae,
                        ["print_if_exists", joinpath(sauce_dir, "applesauce"),
                            "applesauce\n"])...; args = ["list", "--formula"]),
                rule(lines(casks)...; args = ["list", "--cask"]),
                rule(lines(deps)...; args = ["deps"]),
                rule(["log"]; args = ["install", "--cask"], rc = cask_fail ? 1 : 0),
                rule(["log"],
                    (sauce_fail ? Any[] : Any[["launcher", sauce_dir, "applesauce"]])...;
                    args = ["install"], rc = sauce_fail ? 1 : 0),
                rule(["log"], ["remove", joinpath(sauce_dir, "applesauce")];
                    args = ["uninstall"]),
                rule(["log"]),
            ]
            # applesauce compress writes the marker: the `compressed` flag of ls (below)
            # then holds for the files it was given
            marker = slash(joinpath(case, "compressed.txt"))
            sauce_rules = [
                rule(["print", "1.0\n"]; args = ["--version"]),
                sauce_compress_fail ? rule(["log"]; args = ["compress"], rc = 1) :
                rule(["log"], ["write_args", marker]; args = ["compress"]),
                rule(["log"]),
            ]
            sauce ? fake!(sh, sauce_dir, "applesauce", sauce_rules) :
            rules!(sh, "applesauce", sauce_rules)
            # brew: :present (on the PATH), :install (absent; the fake official
            # installer creates it), :fail (absent; the fake installer fails)
            brew === :present ? fake!(sh, fake, "brew", brew_rules) :
            rules!(sh, "brew", brew_rules)
            ni = "homebrew-install NI={env:NONINTERACTIVE}"
            fake!(
                sh,
                fake,
                "homebrew-install",
                [
                    brew === :fail ? rule(["log", ni]; rc = 1) :
                    rule(["log", ni], ["launcher", fake, "brew"])],
            )
            fake!(sh, fake, "homebrew-uninstall",
                [rule(["log", "homebrew-uninstall"], ["remove", joinpath(fake, "brew")])])
            fake!(
                sh,
                fake,
                "curl",
                [
                    rule(["log"], ["print", "homebrew-uninstall\n"]; has = "uninstall.sh"),
                    rule(["log"], ["print", "homebrew-install\n"]; has = "install.sh"),
                    rule(["log"])],
            )
            fake!(sh, fake, "ditto",
                [
                    ditto_fail ? rule(["log"], ["mkdir_last"]; rc = 1) :
                    rule(["log"], ["copy_args"]),
                ])
            fake!(
                sh,
                fake,
                "hdiutil",
                [rule(["print_file", inf]; args = ["info"]),
                    rule(["log"]; args = ["detach"])],
            )
            fake!(
                sh,
                fake,
                "df",
                [
                    rule(["print",
                        "Filesystem 1024-blocks Used Available Capacity Mounted on\n" *
                        "/dev/disk1s1 9999999 1 $free 1% /\n"]),
                ],
            )
            fake!(sh, fake, "du", [rule(["print", "$need\t{arg2}\n"])])
            fake!(sh, fake, "uname", [rule(["print", "$uname\n"])])
            # ls -lO: the `compressed` flag of the three executables. ditto_plain leaves
            # baysol plain until applesauce has compressed it (the marker)
            comp = "-rwxr-xr-x  1 u  staff  compressed 665353120 baysol\n"
            plain = "-rwxr-xr-x  1 u  staff  - 665353120 baysol\n"
            fake!(
                sh,
                fake,
                "ls",
                [
                    rule(["print", comp]; has = "/baysol-tui"),
                    rule(["print", comp]; has = "/baysol-pytools"),
                    rule(["print", comp]; has = "/baysol", exists = marker),
                    ditto_plain ? rule(["print", plain]; has = "/baysol") :
                    rule(["print", comp]; has = "/baysol"),
                    rule(["print", comp]),
                ],
            )
            # MacPorts is there only with port = true; sudo logs, then runs its command
            port && fake!(sh, fake, "port", [rule(["log"]; rc = port_fail ? 1 : 0)])
            # sudo logs and stands for the port command it runs (its fake logs nothing)
            fake!(
                sh,
                fake,
                "sudo",
                [
                    rule(["log"], ["log", "port {arg2} {arg3} {arg4}"];
                        rc = port_fail ? 1 : 0),
                ],
            )
            # the stand-in wizard: logs when it starts and ends and whether the image
            # file is still there, prints its arguments, ends with its status or is
            # killed by a signal
            fake!(
                sh,
                folder,
                "BAYSOL.command",
                [
                    rule(["log", "child-start"],
                        ["log_exists", img, "child-image-present", "child-image-gone"],
                        ["print", "ARGS\n"], ["print_args"],
                        (child_signal ? Any[["kill", 9]] : Any[])...,
                        ["log", "child-end"]; rc = child_rc),
                ],
            )
            script = joinpath(mount, "Install BAYSOL.command")
            write(script, text)
            ans = joinpath(case, "answers.txt")
            write(ans, answers)
            outf = joinpath(case, "out.txt")
            cmd = addenv(
                Cmd([zsh, Platform.posix_path(script), args...]),
                # the tools of the zsh's own installation first: the awk of Git for Windows
                # run by the zsh of MSYS2 gets no environment variables
                "PATH" => tools_path(fake, sauce_dir, dirname(zsh)),
                "HOME" => case,
                "BAYSOL_INSTALL_DIR" => dest,
                # an iTerm2 in the real /Applications of this machine must not count
                "BAYSOL_SYSTEM_APPLICATIONS" => joinpath(case, "SystemApplications"),
                env...,
            )
            piped = pipeline(ignorestatus(cmd); stdin = ans, stdout = outf)
            proc = run(pipeline(piped; stderr = devnull))
            # the detached job is short (a 0.2 s poll); give it time to finish
            started =
                proc.exitcode == 0 && listed && present && !("--keep" in args) &&
                !("--help" in args) && !dest_exists && uname == "Darwin"
            # Windows reports a file whose delete is pending as `EACCES`: that is gone
            there(p) =
                try
                    isfile(p)
                catch e
                    e isa Base.IOError ? false : rethrow()
                end
            # up to 30 s: a loaded machine runs the detached job late, a quiet one at once
            for _ in 1:600
                started && !there(img) && occursin("hdiutil", read(logfile, String)) &&
                    break
                sleep(0.05)
            end
            !started && sleep(0.3)
            (;
                out = read(outf, String), code = proc.exitcode, img, mount, dest,
                log = read(logfile, String), gone = !there(img),
                src = slash(joinpath(mount, "baysol")),
            )
        end
        at_(r, s) = (i = findfirst(s, r.log); i === nothing ? 0 : first(i))
        has(r, s) = occursin(s, r.log)
        said(r, s) = occursin(s, r.out)
        # Homebrew's usual homes are looked up too: the cases that start without
        # Homebrew need a machine that has none there
        no_home =
            !isfile("/opt/homebrew/bin/brew") && !isfile("/usr/local/bin/brew") &&
            !isfile("/opt/local/bin/port")
        # THE RULE (the matrix below): its cases do not depend on any other case, so they
        # run in the background, four at a time. A fake
        # program is a Julia start (0.2 s), and one case calls about 15 of them.
        # Where applesauce is there nothing is asked (the answers and a failing install
        # change nothing): one case per Homebrew state. Where it is absent, a failing
        # `brew install` matters only when applesauce is asked for and accepted: not for
        # the answer no, not when Homebrew itself failed.
        states = no_home ? (:present, :install, :fail) : (:present,)
        combos = [
            (brew, sauce, mode, sfail) for brew in states, sauce in (false, true),
            mode in (:enter, :yes, :no), sfail in (false, true) if
            !(sauce && (mode !== :enter || sfail)) &&
                !(sfail && (mode === :no || brew === :fail))
        ]
        gate = Base.Semaphore(4)
        matrix = Dict(
            c => @async(
                Base.acquire(gate) do
                    brew, sauce, mode, sfail = c
                    answers = mode === :enter ? "" : mode === :yes ? "y\n"^8 : "n\n"^8
                    run_case(; brew, sauce, sauce_fail = sfail, answers)
                end
            ) for c in combos
        )
        # the cases are independent: they run in the background, four at a time. A task
        # does not inherit the test set of its parent, so it is handed this one.
        jobs = Task[]
        stack = task_local_storage(:__BASETESTNEXT__)
        section(f) = push!(jobs, @async begin
            task_local_storage(:__BASETESTNEXT__, stack)
            Base.acquire(f, gate)
        end)
        cask = "brew install --cask iterm2\n"
        section() do
            # not macOS: refuses, does nothing
            r = run_case(; uname = "Linux")
            @test r.code == 1 && said(r, "macOS only") && r.log == "" && !isdir(r.dest)
            # default (Homebrew there, applesauce not): copy, compress, remove what was
            # installed here, then eject
            r = run_case(; need = 1000, free = 1100)       # exactly the margin: enough
            @test r.code == 0 && isfile(joinpath(r.dest, "BAYSOL.command"))
            @test !said(r, "Only")
            @test 0 < at_(r, "brew install Dr-Emann/homebrew-tap/applesauce") <
                  at_(r, "ditto $(r.src) $(r.dest)") <
                  at_(r, "applesauce compress -c zlib -l 9 $(r.dest)") <
                  at_(r, "brew uninstall applesauce") < at_(r, "hdiutil detach")
            @test !has(r, "hfsCompression") && !has(r, "curl")
            @test has(r, "hdiutil detach $(r.mount) -force\n") && r.gone
            @test said(r, "Ejecting the BAYSOL image and deleting $(r.img) ...")
            @test occursin("ARGS\nsetup\n--installer\n", r.out)
            # applesauce declined: ditto compresses, nothing installed or removed
            r = run_case(; answers = "n\n")
            @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)")
            @test !has(r, "brew") && !has(r, "applesauce") && r.code == 0
            @test !said(r, "Remove")
            # installed here, removal declined: it stays, with the way to remove it
            r = run_case(; answers = "y\nn\n")
            @test has(r, "brew install") && has(r, "applesauce compress")
            @test !has(r, "brew uninstall") && said(r, "brew uninstall applesauce")
            # a copy fails: partial copy removed, exit 1, no hand-over, no eject
            r = run_case(; ditto_fail = true)
            @test r.code == 1 && !isdir(r.dest) && said(r, "enough room")
            @test !said(r, "ARGS") && !has(r, "hdiutil") && !r.gone
            # an existing folder is never touched: status 4, before anything is written
            r = run_case(; dest_exists = true)
            @test r.code == 4 && read(joinpath(r.dest, "mine.txt"), String) == "m"
            @test r.log == "" && !r.gone
            # too little room for copy-then-compress: ditto route, one line why, and no
            # question, no download, no install, whatever is installed
            r = run_case(; need = 1000, free = 1099, sauce = true)
            @test said(r, "Only 1099 KiB free for 1000 KiB")
            @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)")
            @test !has(r, "applesauce") && !has(r, "brew")
            @test !said(r, "Install applesauce") && !said(r, "Install Homebrew")
            # ditto leaves baysol plain: applesauce on the PATH compresses just that file
            # when the copy is not in place (low room); with it in place, it does all
            r = run_case(; need = 1000, free = 1099, sauce = true, ditto_plain = true)
            @test r.code == 0 && has(r, "applesauce compress -c zlib -l 9 $(r.dest)/baysol")
            @test !has(r, "applesauce compress -c zlib -l 9 $(r.dest)\n")
            @test !said(r, "warning:")
            r = run_case(; sauce = true, ditto_plain = true)
            @test r.code == 0 && has(r, "applesauce compress -c zlib -l 9 $(r.dest)\n")
            @test !said(r, "warning:")
            # no applesauce, or it fails on the plain file: a warning names the file and
            # the command that compresses it; the install still succeeds
            r = run_case(; need = 1000, free = 1099, ditto_plain = true)
            @test r.code == 0 && !has(r, "applesauce") && !has(r, "brew")
            @test said(r, "warning: baysol is stored uncompressed")
            @test said(r, "applesauce compress -c zlib -l 9") &&
                  !said(r, "warning: baysol-tui")
            r = run_case(; need = 1000, free = 1099, sauce = true, ditto_plain = true,
                sauce_compress_fail = true)
            @test r.code == 0 && said(r, "warning: baysol is stored uncompressed")
            # ditto compressed all three: applesauce is not asked again, no warning
            r = run_case(; need = 1000, free = 1099, sauce = true)
            @test r.code == 0 && !has(r, "applesauce compress") && !said(r, "warning:")
            r = run_case(; need = 1000, free = 5, brew = :install)
            @test said(r, "Only 5 KiB free") && !has(r, "brew") && !has(r, "curl")
            @test !said(r, "Install Homebrew") && !said(r, "Install applesauce")
            # the image file is gone, or the script was copied out of the image
            r = run_case(; present = false)
            @test r.code == 0 && !said(r, "Ejecting") && !has(r, "hdiutil")
            r = run_case(; listed = false)
            @test r.code == 0 && !said(r, "Ejecting") && !has(r, "hdiutil") && !r.gone
        end
        section() do
            # --keep in any position: installs, leaves image and file, passes the rest on
            for a in (
                ["--keep", "x y", "-z"], ["x y", "--keep", "-z"], ["x y", "-z", "--keep"],
            )
                r = run_case(; args = a)
                @test r.code == 0 && occursin("ARGS\nsetup\n--installer\nx y\n-z\n", r.out)
                @test !has(r, "hdiutil") && !r.gone && isdir(r.dest) && !said(r, "Ejecting")
                # --keep is about the image only: what was installed here is still offered
                @test said(r, "Remove applesauce again")
            end
            # without --keep the other arguments reach the wizard unchanged, in order
            r = run_case(; args = ["b", "--a c", ""])
            @test occursin("ARGS\nsetup\n--installer\nb\n--a c\n\n", r.out)
            @test has(r, "hdiutil") && r.gone
            # --help lists the switches and stops before anything is done
            r = run_case(; args = ["--help"])
            @test said(r, "--keep") && said(r, "--no-setup") && r.code == 0
            @test r.log == "" && !isdir(r.dest)

        end
        section() do
            # THE WIZARD AS A CHILD: the image goes only after it exited with 0
            after(r, a, b) = 0 < at_(r, a) < at_(r, b)
            r = run_case()
            @test r.code == 0 && has(r, "child-start\nchild-image-present\nchild-end\n")
            @test after(r, "child-end", "hdiutil detach") && r.gone
            @test occursin("ARGS\nsetup\n--installer\n", r.out)
            @test count("child-start", r.log) == 1
            # every other outcome keeps the image and its file and ends with that status;
            # 130 and 22 are the wizard's ^c and uninstall, 23 a cancelled setup
            for rc in (23, 22, 130, 1, 134)
                r = run_case(; child_rc = rc)
                @test r.code == rc && has(r, "child-end") && !has(r, "hdiutil")
                @test !r.gone && isdir(r.dest) && !said(r, "Ejecting")
                @test said(r, "The setup did not finish (status $rc)")
            end
            # a wizard killed by a signal (status 137): the same
            r = run_case(; child_signal = true)
            @test r.code == 137 && has(r, "child-start") && !has(r, "child-end")
            @test !has(r, "hdiutil") && !r.gone
            # --keep: the wizard runs, nothing is deleted, whatever it answers
            r = run_case(; args = ["--keep"])
            @test r.code == 0 && has(r, "child-end") && !has(r, "hdiutil") && !r.gone
            # --no-setup, in any position: no wizard, the image goes at once
            for a in (["--no-setup"], ["x y", "--no-setup"], ["--no-setup", "x y"])
                r = run_case(; args = a)
                @test r.code == 0 && !has(r, "child") && !said(r, "ARGS")
                @test has(r, "hdiutil detach") && r.gone && isdir(r.dest)
            end
            r = run_case(; args = ["--no-setup", "--keep"])
            @test !has(r, "child") && !has(r, "hdiutil") && !r.gone
            # a failed copy starts no wizard and keeps everything
            r = run_case(; ditto_fail = true)
            @test r.code == 1 && !has(r, "child") && !has(r, "hdiutil") && !r.gone
            # an existing folder: no wizard either
            r = run_case(; dest_exists = true)
            @test r.code == 4 && !has(r, "child") && !r.gone

        end
        section() do
            # applesauce is there but not on the PATH: Homebrew lists it, so it counts
            r = run_case(; formulae = "applesauce")
            @test !said(r, "Install applesauce") && !said(r, "Install Homebrew")
            @test !said(r, "Remove") && !has(r, "brew")
            @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)")
        end
        section() do
            # iTerm2 through Homebrew (the cases above have it installed already: skipped
            # silently). Enter installs, with the exact wizard command; never removed.
            r = run_case(; iterm_app = false, sauce = true)
            @test has(r, cask) && r.code == 0 && said(r, "Install iTerm2 (shows BAYSOL")
            @test !has(r, "uninstall") && !said(r, "iTerm2 was not installed")
            @test has(r, "hdiutil detach") && occursin("ARGS\nsetup\n--installer\n", r.out)
            r = run_case(; iterm_app = false, sauce = true, answers = "n\n")
            @test !has(r, "iTerm2\n") && !has(r, "--cask") && r.code == 0
            r = run_case(; sauce = true)               # installed already: no question
            @test !said(r, "iTerm2") && !has(r, "--cask")
            # --keep does not affect it
            r = run_case(; iterm_app = false, sauce = true, args = ["--keep"])
            @test has(r, cask) && !has(r, "hdiutil")
            # a failing cask install: a note, the install still succeeds and hands over
            r = run_case(; iterm_app = false, sauce = true, cask_fail = true)
            @test r.code == 0 && said(r, "iTerm2 was not installed")
            @test has(r, "hdiutil detach") && isdir(r.dest)
            @test occursin("ARGS\nsetup\n--installer\n", r.out)
            # no room: no Homebrew work at all, one line about the wizard
            r = run_case(; iterm_app = false, free = 5)
            @test !has(r, "--cask") && said(r, "setup wizard offers it")
        end
        section() do
            # MacPorts and BAYSOL_PACKAGE_MANAGER: iTerm2 comes through the preferred
            # installed manager (a sudo command is shown first), the other one is the
            # fallback; applesauce is always Homebrew's
            both = (; iterm_app = false, sauce = true, port = true)
            pref(m) = ["BAYSOL_PACKAGE_MANAGER" => m]
            port_cmd = "port -N install iTerm2"
            r = run_case(; both...)                       # brew first, as the table says
            @test r.code == 0 && has(r, cask) && !has(r, "port") && !has(r, "sudo")
            @test said(r, "iTerm2 is installed with: ") && !said(r, "sudo asks")
            r = run_case(; both..., env = pref("port"))   # preferred: port, sudo shown
            @test r.code == 0 && !has(r, "--cask") && has(r, "\nport -N install iTerm2\n")
            @test 0 < at_(r, "sudo ") < at_(r, "\nport -N install iTerm2\n")
            @test said(r, "iTerm2 is installed with: sudo ") && said(r, port_cmd)
            @test said(r, "(sudo asks for your password.)") && has(r, "hdiutil detach")
            @test occursin("ARGS\nsetup\n--installer\n", r.out)
            r = run_case(; both..., env = pref("port"), answers = "n\n")  # the sudo no
            @test r.code == 0 && !has(r, "port") && !has(r, "sudo") && !has(r, "--cask")
            # brew fails, port is the fallback: its sudo command is shown and asked again
            r = run_case(; both..., cask_fail = true)
            @test has(r, cask) && said(r, "note: iTerm2 was not installed with brew.")
            @test 0 < at_(r, cask) < at_(r, "sudo ") < at_(r, "\nport -N install iTerm2\n")
            @test said(r, "iTerm2 with port instead: sudo ") && !said(r, "offers it later")
            r = run_case(; both..., cask_fail = true, answers = "y\nn\n")
            @test has(r, cask) && !has(r, "port") && said(r, "wizard offers it later")
            r = run_case(; both..., cask_fail = true, port_fail = true)
            @test said(r, "not installed with brew") && said(r, "not installed with port")
            @test said(r, "wizard offers it later") && r.code == 0 && isdir(r.dest)
            # a value that is no manager, or a manager that is not installed: ignored
            r = run_case(; both..., env = pref("apt"))
            @test said(r, "BAYSOL_PACKAGE_MANAGER=apt is not one of: brew port; ignored")
            @test has(r, cask) && !has(r, "sudo")
            r = run_case(; both..., port = false, env = pref("port"))
            @test said(r, "the package manager port is not installed; ignored")
            @test has(r, cask) && !said(r, "is not one of")
            r = run_case(; both..., env = pref(""))
            @test !said(r, "ignored") && has(r, cask)
            if no_home
                # port only: Homebrew is offered for applesauce; declined, ditto compresses
                # and iTerm2 comes through port
                r = run_case(; iterm_app = false, brew = :fail, port = true,
                    answers = "n\n")
                @test said(r, "Install Homebrew (to get applesauce)?") && !has(r, "curl")
                @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)")
                @test has(r, "\nport -N install iTerm2\n") && !has(r, "--cask")
                @test !said(r, "Remove") && r.code == 0
                # accepted: applesauce through Homebrew; then brew is first for iTerm2,
                # port when preferred
                r = run_case(; iterm_app = false, brew = :install, port = true,
                    answers = "y\ny\nn\ny\n")
                @test has(r, "brew install Dr-Emann/homebrew-tap/applesauce")
                @test has(r, cask) && !has(r, "port") && !has(r, "homebrew-uninstall")
                r = run_case(; iterm_app = false, brew = :install, port = true,
                    answers = "y\ny\nn\ny\n", env = pref("port"))
                @test has(r, "brew install Dr-Emann/homebrew-tap/applesauce")
                @test has(r, "\nport -N install iTerm2\n") && !has(r, "--cask")
                @test said(r, "Homebrew stays (applesauce is installed in it)")
                # port only, brew preferred: a note
                r = run_case(; iterm_app = false, brew = :fail, port = true,
                    answers = "n\n", env = pref("brew"))
                @test said(r, "the package manager brew is not installed; ignored")
                @test has(r, "\nport -N install iTerm2\n")
                # no manager at all: Homebrew is offered, declined, ditto, the note
                r = run_case(; iterm_app = false, brew = :fail, answers = "n\n")
                @test said(r, "Install Homebrew (to get applesauce)?") && !has(r, "curl")
                @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)")
                @test !has(r, "port") && !has(r, "--cask")
                @test !said(r, "iTerm2 is installed")
                @test said(r, "setup wizard offers it") && r.code == 0 && r.gone
            end
        end
        section() do
            # an exported applesauce_here / brew_here / had_* changes nothing
            fake_env = [
                "applesauce_here" => "1", "brew_here" => "1",
                "had_brew" => "0", "had_applesauce" => "0",
            ]
            r = run_case(; sauce = true, env = fake_env, answers = "y\ny\ny\n")
            @test !said(r, "Remove") && !has(r, "uninstall") && !has(r, "curl")
            r = run_case(; env = fake_env, answers = "y\ny\ny\n")  # Homebrew there
            @test said(r, "Remove applesauce again") && !said(r, "Remove Homebrew")
            @test has(r, "brew uninstall applesauce") && count("uninstall", r.log) == 1
        end
        if no_home
            section() do
                # Homebrew declined: no download, the ditto route, nothing to remove
                r = run_case(; brew = :install, answers = "n\n")
                @test !has(r, "curl") && !has(r, "brew") && !said(r, "Remove")
                @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)")
                # installed here (the installer's own prompts, no NONINTERACTIVE), the
                # applesauce removed on Enter, Homebrew kept on Enter
                r = run_case(; brew = :install)
                @test 0 < at_(r, "homebrew-install NI=\n") <
                      at_(r, "brew install Dr-Emann/homebrew-tap/applesauce") <
                      at_(r, "ditto $(r.src) $(r.dest)") <
                      at_(r, "applesauce compress -c zlib -l 9 $(r.dest)") <
                      at_(r, "brew uninstall applesauce") < at_(r, "hdiutil detach")
                @test said(r, "may download the Command Line Tools")
                @test said(r, "Remove Homebrew again (this installer installed it)? [y/N]")
                @test said(r, "Homebrew stays. Remove it later") && !has(r, "uninstall.sh")
                @test !has(r, "homebrew-uninstall")
                @test occursin("ARGS\nsetup\n--installer\n", r.out)
                # yes to both, applesauce first and Homebrew after it
                r = run_case(; brew = :install, answers = "y\ny\ny\ny\n")
                @test 0 < at_(r, "brew uninstall applesauce") <
                      at_(r, "homebrew-uninstall") <
                      at_(r, "hdiutil detach")
                @test said(r, "Removing Homebrew from /opt/fakebrew")
                # applesauce kept: Homebrew stays too (it holds the applesauce)
                r = run_case(; brew = :install, answers = "y\ny\nn\ny\n")
                @test !has(r, "brew uninstall") && !has(r, "homebrew-uninstall")
                @test said(r, "Homebrew stays (applesauce is installed in it)")
            end
            section() do
                # something else lives in Homebrew now: an explicit yes removes nothing
                for (fm, cs, dp, gone) in (
                    ("git\nwget", "", "", false),         # other formulae
                    ("", "firefox", "", false),           # a cask
                    ("zstd\ngit", "", "zstd", false),     # a dependency and another one
                    ("zstd", "", "zstd", true),           # applesauce's own dependency
                )
                    r = run_case(;
                        brew = :install, formulae = fm, casks = cs, deps = dp,
                        answers = "y\ny\ny\ny\n",
                    )
                    @test has(r, "homebrew-uninstall") == gone
                    @test said(r, "something else") == !gone
                    @test has(r, "brew uninstall applesauce")
                end
            end
            section() do
                # Homebrew declined: iTerm2 is skipped with the note about the wizard
                r = run_case(; brew = :install, iterm_app = false, answers = "n\n")
                @test !has(r, "--cask") && said(r, "setup wizard offers it")
                # iTerm2 installed in this run through the Homebrew of this run: that
                # Homebrew is not offered for removal
                r = run_case(;
                    brew = :install, iterm_app = false, answers = "y
    y
    y
    y
    y
    ",
                )
                @test has(r, cask) && !said(r, "Remove Homebrew again")
                @test said(r, "Homebrew stays (iTerm2 was installed through it)")
                @test !has(r, "homebrew-uninstall") && !has(r, "uninstall --cask")
                # iTerm2 declined: the Homebrew prompt is back (Enter keeps it)
                r = run_case(; brew = :install, iterm_app = false, answers = "y\ny\ny\nn\n")
                @test !has(r, "--cask") && said(r, "Remove Homebrew again")
                @test !has(r, "homebrew-uninstall")
                # the cask install fails: Homebrew is offered as without iTerm2
                r = run_case(; brew = :install, iterm_app = false, cask_fail = true)
                @test said(r, "Remove Homebrew again") && r.code == 0
                # the Homebrew installer fails: ditto route, nothing removed, no prompt
                r = run_case(; brew = :fail)
                @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)") && r.code == 0
                @test !has(r, "uninstall") && !said(r, "Remove") && isdir(r.dest)
            end
        end
        foreach(wait, jobs)
        foreach(wait, values(matrix))
        # THE RULE: a tool is offered for removal only when this run installed it, each
        # alone. applesauce: Enter removes; Homebrew: Enter keeps, only yes removes.
        # Matrix: Homebrew (there / absent and installed by the fake official script /
        # absent and its install fails) x applesauce (there or not) x answers (Enter,
        # all yes, all no) x `brew install` ok or failing (the redundant ones left out)
        for (brew, sauce, mode, sfail) in combos
            let r = fetch(matrix[(brew, sauce, mode, sfail)])
                install_yes = mode !== :no
                asks_hb = !sauce && brew !== :present
                hb_ok = asks_hb && install_yes && brew === :install
                asks_ap = !sauce && (brew === :present || hb_ok)
                ap_ok = asks_ap && install_yes && !sfail
                @testset "brew=$brew sauce=$sauce mode=$mode sfail=$sfail" begin
                    @test r.code == 0
                    @test said(r, "Install Homebrew") == asks_hb
                    @test has(r, "homebrew-install") == (asks_hb && install_yes)
                    @test said(r, "Install applesauce") == asks_ap
                    @test has(r, "brew install Dr-Emann") == (asks_ap && install_yes)
                    # each removal prompt exists only for a tool installed here
                    @test said(r, "Remove applesauce again") == ap_ok
                    @test said(r, "Remove Homebrew again") == hb_ok
                    # applesauce goes on Enter; Homebrew only on an explicit yes
                    @test has(r, "brew uninstall applesauce") == ap_ok
                    @test has(r, "homebrew-uninstall") == (hb_ok && mode === :yes)
                    @test count("brew uninstall", r.log) == (ap_ok ? 1 : 0)
                    # nothing at all for a tool that was already there
                    sauce && @test !has(r, "brew uninstall") && !said(r, "Remove app")
                    brew === :present && @test !said(r, "Remove Homebrew") &&
                          !has(r, "homebrew-uninstall")
                    mode === :enter && @test !has(r, "homebrew-uninstall")
                    @test has(r, "hdiutil detach") && r.gone
                end
            end
        end
    end
end
