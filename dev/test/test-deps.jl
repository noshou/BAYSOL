# SPDX-License-Identifier: GPL-3.0-or-later

# Tests of `bysl deps`: which items apply on which system, the report and its exit status,
# the install command of each system, and the installer with a runner that never installs.

using Test
using Dev
using Dev: Platform
using .Main.Helpers

const D = Dev.Deps

# The managers of each system are fixed, so no test depends on this machine.
D.MANAGERS[:linux] = [:apt]
D.MANAGERS[:macos] = [:brew]
D.MANAGERS[:windows] = [:winget]

byname(name) = only(filter(i -> i.name == name, D.ITEMS))

# Detectors that say every item is present, except those in `absent`.
probes(; absent = String[]) =
    Dict(
        i.name => (() -> (!(i.name in absent), i.name in absent ? "not found" : "found"))
        for i in D.ITEMS
    )

function survey_text(os; absent = String[])
    rows = D.survey(os; probes = probes(; absent))
    io = IOBuffer()
    status = D.report(io, os, rows)
    return status, String(take!(io)), rows
end

# A TeX installation that is not real: `have` programs on the PATH, `kpse` files found,
# `fonts` found by luaotfload-tool.
TexSys(; have = String[], kpse = String[], fonts = String[]) =
    D.TexSystem(n -> n in have ? "/fake/$n" : nothing, f -> f in kpse, f -> f in fonts)

function with_tex(f, sys)
    old = D.TEX[]
    D.TEX[] = sys
    try
        return f()
    finally
        D.TEX[] = old
    end
end

const ALL_FILES = [r.file for r in D.TEX_PACKAGES]
const ALL_FONTS = [r.file for r in D.TEX_FONTS]
const FULL = TexSys(have = ["kpsewhich", "lualatex", "luaotfload-tool"], kpse = ALL_FILES,
    fonts = ALL_FONTS)

# probes that say every non-TeX item is present
non_tex() = Dict(
    i.name => (() -> (true, "x")) for i in D.ITEMS if !startswith(i.name, "tex-")
)

@testset "items are gated by system" begin
    states(os) = Dict(i.name => s for (i, s, _) in D.survey(os; probes = probes()))
    win, mac, lin = states(:windows), states(:macos), states(:linux)
    @test win["rdkit"] == :unavailable && win["ambertools"] == :unavailable
    @test mac["rdkit"] == :ok && lin["rdkit"] == :ok && lin["ambertools"] == :ok
    @test win["memory"] == :na && mac["memory"] == :na && lin["memory"] == :ok
    # the test shells and archivers apply to every system, PowerShell to Windows
    for n in ("bash", "zsh", "sh", "awk", "tar", "xz")
        @test win[n] == :ok && mac[n] == :ok && lin[n] == :ok
    end
    @test win["powershell"] == :ok && mac["powershell"] == :na &&
          lin["powershell"] == :na
    # makensis builds the Windows installer
    @test win["makensis"] == :ok && mac["makensis"] == :na && lin["makensis"] == :na
    # an item that cannot work is never missing, whatever its detector says
    s = D.survey(:windows; probes = probes(absent = ["rdkit", "ambertools"]))
    @test Dict(i.name => st for (i, st, _) in s)["rdkit"] == :unavailable
    reason = Dict(i.name => d for (i, _, d) in s)["rdkit"]
    @test says(reason, "unavailable on this OS", "pmv tools are skipped")
    # required or optional decides MISSING or missing
    s = D.survey(:linux; probes = probes(absent = ["git", "tex-engine", "llvm-strip"]))
    st = Dict(i.name => x for (i, x, _) in s)
    @test st["git"] == :missing && st["tex-engine"] == :optional &&
          st["llvm-strip"] == :missing
    @test byname("julia").required == false
    # bysl pkg downloads the pinned NSIS when none is found: makensis is optional
    @test byname("makensis").required == false
    @test all(
        n -> byname(n).required,
        ["git", "node", "npm-packages", "7z", "uv", "curl",
            "tar", "gcc", "cmake", "llvm-strip", "xz", "memory", "bash",
            "zsh", "sh", "awk", "powershell"],
    )
end

@testset "makensis detection" begin
    mktempdir() do d
        exe = joinpath(d, "makensis.exe")
        none = Dict{String,String}()
        nowhere(_) = nothing
        @test !D.detect_makensis(; env = none, which = nowhere, hints = [d])[1]
        touch(exe)
        @test D.detect_makensis(; env = none, which = nowhere, hints = [d]) == (true, exe)
        @test D.detect_makensis(;
            env = Dict("BAYSOL_MAKENSIS" => exe), which = nowhere, hints = String[],
        ) == (true, exe)
        @test D.detect_makensis(; env = none, which = _ -> "/p/makensis", hints = [d]) ==
              (true, "/p/makensis")
        ok, why = D.detect_makensis(;
            env = Dict("BAYSOL_MAKENSIS" => joinpath(d, "none")), which = nowhere,
            hints = [d])
        @test !ok && occursin("not a file", why)
    end
    _, text, _ = survey_text(:windows; absent = ["makensis"])
    @test says(text, "winget install --id NSIS.NSIS", "BAYSOL_MAKENSIS")
    _, text, _ = survey_text(:linux; absent = ["xz"])
    @test says(text, "sudo apt-get install -y xz-utils")
end

@testset "the shells, archivers and PowerShell of the tests" begin
    miss(os, n) = survey_text(os; absent = [n])
    # Windows: bash, sh, tar and xz come with Git for Windows; zsh has no winget package
    for n in ("bash", "sh", "awk", "tar", "xz")
        status, text, _ = miss(:windows, n)
        @test status == 1 && says(text, "MISSING", "Git for Windows")
    end
    status, text, _ = miss(:windows, "bash")
    @test says(text, "System32\\bash.exe is the WSL launcher")
    status, text, _ = miss(:windows, "zsh")
    @test status == 1 && says(text, "no winget package", "pacman -S zsh", "MSYS2", "WSL")
    @test !occursin("winget install --id zsh", text)
    # the install runs: winget for MSYS2 when it is absent, then pacman inside it
    absent = D.msys2_plan("zsh"; root = "R", present = _ -> false, winget = true)
    @test length(absent.commands) == 2 && absent.commands[1][1] == "winget" &&
          "MSYS2.MSYS2" in absent.commands[1] && !absent.admin
    @test absent.commands[2] == [joinpath("R", "usr", "bin", "bash.exe"), "-lc",
        "pacman -S --noconfirm --needed zsh"]
    there = D.msys2_plan("zsh"; root = "R", present = _ -> true, winget = false)
    @test length(there.commands) == 1 && there.commands[1][2] == "-lc"
    # no MSYS2 and no winget: no command, only the route text
    @test isempty(
        D.msys2_plan("zsh"; route = "r", root = "R", present = _ -> false,
            winget = false).commands,
    )
    status, text, _ = miss(:windows, "powershell")
    @test status == 1 && says(text, "ships with Windows", "powershell")
    # macOS: built in, as a route text (xz through Homebrew)
    for n in ("bash", "zsh", "sh", "awk")
        status, text, _ = miss(:macos, n)
        @test status == 1 && says(text, "part of macOS")
    end
    @test says(miss(:macos, "xz")[2], "brew install xz")
    # Linux: apt
    for (n, pkg) in (("bash", "bash"), ("zsh", "zsh"), ("awk", "gawk"), ("tar", "tar"))
        @test says(miss(:linux, n)[2], "sudo apt-get install -y $pkg")
    end
    @test says(miss(:linux, "sh")[2], "part of every Linux distribution")
    # PowerShell is not asked for outside Windows
    @test D.state(byname("powershell"), :linux)[1] == :na
    @test D.state(byname("powershell"), :macos)[1] == :na
    # the detectors: found tools say where, a missing one says where it looked
    ok, detail = D.detect_posix("sh"; system = :linux)
    @test ok == (Platform.which("sh") !== nothing)
    ok, detail = D.detect_posix("no-such-tool-baysol"; system = :windows)
    @test !ok && says(detail, "Git for Windows or MSYS2")
    # the test tools that this system lacks are named
    @test D.missing_test_tools(
        Platform.os();
        probes = Dict(
            n => () -> (true, "x") for n in D.TEST_TOOLS),
    ) == String[]
end

@testset "posix tool folders and paths of the platform module" begin
    mktempdir() do d
        git = joinpath(d, "Git", "cmd", "git.exe")
        mkpath(dirname(git))
        for sub in (("usr", "bin"), ("mingw64", "bin"))
            mkpath(joinpath(d, "Git", sub...))
        end
        dirs = Platform.posix_tool_dirs(:windows; env = Dict{String,String}(), git)
        @test joinpath(d, "Git", "usr", "bin") in dirs &&
              joinpath(d, "Git", "mingw64", "bin") in dirs
        @test !any(occursin("System32", x) for x in dirs)
        touch(joinpath(d, "Git", "mingw64", "bin", "xz.exe"))
        @test Platform.posix_tool("xz", :windows; dirs) ==
              joinpath(d, "Git", "mingw64", "bin", "xz.exe")
        @test Platform.posix_tool("no-such-tool-baysol", :windows; dirs) === nothing
    end
    @test isempty(Platform.posix_tool_dirs(:linux))
    @test isempty(Platform.posix_tool_dirs(:macos))
    @test Platform.posix_path("C:\\Users\\a b\\x", :windows) == "/c/Users/a b/x"
    @test Platform.posix_path("D:\\", :windows) == "/d/"
    @test Platform.posix_path("/tmp/x", :linux) == "/tmp/x"
    @test Platform.native_path("/c/Users/a", :windows) == "C:/Users/a"
    @test Platform.native_path("/c", :windows) == "C:/"
    @test Platform.native_path("/Volumes/BAYSOL", :windows) == "/Volumes/BAYSOL"
    @test Platform.native_path("/c/Users/a", :linux) == "/c/Users/a"
end

@testset "report and exit status" begin
    status, text, _ = survey_text(:linux)
    @test status == 0 && says(text, "bysl deps: linux", "ok  ", "julia", "git", "7z")
    @test !occursin("to install what is missing", text)

    status, text, _ = survey_text(:linux; absent = ["git", "tex-engine"])
    @test status == 1
    @test says(text, "MISSING", "missing", "to install what is missing", "git:",
        "sudo apt-get install -y git", "needs an administrator", "tex-engine:")

    # only an optional item missing: exit status 0
    status, text, _ = with_tex(TexSys()) do
        survey_text(:macos; absent = ["tex-engine"])
    end
    @test status == 0 && says(text, "brew install --cask basictex")

    # llvm-strip is required: without it the status is 1 and the install is offered
    status, text, _ = survey_text(:macos; absent = ["llvm-strip"])
    @test status == 1 && says(text, "MISSING", "brew install llvm")

    status, text, _ = survey_text(:windows; absent = ["git", "7z", "gcc", "tar"])
    @test status == 1
    @test says(
        text,
        "winget install --id Git.Git",
        "winget install --id 7zip.7zip",
        "the tools find it in C:\\Program Files\\7-Zip",
    )
    @test !occursin("sudo", text) && !occursin("brew", text)
    # the pytools stage builds oxpy and OAT with MinGW-w64 on Windows: gcc is required there
    @test occursin("gcc:", text) && says(text, "MinGW-w64", "pacman -S --needed")
    @test D.state(byname("gcc"), :windows; probe = () -> (false, "x"))[1] == :missing
    @test D.state(byname("cmake"), :windows; probe = () -> (false, "x"))[1] == :missing
    @test D.state(byname("cmake"), :linux; probe = () -> (false, "x"))[1] == :na
    @test D.state(byname("gcc"), :linux; probe = () -> (false, "x"))[1] == :missing
    # Windows never offers an install for RDKit or AmberTools
    status, text, _ = survey_text(:windows; absent = ["rdkit", "ambertools"])
    @test status == 0 && says(text, "unavailable", "the pmv tools are skipped")
    @test !occursin(r"rdkit:|ambertools:", text) && !occursin("conda", text)
    # a program that is installed but not on the PATH gets no second install
    rows = D.survey(
        :windows;
        probes = Dict(
            "7z" =>
                () -> (false, "installed at C:\\x\\7z.exe but not on the PATH"),
        ),
    )
    io = IOBuffer()
    D.report(io, :windows, rows)
    @test says(String(take!(io)), "add its folder to the PATH") &&
          !occursin("winget install --id 7zip.7zip", String(take!(io)))
end

@testset "install plans" begin
    for os in (:windows, :macos, :linux), item in D.ITEMS
        isempty(item.oses) || os in item.oses || continue
        plan = item.plan(os)
        @test all(c -> !isempty(c) && all(a -> a isa String, c), plan.commands)
        @test !plan.admin || any(c -> first(c) == "sudo", plan.commands)
        os == :linux || @test !any(c -> first(c) == "sudo", plan.commands)
    end
    @test byname("git").plan(:windows).commands[1][1:2] == ["winget", "install"]
    @test byname("git").plan(:macos).commands == [["brew", "install", "git"]]
    @test byname("git").plan(:linux).admin
    @test byname("npm-packages").plan(:linux).commands == [["npm", "ci"]]
    @test byname("npm-packages").plan(:windows).dir == Dev.Common.root()
    @test isempty(byname("node").plan(:linux).commands)
    @test occursin("nodejs.org", byname("node").plan(:linux).route)
    @test byname("memory").plan(:linux).route != ""
end

@testset "installer with a runner that does not install" begin
    ran = Vector{Vector{String}}()
    present = Ref(false)
    runner(cmd, dir) = (push!(ran, cmd); present[] = true; true)
    probe() = (present[], "x")
    ok_probe() = (true, "x")
    item(name; plan, required = true, kw...) =
        D.Item(name, "a thing", required, probe, plan; kw...)
    plan = _ -> D.Plan(; commands = [["tool", "install"], ["tool", "setup"]])
    io() = IOBuffer()

    # installs, runs the commands in order, checks again
    out = io()
    @test D.install!(out, item("a"; plan), :macos; runner, probe) == :installed
    @test ran == [["tool", "install"], ["tool", "setup"]]
    @test says(String(take!(out)), "\$ tool install", "installed")
    # already there: nothing runs
    empty!(ran)
    @test D.install!(io(), item("a"; plan), :macos; runner, probe = ok_probe) == :ok
    @test isempty(ran)
    # a failing command stops the item
    present[] = false
    @test D.install!(io(), item("a"; plan), :macos; runner = (c, d) -> false, probe) ==
          :failed
    # a command that ran but left the item absent
    @test D.install!(io(), item("a"; plan), :macos; runner = (c, d) -> true, probe) ==
          :failed
    # an administrator's command is shown, never run
    empty!(ran)
    sudo = _ -> D.Plan(; admin = true, commands = [["sudo", "apt-get", "install", "x"]])
    out = io()
    @test D.install!(out, item("a"; plan = sudo), :linux; runner, probe) == :admin
    @test isempty(ran) &&
          says(String(take!(out)), "run it yourself", "sudo apt-get install x")
    # a route without command
    route = _ -> D.Plan(; route = "do it by hand")
    out = io()
    @test D.install!(out, item("a"; plan = route), :linux; runner, probe) == :no_route
    @test isempty(ran) && says(String(take!(out)), "do it by hand")
    # an item for another system, and one that cannot work here, are never installed
    @test D.install!(io(), item("a"; plan, oses = [:linux]), :windows; runner, probe) == :na
    gone = item("a"; plan, unavailable = Dict(:windows => "never here"))
    @test D.install!(io(), gone, :windows; runner, probe) == :unavailable
    @test isempty(ran)
    # a program installed but not on the PATH is not installed again
    hint =
        D.Item("a", "x", true, () -> (false, "installed at C:\\x.exe but not on the PATH"),
            plan)
    @test D.install!(io(), hint, :windows; runner) == :no_route && isempty(ran)
end

@testset "--install and --yes choose the items" begin
    ran = Vector{Vector{String}}()
    runner(cmd, dir) = (push!(ran, cmd); true)
    p = probes(absent = ["git", "uv", "pdftocairo", "tex-engine", "gcc"])
    # --yes: the missing required ones that have a command; the optional one is left alone
    out = IOBuffer()
    status = D.run_install(out, :macos, String[], true; runner, probes = p)
    text = String(take!(out))
    @test ["brew", "install", "git"] in ran && ["brew", "install", "uv"] in ran
    @test ["xcode-select", "--install"] in ran
    @test !any(c -> "poppler" in c, ran)
    # the fake runner installs nothing, so the required items are still missing
    @test status == 1 && says(text, "the command ran but", "to install what is missing")
    # --install NAME: that one, optional or not
    empty!(ran)
    D.run_install(IOBuffer(), :macos, ["pdftocairo"], false; runner, probes = p)
    @test ran == [["brew", "install", "poppler"]]
    # a TeX install is never a command: only its route is printed
    empty!(ran)
    out = IOBuffer()
    with_tex(TexSys()) do
        D.run_install(out, :macos, ["tex-engine"], false; runner, probes = p)
    end
    @test isempty(ran) && says(String(take!(out)), "no command for this system")
    # a name that is not an item: a wrong command line
    @test_throws Dev.Common.ToolError D.run_install(IOBuffer(), :macos, ["nope"], false;
        runner, probes = p)
    # Linux with sudo: nothing runs
    empty!(ran)
    out = IOBuffer()
    D.run_install(out, :linux, String[], true; runner, probes = p)
    # only uv, which needs none
    @test !any(c -> first(c) == "sudo", ran) && length(ran) == 1
    @test says(String(take!(out)), "run it yourself")
    # Windows: RDKit is never installed, even when named
    empty!(ran)
    out = IOBuffer()
    D.run_install(
        out,
        :windows,
        ["rdkit"],
        false;
        runner,
        probes = probes(absent = ["rdkit"]),
    )
    @test isempty(ran) && says(String(take!(out)), "the pmv tools are skipped")
    # AmberTools is optional: absent it is never `missing`, `--yes` never installs it, and
    # only naming it installs it (Linux, where it can work)
    amber = only(i for i in D.ITEMS if i.name == "ambertools")
    @test !amber.required
    @test D.state(amber, :linux; probe = () -> (false, "absent"))[1] == :optional
    empty!(ran)
    D.run_install(IOBuffer(), :linux, String[], true; runner,
        probes = probes(absent = ["ambertools"]))
    @test !any(c -> any(occursin("amber", w) for w in c), ran)
    # named, it acts: the conda command when conda is there, else the route text
    empty!(ran)
    out = IOBuffer()
    D.run_install(out, :linux, ["ambertools"], false; runner,
        probes = probes(absent = ["ambertools"]))
    @test any(c -> "ambertools" in c, ran) || says(String(take!(out)), "amber26")
end

@testset "bysl deps command line" begin
    @test run_tool("deps", "--help")[1] == 0
    @test run_tool("deps", "--bogus")[1] == 2
    @test run_tool("deps", "extra")[1] == 2
    status, out = run_tool("deps", "--install", "no-such-item")
    @test status == 2 && says(out, "no item named no-such-item")
    # the real report of this machine: only detectors run, nothing is installed
    status, out = run_tool("deps")
    @test status in (0, 1) && says(out, "bysl deps: $(Platform.os())", "julia", "git", "7z")
    @test (status == 1) == occursin(r"^MISSING"m, out)
    @test occursin(string(VERSION), out)
    Platform.iswindows() && @test says(out, "unavailable", "the pmv tools are skipped")
end

@testset "TeX: the minimum for the plots" begin
    texstate(sys, os = :linux) = with_tex(sys) do
        Dict(i.name => (st, d) for (i, st, d) in D.survey(os; probes = non_tex()))
    end
    tex_items = ["tex-engine", "tex-packages", "tex-fonts"]
    # the list is the evidence-backed one
    @test ALL_FILES == ["standalone.cls", "tikz.sty", "pgfplots.sty",
        "tikzlibraryfillbetween.code.tex", "xcolor.sty", "fontspec.sty", "unicode-math.sty",
        "lualatex-math.sty"]
    @test ALL_FONTS == ["TeX Gyre PagellaX", "TeX Gyre Pagella Math"]

    # no TeX: every item optional, said so, and the exit status is not touched
    s = texstate(TexSys())
    for n in tex_items
        @test s[n] == (:optional, D.TEX_NOT_INSTALLED)
    end
    rows = with_tex(TexSys()) do
        D.survey(:linux; probes = non_tex())
    end
    @test D.report(IOBuffer(), :linux, rows) == 0
    @test all(!item.required for (item, _, _) in rows if startswith(item.name, "tex-"))

    # TeX with everything: ok
    s = texstate(FULL)
    @test all(n -> s[n][1] == :ok, tex_items)
    @test says(s["tex-engine"][2], "lualatex", "default")
    @test says(s["tex-packages"][2], "all 8 found", "pgfplots.sty")
    @test says(s["tex-fonts"][2], "TeX Gyre PagellaX", "found")

    # packages missing: incomplete and one ready-to-run line per package manager
    part = TexSys(have = ["kpsewhich", "lualatex", "luaotfload-tool"],
        kpse = setdiff(
            ALL_FILES,
            ["pgfplots.sty", "tikzlibraryfillbetween.code.tex",
                "unicode-math.sty"],
        ), fonts = ["TeX Gyre PagellaX"])
    s = texstate(part)
    @test s["tex-packages"][1] == :optional &&
          says(s["tex-packages"][2], "incomplete: missing pgfplots.sty", "unicode-math.sty")
    @test !occursin("tikz.sty", s["tex-packages"][2])
    @test says(s["tex-fonts"][2], "incomplete", "TeX Gyre Pagella Math")
    out = IOBuffer()
    status = with_tex(part) do
        D.report(out, :linux, D.survey(:linux; probes = non_tex()))
    end
    text = String(take!(out))
    @test status == 0
    @test says(text, "tlmgr install pgfplots unicode-math",
        "sudo apt-get install -y texlive-pictures texlive-latex-recommended",
        "tlmgr install tex-gyre-math", "luaotfload-tool --update")
    @test !occursin("tlmgr install standalone", text)
    # macOS and Windows: tlmgr (sudo on macOS), no apt
    mac = with_tex(part) do
        D.tex_plan(:packages)(:macos).route
    end
    @test mac == "sudo tlmgr install pgfplots unicode-math"
    win = with_tex(part) do
        D.tex_plan(:packages)(:windows).route
    end
    @test startswith(win, "tlmgr install pgfplots unicode-math") && !occursin("sudo", win)

    # engine: only pdflatex is incomplete; xelatex alone is enough
    s = texstate(TexSys(have = ["kpsewhich", "pdflatex"], kpse = ALL_FILES))
    @test s["tex-engine"][1] == :optional &&
          says(
        s["tex-engine"][2],
        "incomplete",
        "pdflatex only compiles with font = nothing",
    )
    s = texstate(TexSys(have = ["kpsewhich", "xelatex"], kpse = ALL_FILES))
    @test s["tex-engine"][1] == :ok && says(s["tex-engine"][2], "xelatex")
    # no luaotfload-tool: the fonts cannot be checked
    s = texstate(TexSys(have = ["kpsewhich", "lualatex"], kpse = ALL_FILES))
    @test s["tex-fonts"][1] == :optional && says(s["tex-fonts"][2], "cannot be checked")

    # the minimal install from nothing, per system (text, never a command)
    route(os) = with_tex(TexSys()) do
        D.tex_plan(:engine)(os)
    end
    lin = route(:linux)
    @test isempty(lin.commands) && !lin.admin
    @test says(lin.route, "sudo apt-get install -y texlive-latex-base texlive-luatex",
        "texlive-latex-extra", "texlive-pictures", "texlive-fonts-extra",
        "fonts-texgyre-math",
        "tlmgr install luatex luaotfload standalone pgf")
    mac = route(:macos)
    @test isempty(mac.commands) &&
          says(mac.route, "brew install --cask basictex", "sudo tlmgr install",
        "MacTeX is much bigger")
    win = route(:windows)
    @test isempty(win.commands) &&
          says(win.route, "install-tl-windows.exe", "scheme-basic", "MiKTeX",
        "on the fly", "large")
    @test !occursin("apt", win.route) && !occursin("brew", win.route)
    # the other tex items point to the engine's route when TeX is absent
    @test with_tex(TexSys()) do
        D.tex_plan(:fonts)(:linux).route
    end == "see the tex-engine route above"
    # the converter has an ordinary install plan
    @test byname("pdftocairo").plan(:linux).commands ==
          [["sudo", "apt-get", "install", "-y", "poppler-utils"]]
    @test byname("pdftocairo").plan(:macos).commands == [["brew", "install", "poppler"]]
    @test all(n -> !byname(n).required,
        ["tex-engine", "tex-packages", "tex-fonts", "pdftocairo"])
end

# --- package managers: the plans, the fallbacks and the bootstrap of every system

# Every Linux manager: the command of an item (the administrator prefix only when not root).
@testset "install plans per Linux package manager" begin
    root = Platform.uid() == 0
    sudo = root ? String[] : ["sudo"]
    for (manager, git, gcc) in (
        (:apt, ["apt-get", "install", "-y", "git"],
            ["apt-get", "install", "-y", "build-essential"]),
        (:dnf, ["dnf", "install", "-y", "git"], ["dnf", "install", "-y", "gcc", "make"]),
        (:yum, ["yum", "install", "-y", "git"], ["yum", "install", "-y", "gcc", "make"]),
        (:pacman, ["pacman", "-S", "--needed", "--noconfirm", "git"],
            ["pacman", "-S", "--needed", "--noconfirm", "base-devel"]),
        (:zypper, ["zypper", "--non-interactive", "install", "git"],
            ["zypper", "--non-interactive", "install", "gcc", "make"]),
        (:apk, ["apk", "add", "git"], ["apk", "add", "build-base"]),
        (:xbps, ["xbps-install", "-Sy", "git"], ["xbps-install", "-Sy", "base-devel"]),
        (:emerge, ["emerge", "--ask=n", "--noreplace", "dev-vcs/git"],
            ["emerge", "--ask=n", "--noreplace", "sys-devel/gcc", "dev-build/make"]),
    )
        D.MANAGERS[:linux] = [manager]
        plan = byname("git").plan(:linux)
        @test plan.commands == [vcat(sudo, git)] && plan.admin == !root
        @test isempty(plan.fallbacks)
        @test byname("gcc").plan(:linux).commands == [vcat(sudo, gcc)]
        @test byname("xz").plan(:linux).commands == [
            vcat(sudo, Platform.install_command("xz", manager))]
        # no other manager's name in the plan, and a Fedora survey never says apt
        _, text, _ = survey_text(:linux; absent = ["git", "xz", "gcc", "pdftocairo"])
        manager == :apt || @test !occursin("apt-get", text)
        @test says(text, first(git))
    end
    # nix and guix: no administrator
    for (manager, git) in (
        (:nix, ["nix", "profile", "install", "nixpkgs#git"]),
        (:guix, ["guix", "install", "git"]))
        D.MANAGERS[:linux] = [manager]
        plan = byname("git").plan(:linux)
        @test plan.commands == [git] && !plan.admin
    end
    # a tool without a package: no command, a text with the tool and what it is for
    D.MANAGERS[:linux] = [:nix]
    @test isempty(byname("llvm-strip").plan(:linux).fallbacks)
    D.MANAGERS[:linux] = Symbol[]
    plan = byname("git").plan(:linux)
    @test isempty(plan.commands) && isempty(plan.fallbacks)
    _, text, _ = survey_text(:linux; absent = ["git"])
    @test says(text, "no package manager found", "no package of git (history", "by hand")
    @test !occursin("apt-get", text) && !occursin("sudo ", text)
    D.MANAGERS[:linux] = [:apt]
end

@testset "RHEL-likes: EPEL 10, and what does not exist there" begin
    D.MANAGERS[:linux] = [:dnf]
    D.OSRELEASE[] = "ID=rocky\nID_LIKE=\"rhel centos fedora\"\n"
    try
        @test occursin("EPEL 10", byname("7z").plan(:linux).route)
        @test !isempty(byname("git").plan(:linux).commands)
        D.OSRELEASE[] = "ID=fedora\n"
        @test !occursin("EPEL", byname("7z").plan(:linux).route)
    finally
        D.OSRELEASE[] = nothing
        D.MANAGERS[:linux] = [:apt]
    end
end

@testset "TeX lines name the manager of the machine" begin
    reqs = D.TEX_PACKAGES[1:2]
    for (manager, word) in ((:apt, "apt-get install -y texlive-latex-extra"),
        (:dnf, "dnf install -y texlive-standalone"),
        (:yum, "yum install -y texlive-standalone"),
        (:pacman, "pacman -S --needed --noconfirm texlive-latexextra"))
        D.MANAGERS[:linux] = [manager]
        lines = D.tex_linux_lines(reqs)
        @test occursin(word, first(lines)) && occursin("tlmgr install", last(lines))
        @test length(lines) == 2
    end
    # a manager whose TeX names are not listed: the tlmgr line only; no manager: the same
    for managers in ([:zypper], [:nix], Symbol[])
        D.MANAGERS[:linux] = managers
        @test length(D.tex_linux_lines(reqs)) == 1
    end
    D.MANAGERS[:linux] = [:apt]
end

@testset "fallbacks: the next manager when the first fails" begin
    ran = Vector{Vector{String}}()
    present = Ref(false)
    probe() = (present[], present[] ? "found" : "not found")
    item = D.Item("foot", "a sixel terminal", true, probe, os -> D.pkg_plan(os, "foot"))
    function walk(os, answers)
        empty!(ran)
        present[] = false
        script = copy(answers)
        runner(cmd, dir) = (push!(ran, cmd); r = popfirst!(script); present[] = r === 0; r)
        out = IOBuffer()
        result = D.install!(out, item, os; runner, probe)
        return result, String(take!(out))
    end
    nonroot = Platform.uid() != 0
    # Linux: the native manager fails, flatpak has the app and runs
    D.MANAGERS[:linux] = [:nix, :flatpak]
    plan = item.plan(:linux)
    @test first(plan.commands[1], 2) == ["nix", "profile"] && length(plan.fallbacks) == 1
    result, text = walk(:linux, [3, 0])
    @test result == :installed && length(ran) == 2
    @test ran[1][1] == "nix" && ran[2][1:2] == ["flatpak", "install"]
    @test says(text, "the command failed (exit status 3)", "installed")
    # both fail: every attempt is reported and the walk ends, no command twice
    result, text = walk(:linux, [3, 1])
    @test result == :failed && length(ran) == 2 && allunique(ran)
    @test says(text, "exit status 3", "exit status 1")
    # the first works: the second is never tried
    result, _ = walk(:linux, [0])
    @test result == :installed && length(ran) == 1
    # flatpak and snap come after the native one, whatever the order given by detection
    D.MANAGERS[:linux] = [:nix, :flatpak, :snap]
    plans = vcat([item.plan(:linux)], item.plan(:linux).fallbacks)
    @test [c[1] for p in plans for c in p.commands] == ["nix", "flatpak"]  # no snap of foot
    # a tool that exists nowhere (no entry for the manager, nor flatpak): the route text
    D.MANAGERS[:linux] = [:apk, :flatpak]
    present[] = false
    other = D.Item("mystery", "a tool with no package", true, probe,
        os -> D.pkg_plan(os, "mystery"))
    out = IOBuffer()
    @test D.install!(out, other, :linux; probe) == :no_route
    @test says(String(take!(out)), "no command for this system", "no package of mystery")
    # an administrator's first route is shown, never run, and no fallback runs after it
    if nonroot
        D.MANAGERS[:linux] = [:apt, :flatpak]
        result, text = walk(:linux, [0])
        @test result == :admin && isempty(ran)
        @test says(text, "needs an administrator", "sudo apt-get install -y foot")
    end
    # Windows: winget fails, choco needs an elevated shell (shown, skipped), scoop runs
    D.MANAGERS[:windows] = [:winget, :choco, :scoop]
    git = D.Item("git", "git", true, probe, os -> D.pkg_plan(os, "git"))
    empty!(ran)
    present[] = false
    script = [1, 0]
    runner(cmd, dir) = (push!(ran, cmd); r = popfirst!(script); present[] = r === 0; r)
    out = IOBuffer()
    @test D.install!(out, git, :windows; runner, probe) == :installed
    text = String(take!(out))
    @test [c[1] for c in ran] == ["winget", "scoop"]
    @test says(text, "exit status 1", "needs an administrator", "choco install -y git")
    # choco first (the user's choice): shown, nothing runs
    D.MANAGERS[:windows] = [:choco, :winget]
    present[] = false
    empty!(ran)
    @test D.install!(IOBuffer(), git, :windows; runner, probe) == :admin && isempty(ran)
    # macOS: brew fails, port needs sudo: shown, not run
    D.MANAGERS[:macos] = [:brew, :port]
    present[] = false
    empty!(ran)
    script = [1]
    out = IOBuffer()
    @test D.install!(out, git, :macos; runner, probe) == :failed
    @test [c[1] for c in ran] == ["brew"] &&
          says(String(take!(out)), "needs an administrator", "port -N install git")
    # only port: its command needs sudo, so it is shown (macOS has no root user for this)
    D.MANAGERS[:macos] = [:port]
    present[] = false
    empty!(ran)
    @test D.install!(IOBuffer(), git, :macos; runner, probe) == :admin && isempty(ran)
    D.MANAGERS[:linux] = [:apt]
    D.MANAGERS[:windows] = [:winget]
    D.MANAGERS[:macos] = [:brew]
end

@testset "no package manager: the bootstrap" begin
    ran = Vector{Vector{String}}()
    runner(cmd, dir) = (push!(ran, cmd); 0)
    for (os, program) in ((:macos, "/bin/bash"), (:windows, "powershell"))
        D.MANAGERS[os] = Symbol[]
        # the report names the way, and the command is the official one
        _, text, _ = survey_text(os; absent = ["git"])
        b = Platform.bootstrap(os)
        @test says(text, "no package manager found", b.text, "--install-manager")
        @test says(text, D.command_text(b.command))
        # --yes alone never runs it; --install-manager does, and only that
        empty!(ran)
        D.run_install(IOBuffer(), os, String[], true; runner,
            probes = probes(absent = ["git"]))
        @test !any(c -> c[1] == program, ran)
        empty!(ran)
        out = IOBuffer()
        D.run_install(out, os, String[], false; runner, install_manager = true,
            probes = probes())
        @test ran == [b.command] && ran[1][1] == program
        @test says(String(take!(out)), "installed; open a new shell")
        # a failing bootstrap is reported with its status
        out = IOBuffer()
        @test D.bootstrap!(out, os; runner = (c, d) -> 5) == :failed
        @test says(String(take!(out)), "exit status 5")
        # a machine that has a manager needs none
        D.MANAGERS[os] = [os == :macos ? :port : :scoop]
        @test D.bootstrap!(IOBuffer(), os; runner) == :ok
    end
    # Linux: the manager comes with the distribution: text only, nothing to run
    D.MANAGERS[:linux] = Symbol[]
    empty!(ran)
    out = IOBuffer()
    @test D.bootstrap!(out, :linux; runner) == :no_route && isempty(ran)
    @test says(String(take!(out)), "no package manager found", "snapd", "flatpak")
    D.MANAGERS[:linux] = [:apt]
    D.MANAGERS[:windows] = [:winget]
    D.MANAGERS[:macos] = [:brew]
end

@testset "no package manager on macOS or Windows: no install command" begin
    # the plan names no command of a manager the machine lacks; the route names the way
    for (os, others) in ((:macos, ("brew install", "port -N install")),
        (:windows, ("winget install", "choco install", "scoop install")))
        D.MANAGERS[os] = Symbol[]
        for item in D.ITEMS
            plan = item.plan(os)
            @test isempty(plan.fallbacks) &&
                  all(c -> !(c[1] in values(Platform.MANAGER_PROGRAMS)), plan.commands)
        end
        plan = byname("git").plan(os)
        b = Platform.bootstrap(os)
        @test says(plan.route, "no package manager is installed", b.text,
            "--install-manager")
        _, text, _ = survey_text(os; absent = [i.name for i in D.ITEMS])
        @test says(text, "no package manager found", b.text)
        @test !any(o -> occursin(o, text), others)
        D.MANAGERS[os] = [os == :macos ? :brew : :winget]
    end
    # one manager found: its commands alone
    D.MANAGERS[:macos] = [:port]
    plan = byname("git").plan(:macos)
    @test plan.admin && "port" in plan.commands[1] && isempty(plan.fallbacks)
    @test !occursin("brew install", plan.route) &&
          !occursin("no package manager", plan.route)
    D.MANAGERS[:windows] = [:scoop]
    plan = byname("git").plan(:windows)
    @test plan.commands == [["scoop", "install", "git"]] && isempty(plan.fallbacks)
    # a Linux machine of an unknown distribution keeps the text of the Linux bootstrap
    D.MANAGERS[:linux] = Symbol[]
    _, text, _ = survey_text(:linux; absent = ["git"])
    @test says(text, "no package manager found", "no package of git")
    D.MANAGERS[:linux] = [:apt]
    D.MANAGERS[:windows] = [:winget]
    D.MANAGERS[:macos] = [:brew]
end

@testset "the user's preferred manager" begin
    D.MANAGERS[:windows] = [:choco, :winget, :scoop]
    plan = byname("git").plan(:windows)
    @test plan.commands[1][1] == "choco" &&
          [p.commands[1][1] for p in plan.fallbacks] ==
          ["winget", "scoop"]
    D.MANAGERS[:windows] = [:winget]
    # --manager and the environment reach Platform.package_managers
    D.MANAGERS[:macos] = Symbol[]
    delete!(D.MANAGERS, :macos)
    delete!(D.MANAGERS, :windows)
    try
        D.PREFERRED[] = :port
        @test Platform.package_managers(:macos; preferred = D.preferred(),
            which = n -> n in ("brew", "port") ? n : nothing) == [:port, :brew]
    finally
        D.PREFERRED[] = nothing
        D.MANAGERS[:macos] = [:brew]
        D.MANAGERS[:windows] = [:winget]
    end
    @test occursin("--manager", D.USAGE) && occursin("--install-manager", D.USAGE)
end

@testset "every table tool of the items has a Linux entry, and no route names apt" begin
    tools = Set(Platform.package_tools())
    # the tool ids the items use
    for id in ("git", "7z", "curl", "tar", "gcc", "llvm-strip", "xz", "pdftocairo",
        "node", "makensis", "uv")
        @test id in tools
    end
    # every table cell is a command; apt appears only in the apt cells
    for tool in tools, (manager, names) in Platform.PACKAGES[tool]
        manager == :apt || @test !any(n -> occursin("apt-get", n), names)
    end
    # the routes of the items on Linux, for every manager, never name another one
    for manager in (:dnf, :pacman, :zypper, :apk, :xbps, :nix, :emerge, :guix)
        D.MANAGERS[:linux] = [manager]
        for item in D.ITEMS
            (isempty(item.oses) || :linux in item.oses) || continue
            plan = item.plan(:linux)
            text = join(vcat(plan.route, [join(c, " ") for c in plan.commands]), " ")
            @test !occursin("apt-get", text) && !occursin("apt install", text)
        end
    end
    D.MANAGERS[:linux] = [:apt]
    depsDir = joinpath(@__DIR__, "..", "src", "deps")
    depsFiles = filter(endswith(".jl"), readdir(depsDir; join = true))
    source = join(read.(depsFiles, String), "\n")
    @test !occursin("apt(", source) && !occursin("\"apt-get\"", source)
end
