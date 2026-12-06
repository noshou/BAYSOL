# SPDX-License-Identifier: LGPL-3.0-or-later

# Tests of `bysl cleanroom`: the plan gating for every system and processor, the command
# strings and their checks, the Windows Sandbox configuration text, the skip lines and the
# rootfs check. No VM is started: the live runs belong to `bysl cleanroom`.

using Test
using Dev: Platform
using Dev
using .Main.Helpers

const C = Dev.Cleanroom

stepnamed(steps, prefix) = only(s for s in steps if startswith(s.name, prefix))

ubuntu = C.target_named("ubuntu")
alpine = C.target_named("alpine")
guest_installer = "/mnt/c/Users/Nathan/inst/baysol-0.5.2-linux-x64-squashfs.run"

@testset "plan gating" begin
    systems = (:windows, :linux, :macos, :other)
    arches = (:x86_64, :aarch64)
    for system in systems, arch in arches, nspawn in (false, true)
        runs = C.plan(system, arch; installer = "x.run", nspawn)
        kinds = Set(r.kind for r in runs)
        if system === :macos
            @test length(runs) == 1 && only(runs).kind === :skip
            @test only(runs).skip == "needs a Tart or UTM machine, not implemented"
        elseif system === :windows
            # a .run on a Windows host: the WSL targets only, no Sandbox, no nspawn
            @test !(:nspawn in kinds) && !(:sandbox in kinds)
            @test all(r -> r.kind in (:wsl, :musl), runs)
            @test all(r -> (isempty(r.skip)) == (arch === :x86_64), runs)
        elseif system === :linux
            # a non-WSL Linux host never plans a Windows or a macOS run
            @test all(r -> r.kind === :nspawn, runs)
            @test all(r -> !isempty(r.skip), runs)   # the runner is not written
            if arch === :x86_64 && !nspawn
                @test all(r -> occursin("systemd-nspawn", r.skip), runs)
            end
        else
            @test length(runs) == 1 && only(runs).kind === :skip
        end
    end
    @test length(C.plan(:windows, :x86_64; installer = "x.run")) == 3
    @test length(C.plan(:linux, :x86_64; nspawn = true)) == 3
end

@testset "plan: the installer file decides the runs" begin
    exe = C.plan(:windows, :x86_64; installer = "x.exe", sandbox = true)
    @test [r.target for r in exe] == ["sandbox"]
    @test only(exe).kind === :sandbox && isempty(only(exe).skip)
    run = C.plan(:windows, :x86_64; installer = "x.run")
    @test !any(r -> r.kind === :sandbox, run)
    @test length(run) == 3 && all(r -> r.kind === :wsl, run)
    # the dry run (no installer name) plans the Sandbox and every target
    dry = C.plan(:windows, :x86_64)
    @test dry[1].kind === :sandbox && length(dry) == 4
    # an .exe on a Linux host is not a run here; another name is not an installer
    linux = C.plan(:linux, :x86_64; installer = "x.exe", nspawn = true)
    @test length(linux) == 1 && occursin("Windows host", only(linux).skip)
    @test occursin("must be a .exe or a .run",
        only(C.plan(:windows, :x86_64; installer = "x.tar.gz")).skip)
end

@testset "plan: a WSL host plans the WSL targets through wsl.exe" begin
    runs = C.plan(:linux, :x86_64; installer = "x.run", wsl = true)
    @test length(runs) == 3 && all(r -> r.kind === :wsl, runs)
    @test all(r -> isempty(r.skip), runs)
    @test [r.target for r in runs] == C.DEFAULT_TARGETS
    musl = C.plan(:linux, :x86_64; installer = "x.run", wsl = true, targets = ["alpine"])
    @test musl[1].kind === :musl && isempty(musl[1].skip)
    # the dry run plans the same, and a WSL host never plans nspawn or the Sandbox
    dry = C.plan(:linux, :x86_64; wsl = true)
    @test all(r -> r.kind === :wsl, dry) && length(dry) == 3
    # an arm64 WSL host gets the processor reason on every target
    arm = C.plan(:linux, :aarch64; installer = "x.run", wsl = true)
    @test all(r -> occursin("needs an x86-64 host", r.skip), arm)
    # an .exe on a WSL host is not planned: it installs on Windows only
    exe = C.plan(:linux, :x86_64; installer = "x.exe", wsl = true)
    @test length(exe) == 1 && occursin("Windows host", only(exe).skip)
    # a Windows host without the Sandbox: the .exe run is a skip with the enabling command
    off = C.plan(:windows, :x86_64; installer = "x.exe", sandbox = false)
    @test only(off).kind === :sandbox && only(off).skip == C.SANDBOX_SKIP_LINE
    @test occursin("Containers-DisposableClientVM", only(off).skip)
end

@testset "plan targets" begin
    runs = C.plan(:windows, :x86_64; targets = ["alpine"], installer = "x.run")
    @test [r.target for r in runs] == ["alpine"]
    @test runs[1].kind === :musl
    @test_throws Dev.Common.ToolError C.plan(:windows, :x86_64; targets = ["arch"])
    @test C.DEFAULT_TARGETS == ["ubuntu", "fedora", "debian"]
end

@testset "iswsl: the kernel release, and the system argument" begin
    wsl2 = "5.15.167.4-microsoft-standard-WSL2"
    @test Platform.iswsl(:linux; release = wsl2)
    @test !Platform.iswsl(:linux; release = "6.8.0-45-generic")
    @test !Platform.iswsl(:linux; release = "")
    @test !Platform.iswsl(:windows; release = wsl2)
    @test !Platform.iswsl(:macos; release = wsl2)
end

@testset "wsl.exe: the PATH first, then the Windows folder" begin
    folder = mktempdir()
    file = joinpath(folder, "wsl.exe")
    write(file, "")
    @test Platform.wsl_exe(; which = _ -> "/usr/bin/wsl.exe") == "/usr/bin/wsl.exe"
    @test Platform.wsl_exe(; which = _ -> nothing, folder) == file
    @test Platform.wsl_exe(; which = _ -> nothing, folder = mktempdir()) === nothing
end

@testset "the WSL command line and the host paths" begin
    cmd = C.wsl_cmd("/mnt/c/Windows/System32/wsl.exe", "-l", "-q")
    @test cmd.exec == ["/mnt/c/Windows/System32/wsl.exe", "-l", "-q"]
    @test "WSL_UTF8=1" in cmd.env
    @test any(e -> startswith(e, "WSLENV=") && occursin("WSL_UTF8", e), cmd.env)
    # a WSL host starts the Windows program from a drive folder, a Windows host as it is
    @test cmd.dir == pwd() || cmd.dir == ""
    wslcmd = C.wsl_cmd("/mnt/c/Windows/System32/wsl.exe", "-l"; wslhost = true)
    @test wslcmd.dir == "/mnt/c" && "WSL_UTF8=1" in wslcmd.env
    @test wslcmd.exec == ["/init", "/mnt/c/Windows/System32/wsl.exe",
        "/mnt/c/Windows/System32/wsl.exe", "-l"]
    @test C.wsl_cmd("wsl", "-l"; wslhost = false).dir in (pwd(), "")
    # interop is shared by the whole VM: a WSL host's guests keep it on
    @test occursin("enabled=false", C.wsl_conf_script(; wslhost = false))
    @test !occursin("enabled=false", C.wsl_conf_script(; wslhost = true))
    for w in (false, true)
        @test count("[interop]", C.wsl_conf_script(; wslhost = w)) == 1
        @test occursin("appendWindowsPath=false", C.wsl_conf_script(; wslhost = w))
    end
    @test C.WINDOWS_HOST.prog == "wsl" && C.WINDOWS_HOST.windows("C:\\a") == "C:\\a"
    host = C.WslHost("wsl.exe", p -> "C:\\wsl\\" * basename(p))
    @test host.windows("/mnt/c/x/y") == "C:\\wsl\\y"
end

@testset "the staged copies of a WSL host: the Windows side only" begin
    work = mktempdir()
    @test C.windows_side("/mnt/c/inst/a.run", joinpath(work, "s")) == "/mnt/c/inst/a.run"
    src = joinpath(work, "a.run")
    write(src, "bytes")
    copy = C.windows_side(src, joinpath(work, "staged"))
    @test read(copy, String) == "bytes" && dirname(copy) == joinpath(work, "staged")
    wl = joinpath(work, "wl")
    mkpath(joinpath(wl, "SASDMJ9"))
    write(joinpath(wl, "SASDMJ9", "buffer.json"), "{}")
    mkpath(joinpath(wl, "other"))          # not staged: only the project is copied
    staged = C.workload_side(wl, "SASDMJ9", joinpath(work, "staged"))
    @test isfile(joinpath(staged, "SASDMJ9", "buffer.json"))
    @test !isdir(joinpath(staged, "other"))
    @test C.workload_side("/mnt/c/wl", "SASDMJ9", work) == "/mnt/c/wl"
end

@testset "plan lines" begin
    out = IOBuffer()
    C.print_plan(out, C.plan(:macos, :arm64; installer = "x"))
    @test String(take!(out)) ==
          "skipped: needs a Tart or UTM machine, not implemented\n"
    C.print_plan(out, C.plan(:linux, :x86_64; nspawn = false))
    lines = split(String(take!(out)), '\n'; keepempty = false)
    @test length(lines) == 3
    @test all(l -> startswith(l, "skipped: "), lines)
    C.print_plan(out, C.plan(:windows, :x86_64; installer = "x.exe", sandbox = true))
    text = String(take!(out))
    @test occursin(r"^run     sandbox", text)
    C.print_plan(out, C.plan(:windows, :x86_64; installer = "x.run"))
    @test occursin("run     ubuntu", String(take!(out)))
end

@testset "a skipped run is a failure: the plan lines and the verdict" begin
    runner = (args...; kw...) -> error("a skipped run must not run")
    out = IOBuffer()
    # macOS and an arm64 Windows host: each skip prints the FAILED line, nothing runs
    code = C.execute_plan(C.plan(:macos, :arm64; installer = "x"), "x", mktempdir();
        io = out, wsl_run = runner, sandbox_run = runner)
    @test code == 1
    @test String(take!(out)) ==
          "FAILED (skipped): macos: needs a Tart or UTM machine, not implemented\n"
    # a non-WSL Linux host: every target is a failed skip (no runner yet)
    code = C.execute_plan(C.plan(:linux, :x86_64; nspawn = true), "x.run", mktempdir();
        io = out, wsl_run = runner, sandbox_run = runner)
    @test code == 1
    @test count("FAILED (skipped): ", String(take!(out))) == 3
    # a Windows host without the Sandbox fails on its .exe, and runs no WSL target
    off = C.plan(:windows, :x86_64; installer = "x.exe", sandbox = false)
    @test C.execute_plan(off, "x.exe", mktempdir(); io = out, wsl_run = runner,
        sandbox_run = runner) == 1
    @test occursin("FAILED (skipped): sandbox: ", String(take!(out)))
    # every run passes: 0; one run fails: 1, the others still run
    seen = String[]
    ok = (t, inst, cache; kw...) -> (push!(seen, t.name); true)
    no = (inst, cache; kw...) -> (push!(seen, "sandbox"); false)
    runs = C.plan(:windows, :x86_64; installer = "x.run")
    @test C.execute_plan(runs, "x.run", mktempdir(); io = out, wsl_run = ok,
        sandbox_run = no) == 0
    @test length(seen) == 3
    empty!(seen)
    @test C.execute_plan(C.plan(:windows, :x86_64; installer = "x.exe", sandbox = true),
        "x.exe", mktempdir(); io = out, wsl_run = ok, sandbox_run = no) == 1
    @test seen == ["sandbox"]
end

@testset "quoting and paths" begin
    @test C.sq("plain") == "'plain'"
    @test C.sq("it's") == "'it'\\''s'"
    @test C.wsl_path("C:\\Users\\Nathan\\BAYSOL") == "/mnt/c/Users/Nathan/BAYSOL"
    @test C.wsl_path("D:/a b/c.run") == "/mnt/d/a b/c.run"
    @test C.wsl_name(ubuntu) == "baysol-clean-ubuntu"
    @test C.fuse_install(:apt) == "apt-get install -y fuse3"
    @test C.fuse_install(:dnf) == "dnf install -y fuse3"
    @test C.fuse_install(:zypper) == "zypper --non-interactive install fuse3"
end

@testset "scenario steps: names, users and order" begin
    steps = C.scenario(ubuntu; installer = guest_installer)
    names = [s.name for s in steps]
    @test startswith(names[1], "prepare")
    @test startswith(names[2], "copy the installer")
    @test any(startswith(n, "(a)") for n in names)
    @test any(startswith(n, "(b)") for n in names)
    @test any(startswith(n, "(c)") for n in names)
    @test any(startswith(n, "(e)") for n in names)
    @test stepnamed(steps, "(a)").user == "tester"
    @test stepnamed(steps, "(b) install").user == "root"
    @test all(s -> s.user in ("root", "tester"), steps)
    a = stepnamed(steps, "(a)").script
    @test occursin("env -i HOME='/home/tester' PATH=", a)
    @test occursin("sh '/opt/cleanroom/baysol-0.5.2-linux-x64-squashfs.run'", a)
    @test occursin("'/home/tester/baysol-clean'", a)
    # no ambient environment reaches the scenario: no DISPLAY, no JULIA_DEPOT_PATH
    @test !occursin("DISPLAY", a) && !occursin("JULIA_DEPOT_PATH", a)
    c = stepnamed(steps, "(c)").script
    @test occursin("EH=\$(mktemp -d)", c)
    @test occursin("env -i HOME=\"\$EH\" PATH=", c) && !occursin("'\$EH'", c)
    @test occursin("version; rc=\$?", c)
    @test occursin("/home/tester/baysol-clean/baysol/baysol", c)
    @test occursin("--keep --no-setup", stepnamed(steps, "(b) the").script)
    # the fit is skipped with a reason when no workload is given
    fit = stepnamed(steps, "(d) short fit")
    @test occursin("no workload folder", fit.skip)
    @test !any(startswith(n, "copy the workload") for n in names)
end

@testset "scenario: the install-command checks" begin
    steps = C.scenario(ubuntu; installer = guest_installer)
    a = stepnamed(steps, "(a)").check
    # the header names what is missing and the command, in the manager's own shape
    header(cmd) = "missing: fuse3 libatomic (the .run needs x)\ninstall them with: $cmd\n"
    @test a(1, header("sudo apt-get install -y fuse3 libatomic1"))[1] == true
    @test a(1, header("sudo apt-get install -y fuse3"))[1] == false   # libatomic is named
    @test a(0, "anything")[1] == false
    @test a(1, header("apt-get install -y fuse3 libatomic1") * "UNPACKED")[1] == false
    @test a(1, "no install command here")[1] == false
    @test C.expected_install(:apt, ["fuse3", "libatomic"]) ==
          "apt-get install -y fuse3 libatomic1"
    @test C.expected_install(:dnf, ["fuse3", "libatomic"]) ==
          "dnf install -y fuse3 libatomic"
    @test C.expected_install(:zypper, ["fuse3", "libatomic"]) ==
          "zypper --non-interactive install fuse3 libatomic1"
    @test C.expected_install(:apt, ["fuse3"]) == "apt-get install -y fuse3"
    b = stepnamed(steps, "(b) the").check
    @test b(0, "unpacked into /home/tester/baysol-clean/\n")[1] == true
    @test b(1, "unpacked into x")[1] == false
    fedora = C.scenario(C.target_named("fedora"); installer = guest_installer)
    @test stepnamed(fedora, "(a)").check(
        1, "missing: fuse3\ninstall them with: dnf install -y fuse3\n",
    )[1] == true
    # (b) runs the command the header printed, whatever it names: no package list in it
    for s in (steps, fedora)
        script = stepnamed(s, "(b) install").script
        @test occursin("install them with: ", script) && occursin("sh -c ", script)
        @test !occursin("fuse3", script) && !occursin("libatomic", script)
    end
    suse = C.scenario(C.target_named("opensuse-tumbleweed"); installer = guest_installer)
    @test !occursin("apt-get", stepnamed(suse, "(b) install").script)
    @test !occursin("apt-get", stepnamed(fedora, "(b) install").script)
    @test occursin("apt-get update", stepnamed(steps, "(b) install").script)
end

@testset "scenario: the version timing and the tui check" begin
    steps = C.scenario(ubuntu; installer = guest_installer)
    c = stepnamed(steps, "(c)").check
    ok, detail = c(0, "TIME first 1200 ms rc=0\nTIME next 310 ms rc=0\nv0.5.2\n")
    @test ok && occursin("first 1200 ms", detail) && occursin("next 310 ms", detail)
    @test c(0, "TIME first 1200 ms rc=1\nTIME next 310 ms rc=0\nv0.5.2")[1] == false
    @test c(0, "TIME first 1 ms rc=0\nv0.5.2")[1] == false
    @test c(0, "TIME first 1 ms rc=0\nTIME next 1 ms rc=0\nnothing")[1] == false
    d = stepnamed(steps, "(d) baysol tui").check
    @test d(0, "BAYSOL v0.5.2\nUsage: baysol-tui")[1] == true
    @test d(0, "nothing")[1] == false
end

@testset "scenario: the short fit and the uninstall" begin
    wl = mktempdir()
    steps = C.scenario(ubuntu; installer = guest_installer, workload = wl)
    @test any(startswith(s.name, "copy the workload") for s in steps)
    fit = stepnamed(steps, "(d) short fit")
    @test isempty(fit.skip)
    @test occursin("--n-samples 300 --ladder off", fit.script)
    @test fit.check(0, "RUN 0\nXLSX\n")[1] == true
    @test fit.check(0, "RUN 0\n")[1] == false
    @test fit.check(1, "RUN 1\nXLSX\n")[1] == false
    @test fit.check(0, "RUN 0\nXLSX\nnothing at all")[1] == true
    # the uninstall leaves the home as it was listed before the install
    before = stepnamed(steps, "home before")
    @test before.check(0, "/home/tester\n/home/tester/.profile\n")[1] == true
    e = stepnamed(steps, "(e)")
    listing = "/home/tester\n/home/tester/.profile\n"
    before.check(0, listing)
    @test e.check(0, listing)[1] == true
    @test e.check(0, listing * "/home/tester/.cache\n")[1] == false
end

@testset "scenario: the self-delete steps run on copies, with and without --keep" begin
    steps = C.scenario(ubuntu; installer = guest_installer)
    names = [s.name for s in steps]
    # after the install (b) and before the version (c)
    @test findfirst(startswith("(f)"), names) == findfirst(startswith("(b) the"), names) + 1
    @test findfirst(startswith("(g)"), names) == findfirst(startswith("(f)"), names) + 1
    f = stepnamed(steps, "(f)")
    g = stepnamed(steps, "(g)")
    @test f.user == "tester" && g.user == "tester"
    # the copy is in the tester's home, never the root-owned file of GUEST_DIR
    @test occursin("cp -- '/opt/cleanroom/baysol-0.5.2-linux-x64-squashfs.run'", f.script)
    @test occursin("'/home/tester/selfdelete/one/baysol-0.5.2-linux-x64-squashfs.run'",
        f.script)
    @test occursin("--no-setup", f.script) && !occursin("--keep", f.script)
    @test occursin("--keep --no-setup", g.script)
    @test occursin("rm -rf '/home/tester/selfdelete'", f.script)
    # the verdicts: gone (exit 0) passes; still there, a failed install, or no line fails
    @test f.check(0, "GONE\nRC 0\n")[1] == true
    @test f.check(0, "STILL-THERE\nRC 0\n")[1] == false
    @test f.check(1, "GONE\nRC 1\n")[1] == false
    @test f.check(0, "nothing")[1] == false
    @test g.check(0, "KEPT\nRC 0\n")[1] == true
    @test g.check(0, "MISSING\nRC 0\n")[1] == false
    @test g.check(1, "KEPT\nRC 1\n")[1] == false
    # the home comparison of (e) still holds: the copies are removed by their steps
    @test all(
        s ->
            !occursin("selfdelete", s.script) || startswith(s.name, "(f)") ||
            startswith(s.name, "(g)"), steps)
end

@testset "scenario: the musl check" begin
    steps = C.scenario(alpine; installer = guest_installer)
    @test length(steps) == 3
    m = steps[end]
    @test startswith(m.name, "(musl)")
    @test m.check(1, "this system is musl: needs glibc")[1] == true
    @test m.check(1, "exit 1: sh: not found")[1] == false
    @test m.check(1, "needs glibc UNPACKED")[1] == false
    @test occursin("sh '/opt/cleanroom/", m.script)
end

@testset "scenario: describe prints every step" begin
    steps = C.scenario(ubuntu; installer = guest_installer)
    text = C.describe(steps)
    @test occursin("== (a) the .run without fuse3 stops (as tester)", text)
    @test occursin("install them with: ", text) && occursin("apt-get update", text)
    @test !occursin(
        "skipped:",
        C.describe(
            C.scenario(ubuntu; installer = guest_installer, workload = "C:\\wl")),
    )
end

@testset "execute stops at the first failure" begin
    steps = C.scenario(ubuntu; installer = guest_installer)
    calls = String[]
    exec = (user, script) -> (push!(calls, user); (0, "nothing useful"))
    out = IOBuffer()
    results = C.execute(steps, exec; io = out)
    text = String(take!(out))
    # (a) wants exit 1: the run stops there, the later steps never run
    @test results[end].name == stepnamed(steps, "(a)").name
    @test results[end].status === :fail
    @test occursin("FAIL    (a) the .run without fuse3 stops", text)
    @test length(results) == 4
    # a skipped step prints its skip line, runs nothing and is not a failure
    lone = [C.Step("(d) short fit", "tester", "false", (c, t) -> (false, ""), "no folder")]
    out2 = IOBuffer()
    res = C.execute(lone, (u, s) -> error("a skipped step must not run"); io = out2)
    @test res[1].status === :skipped
    @test occursin("skipped: (d) short fit: no folder", String(take!(out2)))
end

@testset "rootfs check: the SHA-256 is verified before the file is kept" begin
    work = mktempdir()
    src = joinpath(work, "src.bin")
    write(src, "rootfs bytes")
    good = C.sha256_file(src)
    t_good = (file = "root.bin", url = "file:///" * replace(src, "\\" => "/"),
        sha256 = good)
    got = C.ensure_rootfs(t_good, joinpath(work, "cache"))
    @test isfile(got) && C.sha256_file(got) == good
    @test C.ensure_rootfs(t_good, joinpath(work, "cache")) == got   # kept, not fetched
    t_bad = (file = "other.bin", url = t_good.url, sha256 = "0"^64)
    @test_throws Dev.Common.ToolError C.ensure_rootfs(t_bad, joinpath(work, "cache"))
    @test !isfile(joinpath(work, "cache", "rootfs", "other.bin"))
end

@testset "rootfs headers: a registry token, or none" begin
    plain = (; file = "a", url = "u", sha256 = "0"^64)
    @test isempty(C.rootfs_headers(plain; read = _ -> error("never reached")))
    reg = (; file = "a", url = "u", sha256 = "0"^64, token_url = "https://t/x")
    asked = String[]
    read_token = u -> (push!(asked, u); "{\"token\":\"abc.def\",\"expires_in\":300}")
    @test C.rootfs_headers(reg; read = read_token) == ["Authorization" => "Bearer abc.def"]
    @test asked == ["https://t/x"]
    @test_throws Dev.Common.ToolError C.rootfs_headers(reg; read = _ -> "{}")
    # every target carries a 64-digit sum and a file name that says what it is
    for t in C.LINUX_TARGETS
        @test occursin(r"^[0-9a-f]{64}$", t.sha256)
        @test !isempty(t.file) && startswith(t.url, "https://")
    end
    deb = C.target_named("debian")
    @test hasproperty(deb, :token_url) && endswith(deb.url, deb.sha256)
end

@testset "the Sandbox starts on a desktop: directly, or through a task from session 0" begin
    @test Platform.windows_session(:windows; query = () -> 0) == 0
    @test Platform.windows_session(:windows; query = () -> 1) == 1
    @test Platform.windows_session(:linux; query = () -> error("never reached")) ===
          nothing
    @test Platform.windows_session(:macos; query = () -> error("never reached")) ===
          nothing
    cfg = "C:\\w\\baysol-clean.wsb"
    exe = "C:\\Windows\\System32\\WindowsSandbox.exe"
    # a desktop session: the program itself, nothing to remove afterwards, not waited for
    d = C.sandbox_launch(cfg; session = 1, exe, user = "PC\\me")
    @test length(d.setup) == 1 && isempty(d.teardown) && !d.wait
    @test d.setup[1].exec == [exe, cfg]
    # session 0 (ssh, WMI, a detached build): a one-off task on the interactive logon
    s = C.sandbox_launch(cfg; session = 0, exe, user = "PC\\me")
    create, start = s.setup
    @test s.wait && length(s.setup) == 2 && length(s.teardown) == 1
    @test create.exec[1:2] == ["schtasks", "/Create"]
    @test "/IT" in create.exec && "/F" in create.exec
    @test create.exec[findfirst(==("/RU"), create.exec)+1] == "PC\\me"
    @test occursin(exe, create.exec[findfirst(==("/TR"), create.exec)+1])
    @test occursin(cfg, create.exec[findfirst(==("/TR"), create.exec)+1])
    @test start.exec == ["schtasks", "/Run", "/TN", C.SANDBOX_TASK]
    @test s.teardown[1].exec == ["schtasks", "/Delete", "/TN", C.SANDBOX_TASK, "/F"]
    # an unknown session is treated as a desktop
    @test length(C.sandbox_launch(cfg; session = nothing, exe, user = "x").setup) == 1
end

@testset "the Sandbox configuration text" begin
    host = "C:\\Users\\Nathan\\a&b <c>\\inst"
    text = C.sandbox_xml(; installer_dir = host, result_dir = "C:\\res",
        workload_dir = "C:\\wl")
    @test occursin("a&amp;b &lt;c&gt;", text)
    @test occursin("<Networking>Disable</Networking>", text)
    @test occursin("WDAGUtilityAccount\\Desktop\\result\\run.cmd", text)
    @test count("<MappedFolder>", text) == 3
    @test count("<ReadOnly>true</ReadOnly>", text) == 2
    @test count("<ReadOnly>false</ReadOnly>", text) == 1
    # well-formed: every element opened is closed in the same order
    tags = [m.captures[1] for m in eachmatch(r"<(/?\w+)>", text)]
    stack = String[]
    ok = true
    for t in tags
        if startswith(t, "/")
            ok = ok && !isempty(stack) && last(stack) == t[2:end]
            isempty(stack) || pop!(stack)
        else
            push!(stack, t)
        end
    end
    @test ok && isempty(stack)
    @test !occursin(r"@[A-Z]+@", text) && !occursin("\$", text)
    @test count(
        "<MappedFolder>",
        C.sandbox_xml(; installer_dir = "C:\\i",
            result_dir = "C:\\r"),
    ) == 2
end

@testset "the Sandbox logon batch file" begin
    cmd = C.sandbox_cmd("baysol-0.5.2-windows-x64.exe", "SASDMJ9")
    lines = split(cmd, "\r\n"; keepempty = false)
    install = only(l for l in lines if occursin("/S /D=", l))
    @test endswith(install, "/D=C:\\Users\\WDAGUtilityAccount\\baysol-test")
    @test occursin("\\baysol\\bin\\baysol.exe\" version", cmd)
    @test startswith(last(lines), "echo EXIT %errorlevel%")
    @test !occursin(r"@[A-Z]+@", cmd)
end

@testset "the Sandbox self-delete and the fit of its batch file" begin
    cmd = C.sandbox_cmd("baysol-0.5.2-windows-x64.exe", "SASDMJ9")
    # the install runs a writable copy, not the read-only mapped file, without /KEEP
    @test occursin("copy /Y \"C:\\Users\\WDAGUtilityAccount\\Desktop\\installer\\", cmd)
    @test occursin("\\selfdelete\\baysol-0.5.2-windows-x64.exe\" /S /D=", cmd)
    @test !occursin("/KEEP", cmd) && !occursin("--keep", cmd)
    @test occursin("SELFDELETE 1", cmd) && occursin("SELFDELETE 0", cmd)
    @test occursin("Test-Path -LiteralPath", cmd)
    # with a workload folder the fit runs; without one it is absent, as on Linux
    @test occursin("FIT %errorlevel%", cmd) && occursin("xcopy", cmd)
    bare = C.sandbox_cmd("baysol-0.5.2-windows-x64.exe", "SASDMJ9"; fit = false)
    @test !occursin("FIT %errorlevel%", bare) && !occursin("xcopy", bare)
    last_line = last(split(bare, "\r\n"; keepempty = false))
    @test occursin("SELFDELETE", bare) && startswith(last_line, "echo EXIT")
end

@testset "the Sandbox result reading" begin
    good = "INSTALL 0\nSELFDELETE 0\nVERSION 0\nTUI 0\nFIT 0\nEXIT 0\n"
    @test C.sandbox_result(good)[1] == true
    failed = "INSTALL 0\nSELFDELETE 0\nVERSION 1\nTUI 0\nFIT 0\nEXIT 1\n"
    @test C.sandbox_result(failed)[1] == false
    @test C.sandbox_result("INSTALL 0\nSELFDELETE 0\nVERSION 0\nTUI 0\nFIT 0\n")[1] == false
    @test C.sandbox_result("INSTALL 0\nVERSION 0\nFIT 0\nEXIT 0\n")[1] == false
    # the installer still there after the wait: a failed self-delete, the run fails
    still = C.sandbox_result("INSTALL 0\nSELFDELETE 1\nVERSION 0\nTUI 0\nFIT 0\nEXIT 0\n")
    @test still[1] == false && occursin("SELFDELETE 1", still[2])
    # no workload: no FIT line is needed, and a FIT line is not required
    bare = "INSTALL 0\nSELFDELETE 0\nVERSION 0\nTUI 0\nEXIT 0\n"
    @test C.sandbox_result(bare; fit = false)[1] == true
    @test C.sandbox_result(bare)[1] == false
end

@testset "the Sandbox skip line when the feature is off" begin
    line = C.SANDBOX_SKIP_LINE
    @test occursin("Containers-DisposableClientVM", line)
    @test occursin("reboot", line)
    @test C.SANDBOX_ENABLE ==
          "Enable-WindowsOptionalFeature -Online " *
          "-FeatureName Containers-DisposableClientVM -All"
    @test occursin(C.SANDBOX_ENABLE, line)
    @test C.sandbox_exe() == joinpath(get(ENV, "SystemRoot", "C:\\Windows"), "System32",
        "WindowsSandbox.exe")
    # the plan decides: a missing Sandbox is a skip on a Windows x64 host, not a run
    runs = C.plan(:windows, :x86_64; installer = "x.exe", sandbox = false)
    @test only(runs).skip == line
end

@testset "the command line" begin
    @test Dev.main("cleanroom", ["--help"]) == 0
    @test Dev.main("cleanroom", ["--bogus"]) == 2
    @test Dev.main("cleanroom", String[]) == 2       # no --installer, not a dry run
    status = Helpers.run_tool_call(
        () -> Dev.main("cleanroom",
            ["--dry-run", "--target", "ubuntu"]),
    )
    @test status[1] == 0
    if Platform.os() === :windows && Platform.arch() === :x86_64
        @test occursin("== ubuntu in baysol-clean-ubuntu", status[2])
        @test occursin("(a) the .run without fuse3 stops", status[2])
    else
        Helpers.skipped("cleanroom dry run", "the WSL plan needs a Windows x86-64 host")
    end
end
