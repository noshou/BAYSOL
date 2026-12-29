# SPDX-License-Identifier: GPL-3.0-or-later

# The Linux .run file: its header, its build and a real run.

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
            # DIR defaults to ~/.local/opt: not the current folder, not
            # ~/.local/share/baysol (the projects of the user live there)
            f = fresh("three.run")
            here = mkpath(joinpath(d, "here"))
            home = mkpath(joinpath(d, "home"))
            held = mkpath(joinpath(home, ".local", "share", "baysol", "projects", "x"))
            write(joinpath(held, "keep.txt"), "k")
            @test read_ok(
                addenv(Cmd(shcmd("../three.run", "--no-setup"); dir = here),
                    "HOME" => sp(home)),
            )
            @test isfile(joinpath(home, ".local", "opt", "baysol", "baysol")) && !ispath(f)
            @test !ispath(joinpath(here, "baysol"))
            # a second install into the default folder: status 4, the folder is not changed
            f = fresh("three-c.run")
            run3 = run(
                pipeline(
                    ignorestatus(
                        addenv(Cmd(shcmd("../three-c.run", "--no-setup"); dir = here),
                            "HOME" => sp(home)),
                    );
                    stdout = devnull, stderr = devnull,
                ),
            )
            @test run3.exitcode == 4 && isfile(f)
            @test read(joinpath(held, "keep.txt"), String) == "k"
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
            for sig in ("9", "1")   # killed, hung up: the file stays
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
