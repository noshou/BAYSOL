# SPDX-License-Identifier: LGPL-3.0-or-later

# The operating-system module (platform/, the one place that detects the system): the
# predicates agree with each other, and the helpers give what their system uses.
include(joinpath(@__DIR__, "..", "testsetup.jl"))

using BAYSOL: Platform

@testset "Platform" begin
    @testset "detection" begin
        @test count((Platform.iswindows(), Platform.ismacos(), Platform.islinux())) <= 1
        @test Platform.isunix() == !Platform.iswindows()
        @test Platform.islinuxx64() == (Platform.islinux() && Platform.isx64())
        @test !(Platform.islinuxx64() && Platform.ismacosx64())
        # the named system-and-architecture switches
        # agree with their parts and exclude each other
        @test Platform.isarm64() == (Platform.arch() === :aarch64)
        @test Platform.iswindowsx64() == (Platform.iswindows() && Platform.isx64())
        @test Platform.islinuxarm64() == (Platform.islinux() && Platform.isarm64())
        @test Platform.ismacosarm64() == (Platform.ismacos() && Platform.isarm64())
        named = (
            Platform.iswindowsx64(),
            Platform.islinuxx64(),
            Platform.islinuxarm64(),
            Platform.ismacosx64(),
            Platform.ismacosarm64(),
        )
        @test count(named) <= 1
        @test !(Platform.isx64() && Platform.isarm64())
        @test Platform.os() in (:windows, :macos, :linux, :other)
        @test (Platform.os() === :windows) == Platform.iswindows()
        @test Platform.arch() isa Symbol
        @test occursin(string(Platform.arch()), Platform.describe()) ||
              !isempty(Platform.describe())
    end

    @testset "names and separators" begin
        @test Platform.exe("tool") == (Platform.iswindows() ? "tool.exe" : "tool")
        @test Platform.PATH_SEP == (Platform.iswindows() ? ';' : ':')
        @test '/' in Platform.DIR_SEPARATORS
        @test ('\\' in Platform.DIR_SEPARATORS) == Platform.iswindows()
        @test Platform.library_path_variable() in
              ("PATH", "DYLD_FALLBACK_LIBRARY_PATH", "LD_LIBRARY_PATH")
    end

    @testset "which" begin
        bindir = Sys.BINDIR
        withenv("PATH" => bindir * Platform.PATH_SEP * get(ENV, "PATH", "")) do
            found = Platform.which("julia")
            @test found !== nothing
            @test isabspath(found)
        end
        @test Platform.which("no-such-program-baysol-xyz") === nothing
    end

    @testset "folders" begin
        home = abspath("some-home")
        abs1 = abspath("abs-folder")
        env = Dict("LOCALAPPDATA" => abs1, "APPDATA" => abs1, "XDG_DATA_HOME" => abs1,
            "XDG_CACHE_HOME" => abs1, "XDG_CONFIG_HOME" => abs1, "SHELL" => abs1,
            "COMSPEC" => abs1, "XDG_RUNTIME_DIR" => abs1, "TMPDIR" => abs1)
        if Platform.ismacos()
            @test Platform.data_home(; env, home) ==
                  joinpath(home, "Library", "Application Support")
            @test Platform.cache_home(; env, home) == joinpath(home, "Library", "Caches")
        else
            @test Platform.data_home(; env, home) == abs1
            @test Platform.cache_home(; env, home) == abs1
            @test Platform.config_home(; env, home) == abs1
        end
        @test Platform.shell(; env) == abs1
        # a relative value counts as unset
        rel = Dict("XDG_DATA_HOME" => "rel", "LOCALAPPDATA" => "rel", "SHELL" => "sh",
            "COMSPEC" => "cmd")
        if !Platform.ismacos()
            @test Platform.data_home(; env = rel, home) ==
                  (
                Platform.iswindows() ? joinpath(home, "AppData", "Local") :
                joinpath(home, ".local", "share")
            )
        end
        @test Platform.shell(; env = rel) == (Platform.iswindows() ? "cmd.exe" : "/bin/sh")
        @test !isempty(Platform.user_id())
    end

    # The same table is pinned by tui/test/platform.test.ts (`cacheFolder` and friends):
    # change both together, or the two implementations have drifted.
    @testset "the caches folder, one default" begin
        slashes(p) = replace(p, "\\" => "/")
        cases = [
            (:windows, Dict{String,String}(), "/h/u/AppData/Local/baysol-cache"),
            (:windows, Dict("LOCALAPPDATA" => "/d/local"), "/d/local/baysol-cache"),
            (:windows, Dict("LOCALAPPDATA" => "rel"), "/h/u/AppData/Local/baysol-cache"),
            (:macos, Dict{String,String}(), "/h/u/Library/Caches/baysol"),
            (:linux, Dict{String,String}(), "/h/u/.cache/baysol"),
            (:linux, Dict("XDG_CACHE_HOME" => "/x/cache"), "/x/cache/baysol"),
            (:linux, Dict("XDG_CACHE_HOME" => "/x/data", "XDG_DATA_HOME" => "/x/data"),
                "/x/data/baysol-cache"),
        ]
        for (system, env, folder) in cases
            kw = (; env, home = "/h/u", system)
            @test slashes(Platform.cache_dir(; kw...)) == folder
            @test slashes(Platform.default_cache(; kw...)) == "$folder/_cache"
            @test slashes(Platform.default_structure_cache(; kw...)) ==
                  "$folder/_structures"
            @test slashes(Platform.structure_cache(; kw...)) == "$folder/_structures"
        end
        kw = (; home = "/h/u", system = :linux)
        @test Platform.structure_cache(; env = Dict("BAYSOL_CACHE" => "/b/c"), kw...) ==
              "/b/c"
        @test slashes(
            Platform.structure_cache(; env = Dict("BAYSOL_CACHE" => "rel"), kw...),
        ) ==
              "/h/u/.cache/baysol/_structures"
        @test slashes(
            Platform.default_cache(; env = Dict("BAYSOL_CACHE" => "/b/c"), kw...),
        ) ==
              "/h/u/.cache/baysol/_cache"
        @test Platform.within("/a/b", "/a") && Platform.within("/a", "/a")
        @test !Platform.within("/ab", "/a")
    end

    # The same names are pinned by tui/test/platform.test.ts (`tmpFolder`).
    @testset "the temporary root, one folder" begin
        slashes(p) = replace(p, "\\" => "/")
        @test slashes(Platform.tmp_dir(; base = "/t")) == "/t/baysol"
        @test slashes(Platform.tmp_process_dir(4242; base = "/t")) == "/t/baysol/4242"
        @test slashes(Platform.tmp_dir(; base = "/var/folders/x/T")) ==
              "/var/folders/x/T/baysol"
        @test Platform.tmp_dir() == joinpath(tempdir(), "baysol")
        @test basename(Platform.tmp_process_dir()) == string(getpid())
    end

    @testset "which and find_tool" begin
        dir = mktempdir()
        script(name, body = "") = (
            f = joinpath(dir, name);
            write(f, body);
            chmod(f, 0o755);
            f
        )
        # Windows: the `.cmd` beside an extensionless shell script is the one found
        # (the script cannot be started; this is `npm` and `npm.cmd`)
        if Platform.iswindows()
            script(
                "npmx",
                "#!/bin/sh
",
            )
            cmd = script(
                "npmx.cmd",
                "@exit /b 0
",
            )
            withenv("PATH" => dir) do
                @test Platform.which("npmx") == cmd
                @test Platform.which("NPMX") == cmd
                @test Platform.which("npmx.cmd") == cmd
            end
        end
        # find_tool: the PATH first, then the folders installers use
        tool = script(
            Platform.exe("baysol-fake-tool"),
            "#!/bin/sh
exit 0
",
        )
        withenv("PATH" => "") do
            @test Platform.which("baysol-fake-tool") === nothing
            @test Platform.find_tool("baysol-fake-tool"; dirs = String[]) === nothing
            @test Platform.find_tool("baysol-fake-tool"; dirs = [dir]) == tool
            @test Platform.find_tool("nope-1", "baysol-fake-tool"; dirs = [dir]) == tool
        end
        withenv("PATH" => dir) do
            other = mktempdir()
            write(joinpath(other, Platform.exe("baysol-fake-tool")), "")
            @test Platform.find_tool("baysol-fake-tool"; dirs = [other]) ==
                  Platform.which("baysol-fake-tool")
        end
        @test all(isdir, Platform.tool_dirs())
        Platform.iswindows() || Platform.ismacos() || @test isempty(Platform.tool_dirs())
    end
end

@testset "free_memory: between the free pages and the total" begin
    free = Platform.free_memory()
    @test free isa Int && 0 < free <= Sys.total_memory()
    # macOS: the kernel answers, with more than the empty pages (a quarter less for drift)
    Platform.ismacos() && @test Platform._mac_available_memory() > 0.75 * Sys.free_memory()
    @test (Platform._mac_available_memory() === nothing) == !Platform.ismacos()
end

@testset "macOS free memory: kernel page size, canned vm_stat text" begin
    vmStat(pageSize) = """
        Mach Virtual Memory Statistics: (page size of $pageSize bytes)
        Pages free:                               1000.
        Pages active:                             5000.
        Pages inactive:                           3000.
        Pages speculative:                         200.
        Pages throttled:                             0.
        Pages wired down:                         2000.
        File-backed pages:                        2200.
        Anonymous pages:                          6000.
        """
    GiB = 1024^3
    # free 1000 + speculative 200, inactive capped at file-backed 2200 - 200 = 2000
    pages = 1200 + 2000
    for pageSize in (4096, 16384)
        @test Platform._parse_vm_stat(vmStat(pageSize)) == pages * pageSize
    end
    # the same counts under Rosetta 2 read with getpagesize() would be four times too low
    @test Platform._parse_vm_stat(vmStat(16384)) ==
          4 * Platform._parse_vm_stat(vmStat(4096))
    # never more than the machine has
    @test Platform._parse_vm_stat(vmStat(16384); total = 10_000) == 10_000
    @test Platform._parse_vm_stat("page size of 4096 bytes\nPages free: 1.\n") === nothing
    @test Platform._parse_vm_stat("nothing useful") === nothing
    @test Platform._mac_available_bytes(10, 100, 5, 40, 16384) == (10 + 35) * 16384
    @test Platform._mac_available_bytes(10, 100, 50, 40, 4096) == 10 * 4096
    @test Platform._mac_available_bytes(10, 100, 5, 40, 4096; total = 4096) == 4096
    @test Platform._mac_implausibly_low(GiB ÷ 4, 16 * GiB)
    @test !Platform._mac_implausibly_low(8 * GiB, 16 * GiB)
    @test !Platform.isrosetta() || Platform.ismacosx64()
end

@testset "utc_offset: the zone's offset as a number, on every system" begin
    t = 1.7e9
    off = Platform.utc_offset(t)
    @test off isa Int && abs(off) <= 14 * 3600 && off % 60 == 0
    text = Platform.utc_offset_text(t)
    @test occursin(r"^[+-]\d{4}$", text)
    @test (text[1] == '-') == (off < 0)
    @test parse(Int, text[2:3]) * 3600 + parse(Int, text[4:5]) * 60 == abs(off)
    # two instants a half year apart can differ by the daylight-saving hour, no more
    @test abs(Platform.utc_offset(t) - Platform.utc_offset(t + 182 * 86400)) <= 3600
    # the stamp the logs use ends with that offset, never with a zone name
    @test occursin(r"[+-]\d{4}$", BAYSOL.Pipeline._logStamp())
end

# The package managers: detection from a fake `which` and a fake package database, so
# every system is tested on any machine. No distribution name is read.
@testset "package managers" begin
    fake(names...) = n -> n in names ? "/fake/bin/$n" : nothing
    release(id, like = "") =
        "NAME=\"x\"\nID=$id\n" * (isempty(like) ? "" : "ID_LIKE=\"$like\"\n")
    managers(mine, programs...; kw...) = Platform.package_managers(
        :linux; which = fake(programs...), owns = ==(mine), kw...)
    pm(mine, programs...) = Platform.package_manager(
        :linux; which = fake(programs...), owns = ==(mine))

    @testset "the native manager is the one the system has" begin
        for m in (:apt, :dnf, :pacman, :zypper, :apk, :xbps, :emerge, :guix, :nix, :brew)
            @test pm(:none, Platform.MANAGER_PROGRAMS[m]) == m
        end
        @test pm(:none, "dnf", "yum") == :dnf && pm(:none, "yum") == :yum
        # several: the one whose database installed the shell
        @test pm(:dnf, "dnf", "apt-get", "pacman") == :dnf
        @test pm(:pacman, "dnf", "apt-get", "pacman") == :pacman
        # none claims it: the order of the table, nix and brew last
        @test pm(:none, "nix", "apt-get") == :apt && pm(:none, "brew", "dnf") == :dnf
        @test pm(:none) == :unknown
    end

    @testset "which database owns the shell" begin
        which = n -> "/usr/bin/$n"
        asked = String[]
        # the database knows the file only without `/usr`, as on a merged system
        yes = cmd -> (push!(asked, join(cmd.exec, " ")); startswith(cmd.exec[end], "/bin/"))
        @test Platform.owns_shell(:apt; which, run = yes)
        @test length(asked) == 2 && all(startswith("dpkg -S "), asked)
        @test !Platform.owns_shell(:nix; which, run = yes)    # no database to ask
        @test !Platform.owns_shell(:apt; which = _ -> nothing, run = yes)
    end

    @testset "Linux: the native manager, then flatpak and snap, never another native" begin
        @test managers(:dnf, "dnf", "pacman", "apt-get", "nix") == [:dnf]
        @test managers(:dnf, "dnf", "snap", "flatpak") == [:dnf, :flatpak, :snap]
        @test managers(:dnf, "dnf", "snap") == [:dnf, :snap]
        @test managers(:dnf, "dnf", "snap", "flatpak"; preferred = :snap) ==
              [:dnf, :snap, :flatpak]
        @test managers(:dnf, "dnf", "flatpak"; preferred = :apt) == [:dnf, :flatpak]
        @test managers(:dnf, "dnf"; preferred = :flatpak) == [:dnf]
        @test managers("", "snap") == [:snap] && pm("", "snap") == :snap
        snap = Dict("BAYSOL_PACKAGE_MANAGER" => "snap")
        @test managers(:dnf, "dnf"; env = snap) == [:dnf]
        @test managers(:dnf, "dnf", "snap", "flatpak"; env = snap) ==
              [:dnf, :snap, :flatpak]
    end

    @testset "macOS and Windows: the preferred manager first" begin
        mac(programs...; kw...) =
            Platform.package_managers(:macos; which = fake(programs...), kw...)
        @test mac("brew", "port") == [:brew, :port] && mac("port") == [:port]
        @test mac("brew", "port"; preferred = :port) == [:port, :brew]
        @test mac("brew"; preferred = :port) == [:brew]  # not installed: ignored
        @test mac("brew", "port"; preferred = :nonsense) == [:brew, :port]
        @test mac() == Symbol[] &&
              Platform.package_manager(:macos; which = fake()) == :unknown
        @test Platform.package_manager(:macos; which = fake("port")) == :port
        win(programs...; kw...) =
            Platform.package_managers(:windows; which = fake(programs...), kw...)
        @test win("winget", "choco", "scoop") == [:winget, :choco, :scoop]
        @test win("winget", "choco", "scoop"; preferred = :choco) ==
              [:choco, :winget, :scoop]
        @test win("scoop") == [:scoop] && win() == Symbol[]
        @test win("winget", "scoop"; env = Dict("BAYSOL_PACKAGE_MANAGER" => "scoop")) ==
              [:scoop, :winget]
        @test Platform.package_manager(:other; which = fake("apt-get")) == :unknown
        note(system, p, programs...) =
            Platform.preference_note(system, p; which = fake(programs...))
        @test note(:windows, :choco, "winget", "choco") == ""
        @test note(:windows, nothing, "winget") == ""
        @test occursin("not installed", note(:windows, :choco, "winget"))
        @test occursin("not a package manager", note(:windows, :nonsense, "winget"))
    end

    @testset "admin prefix" begin
        @test Platform.admin_prefix(:linux; which = fake("sudo"), uid = 1000) == ["sudo"]
        @test Platform.admin_prefix(:linux; which = fake("doas"), uid = 1000) == ["doas"]
        @test Platform.admin_prefix(:linux; which = fake("sudo", "doas"), uid = 1000) ==
              ["sudo"]
        @test Platform.admin_prefix(:linux; which = fake(), uid = 1000) == ["sudo"]
        @test isempty(Platform.admin_prefix(:linux; which = fake("sudo"), uid = 0))
        @test isempty(Platform.admin_prefix(:windows; which = fake("sudo"), uid = nothing))
        @test Platform.needs_admin(:apt; uid = 1000) && !Platform.needs_admin(:apt; uid = 0)
        @test !Platform.needs_admin(:nix; uid = 1000) &&
              !Platform.needs_admin(:brew; uid = 1000)
        @test !Platform.needs_admin(:scoop; uid = nothing) &&
              !Platform.needs_admin(:guix; uid = 1000) &&
              !Platform.needs_admin(:flatpak; uid = 1000)
        @test Platform.needs_admin(:choco; uid = nothing) &&
              Platform.needs_admin(:port; uid = 1000) &&
              Platform.needs_admin(:snap; uid = 1000)
    end

    @testset "install commands" begin
        ic(tool, m; kw...) = Platform.install_command(tool, m; kw...)
        @test ic("xz", :apt) == ["apt-get", "install", "-y", "xz-utils"]
        @test ic("xz", :dnf) == ["dnf", "install", "-y", "xz"]
        @test ic("xz", :yum) == ["yum", "install", "-y", "xz"]
        @test ic("xz", :pacman) == ["pacman", "-S", "--needed", "--noconfirm", "xz"]
        @test ic("xz", :zypper) == ["zypper", "--non-interactive", "install", "xz"]
        @test ic("xz", :apk) == ["apk", "add", "xz"]
        @test ic("xz", :xbps) == ["xbps-install", "-Sy", "xz"]
        @test ic("xz", :nix) == ["nix", "profile", "install", "nixpkgs#xz"]
        @test ic("xz", :emerge) == ["emerge", "--ask=n", "--noreplace", "app-arch/xz-utils"]
        @test ic("xz", :guix) == ["guix", "install", "xz"]
        @test ic("xz", :brew) == ["brew", "install", "xz"]
        @test ic("xz", :port) == ["port", "-N", "install", "xz"]
        @test ic("gcc", :apt) == ["apt-get", "install", "-y", "build-essential"]
        @test ic("gcc", :dnf) == ["dnf", "install", "-y", "gcc", "make"]
        @test ic("gcc", :pacman)[end] == "base-devel"
        @test ic("gcc", :apk)[end] == "build-base"
        @test ic("gcc", :nix)[(end-1):end] == ["nixpkgs#gcc", "nixpkgs#gnumake"]
        @test ic("git", :winget)[1:4] == ["winget", "install", "--id", "Git.Git"]
        @test ic("git", :choco) == ["choco", "install", "-y", "git"]
        @test ic("git", :scoop) == ["scoop", "install", "git"]
        @test ic("wezterm", :flatpak) ==
              ["flatpak", "install", "--user", "-y", "--noninteractive", "flathub",
            "org.wezfurlong.wezterm"]
        @test ic("iterm2", :brew) == ["brew", "install", "--cask", "iterm2"]
        @test ic("applesauce", :brew) ==
              ["brew", "install", "Dr-Emann/homebrew-tap/applesauce"]
        @test ic("applesauce", :port) === nothing
        # no package: nothing, never a guess
        @test ic("foot", :snap) === nothing && ic("foot", :brew) === nothing
        # the names read from the package indexes (verified-package-names report)
        @test ic("7z", :apt)[end] == "7zip"
        @test ic("7z", :pacman)[end] == "7zip" && ic("7z", :winget)[4] == "7zip.7zip"
        @test ic("pdftocairo", :winget)[4] == "oschwartz10612.Poppler"
        @test ic("iterm2", :port)[end] == "iTerm2"
        @test ic("node", :dnf)[(end-1):end] == ["nodejs24", "nodejs24-npm"]
        @test ic("node", :pacman)[(end-1):end] == ["nodejs-lts-krypton", "npm"]
        @test ic("node", :nix)[end] == "nixpkgs#nodejs_24" && ic("node", :apt) === nothing
        @test ic("uv", :apt) === nothing && ic("makensis", :dnf) === nothing
        @test ic("makensis", :apt)[end] == "nsis"
        @test ic("pdftocairo", :zypper)[end] == "poppler-tools"
        @test ic("pdftocairo", :nix)[end] == "nixpkgs#poppler-utils"
        # RHEL-likes: no foot; EPEL for 7zip
        @test ic("foot", :dnf; rhel = true) === nothing && ic("foot", :dnf) !== nothing
        @test ic("foot", :yum; rhel = true) === nothing
        @test ic("git", :dnf; rhel = true) !== nothing
        @test occursin("EPEL 10", Platform.repo_note("7z", :dnf; rhel = true))
        @test isempty(Platform.repo_note("7z", :dnf))
        @test isempty(Platform.repo_note("git", :dnf; rhel = true))
        @test Platform.rhel_like("ID=rocky\nID_LIKE=\"rhel centos fedora\"\n")
        @test !Platform.rhel_like("ID=fedora\n") && !Platform.rhel_like("")
        # a Scoop bucket needs `scoop bucket add extras` first
        @test Platform.install_commands("wezterm", :scoop) ==
              [["scoop", "bucket", "add", "extras"], ["scoop", "install", "extras/wezterm"]]
        @test Platform.install_commands("git", :scoop) == [["scoop", "install", "git"]]
        @test isempty(Platform.install_commands("foot", :snap))
        @test ic("nonsense", :apt) === nothing && ic("xz", :unknown) === nothing
        @test Platform.package_names("xz", :unknown) === nothing
    end

    @testset "the table is consistent" begin
        known = Set(vcat(values(Platform.MANAGERS)...))
        @test allunique(Platform.package_tools())
        for tool in Platform.package_tools()
            row = Platform.PACKAGES[tool]
            @test !isempty(row) && all(m -> m in known, keys(row))
            @test all(names -> !isempty(names) && all(!isempty, names), values(row))
            @test all(m -> Platform.install_command(tool, m) !== nothing, keys(row))
        end
        @test all(
            m -> haskey(Platform.INSTALL_SHAPES, m) && haskey(Platform.MANAGER_PROGRAMS, m),
            known)
    end

    @testset "bootstrap" begin
        b = Platform.bootstrap(:macos)
        @test b.manager == :brew && !b.admin && b.command[1] == "/bin/bash" &&
              occursin("Homebrew/install", b.command[3])
        b = Platform.bootstrap(:windows)
        @test b.manager == :scoop && !b.admin && occursin("get.scoop.sh", b.command[end]) &&
              occursin("App Installer", b.text) && occursin("elevated", b.text)
        b = Platform.bootstrap(:linux)
        @test b.command === nothing && occursin("snapd", b.text) &&
              occursin("flatpak", b.text)
        @test Platform.bootstrap(:other).command === nothing
    end

    @testset "the .run header text" begin
        tools = ["tar", "xz", "tail"]
        text = Platform.sh_missing_tools(tools)
        # every table entry of the header's tools and every manager's command is there
        for m in Platform.SH_MANAGERS
            @test occursin(join(Platform.INSTALL_SHAPES[m][1], " "), text)
            for t in tools
                names = Platform.package_names(t, m)
                names === nothing && continue
                names = m == :nix ? "nixpkgs#" .* names : names
                @test occursin("$m:$t) pkgs=\"\$pkgs $(join(names, " "))\"", text)
            end
        end
        sh = Sys.which("sh")
        if sh !== nothing && !Sys.iswindows()
            # run it: PATH holds only the manager's program, so all three tools are missing
            # and the message names the command of that manager
            function message(programs...)
                dir = mktempdir()
                for p in (programs..., "sudo")
                    write(joinpath(dir, p), "#!/bin/sh\n")
                    chmod(joinpath(dir, p), 0o755)
                end
                script = Platform.sh_missing_tools(tools)
                err = IOBuffer()
                cmd = addenv(`$sh -c $script`, "PATH" => dir)
                ok = success(pipeline(ignorestatus(cmd); stderr = err, stdout = devnull))
                return ok, String(take!(err))
            end
            for (program, expected) in (
                ("apt-get", "sudo apt-get install -y tar xz-utils coreutils"),
                ("dnf", "sudo dnf install -y tar xz coreutils"),
                ("pacman", "sudo pacman -S --needed --noconfirm tar xz coreutils"),
                ("zypper", "sudo zypper --non-interactive install tar xz coreutils"),
                ("apk", "sudo apk add tar xz coreutils"),
                ("xbps-install", "sudo xbps-install -Sy tar xz coreutils"),
                ("emerge",
                    "sudo emerge --ask=n --noreplace app-arch/tar app-arch/xz-utils"),
                ("guix", "guix install tar xz coreutils"),
                ("nix",
                    "nix profile install nixpkgs#gnutar nixpkgs#xz nixpkgs#coreutils"),
            )
                ok, err = message(program)
                @test !ok
                @test occursin("missing: tar xz tail", err) && occursin(expected, err)
                @test !occursin("apt-get", err) || startswith(expected, "sudo apt-get")
            end
            # several managers: the one whose database installed the shell
            dir = mktempdir()
            for (name, body) in (("apt-get", ""), ("dpkg", "exit 1"), ("dnf", ""),
                ("rpm", "exit 0"), ("sudo", ""))
                write(joinpath(dir, name), "#!/bin/sh\n$body\n")
                chmod(joinpath(dir, name), 0o755)
            end
            err = IOBuffer()
            cmd = addenv(`$sh -c $(Platform.sh_missing_tools(tools))`, "PATH" => dir)
            run(pipeline(ignorestatus(cmd); stderr = err, stdout = devnull))
            @test occursin("sudo dnf install -y", String(take!(err)))
            # no manager at all: the names of the tools, no command
            ok, err = message()
            @test !ok && occursin("missing: tar xz tail", err) &&
                  occursin("install the packages that provide: tar xz tail", err)
            # nothing is missing: the text does nothing
            @test success(`$sh -c $(Platform.sh_missing_tools(["sh"]))`)
        end
    end

    @testset "the FUSE check of the squashfs .run header" begin
        # fuse3 is found by its helper, and its names are those read from Repology
        @test Platform.TOOL_PROGRAMS["fuse3"] == ["fusermount3"]
        for (m, names) in (:apt => ["fuse3"], :dnf => ["fuse3"], :pacman => ["fuse3"],
            :zypper => ["fuse3"], :apk => ["fuse3"], :xbps => ["fuse3"],
            :nix => ["fuse3"], :emerge => ["sys-fs/fuse"], :guix => ["fuse"])
            @test Platform.package_names("fuse3", m) == names
        end
        tools = ["tar", "tail", "fuse3"]
        plain = Platform.sh_missing_tools(tools)
        offered = Platform.sh_missing_tools(tools; offer = true)
        @test occursin(
            "fuse3) command -v fusermount3 >/dev/null 2>&1 && " *
            "have_lib 'libfuse3\\.so\\.[34]' ;;",
            plain,
        )
        withlib = Platform.sh_missing_tools(["libatomic"])
        @test occursin("libatomic) have_lib 'libatomic\\.so\\.1' ;;", withlib)
        @test occursin("have_lib() {", plain) && occursin("ldconfig -p", plain)
        for (m, names) in (:apt => ["libatomic1"], :dnf => ["libatomic"],
            :pacman => ["gcc-libs"], :zypper => ["libatomic1"], :apk => ["libatomic"])
            @test Platform.package_names("libatomic", m) == names
        end
        @test occursin("apt:fuse3) pkgs=\"\$pkgs fuse3\" ;;", plain)
        # the offer is only in the text that asks for it, and only for the root managers
        @test !occursin("Install them now", plain)
        @test occursin("Install them now with that command? [Y/n]", offered)
        @test occursin("apt|dnf|yum|pacman|zypper|apk|xbps)", offered)
        @test occursin("still missing:", offered)
        # the reason given to the user
        @test occursin("(the unpack needs tar tail fuse3)", plain)
        @test occursin("(a reason)", Platform.sh_missing_tools(tools; needs = "a reason"))
    end

    @testset "the install command per distribution (the squashfs .run header)" begin
        # each manager's program, install command and the package names of tar, tail
        # (coreutils) and fuse3, as the generated text has them; no distribution is named
        text = Platform.sh_missing_tools(["tar", "tail", "fuse3"]; offer = true)
        lines = split(text, '\n')
        for (m, head) in ((:apt, "apt-get install -y"), (:dnf, "dnf install -y"),
            (:pacman, "pacman -S --needed --noconfirm"),
            (:zypper, "zypper --non-interactive install"), (:apk, "apk add"))
            program = Platform.MANAGER_PROGRAMS[m]
            @test any(l -> startswith(l, "    for p in ") &&
                           occursin(" $program:$m", l), lines)
            @test occursin("$m) cmd=\"$head\"; admin=1; refresh=", text)
            @test occursin("$m:tail) pkgs=\"\$pkgs coreutils\" ;;", text)
            @test occursin("$m:tar) pkgs=\"\$pkgs tar\" ;;", text)
            @test occursin("$m:fuse3) pkgs=\"\$pkgs fuse3\" ;;", text)
        end
        @test !occursin("os-release", text) && !occursin("ID_LIKE", text)
    end

    @testset "the zsh text of the macOS installer" begin
        text = Platform.zsh_macos_managers(["applesauce", "iterm2"])
        url = "https://raw.githubusercontent.com/Homebrew/install/HEAD"
        @test occursin("pm_known=(brew port)", text)
        @test occursin("brew_url=\"$url\"", text)
        @test Platform.homebrew_scripts_url() == url
        # the commands of the table, the program as a variable, sudo for MacPorts only
        @test occursin("brew:iterm2) pm_cmd=(\"\$brew_bin\" install --cask iterm2)", text)
        @test occursin("port:iterm2) pm_cmd=(sudo \"\$port_bin\" -N install iTerm2)", text)
        @test occursin("brew:applesauce) pm_cmd=(\"\$brew_bin\" install Dr-Emann/", text)
        @test !occursin("port:applesauce", text)
        # the folders of each manager come from the table
        for m in Platform.MANAGERS[:macos], h in Platform.MACOS_MANAGER_HOMES[m]
            @test occursin(h, text)
        end
        @test Platform.zsh_word("a b") == "'a b'" && Platform.zsh_word("x-y") == "x-y"
    end
end

@testset "the minimum-version table" begin
    # one table, two groups: what a user's system must provide, and what the build uses
    @test keys(Platform.MIN_VERSIONS) == (:system, :build)
    system, build = Platform.MIN_VERSIONS.system, Platform.MIN_VERSIONS.build
    @test system.glibc isa VersionNumber && system.fuse isa Integer && system.fuse >= 3
    @test build.glibc isa VersionNumber
    # the build image is never newer than what a user's system must provide
    @test build.glibc <= system.glibc
end
