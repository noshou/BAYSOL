# SPDX-License-Identifier: GPL-3.0-or-later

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
    for system in systems, arch in arches, userns in (false, true), wsl in (false, true)
        runs = C.plan(system, arch; installer = "x.run", userns, wsl)
        kinds = Set(r.kind for r in runs)
        if system === :macos
            # a .run is not a macOS installer
            @test length(runs) == 1 && only(runs).kind === :skip
            @test only(runs).skip == "the installer must be a .dmg"
        elseif system === :windows
            # a .run on a Windows host: the WSL targets only, no Sandbox, no user namespace
            @test !(:userns in kinds) && !(:sandbox in kinds)
            @test all(r -> r.kind in (:wsl, :musl), runs)
            @test all(r -> (isempty(r.skip)) == (arch === :x86_64), runs)
        elseif system === :linux
            # a Linux host never plans a Windows or a macOS run; userns wins over wsl
            @test !(:sandbox in kinds) && !(:skip in kinds)
            if userns
                @test all(r -> r.kind === :userns, runs)
                @test all(r -> r.skip == "", runs)   # the arm64 skip is gone
            elseif wsl
                @test all(r -> r.kind in (:wsl, :musl), runs)
                @test all(r -> (isempty(r.skip)) == (arch === :x86_64), runs)
            else
                @test all(r -> r.kind === :userns, runs)
                @test all(r -> r.skip == C.USERNS_SKIP, runs)
            end
        else
            @test length(runs) == 1 && only(runs).kind === :skip
        end
    end
    n = length(C.DEFAULT_TARGETS)
    importable = filter(C.importable, C.DEFAULT_TARGETS)
    @test setdiff(C.DEFAULT_TARGETS, importable) == ["nixos"]
    @test length(C.plan(:windows, :x86_64; installer = "x.run")) == length(importable)
    @test length(C.plan(:linux, :x86_64; userns = true)) == n
end

@testset "plan: a Linux host plans its user-namespace runs" begin
    for arch in (:x86_64, :aarch64)
        runs = C.plan(:linux, arch; installer = "x.run", userns = true)
        here = filter(n -> C.has_image(C.target_named(n), arch), C.DEFAULT_TARGETS)
        @test [r.target for r in runs] == here
        @test here == C.DEFAULT_TARGETS    # every target has an image of both
        @test all(r -> r.kind === :userns && isempty(r.skip), runs)
        # alpine is a musl target, and it is planned the same way on Linux
        musl =
            C.plan(:linux, arch; installer = "x.run", userns = true, targets = ["alpine"])
        @test only(musl).kind === :userns && isempty(only(musl).skip)
        # no user namespace: every target is a skip with the reason, on either processor
        off = C.plan(:linux, arch; installer = "x.run", userns = false)
        @test all(r -> r.kind === :userns && r.skip == C.USERNS_SKIP, off)
        @test occursin("newuidmap", C.USERNS_SKIP) && occursin("subuid", C.USERNS_SKIP)
    end
    # the dry run (no installer) plans the same user-namespace runs
    @test all(r -> r.kind === :userns, C.plan(:linux, :x86_64; userns = true))
    # a WSL host that can make a user namespace uses it, not wsl.exe
    @test all(r -> r.kind === :userns && isempty(r.skip),
        C.plan(:linux, :x86_64; installer = "x.run", userns = true, wsl = true))
    # a WSL host without user namespaces plans the wsl.exe runs, x86-64 only
    wsl = C.plan(:linux, :x86_64; installer = "x.run", userns = false, wsl = true)
    @test all(r -> r.kind in (:wsl, :musl) && isempty(r.skip), wsl)
    @test [r.target for r in wsl] == filter(C.importable, C.DEFAULT_TARGETS)
    arm = C.plan(:linux, :aarch64; installer = "x.run", userns = false, wsl = true)
    @test all(r -> r.kind in (:wsl, :musl) && occursin("needs an x86-64 host", r.skip), arm)
end

@testset "plan: the installer file decides the runs" begin
    exe = C.plan(:windows, :x86_64; installer = "x.exe", sandbox = true)
    @test [r.target for r in exe] == ["sandbox"]
    @test only(exe).kind === :sandbox && isempty(only(exe).skip)
    run = C.plan(:windows, :x86_64; installer = "x.run")
    @test !any(r -> r.kind === :sandbox, run)
    n = count(C.importable, C.DEFAULT_TARGETS)
    @test length(run) == n && all(r -> r.kind in (:wsl, :musl), run)
    # the dry run (no installer name) plans the Sandbox and every target
    dry = C.plan(:windows, :x86_64)
    @test dry[1].kind === :sandbox && length(dry) == n + 1
    # an .exe on a Linux host is not a run here; another name is not an installer
    linux = C.plan(:linux, :x86_64; installer = "x.exe", userns = true)
    @test length(linux) == 1 && occursin("Windows host", only(linux).skip)
    @test occursin("must be a .exe or a .run",
        only(C.plan(:windows, :x86_64; installer = "x.tar.gz")).skip)
end

@testset "plan: a WSL host plans the WSL targets through wsl.exe" begin
    runs = C.plan(:linux, :x86_64; installer = "x.run", wsl = true)
    n = count(C.importable, C.DEFAULT_TARGETS)
    @test length(runs) == n && all(r -> r.kind in (:wsl, :musl), runs)
    @test all(r -> isempty(r.skip), runs)
    @test [r.target for r in runs] == filter(C.importable, C.DEFAULT_TARGETS)
    musl = C.plan(:linux, :x86_64; installer = "x.run", wsl = true, targets = ["alpine"])
    @test musl[1].kind === :musl && isempty(musl[1].skip)
    # the dry run plans the same, and a WSL host never plans a user namespace or the Sandbox
    dry = C.plan(:linux, :x86_64; wsl = true)
    @test all(r -> r.kind in (:wsl, :musl), dry) && length(dry) == n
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
    @test_throws Dev.Common.ToolError C.plan(:windows, :x86_64; targets = ["plan9"])
    # every target of the table runs by default
    @test sort(C.DEFAULT_TARGETS) == sort([t.name for t in C.LINUX_TARGETS])
    # a target the installer turns away runs the refusal check only
    for name in ("rocky-8", "nixos", "alpine", "void-musl")
        @test C.refused(C.target_named(name))
    end
    @test !C.refused(C.target_named("almalinux-9"))
    # the layers of an image, in the order of its manifest
    a, b = "a"^64, "b"^64
    manifest =
        "{\"config\":{\"digest\":\"sha256:$("c"^64)\"}," *
        "\"layers\":[{\"digest\":\"sha256:$a\"},{\"digest\":\"sha256:$b\"}]}"
    @test C.layer_digests(manifest) == [a, b]
    @test_throws Dev.Common.ToolError C.layer_digests("{}")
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
    cmd = C.wsl_cmd("/mnt/c/Windows/System32/wsl.exe", "-l", "-q"; wslhost = false)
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
    C.print_plan(out, C.plan(:macos, :arm64; installer = "x.run"))
    @test String(take!(out)) == "skipped: the installer must be a .dmg\n"
    @test only(C.plan(:macos, :aarch64; installer = "x.dmg")).kind === :macos
    C.print_plan(out, C.plan(:linux, :x86_64; userns = false))
    lines = split(String(take!(out)), '\n'; keepempty = false)
    @test length(lines) == length(C.DEFAULT_TARGETS)
    @test all(l -> startswith(l, "skipped: ") && occursin(C.USERNS_SKIP, l), lines)
    # with a user namespace the plan lines are runs, not skips
    C.print_plan(out, C.plan(:linux, :x86_64; userns = true))
    @test occursin(r"^run     ubuntu", String(take!(out)))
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
    code = C.execute_plan(C.plan(:macos, :arm64; installer = "x.run"), "x", mktempdir();
        io = out, wsl_run = runner, sandbox_run = runner)
    @test code == 1
    @test String(take!(out)) ==
          "FAILED (skipped): installer: the installer must be a .dmg\n"
    # a Linux host without a user namespace: every target is a failed skip, none runs
    code = C.execute_plan(C.plan(:linux, :x86_64; userns = false), "x.run", mktempdir();
        io = out, wsl_run = runner, sandbox_run = runner, userns_run = runner)
    @test code == 1
    text = String(take!(out))
    @test count("FAILED (skipped): ", text) == length(C.DEFAULT_TARGETS)
    @test occursin("FAILED (skipped): ubuntu: " * C.USERNS_SKIP, text)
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
    @test length(seen) == count(C.importable, C.DEFAULT_TARGETS)
    empty!(seen)
    @test C.execute_plan(C.plan(:windows, :x86_64; installer = "x.exe", sandbox = true),
        "x.exe", mktempdir(); io = out, wsl_run = ok, sandbox_run = no) == 1
    @test seen == ["sandbox"]
end

@testset "execute: the user-namespace runs (injected runner)" begin
    out = IOBuffer()
    seen = String[]
    # every run passes: 0, each target once, in the plan's order
    pass = (t, inst, cache; kw...) -> (push!(seen, t.name); true)
    runs = C.plan(:linux, :x86_64; installer = "x.run", userns = true)
    @test C.execute_plan(runs, "x.run", mktempdir(); io = out, userns_run = pass) == 0
    @test seen == C.DEFAULT_TARGETS
    # one run fails: 1, and the others still run
    empty!(seen)
    one = (t, inst, cache; kw...) -> (push!(seen, t.name); t.name != "fedora")
    @test C.execute_plan(runs, "x.run", mktempdir(); io = out, userns_run = one) == 1
    @test seen == C.DEFAULT_TARGETS
    # a skipped run (no user namespace) is a FAILED (skipped) line and never runs
    empty!(seen)
    off = C.plan(:linux, :x86_64; installer = "x.run", userns = false)
    @test C.execute_plan(off, "x.run", mktempdir(); io = out, userns_run = pass) == 1
    @test isempty(seen)
    @test occursin("FAILED (skipped): debian: " * C.USERNS_SKIP, String(take!(out)))
end

@testset "for_arch: the arm64 root file systems of every target" begin
    for t in C.LINUX_TARGETS
        C.has_image(t, :aarch64) || continue
        # the amd64 host (and any other processor) keeps the table as it is
        @test C.for_arch(t, :x86_64) === t
        a = C.for_arch(t, :aarch64)
        if hasproperty(a, :manifest)    # a stack of layers, pinned by its manifest
            @test occursin(r"^[0-9a-f]{64}$", a.manifest)
            @test !hasproperty(t, :manifest) || a.manifest != t.manifest
            continue
        end
        @test occursin(r"arm64|aarch64", a.file)
        @test startswith(a.url, "https://")
        @test occursin(r"^[0-9a-f]{64}$", a.sha256)
        @test a.sha256 != t.sha256
        @test a.sha256 == t.arm64.sha256 && a.file == t.arm64.file
        @test a.name == t.name && a.musl == t.musl && a.manager == t.manager
        # a registry image is reached through a token, on both processors
        @test hasproperty(a, :token_url) == hasproperty(t, :token_url)
    end
    deb = C.for_arch(C.target_named("debian"), :aarch64)
    @test startswith(deb.url, "https://registry-1.docker.io/") &&
          endswith(deb.url, deb.sha256)
    @test deb.token_url == C.target_named("debian").arm64.token_url
    @test occursin("arm64", C.for_arch(C.target_named("ubuntu"), :aarch64).file)
end

@testset "userns_prefix and userns_cmd: the words, pure" begin
    @test C.userns_prefix(; root = true) == String[]
    @test C.userns_prefix(; root = false) == ["unshare", "--map-root-user", "--map-auto"]
    rootfs, host, work = "/r/root", "/h/inst", "/h/wl"
    words(spec) = ["unshare", "--mount", "--pid", "--fork", "sh", "-c", C.USERNS_SCRIPT,
        "sh", rootfs, spec, host, work]
    prefix = ["unshare", "--map-root-user", "--map-auto"]
    # root already: the script runs straight away, no prefix; "root" is the 0:0 spec
    @test C.userns_cmd(rootfs, "root", host, work; root = true).exec == words("0:0")
    # a user that is not root: the prefix, then the same words with the user as spec
    @test C.userns_cmd(rootfs, "tester", host, work; root = false).exec ==
          vcat(prefix, words("tester"))
    # the root spec is 0:0 whatever the process, and a Cmd is what the caller runs
    @test C.userns_cmd(rootfs, "root", host, work; root = false).exec ==
          vcat(prefix, words("0:0"))
    @test C.userns_cmd(rootfs, "root", host, work; root = true) isa Cmd
end

@testset "Platform.wsl_x64: x86-64 WSL only" begin
    wsl2 = "5.15.153.1-microsoft-standard-WSL2"
    @test Platform.wsl_x64(:linux; release = wsl2, processor = :x86_64)
    @test !Platform.wsl_x64(:linux; release = wsl2, processor = :aarch64)
    @test !Platform.wsl_x64(:linux; release = "6.8.0-45-generic", processor = :x86_64)
    @test !Platform.wsl_x64(:linux; release = "", processor = :x86_64)
    @test !Platform.wsl_x64(:windows; release = wsl2, processor = :x86_64)
    @test !Platform.wsl_x64(:macos; release = wsl2, processor = :x86_64)
end

@testset "quoting and paths" begin
    @test C.sq("plain") == "'plain'"
    @test C.sq("it's") == "'it'\\''s'"
    @test C.wsl_path("C:\\Users\\Nathan\\BAYSOL") == "/mnt/c/Users/Nathan/BAYSOL"
    @test C.wsl_path("D:/a b/c.run") == "/mnt/d/a b/c.run"
    @test C.wsl_name(ubuntu) == "baysol-clean-ubuntu"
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
    @test occursin("version 2>&1); rc=\$?", c)   # a variable, never a shared file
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
    # openSUSE: short download timeouts, so a slow mirror fails an attempt quickly
    suse = C.target_named("opensuse-tumbleweed")
    conf = tempname()
    write(
        conf,
        "[main]\n# download.connect_timeout = 180\n# download.transfer_timeout = 180\n" *
        "download.max_silent_tries = 5\n",
    )
    sedpart = first(split(suse.refresh, "; zypper"))
    @test occursin("/etc/zypp/zypp.conf", sedpart)
    sed(cmd) = replace(cmd, "/etc/zypp/zypp.conf" => Platform.posix_path(conf))
    # the same expressions without `-i` (BSD and GNU `sed` differ there): the output
    @test startswith(sedpart, "sed -i -E ")
    shown = read(
        addenv(
            `$(need_tool("sh")) -c $(sed(replace(sedpart, "sed -i -E" => "sed -E")))`,
            "PATH" => tools_path(),
        ),
        String,
    )
    @test shown ==
          "[main]\ndownload.connect_timeout = 30\n" *
          "download.transfer_timeout = 30\n" *
          "download.max_silent_tries = 2\n"
    rm(conf)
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
    # the header's own command refreshes the apt index
    @test !occursin("apt-get update", stepnamed(steps, "(b) install").script)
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
    # `baysol run` refuses a run folder that is not there
    @test occursin(r"mkdir -p [^\n]*fit-work/runs", fit.script)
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
    @test startswith(m.name, "(refuse)")
    @test m.check(1, "this system is musl: needs glibc")[1] == true
    @test m.check(1, "exit 1: sh: not found")[1] == false
    @test m.check(1, "needs glibc UNPACKED")[1] == false
    @test occursin("sh '/opt/cleanroom/", m.script)
end

@testset "scenario: describe prints every step" begin
    steps = C.scenario(ubuntu; installer = guest_installer)
    text = C.describe(steps)
    @test occursin("== (a) the .run without fuse3 stops (as tester)", text)
    # the printed command refreshes apt itself: the clean room adds nothing
    @test occursin("install them with: ", text) && !occursin("apt-get update", text)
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
    url = "file:///" * replace(src, "\\" => "/")
    # every target carries an arm64 field too: for_arch reads it on an arm64 host
    arm(file, sum) = (file = file, url = url, sha256 = sum)
    t_good = (file = "root.bin", url = url, sha256 = good, arm64 = arm("root.bin", good))
    got = C.ensure_rootfs(t_good, joinpath(work, "cache"))
    @test isfile(got) && C.sha256_file(got) == good
    @test C.ensure_rootfs(t_good, joinpath(work, "cache")) == got   # kept, not fetched
    t_bad = (file = "other.bin", url = url, sha256 = "0"^64,
        arm64 = arm("other.bin", "0"^64))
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
        hasproperty(t, :manifest) && continue    # layers, no single file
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

@testset "the macOS sandbox runner" begin
    profile = C.macos_profile(C.macos_hidden("/Users/me"))
    @test occursin("(allow default)", profile)
    @test occursin("file-test-existence (subpath \"/Users/me\")", profile)
    steps = C.macos_scenario("/t"; installer = "/b/x.dmg", workload = "/w", home = "/h")
    @test all(s -> isempty(s.skip), steps)
    @test count(s -> occursin("Install BAYSOL.command", s.script), steps) == 4
    cmd = C.macos_command("true", "/t", "/t/p.sb")
    @test cmd.exec[1:3] == ["/usr/bin/env", "-i", "HOME=/t/home"]
    @test C.SANDBOX_EXEC in cmd.exec
    x64 = C.macos_scenario("/t"; installer = "baysol-1-macos-x64.dmg", home = "/h")
    @test occursin("grep -q x86_64", x64[6].script)
    @test occursin("grep -q arm64", steps[6].script)
    @test cmd.dir == "/t/home"
    # the tools folder of the scratch folder is first on the PATH
    @test "PATH=/t/tools:" * C.MACOS_PATH in cmd.exec
    # the host's applesauce is copied there for the installer
    fake = tempname()
    write(fake, "x")
    had = Ref(false)
    C.run_macos(fake, mktempdir(); io = IOBuffer(), user = nothing, applesauce = fake,
        runner = c -> (had[] |= isfile(joinpath(dirname(c.dir), "tools", "applesauce"));
            (1, "")))
    @test had[]
    note = IOBuffer()
    C.run_macos(fake, mktempdir(); io = note, user = nothing, applesauce = nothing,
        runner = _ -> (1, ""))
    @test occursin("no applesauce", String(take!(note)))
    rm(fake; force = true)
    # a fresh user: the same command through sudo; with none, no sudo
    @test !("/usr/bin/sudo" in cmd.exec)
    as = C.macos_command("true", "/t", "/t/p.sb"; user = "u1")
    @test as.exec[1:4] == ["/usr/bin/sudo", "-n", "-u", "u1"]
    @test C.SANDBOX_EXEC in as.exec
    # the user is made only where sudo needs no password and the creation works
    @test C.macos_fresh_user(sudo_free = () -> false, create = _ -> error("no")) === nothing
    @test C.macos_fresh_user(sudo_free = () -> true, create = _ -> false) === nothing
    @test C.macos_fresh_user(sudo_free = () -> true, create = _ -> true) ==
          C.MACOS_CLEAN_USER
    @test !C.quiet_success(`/no/such/program`)
    installed = steps[3].check
    said(note) = "RC 0\nINSTALLED\nMARKS 0\nKEPT\n" * note
    @test installed(0, said(""))[1]
    @test !installed(0, said("warning: baysol is stored uncompressed"))[1]
    @test !installed(0, said("warning: baysol-tui is stored uncompressed"))[1]
    marked =
        "RC 0\nINSTALLED\nMARKS 2\nMARKED-FILE /h/a/baysol: com.apple.quarantine\n" *
        "MARKED-FILE /h/a/lib b: com.apple.quarantine\nKEPT\n"
    @test installed(0, marked) ==
          (false, "the download mark stayed on: /h/a/baysol, /h/a/lib b")
    bare = C.macos_scenario("/t"; installer = "x.dmg", home = "/h")
    @test count(s -> !isempty(s.skip), bare) == 1   # no workload: no fit
    # a run whose every command fails is a failed run, and leaves nothing behind
    dmg = tempname() * ".dmg"
    write(dmg, "")
    out = IOBuffer()
    @test !C.run_macos(dmg, mktempdir(); io = out, runner = _ -> (1, ""), user = nothing)
    @test occursin("FAIL    macos: the build machine is out of reach", String(take!(out)))
end

@testset "the runner target: chosen by the option or a GitHub runner, Windows only" begin
    gh = Dict("GITHUB_ACTIONS" => "true")
    plain = Dict{String,String}()
    for system in (:windows, :linux, :macos, :other), env in (gh, plain),
        flag in (false, true), sandbox in (false, true)

        got = C.use_runner(system; flag, installer = "x.exe", env, sandbox)
        if system === :windows
            @test got == (flag || (env === gh && !sandbox))
        else
            @test !got   # the runner is the Windows clean room only
        end
    end
    @test !C.use_runner(:windows; flag = true, installer = "x.run")
    @test C.use_runner(:windows; flag = false, installer = "x.exe", env = gh)
    @test !C.use_runner(:windows; flag = false, installer = "x.exe", env = gh,
        sandbox = true)
end

@testset "the plan: the runner replaces the Sandbox on Windows only" begin
    runs = C.plan(:windows, :x86_64; installer = "x.exe", runner = true)
    @test [(r.target, r.kind, r.skip) for r in runs] == [("runner", :runner, "")]
    arm = C.plan(:windows, :aarch64; installer = "x.exe", runner = true)
    @test only(arm).kind === :runner && occursin("x86-64", only(arm).skip)
    off = C.plan(:windows, :x86_64; installer = "x.exe", runner = false, sandbox = true)
    @test only(off).kind === :sandbox
    for system in (:linux, :macos)
        @test C.plan(system, :x86_64; installer = "x.run", runner = true) ==
              C.plan(system, :x86_64; installer = "x.run")
    end
end

@testset "the runner script: the silent run, and the /KEEP run" begin
    silent = C.runner_script("C:\\t\\a\\i.exe", "C:\\t\\a\\install", "C:\\t\\a\\result";
        keep = false, workload = "C:\\w", project = "SASDMJ9")
    @test occursin("\"C:\\t\\a\\i.exe\" /S /D=C:\\t\\a\\install", silent)
    @test occursin("SELFDELETE 0", silent) && occursin("TUI %errorlevel%", silent)
    @test occursin("FIT %errorlevel%", silent) && occursin("EXIT %errorlevel%", silent)
    keep = C.runner_script("C:\\t\\k\\i.exe", "C:\\t\\k\\install", "C:\\t\\k\\result";
        keep = true)
    @test occursin("/S /KEEP /D=C:\\t\\k\\install", keep)
    @test occursin("KEPT 0", keep) && !occursin("SELFDELETE", keep)
    @test !occursin("FIT", keep) && !occursin("powershell", keep)
end

@testset "the runner results: the /KEEP result and the silent result" begin
    @test C.keep_result("INSTALL 0\nKEPT 0\nEXIT 0\n")[1]
    @test !C.keep_result("INSTALL 0\nKEPT 1\nEXIT 0\n")[1]
    @test !C.keep_result("INSTALL 3\nKEPT 0\nEXIT 0\n")[1]
    @test !C.keep_result("INSTALL 0\nKEPT 0\n")[1]   # no EXIT line
    good = "INSTALL 0\nSELFDELETE 0\nVERSION 0\nTUI 0\nEXIT 0\n"
    @test C.sandbox_result(good; fit = false)[1]
    @test !C.sandbox_result(replace(good, "SELFDELETE 0" => "SELFDELETE 1"); fit = false)[1]
end

@testset "container_ready: Docker answers, or its service is started once" begin
    @test C.container_ready(query = () -> "windows", start = () -> error("no start"))
    started = Ref(0)
    answers = Ref("")
    @test C.container_ready(query = () -> answers[],
        start = () -> (started[] += 1; answers[] = "windows"; true))
    @test started[] == 1
    @test !C.container_ready(query = () -> "linux", start = () -> true)
    @test !C.container_ready(query = () -> "", start = () -> false)
    @test C.docker_text(`/no/such/program`) == ""
end

@testset "run_runner: the container runs the steps, the workload at C:/workload" begin
    cache = mktempdir()
    installer = joinpath(cache, "baysol-0.6.0-windows-x64.exe")
    write(installer, "x")
    seen = Ref("")
    out = IOBuffer()
    exec =
        (script, home) -> begin
            seen[] = read(script, String)
            dir = dirname(script)
            write(joinpath(dir, "result", "result.txt"),
                occursin("/KEEP", seen[]) ? "INSTALL 0\nKEPT 0\nEXIT 0\n" :
                "INSTALL 0\nSELFDELETE 0\nVERSION 0\nTUI 0\nFIT 0\nEXIT 0\n")
        end
    C.run_runner(installer, cache; io = out, exec, location = () -> nothing,
        container = true, workload = "D:\\w", project = "P")
    @test occursin("run in a new container", String(take!(out)))
    @test occursin(joinpath(C.CONTAINER_WORKLOAD, "P"), seen[]) || occursin("KEEP", seen[])
    rm(cache; recursive = true, force = true)
end

@testset "run_runner: the two installs, checked and removed (injected runs)" begin
    installer = tempname() * ".exe"
    write(installer, "installer")
    cache = mktempdir()
    # fake runs: the silent one writes a good result, the /KEEP one a good result too
    good =
        (script, home) -> begin
            dir = dirname(script)
            mkpath(joinpath(dir, "result"))
            text =
                occursin("/KEEP", read(script, String)) ?
                "INSTALL 0\nKEPT 0\nEXIT 0\n" :
                "INSTALL 0\nSELFDELETE 0\nVERSION 0\nTUI 0\nEXIT 0\n"
            write(joinpath(dir, "result", "result.txt"), text)
        end
    out = IOBuffer()
    @test C.run_runner(
        installer,
        cache;
        io = out,
        exec = good,
        location = () -> nothing,
        container = false,
    )
    text = String(take!(out))
    @test occursin("ok      runner: silent", text) && occursin("ok      runner: keep", text)
    @test !isdir(joinpath(cache, "runner"))   # every scratch folder is removed
    # a silent install whose file was not deleted fails the run
    bad =
        (script, home) -> begin
            dir = dirname(script)
            mkpath(joinpath(dir, "result"))
            write(joinpath(dir, "result", "result.txt"),
                occursin("/KEEP", read(script, String)) ?
                "INSTALL 0\nKEPT 0\nEXIT 0\n" :
                "INSTALL 0\nSELFDELETE 1\nVERSION 0\nTUI 0\nEXIT 0\n")
        end
    @test !C.run_runner(installer, cache; io = IOBuffer(), exec = bad,
        location = () -> nothing, container = false)
    # another install's uninstall entry: refused before anything is written or run
    ran = Ref(false)
    other = (script, home) -> (ran[] = true)
    refuse = IOBuffer()
    @test !C.run_runner(installer, cache; io = refuse, exec = other,
        location = () -> joinpath(cache, "elsewhere"), container = false)
    @test !ran[] && occursin("would overwrite it", String(take!(refuse)))
    rm(installer; force = true)
end

@testset "fresh_script really runs a batch file as the fresh user (Windows)" begin
    if Platform.iswindows()
        mktempdir() do d
            bat = joinpath(d, "t.cmd")
            write(bat, "@echo off\r\nexit /b 7\r\n")
            p = C.fresh_script(bat, joinpath(d, "home"))
            @test p.exitcode == 7   # the exit code of the script comes back
        end
    else
        Helpers.skipped("fresh_script", "it runs a Windows batch file")
    end
end

@testset "remove_install removes a folder with the installer's tooltip attributes" begin
    if Platform.iswindows()
        mktempdir() do d
            install = joinpath(d, "install")
            mkpath(joinpath(install, "baysol"))
            ini = joinpath(install, "baysol", "desktop.ini")
            write(ini, "[.ShellClassInfo]\r\n")
            Base.run(`attrib +r +s +h $ini`)
            Base.run(`attrib +r +s $(joinpath(install, "baysol"))`)
            C.remove_install(install)
            @test !ispath(install)
        end
    else
        Helpers.skipped("remove_install", "it clears Windows file attributes")
    end
end

@testset "bysl cleanroom --runner: the option needs the Windows host and an .exe" begin
    if Platform.iswindows()
        status, out = run_tool("cleanroom", "--dry-run", "--runner", "--installer", "x.exe")
        @test status == 0 && says(out, "== runner: install, fit and remove")
    else
        status, out =
            run_tool("cleanroom", "--dry-run", "--runner", "--installer", "x.exe")
        @test status == 2 && says(out, "--runner is the Windows clean room")
    end
    status, out = run_tool("cleanroom", "--runner", "--installer", "x.run")
    @test status == 2
end

@testset "the build preflight names the runner on a GitHub runner" begin
    rows =
        Dev.PkgTool.cleanroom_checks(:windows, :x86_64; on_runner = true, cache_ok = true)
    @test [r[2] for r in rows] == ["clean-room runner", "clean-room cache writable"]
    @test all(r -> r[1], rows)
    rows =
        Dev.PkgTool.cleanroom_checks(:windows, :x86_64; on_runner = false, cache_ok = true)
    @test "Windows Sandbox" in [r[2] for r in rows]
end

# `sh` and the tools it calls are those of Git for Windows (or MSYS2) on Windows
sh_script(script) = addenv(`$(need_tool("sh")) -c $script`, "PATH" => tools_path())

@testset "the install step tries again when the package repository gives an error" begin
    mktempdir() do dir
        counter = joinpath(dir, "count")
        # a command that fails twice and then works (the repository came back)
        flaky =
            "n=\$(cat $(Platform.posix_path(counter)) 2>/dev/null || echo 0); " *
            "n=\$((n + 1)); echo \$n > $(Platform.posix_path(counter)); [ \$n -ge 3 ]"
        script = C.retry_script(flaky; attempts = 3, pause = 0)
        out = IOBuffer()
        proc = run(pipeline(ignorestatus(sh_script(script)); stdout = out, stderr = out))
        @test proc.exitcode == 0
        @test count("RETRY", String(take!(out))) == 2
        # a repository that stays broken still fails the step, with its own status
        rm(counter)
        script = C.retry_script("false"; attempts = 3, pause = 0)
        out = IOBuffer()
        proc = run(pipeline(ignorestatus(sh_script(script)); stdout = out, stderr = out))
        @test proc.exitcode == 1
        @test count("RETRY", String(take!(out))) == 2
    end
    # the step of a package-manager target uses it
    steps = C.scenario(C.target_named("opensuse-tumbleweed"); installer = guest_installer)
    @test occursin("RETRY", stepnamed(steps, "(b) install").script)
end
