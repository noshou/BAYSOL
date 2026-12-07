# SPDX-License-Identifier: LGPL-3.0-or-later

# The routes of the dependency check come from the package table of `Platform` and the
# package managers of the system: the preferred one first, the fallbacks after it; an
# administrator's command is shown and never run; with no manager the check offers one.
# Included by runtests.jl (it uses `placeEnv` and `Platform`).

@testset "package managers (wizard)" begin
    which(names...) = n -> n in names ? "/fake/bin/$n" : nothing
    fedora = "ID=fedora\n"
    release(id, like = "") = "ID=$id\n" * (isempty(like) ? "" : "ID_LIKE=\"$like\"\n")
    items = defaultItems()
    byId(id) = only(i for i in items if i.id == id)
    sixel, latex, pkgmgr = byId("sixel"), byId("latex"), byId("pkgmgr")
    root = Platform.uid() == 0
    sudo = root ? "" : "sudo "
    firsts(item, os, w; kw...) = [
        (r.manager, r.args, r.admin) for r in SetupWizard.routesFor(item, os, w; kw...)]

    @testset "the route of each Linux manager" begin
        for (id, like, program, cmd, adm) in (
            ("debian", "", "apt-get", ["install", "-y", "foot"], true),
            ("ubuntu", "debian", "apt-get", ["install", "-y", "foot"], true),
            ("fedora", "", "dnf", ["install", "-y", "foot"], true),
            ("arch", "", "pacman", ["-S", "--needed", "--noconfirm", "foot"], true),
            ("manjaro", "arch", "pacman", ["-S", "--needed", "--noconfirm", "foot"], true),
            ("opensuse-leap", "opensuse suse", "zypper",
                ["--non-interactive", "install", "foot"], true),
            ("alpine", "", "apk", ["add", "foot"], true),
            ("void", "", "xbps-install", ["-Sy", "foot"], true),
            ("gentoo", "", "emerge", ["--ask=n", "--noreplace", "gui-terms/foot"], true),
            ("guix", "", "guix", ["install", "foot"], false),
            ("nixos", "", "nix", ["profile", "install", "nixpkgs#foot"], false),
        )
            w = which(program)
            routes = SetupWizard.routesFor(sixel, :linux, w; preferred = nothing,
                osrelease = release(id, like))
            @test !isempty(routes)
            r = first(routes)
            @test r.manager == program && r.args == cmd && r.admin == (adm && !root)
            text = SetupWizard.routeText(r)
            @test text == (adm ? sudo : "") * join([program; cmd], " ")
            # the other managers' programs are not offered: Fedora never gets pacman
            others = which("dnf", "pacman", "apt-get", "zypper", "apk", "xbps-install",
                "emerge", "guix", "nix", program)
            mine = only(m for (m, p) in Platform.MANAGER_PROGRAMS if p == program)
            progs = Set(
                r.manager for r in SetupWizard.routesFor(sixel, :linux, others;
                    preferred = nothing, osrelease = release(id, like), owns = ==(mine))
            )
            @test progs == Set([program])
        end
        # the latex route has the names of the table
        r = first(
            SetupWizard.routesFor(latex, :linux, which("pacman"); preferred = nothing,
                osrelease = release("arch")),
        )
        @test "texlive-luatex" in r.args && "texlive-latexextra" in r.args &&
              "texlive-pictures" in r.args && "texlive-latexrecommended" in r.args
        # an unknown distribution with no manager: no route
        @test isempty(
            SetupWizard.routesFor(sixel, :linux, which(); preferred = nothing,
                osrelease = ""),
        )
        # RHEL-likes have no foot and no wezterm in dnf
        rocky = release("rocky", "rhel centos fedora")
        @test isempty(
            SetupWizard.routesFor(sixel, :linux, which("dnf");
                preferred = nothing,
                osrelease = rocky),
        )
    end

    @testset "fallbacks: flatpak after the native manager, an administrator never run" begin
        # native (nix, no administrator) fails, then flatpak runs; every attempt is shown
        w = which("nix", "flatpak")
        routes = SetupWizard.routesFor(sixel, :linux, w; preferred = nothing,
            osrelease = release("nixos"))
        @test [r.manager for r in routes] == ["nix", "nix", "flatpak", "flatpak"]
        ran = Cmd[]
        results = [false, false, true]
        runner = c -> (push!(ran, c); popfirst!(results))
        io = IOBuffer()
        a = offerInstall(io, sixel, :linux; which = w, runner, ask = (p, c) -> 1,
            preferred = nothing, osrelease = release("nixos"))
        text = String(take!(io))
        @test a == "yes" && length(ran) == 3
        @test ran[1].exec[1] == "/fake/bin/nix" && ran[3].exec[1] == "/fake/bin/flatpak"
        @test occursin("Failed:", text) && occursin("Trying:", text) &&
              occursin("If it fails:", text)
        # all fail: later, nothing repeated
        ran = Cmd[]
        a = offerInstall(IOBuffer(), sixel, :linux; which = w,
            runner = c ->
                (push!(ran, c); false), ask = (p, c) -> 1, preferred = nothing,
            osrelease = release("nixos"))
        @test a == "later" && length(ran) == 4 && length(unique(ran)) == 4
        # the native manager needs an administrator: the command is shown, no question,
        # no fallback runs
        if !root
            ran = Cmd[]
            io = IOBuffer()
            a = offerInstall(io, sixel, :linux; which = which("apt-get", "flatpak"),
                runner = c -> (push!(ran, c); true),
                ask = (p, c) -> (@test false; 1), preferred = nothing,
                osrelease = release("debian"))
            @test a == "later" && isempty(ran)
            @test occursin("sudo apt-get install -y foot", String(take!(io)))
        end
        # macOS: brew fails, the port needs sudo: skipped and shown
        w = which("brew", "port")
        ran = Cmd[]
        io = IOBuffer()
        a = offerInstall(io, sixel, :macos; which = w, runner = c -> (push!(ran, c); false),
            ask = (p, c) -> 1, preferred = nothing)
        text = String(take!(io))
        @test a == "later" && length(ran) == 2  # iterm2 then wezterm, both casks of brew
        @test all(c -> c.exec[1] == "/fake/bin/brew", ran)
        @test occursin("Skipped, run it yourself", text)
        @test occursin("port -N install iTerm2", text)
    end

    @testset "the preferred manager first (macOS and Windows)" begin
        w = which("brew", "port")
        @test first(first(firsts(sixel, :macos, w; preferred = nothing))) == "brew"
        @test first(first(firsts(sixel, :macos, w; preferred = :port))) == "port"
        r = first(SetupWizard.routesFor(sixel, :macos, w; preferred = :port))
        @test r.args == ["-N", "install", "iTerm2"] && r.admin
        # only port installed: it is the route
        port = which("port")
        @test first(first(firsts(sixel, :macos, port; preferred = nothing))) == "port"
        # the preference is not installed or not a manager: ignored
        brew = which("brew")
        @test first(first(firsts(sixel, :macos, brew; preferred = :port))) == "brew"
        @test first(first(firsts(sixel, :macos, w; preferred = :nonsense))) == "brew"
        w = which("winget", "choco", "scoop")
        @test first(first(firsts(sixel, :windows, w; preferred = nothing))) == "winget"
        r = first(SetupWizard.routesFor(sixel, :windows, w; preferred = :choco))
        @test r.manager == "choco" && r.admin &&
              SetupWizard.routeText(r) == "choco install -y microsoft-windows-terminal"
        # scoop's extras bucket needs a command first: no single route for it
        @test isempty(firsts(sixel, :windows, which("scoop"); preferred = nothing))
        git = DepItem("git", "git", :optional, [:windows], "why", false, Route[],
            Pair{Symbol,String}[], Dict(:windows => ["git"]))
        @test first(first(firsts(git, :windows, which("scoop"); preferred = nothing))) ==
              "scoop"
    end

    @testset "the preference is asked when several managers are installed" begin
        d = mktempdir()
        e = placeEnv(d)
        file = installFile(; env = e, home = d)
        writeInstall(
            file,
            Install(; home = joinpath(d, "h"),
                structureCache = joinpath(d, "s")),
        )
        asked = String[]
        ask(pick) = (p, c) -> (push!(asked, p); pick)
        w = which("winget", "choco", "scoop")
        io = IOBuffer()
        @test SetupWizard._askManager(io, :windows, w, ask(1), nothing, e, d) == :choco
        @test length(asked) == 1 && occursin("choco rather than winget", asked[1])
        @test readInstall(file).packageManager == "choco"
        @test SetupWizard.preferredManager(; env = e, home = d) == :choco
        # No to every question keeps the default and remembers it
        d2 = mktempdir()
        e2 = placeEnv(d2)
        file2 = installFile(; env = e2, home = d2)
        writeInstall(
            file2,
            Install(; home = joinpath(d2, "h"),
                structureCache = joinpath(d2, "s")),
        )
        empty!(asked)
        @test SetupWizard._askManager(io, :windows, w, ask(2), nothing, e2, d2) == :winget
        @test length(asked) == 2 && readInstall(file2).packageManager == "winget"
        # one manager only, or a preference already given: no question
        empty!(asked)
        winget = which("winget")
        @test SetupWizard._askManager(io, :windows, winget, ask(1), nothing, e, d) ===
              nothing
        @test SetupWizard._askManager(io, :windows, w, ask(1), :scoop, e, d) == :scoop
        @test isempty(asked)
        # Linux: the distribution's manager, no question
        @test SetupWizard._askManager(io, :linux, which("dnf", "flatpak"), ask(1), nothing,
            e, d) === nothing && isempty(asked)
        # an unknown or an uninstalled preference: a note, then the default order
        io = IOBuffer()
        @test SetupWizard._askManager(io, :windows, which("winget"), ask(1), :nonsense, e,
            d) === nothing
        @test occursin("not a package manager of windows", String(take!(io)))
        io = IOBuffer()
        @test SetupWizard._askManager(io, :windows, which("winget"), ask(1), :choco, e,
            d) === nothing
        @test occursin("choco is not installed", String(take!(io)))
        # the file keeps the preference through the answers of the check
        saveDepAnswers(Dict("latex" => "no"); env = e, home = d)
        @test readInstall(file).packageManager == "choco"
        # round trip, and a file without the key reads as no preference
        i = Install(; home = "/h", structureCache = "/s", packageManager = "port")
        writeInstall(file, i)
        @test readInstall(file) == i && readInstall(file).packageManager == "port"
        @test occursin("\"packageManager\": \"port\"", read(file, String))
        writeInstall(file, Install(; home = "/h", structureCache = "/s"))
        @test readInstall(file).packageManager == "" &&
              !occursin("packageManager", read(file, String))
        # the environment variable is the fallback of the file
        @test SetupWizard.preferredManager(;
            env = merge(e,
                Dict("BAYSOL_PACKAGE_MANAGER" => "port")), home = d) == :port
    end

    @testset "no package manager: the offer of one" begin
        ran = Cmd[]
        runner = c -> (push!(ran, c); true)
        # macOS: Homebrew's official command, a question, the Yes runs it
        have = Set{String}()
        w = n -> n in have ? "/fake/bin/$n" : nothing
        @test !SetupWizard._detectManager(:macos, w).found
        io = IOBuffer()
        a = offerInstall(io, pkgmgr, :macos; which = w,
            runner = c -> (push!(ran, c); push!(have, "brew"); true), ask = (p, c) -> 1)
        text = String(take!(io))
        @test a == "yes" && ran == [SetupWizard.BREW_INSTALL]
        @test SetupWizard.BREW_INSTALL == Cmd(Platform.bootstrap(:macos).command)
        @test occursin("Command: /bin/bash", text) && occursin("Homebrew", text)
        # No: nothing runs; the menu cancelled: later
        empty!(ran)
        empty!(have)
        @test offerInstall(IOBuffer(), pkgmgr, :macos; which = w, runner,
            ask = (p, c) -> 2) == "no" && isempty(ran)
        @test offerInstall(IOBuffer(), pkgmgr, :macos; which = w, runner,
            ask = (p, c) -> 0) == "later" && isempty(ran)
        # the installer ran but Homebrew is still absent: later
        @test offerInstall(IOBuffer(), pkgmgr, :macos; which = w, runner,
            ask = (p, c) -> 1) == "later"
        # only port installed: a manager is there
        @test SetupWizard._detectManager(:macos, which("port")).found
        # Windows: winget is part of the system (text), Scoop's official line is offered
        empty!(ran)
        @test !SetupWizard._detectManager(:windows, which()).found
        io = IOBuffer()
        a = offerInstall(io, pkgmgr, :windows; which = which(), runner, ask = (p, c) -> 1)
        text = String(take!(io))
        @test a == "yes" && length(ran) == 1 && ran[1].exec[1] == "powershell" &&
              occursin("get.scoop.sh", ran[1].exec[end])
        @test occursin("App Installer", text)
        # only scoop installed, or only choco: a manager is there
        @test SetupWizard._detectManager(:windows, which("scoop")).found &&
              SetupWizard._detectManager(:windows, which("choco")).found
        # Linux: the manager comes with the distribution: the text, nothing to ask or run
        empty!(ran)
        io = IOBuffer()
        a = offerInstall(io, pkgmgr, :linux; which = which(), runner,
            ask = (p, c) -> (@test false; 1), preferred = nothing, osrelease = "")
        @test a == "later" && isempty(ran) &&
              occursin("snapd", String(take!(io)))
        # a Linux machine with only snap is not without a manager
        @test SetupWizard._detectManager(:linux, which("snap")).found
        # no manager on macOS or Windows: the other items show text, never a command
        for os in (:macos, :windows), item in (sixel, latex)
            @test isempty(SetupWizard.routesFor(item, os, which()))
            (os == :macos && item === sixel) && continue  # offers Homebrew first
            io = IOBuffer()
            a = offerInstall(io, item, os; which = which(), runner,
                ask = (p, c) -> (@test false; 1))
            text = String(take!(io))
            @test a == "later" && !occursin("Command:", text) &&
                  !occursin(r"brew install|winget install|choco install|scoop install",
                      text)
        end
        # only port on macOS, only choco on Windows: those commands alone
        @test unique(
            r.manager for r in SetupWizard.routesFor(sixel, :macos,
                which("port"))
        ) == ["port"]
        @test unique(
            r.manager for r in SetupWizard.routesFor(sixel, :windows,
                which("choco"))
        ) == ["choco"]
        # the answers are remembered like the other items
        d = mktempdir()
        e = placeEnv(d)
        writeInstall(installFile(; env = e, home = d),
            Install(; home = joinpath(d, "h"), structureCache = joinpath(d, "s")))
        empty!(ran)
        checkDependencies(IOBuffer(); env = e, home = d, os = :windows, which = which(),
            runner, dims = (30, 100), items = [pkgmgr],
            detect = (i, en, w, dm) -> SetupWizard.Detection(false, ""),
            ask = (p, c) -> 2)
        @test readDepAnswers(installFile(; env = e, home = d)) == Dict("pkgmgr" => "no")
    end
end
