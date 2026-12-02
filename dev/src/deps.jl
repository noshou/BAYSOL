# SPDX-License-Identifier: LGPL-3.0-or-later

# The developer toolchain check: what working on BAYSOL needs, what this machine has, and
# how to get the rest. Every item says where it applies (`oses`, or `unavailable` with the
# reason), how to detect it, and the install command or route per system. The report prints
# the commands; `--install NAME` and `--yes` run them through a runner that a test replaces.
# There is no prompt anywhere (the daemon forwards no input), and a command that needs an
# administrator is shown, never run.
module Deps

using ..Common
using ..Platform: Platform
using ..PkgTool: PkgTool
using ..Pmv: Pmv
using ..Plots: Plots

const WHO = "bysl deps"

const USAGE = """
What a developer needs, what this machine has, and how to install the rest.

    bysl deps [--install NAME]... [--yes] [--install-manager] [--manager NAME]

    (no option) print the report and the install command of each missing item
    --install   install one item (repeat the option for more); names are in the report
    --yes       install every missing REQUIRED item that applies to this system
    --manager   the package manager to prefer (winget, choco, scoop; brew, port; flatpak,
                snap), else BAYSOL_PACKAGE_MANAGER; it is used when installed
    --install-manager   with no package manager found, run the official command that
                installs one without administrator rights (Homebrew on macOS, Scoop
                on Windows); --yes alone never does

States: ok; MISSING (required, absent); missing (optional, absent); n/a (not for this
system); unavailable (cannot work on this system, never offered). A command that needs an
administrator (sudo, an elevated shell) is printed for you to run, never run by the tool.
The commands are those of the package manager of this system (apt, dnf, yum, pacman,
zypper, apk, xbps, emerge, guix, nix; winget, choco, scoop; brew, port); when it fails or
has no package, the next one is tried (on Linux flatpak, then snap; never another native
manager). There are no
prompts. Exit status 1 if a required item is missing at the end, 2 for a wrong command line.
"""

"""
How to install an item on one system: the `commands` (each an argument list, run in `dir`
or the current folder), whether they need an `admin`istrator, and a `route` text for what
no command does (or a note to read with the command). `fallbacks` are the routes of the
next package managers, in order of preference, for when the commands fail.
"""
struct Plan
    commands::Vector{Vector{String}}
    admin::Bool
    dir::Union{Nothing,String}
    route::String
    fallbacks::Vector{Plan}
end
Plan(; commands = Vector{String}[], admin = false, dir = nothing, route = "",
    fallbacks = Plan[]) = Plan(commands, admin, dir, route, fallbacks)

"""
One thing a developer needs: its `name`, what it is for (`what`), whether it is `required`,
the systems it applies to (`oses`, empty for all), those where it cannot work at all
(`unavailable`, system => reason), the `detect` function (no arguments, returns
`(ok, detail)`) and the install `plan` function (system => [`Plan`](@ref)).
"""
struct Item
    name::String
    what::String
    required::Bool
    oses::Vector{Symbol}
    unavailable::Dict{Symbol,String}
    detect::Function
    plan::Function
end
Item(
    name,
    what,
    required,
    detect,
    plan;
    oses = Symbol[],
    unavailable = Dict{Symbol,String}(),
) =
    Item(name, what, required, oses, unavailable, detect, plan)

# --- detectors

# The version number `rx` finds in what `exe args...` prints, or "" (never an error).
function version_of(exe, args...; rx = r"\d+(?:\.\d+)+")::String
    out = try
        read(
            pipeline(ignorestatus(Cmd([exe, args...])); stdin = devnull, stderr = devnull),
            String)
    catch
        ""
    end
    m = match(rx, out)
    return m === nothing ? "" : m.match
end

"""
    detect_program(names...; version = nothing, hints = String[]) -> (ok, detail)

Whether one of the programs `names` is on the PATH (with its version, from the argument
list `version`), else, when it sits in one of the folders `hints` (where an installer puts
it without touching the PATH), the way to say so.
"""
function detect_program(names::AbstractString...; version = nothing, hints = String[])
    for n in names
        exe = Platform.which(n)
        exe === nothing && continue
        v = version === nothing ? "" : version_of(exe, version...)
        return true, isempty(v) ? exe : string(v, "  ", exe)
    end
    for dir in hints, n in names
        file = joinpath(dir, Platform.exe(n))
        isfile(file) && return false, "installed at $file but not on the PATH"
    end
    return false, "not on the PATH"
end

"""
    detect_posix(name; version = nothing, system = Platform.os()) -> (ok, detail)

Like [`detect_program`](@ref) for a POSIX tool (`bash`, `zsh`, `sh`, `tar`, `xz`): on
Windows those of Git for Windows or MSYS2 (`Platform.posix_tool`), never the WSL `bash.exe`
or the bsdtar of System32.
"""
function detect_posix(name::AbstractString; version = nothing, system = Platform.os())
    exe = Platform.posix_tool(name, system)
    exe === nothing && return false,
    system == :windows ? "not in Git for Windows or MSYS2 (usr\\bin)" : "not on the PATH"
    v = version === nothing ? "" : version_of(exe, version...)
    return true, isempty(v) ? exe : string(v, "  ", exe)
end

# `Platform.which`, then the `.cmd` script of that name: with Julia 1.12 an extensionless
# `npm` shell script beside `npm.cmd` (the Windows layout of Node) hides the script.
which_script(name) =
    something(Platform.which(name), Platform.which(name * ".cmd"), Some(nothing))

# Folders of the system's installers (empty where the variable does not exist).
program_files() = [get(ENV, "ProgramFiles", ""), get(ENV, "ProgramW6432", "")]

# The NSIS compiler `makensis`, which `bysl pkg` builds the Windows installer with: the file
# named by `BAYSOL_MAKENSIS`, else on the PATH, else in an `NSIS` folder of Program Files
# (`hints`; `env` is the environment).
function detect_makensis(;
    env = ENV,
    which = Platform.which,
    hints = [
        joinpath(get(ENV, "ProgramFiles(x86)", ""), "NSIS"),
        joinpath(get(ENV, "ProgramFiles", ""), "NSIS"),
    ],
)
    file = get(env, "BAYSOL_MAKENSIS", "")
    isempty(file) || return isfile(file) ? (true, file) :
           (false, "BAYSOL_MAKENSIS names $file, which is not a file")
    w = which("makensis")
    w === nothing || return true, w
    for dir in hints
        f = joinpath(dir, "makensis.exe")
        isfile(f) && return true, f
    end
    return false,
    "makensis is not on the PATH, in Program Files\\NSIS, or named by " *
    "BAYSOL_MAKENSIS"
end

function detect_julia()
    note =
        VERSION.major == 1 && VERSION.minor == 12 ? "" :
        "  (BAYSOL is developed on 1.12)"
    return true, string(VERSION, note)
end

function detect_powershell()
    exe = Platform.find_tool("powershell", "pwsh")
    return exe === nothing ? (false, "not on the PATH") : (true, exe)
end

function detect_node()
    exe = Platform.which("node")
    exe === nothing && return false, "not on the PATH"
    v = version_of(exe, "--version")
    isempty(v) && return false, "$exe does not report a version"
    major = parse(Int, first(split(v, '.')))
    major >= 24 || return false, "node $v (needs >= 24)  $exe"
    which_script("npm") === nothing && return false, "node $v but no npm on the PATH"
    return true, "node $v  $exe"
end

function detect_modules()
    dir = joinpath(Common.root(), "node_modules")
    return isdir(dir), isdir(dir) ? dir : "no node_modules in $(Common.root())"
end

detect_memory() = begin
    info = PkgTool.parse_meminfo(read("/proc/meminfo", String))
    mib = (get(info, "MemTotal", 0) + get(info, "SwapTotal", 0)) ÷ 1024
    (mib >= 24_000, "$(mib ÷ 1024) GiB of RAM + swap (juliac peaks near 22 GiB)")
end

function detect_rdkit()
    for (id, m) in Base.loaded_modules
        id.name == "RDKit_jll" || continue
        ok = Base.invokelatest(m.is_available)
        return ok, ok ? "RDKit_jll $(pkgversion(m))" : "RDKit_jll loads but has no library"
    end
    return false, "RDKit_jll is not loaded (dev/ not instantiated?)"
end

function detect_amber()
    home = Pmv.Config.amber_home()
    exe = joinpath(home, "bin", "rism3d.snglpnt")
    return isfile(exe), isfile(exe) ? home : "no rism3d.snglpnt under $home"
end

# --- TeX: the minimum that BAYSOL's plots need (all optional)
#
# Evidence, from the code (paths from the repository root; PGFPlotsX 1.6 in the depot):
#   engine    src/pipeline/results.jl:991-1007 (`_engineKwargs`): with a font, `lualatex`,
#             else `xelatex`; `pdflatex` only for `font = nothing` or a compiler path that
#             is set (results.jl:986); the default font is set (params.jl:226-232)
#   document  PGFPlotsX `\documentclass[tikz,border=..]{standalone}` (tikzdocument.jl:135,
#             119) and its preamble `\usepackage{pgfplots}`, `\pgfplotsset{compat=newest}`
#             and the pgfplots libraries groupplots, polar, smithchart, statistics,
#             dateplot, ternary (build.jl:94-103); BAYSOL adds `\usepgfplotslibrary{
#             fillbetween}` (results.jl:432), `\definecolor`, `\pagecolor`, `\color`
#             (results.jl:435-442; xcolor, loaded by tikz) and, with a font,
#             `\usepackage{unicode-math}`, `\setmainfont`, `\setmathfont` (results.jl:444)
#   fonts     "TeX Gyre PagellaX" and "TeX Gyre Pagella Math" (params.jl:226, 232), found
#             with `luaotfload-tool --no-reload --find=NAME` (results.jl:404-419,
#             dev/src/plots.jl `Fonts.available`)
#   converter PNG: pdftocairo or pdftoppm; SVG: pdftocairo or pdf2svg (PGFPlotsX
#             build.jl:140, 188); `bysl plots render --type svg|png|jpeg` needs pdftocairo
#             (dev/src/plots.jl:79, 102); `bysl pkg` renders with lualatex and pdftocairo
#             (pkg.jl:1016). No dvisvgm, no tikz library (`\usetikzlibrary`) is used.

"""
A file a TeX installation must provide (found by `kpsewhich`) or a font, with the package
that brings it in each system's naming: TeX Live (`tlmgr`), Debian/Ubuntu (`apt`), Fedora
(`dnf`) and Arch (`pacman`). The names were read from the package indexes of Debian 13,
Ubuntu 24.04, Fedora 44 and Arch on 2026-12-01.
"""
struct TexReq
    file::String
    tlmgr::String
    apt::String
    dnf::String
    pacman::String
end

const TEX_PACKAGES = TexReq[
    TexReq("standalone.cls", "standalone", "texlive-latex-extra", "texlive-standalone",
        "texlive-latexextra"),
    TexReq("tikz.sty", "pgf", "texlive-pictures", "texlive-pgf", "texlive-pictures"),
    TexReq("pgfplots.sty", "pgfplots", "texlive-pictures", "texlive-pgfplots",
        "texlive-pictures"),
    TexReq("tikzlibraryfillbetween.code.tex", "pgfplots", "texlive-pictures",
        "texlive-pgfplots", "texlive-pictures"),
    TexReq("xcolor.sty", "xcolor", "texlive-latex-recommended", "texlive-xcolor",
        "texlive-latexrecommended"),
    TexReq("fontspec.sty", "fontspec", "texlive-latex-recommended", "texlive-fontspec",
        "texlive-latexrecommended"),
    TexReq("unicode-math.sty", "unicode-math", "texlive-latex-recommended",
        "texlive-unicode-math", "texlive-latexrecommended"),
    TexReq("lualatex-math.sty", "lualatex-math", "texlive-luatex",
        "texlive-lualatex-math", "texlive-luatex"),
]

"The two fonts of the default `PlotStyle` (params.jl:226, 232), by `fontspec` name."
const TEX_FONTS = TexReq[
    TexReq("TeX Gyre PagellaX", "newpx", "texlive-fonts-extra", "texlive-newpx",
        "texlive-fontsextra"),
    TexReq("TeX Gyre Pagella Math", "tex-gyre-math", "fonts-texgyre-math",
        "texlive-tex-gyre-math", "texlive-fontsrecommended"),
]

"The engines: lualatex (default, with luaotfload) and xelatex (the fallback)."
const TEX_ENGINES = TexReq[
    TexReq("lualatex", "luatex luaotfload", "texlive-latex-base texlive-luatex",
        "texlive-luahbtex texlive-luaotfload", "texlive-luatex"),
    TexReq("xelatex", "xetex", "texlive-xetex", "texlive-xetex", "texlive-xetex"),
]

const TEX_NOT_INSTALLED = "TeX not installed (optional)"

"""
What the TeX checks look at, replaceable in a test: `which(name)` (a path or nothing),
`kpse(file)` (does `kpsewhich` find it) and `font(name)` (does LuaLaTeX find the font).
"""
struct TexSystem
    which::Function
    kpse::Function
    font::Function
end

function kpse_finds(file)
    exe = Platform.which("kpsewhich")
    exe === nothing && return false
    out = try
        read(
            pipeline(ignorestatus(Cmd([exe, file])); stdin = devnull, stderr = devnull),
            String)
    catch
        ""
    end
    return !isempty(strip(out))
end

function font_found(name)
    Platform.which("luaotfload-tool") === nothing && return false
    return Plots.Fonts.available(name)
end

const TEX = Ref(TexSystem(Platform.which, kpse_finds, font_found))

tex_has(name) = TEX[].which(name) !== nothing

"TeX is on this machine when `kpsewhich` or an engine is."
tex_installed() = any(tex_has, ("kpsewhich", "lualatex", "xelatex", "pdflatex"))

"The `lualatex`/`xelatex` that is present, in the order BAYSOL tries them."
tex_engines() = [e.file for e in TEX_ENGINES if tex_has(e.file)]

tex_missing_packages() = [r for r in TEX_PACKAGES if !TEX[].kpse(r.file)]
tex_missing_fonts() = [r for r in TEX_FONTS if !TEX[].font(r.file)]

function detect_tex_engine()
    tex_installed() || return false, TEX_NOT_INSTALLED
    found = tex_engines()
    if isempty(found)
        only_pdf =
            tex_has("pdflatex") ?
            " (pdflatex only compiles with font = nothing)" : ""
        return false,
        "incomplete: no lualatex or xelatex on the PATH$only_pdf; the default font " *
        "needs lualatex (default) or xelatex"
    end
    note =
        "lualatex is the default" * (
            "lualatex" in found ? "" : " (not found: xelatex is the fallback)")
    luaotf =
        "lualatex" in found && !tex_has("luaotfload-tool") ?
        "; no luaotfload-tool, so `bysl plots fonts` cannot check fonts" : ""
    return true,
    string(join(found, ", "), "  (", note, "; pdflatex only for font = ",
        "nothing)", luaotf)
end

function detect_tex_packages()
    tex_installed() || return false, TEX_NOT_INSTALLED
    tex_has("kpsewhich") ||
        return false, "incomplete: TeX has no kpsewhich, so the packages cannot be checked"
    miss = tex_missing_packages()
    isempty(miss) && return true,
    "all $(length(TEX_PACKAGES)) found: " *
    join(r.file for r in TEX_PACKAGES)
    return false, "incomplete: missing " * join((r.file for r in miss), ", ")
end

function detect_tex_fonts()
    tex_installed() || return false, TEX_NOT_INSTALLED
    tex_has("luaotfload-tool") || return false,
    "incomplete: no luaotfload-tool (as `bysl plots fonts`), so the fonts cannot be " *
    "checked"
    miss = tex_missing_fonts()
    isempty(miss) && return true, join((r.file for r in TEX_FONTS), ", ") * " found"
    return false,
    "incomplete: missing " * join((r.file for r in miss), ", ") *
    " (a font installed since the last database build needs " *
    "`luaotfload-tool --update`)"
end

detect_converter() = detect_program("pdftocairo"; version = ("-v",))

# --- TeX install routes (text only: a TeX install is never run)

"The words of every item of `reqs` that `get` names, once each, in order."
tex_names(get, reqs) = unique(vcat((split(get(r)) for r in reqs)...))

tex_tlmgr(reqs) = "tlmgr install " * join(tex_names(r -> r.tlmgr, reqs), " ")

# The field of `TexReq` that names the packages of a manager (the others are not listed).
const TEX_FIELDS = Dict(:apt => :apt, :dnf => :dnf, :yum => :dnf, :pacman => :pacman)

"The package-manager line of Linux for `reqs` (apt, dnf, yum, pacman) and the tlmgr one."
function tex_linux_lines(reqs)
    lines = String[]
    manager = first(managers(:linux), 1)
    field = isempty(manager) ? nothing : get(TEX_FIELDS, only(manager), nothing)
    if field !== nothing
        names = tex_names(r -> getfield(r, field), reqs)
        words = Platform.install_words(only(manager), names)
        push!(lines, join(vcat(Platform.admin_prefix(:linux), words), " "))
    end
    return push!(lines, "or, for a TeX Live from tug.org: sudo " * tex_tlmgr(reqs))
end

const TEX_ALL = vcat(TEX_ENGINES[1:1], TEX_PACKAGES, TEX_FONTS)

"The minimal install from nothing, as text, for `os`."
function tex_full_route(os)
    list = tex_tlmgr(TEX_ALL)
    lines = if os == :windows
        [
            "TeX Live: run install-tl-windows.exe (tug.org/texlive/windows.html), " *
            "pick scheme-basic (or scheme-small), then in an administrator shell:",
            "    $list",
            "or MiKTeX (https://miktex.org): small installer, installs the missing " *
            "packages on the fly (set it to do so without asking); give it the fonts " *
            "newpx and tex-gyre-math",
            "TeX Live's full scheme is large (several GB, not needed); " *
            "sizes of the minimal route are unverified"]
    elseif os == :macos
        [
            :brew in managers(:macos) ?
            "brew install --cask basictex   (BasicTeX; MacTeX is much bigger; " *
            "mactex-no-gui is large)" :
            "BasicTeX (https://tug.org/mactex/; MacTeX is much bigger)",
            "sudo tlmgr update --self",
            "sudo $list"]
    else
        tex_linux_lines(TEX_ALL)
    end
    return join(vcat(lines, "converter (PNG/SVG/JPEG only): see pdftocairo"), "\n    ")
end

"The install lines for the missing `reqs` when TeX is there, for `os`."
function tex_missing_route(os, reqs)
    isempty(reqs) && return ""
    os == :linux && return join(tex_linux_lines(reqs), "\n    ")
    return string(os == :macos ? "sudo " : "", tex_tlmgr(reqs),
        os == :windows ? "   (MiKTeX: its package manager installs them)" : "")
end

function tex_plan(which)
    return function (os)
        which == :engine && return Plan(;
            route = tex_installed() ?
                    tex_missing_route(os, TEX_ENGINES[1:1]) :
                    tex_full_route(os))
        tex_installed() || return Plan(; route = "see the tex-engine route above")
        miss = which == :packages ? tex_missing_packages() : tex_missing_fonts()
        route = tex_missing_route(os, miss)
        which == :fonts && !isempty(route) &&
            (route *= "\n    then: luaotfload-tool --update")
        return Plan(; route)
    end
end

converter_plan(os) = pkg_plan(os, "pdftocairo")

# --- install plans

"The managers to try for `os` per system, set by a test; else those found on this machine."
const MANAGERS = Dict{Symbol,Vector{Symbol}}()

"The package managers found for `os`, preferred first (`MANAGERS` overrides)."
available(os::Symbol) = get(MANAGERS, os) do
    Platform.package_managers(os; preferred = preferred())
end

"The package manager the user prefers (`--manager`), else `BAYSOL_PACKAGE_MANAGER`."
const PREFERRED = Ref{Union{Nothing,Symbol}}(nothing)
preferred() = PREFERRED[] === nothing ? Platform.preference() : PREFERRED[]

"The os-release text of the machine, set by a test."
const OSRELEASE = Ref{Union{Nothing,String}}(nothing)
osrelease() = OSRELEASE[] === nothing ? Platform.read_osrelease() : OSRELEASE[]

# The managers a plan is built for: the ones found (none: no command, see `pkg_plan`).
managers(os::Symbol) = available(os)

"""
    pkg_plan(os, tool; route = "") -> Plan

The install of the table tool `tool` on `os`: the command of the first manager that has a
package for it, the commands of the next ones as `fallbacks` (`snap` and `flatpak` last).
An administrator's command carries the `sudo` or `doas` prefix. No command when no manager
has a package: the plan is empty. No manager on macOS or Windows: no command, the
route is the bootstrap text of `Platform.bootstrap`.
"""
function pkg_plan(os::Symbol, tool::AbstractString; route = "")
    routes = Plan[]
    notes = String[route]
    rhel = os == :linux && Platform.rhel_like(osrelease())
    for m in managers(os)
        cmds = Platform.install_commands(tool, m; rhel)
        isempty(cmds) && continue
        admin = Platform.needs_admin(m)
        prefix = admin ? Platform.admin_prefix(os) : String[]
        push!(routes, Plan(; admin, commands = [vcat(prefix, c) for c in cmds]))
        push!(notes, Platform.repo_note(tool, m; rhel))
    end
    push!(notes, Platform.app_note(os, tool, managers(os)))
    isempty(managers(os)) && os in (:windows, :macos) &&
        push!(notes,
            "no package manager is installed: " * Platform.bootstrap(os).text *
            "; `bysl deps --install-manager` runs the official command of " *
            string(Platform.bootstrap(os).manager))
    route = join(filter(!isempty, unique(notes)), "\n    ")
    isempty(routes) && return Plan(; route)
    return Plan(; commands = routes[1].commands, admin = routes[1].admin, route,
        fallbacks = routes[2:end])
end

# The note of a system, empty elsewhere.
route_for(os; windows = "", macos = "") =
    os == :windows ? windows : os == :macos ? macos : ""

# One plan per system, `route`-only elsewhere.
function per(os; windows = Plan(), macos = Plan(), linux = Plan())
    os == :windows && return windows
    os == :macos && return macos
    return linux
end

julia_plan(os) = Plan(;
    route = os == :windows ?
            (
        :winget in managers(:windows) ?
        "winget install --id Julialang.Juliaup -e, then juliaup add 1.12" :
        "https://julialang.org/install (juliaup), then juliaup add 1.12"
    ) :
            "curl -fsSL https://install.julialang.org | sh, then juliaup add 1.12",
)

# apt (Debian 13: node 20, Ubuntu 24.04: node 18) has no package of Node 24.
node_plan(os) = pkg_plan(
    os,
    "node";
    route = os == :linux ?
            "Node 24 or newer: https://nodejs.org/en/download (or nvm install 24); " *
            "check `node --version` shows 24 or newer" :
            "check `node --version` shows 24 or newer",
)

uv_plan(os) = per(os;
    windows = pkg_plan(os, "uv"), macos = pkg_plan(os, "uv"),
    linux = Plan(;
        commands = [["sh", "-c", "curl -LsSf https://astral.sh/uv/install.sh | sh"]],
        route = "the official installer; puts uv in ~/.local/bin"))

function amber_plan(os)
    conda = something(Platform.which("mamba"), Platform.which("conda"),
        Platform.which("micromamba"), Some(nothing))
    conda === nothing &&
        return Plan(;
            route = "install Miniforge (https://conda-forge.org/download), then " *
                    "conda create -n amber26 -c conda-forge ambertools",
        )
    return Plan(; route = "installs to ~/.conda/envs/amber26 (or set AMBERHOME)",
        commands = [[basename(conda), "create", "-y", "-n", "amber26", "-c", "conda-forge",
            "ambertools"]])
end

"""
    msys2_plan(package; route = "", root = "C:\\msys64", present = isdir,
        winget = :winget in managers(:windows)) -> Plan

The install of an MSYS2 `package` on Windows: `winget install MSYS2.MSYS2` first when
`root` does not exist (no command at all when MSYS2 is absent and winget is too: the
`route` text says where to get it), then `pacman -S` of the package in the MSYS2 shell.
No administrator is needed.
"""
function msys2_plan(package::AbstractString; route = "", root = raw"C:\msys64",
    present = isdir, winget::Bool = :winget in managers(:windows))::Plan
    commands = Vector{String}[]
    if !present(root)
        winget || return Plan(; route)
        push!(commands,
            ["winget", "install", "--id", "MSYS2.MSYS2", "-e", "--silent",
                "--accept-package-agreements", "--accept-source-agreements"])
    end
    push!(
        commands,
        [joinpath(root, "usr", "bin", "bash.exe"), "-lc",
            "pacman -S --noconfirm --needed $package"],
    )
    return Plan(; commands, route)
end

"""
The items of the toolchain, in the order of the report.
"""
const ITEMS = Item[
    Item("julia", "Julia 1.12, runs everything (informational)", false, detect_julia,
        julia_plan),
    Item("git", "history, the pre-commit checks, the revision in a build", true,
        () -> detect_program("git"; version = ("--version",)),
        os -> pkg_plan(os, "git")),
    Item("node", "Node >= 24 and npm, for the terminal interface and its tests", true,
        detect_node, node_plan),
    Item("npm-packages", "node_modules of the checkout (`npm ci`)", true,
        detect_modules,
        _ -> Plan(; commands = [["npm", "ci"]], dir = Common.root())),
    Item("7z",
        "7-Zip on the PATH, for the tests and the fixture archives " *
        "(the build itself uses the npm 7zip-bin)", true,
        () -> detect_program("7z", "7zz"; hints = joinpath.(program_files(), "7-Zip")),
        os -> pkg_plan(
            os,
            "7z";
            route = route_for(os;
                windows = "the tools find it in C:\\Program Files\\7-Zip; add it to the " *
                          "PATH for other programs",
                macos = "provides 7zz"),
        )),
    Item("uv", "the Python tools of the build (propka, pdb2pqr)", true,
        () -> detect_program("uv"; version = ("--version",)), uv_plan),
    Item("curl", "downloads in the build", true,
        () -> detect_program("curl"; version = ("--version",)),
        os -> pkg_plan(
            os,
            "curl";
            route = route_for(os;
                windows = "curl.exe is part of Windows 10/11",
                macos = "curl is part of macOS"),
        )),
    Item("bash", "the shell of the tests (the `.run` file and its launchers)", true,
        () -> detect_posix("bash"; version = ("--version",)),
        os -> per(os;
            windows = Plan(;
                route = "bash comes with Git for Windows (the git item): " *
                        "usr\\bin\\bash.exe; System32\\bash.exe is the WSL launcher and " *
                        "is not used"),
            macos = Plan(; route = "bash is part of macOS (/bin/bash)"),
            linux = pkg_plan(os, "bash"))),
    Item("zsh", "the shell of the macOS installer script, which the tests run", true,
        () -> detect_posix("zsh"; version = ("--version",)),
        os -> per(os;
            windows = msys2_plan("zsh";
                route = "there is no winget package: install MSYS2 (" *
                        (
                            :winget in managers(:windows) ?
                            "winget install --id MSYS2.MSYS2 -e" :
                            "https://www.msys2.org"
                        ) *
                        "), then in its shell `pacman -S zsh` (the " *
                        "tools find C:\\msys64\\usr\\bin); or run the tools inside WSL " *
                        "(wsl --install -d Ubuntu, then sudo apt-get install zsh)"),
            macos = Plan(; route = "zsh is part of macOS (/bin/zsh)"),
            linux = pkg_plan(os, "zsh"))),
    Item("sh", "the POSIX shell of the `.run` file, which the tests run", true,
        () -> detect_posix("sh"),
        os -> per(os;
            windows = Plan(; route = "sh comes with Git for Windows (the git item)"),
            macos = Plan(; route = "sh is part of macOS (/bin/sh)"),
            linux = Plan(; route = "sh is part of every Linux distribution"))),
    Item("awk", "awk, which the macOS installer script and its test run", true,
        () -> detect_posix("awk"; version = ("--version",)),
        os -> per(os;
            windows = Plan(; route = "awk comes with Git for Windows (the git item)"),
            macos = Plan(; route = "awk is part of macOS (/usr/bin/awk)"),
            linux = pkg_plan(os, "awk"))),
    Item("powershell",
        "Windows PowerShell (or pwsh): the shortcuts and the uninstall helper of the " *
        "setup wizard, the TUI file dialog, the process probe of `bysl pkg`", true,
        detect_powershell,
        _ -> Plan(;
            route = "Windows PowerShell 5.1 ships with Windows " *
                    "(System32\\WindowsPowerShell\\v1.0)" *
                    (
                        :winget in managers(:windows) ?
                        "; winget install --id Microsoft.PowerShell -e adds pwsh" :
                        ""
                    ));
        oses = [:windows]),
    Item("tar", "unpacking in the build; the tests write and read the `.run` payload",
        true, () -> detect_posix("tar"; version = ("--version",)),
        os -> per(os;
            windows = Plan(;
                route = "GNU tar comes with Git for Windows (the git item); the bsdtar " *
                        "of System32 is not used"),
            macos = pkg_plan(os, "tar";
                route = "tar is part of macOS (bsdtar); the tests use GNU tar options",
            ),
            linux = pkg_plan(os, "tar"))),
    Item("gcc", "a C compiler (`bysl pkg` preflight; juliac links with it)", true,
        () -> detect_program("gcc"; version = ("--version",),
            hints = joinpath.(program_files(), "mingw64", "bin")),
        os -> per(os;
            windows = pkg_plan(os, "gcc";
                route = "MinGW-w64 gcc; open a new shell afterwards so the PATH is updated",
            ),
            macos = Plan(; commands = [["xcode-select", "--install"]],
                route = "the command line tools; gcc is Apple's clang"),
            linux = pkg_plan(os, "gcc"))),
    Item("llvm-strip",
        "LLVM's strip, the one strip tool of `bysl pkg` (the preflight " *
        "stops without it)", true,
        () -> detect_program("llvm-strip"; version = ("--version",),
            hints = joinpath.(program_files(), "LLVM", "bin")),
        os -> per(os;
            windows = pkg_plan(os, "llvm-strip";
                route = "the tools find it in C:\\Program Files\\LLVM\\bin; add it " *
                        "to the PATH for other programs",
            ),
            macos = pkg_plan(os, "llvm-strip";
                route = :brew in managers(:macos) ?
                        "keg-only: add \$(brew --prefix llvm)/bin to the PATH" : "",
            ),
            linux = pkg_plan(os, "llvm-strip"))),
    Item("upx",
        "UPX, which packs the executables of the bundle (`bysl pkg` preflight on Linux " *
        "and Windows; macOS ships a disk image instead; developers only: the setup " *
        "wizard never needs it)", true,
        () -> detect_program("upx"; version = ("--version",)),
        os -> per(os;
            windows = pkg_plan(os, "upx";
                route = "or unzip a release of " *
                        "https://github.com/upx/upx/releases and put upx.exe on the PATH",
            ),
            linux = pkg_plan(os, "upx"));
        oses = [:linux, :windows]),
    Item("xz",
        "xz, which compresses the Linux release archive (`.run`) (`bysl pkg` " *
        "preflight on Linux; the tests build and unpack it on every system)", true,
        () -> detect_posix("xz"; version = ("--version",)),
        os -> per(os;
            windows = Plan(;
                route = "xz comes with Git for Windows (the git item): " *
                        "mingw64\\bin\\xz.exe"),
            macos = pkg_plan(os, "xz"),
            linux = pkg_plan(os, "xz"))),
    Item("makensis",
        "NSIS `makensis`, which builds the self-deleting Windows installer `.exe` " *
        "(`bysl pkg` preflight on Windows; developers only; BAYSOL_MAKENSIS names it)",
        true,
        detect_makensis,
        os -> pkg_plan(os, "makensis";
            route = "or the portable zip nsis-3.13.zip from " *
                    "https://sourceforge.net/projects/nsis/files/NSIS%203/3.13/ " *
                    "(SHA-256 " *
                    "ba63dffc4410ee89193e1cb5a41989991bd77c61068da17e3156d136b7b0b3d8): " *
                    "unzip it and set BAYSOL_MAKENSIS to its makensis.exe",
        ); oses = [:windows]),
    Item("memory", "RAM + swap >= 24 GiB (`bysl pkg` preflight)", true, detect_memory,
        _ -> Plan(;
            route = "add swap: sudo fallocate -l 16G /swapfile && sudo chmod 600 " *
                    "/swapfile && sudo mkswap /swapfile && sudo swapon /swapfile",
        );
        oses = [:linux]),
    Item("rdkit", "RDKit (RDKit_jll through RDKitMinimalLib), for the pmv tools", false,
        detect_rdkit,
        _ -> Plan(; dir = Common.root(),
            commands = [[
                find_julia(),
                "--project=dev",
                "-e",
                "using Pkg; Pkg.instantiate()",
            ]]);
        unavailable = Dict(
            :windows =>
                "unavailable on this OS; the pmv tools are skipped " *
                "(RDKit_jll's library exports none of the functions " *
                "RDKitMinimalLib calls)",
        )),
    Item("ambertools", "AmberTools 3D-RISM, for `bysl pmv run` and `batch`", false,
        detect_amber, amber_plan;
        unavailable = Dict(
            :windows =>
                "unavailable on this OS (AmberTools has no Windows " *
                "build); pmv run and batch are skipped",
        )),
    Item("tex-engine",
        "lualatex (default) or xelatex for the plots' default font; pdflatex only with " *
        "font = nothing (optional, TeX is not needed otherwise)", false,
        detect_tex_engine, tex_plan(:engine)),
    Item("tex-packages",
        "LaTeX files of the figures: standalone, tikz, pgfplots (+ fillbetween), xcolor, " *
        "fontspec, unicode-math, lualatex-math (optional)", false,
        detect_tex_packages, tex_plan(:packages)),
    Item("tex-fonts",
        "TeX Gyre PagellaX and TeX Gyre Pagella Math, the default figure font " *
        "(optional)", false, detect_tex_fonts, tex_plan(:fonts)),
    Item("pdftocairo",
        "poppler's pdftocairo, for PNG, SVG and JPEG figures (`plots render --type`; " *
        "optional)", false, detect_converter, converter_plan),
]

# --- states

const FETCHED = Dict(
    "gcc" =>
        "fetched by juliac (MinGW-w64 artifact) and Nuitka, nothing to install; needs " *
        "the network")

"""
    state(item, os; probe = item.detect) -> (state, detail)

`:ok`, `:missing` (required and absent), `:optional` (optional and absent), `:na` (the
item is not for `os`) or `:unavailable` (it cannot work on `os`; `detail` is the reason).
`probe` replaces the detector.
"""
function state(item::Item, os::Symbol; probe = item.detect)
    haskey(item.unavailable, os) && return :unavailable, item.unavailable[os]
    isempty(item.oses) || os in item.oses || return :na, ""
    # the build programs are those of the preflight of `bysl pkg`, which knows the system
    item.name in ("uv", "curl", "gcc") &&
        !(item.name in PkgTool.preflight_programs(os)) &&
        return :na, get(FETCHED, item.name, "not needed on this system")
    ok, detail = probe()
    ok && return :ok, detail
    return (item.required ? :missing : :optional), detail
end

"""
The items whose programs the tests run: shells, awk, archivers, 7-Zip and PowerShell.
"""
const TEST_TOOLS = ["bash", "zsh", "sh", "awk", "tar", "xz", "7z", "powershell"]

"""
    missing_test_tools(os = Platform.os(); probes = Dict()) -> Vector{String}

The names of the [`TEST_TOOLS`](@ref) that apply to `os` and are absent.
"""
function missing_test_tools(os::Symbol = Platform.os(); probes = Dict())
    rows = survey(os; items = filter(i -> i.name in TEST_TOOLS, ITEMS), probes)
    # a tool in a known folder off the PATH is found by the tests and the build
    return [
        item.name for (item, st, detail) in rows
        if st == :missing && !startswith(detail, "installed at")
    ]
end

"""
    survey(os; items = ITEMS, probes = Dict()) -> Vector

The `(item, state, detail)` of every item; `probes` maps an item name to a detector that
replaces the real one.
"""
survey(os::Symbol; items = ITEMS, probes = Dict()) =
    [
        (item, state(item, os; probe = get(probes, item.name, item.detect))...) for
        item in items
    ]

const LABELS = Dict(:ok => "ok", :missing => "MISSING", :optional => "missing",
    :na => "n/a", :unavailable => "unavailable")

# The command line as typed.
command_text(cmd) = join([occursin(r"[\s|;]", a) ? "\"$a\"" : a for a in cmd], " ")

"The line for an item no package manager can install: the tool and what it is for."
function no_route_text(item::Item, os::Symbol)
    ms = managers(os)
    return "no package of $(item.name) ($(item.what)) for " *
           (
               isempty(ms) ? "a package manager of this system (none is found)" :
               join(ms, ", ")
           ) * ": install it by hand"
end

"Prints how to get a package manager when `os` has none (the bootstrap of `Platform`)."
function manager_note(io::IO, os::Symbol)
    isempty(available(os)) || return
    b = Platform.bootstrap(os)
    println(io, "\n  no package manager found: ", b.text)
    b.command === nothing && return
    println(io, "    ", command_text(b.command))
    b.admin ? println(io, "    (needs an administrator: run it yourself)") :
    println(io, "    (`bysl deps --install-manager` runs it)")
end

"""
    report(io, os, rows) -> Int

Prints the survey `rows` and, for each missing item, how to install it on `os`: the command
of the first package manager and, after `if that fails:`, those of the next ones; returns 1
if a required item is missing, else 0.
"""
function report(io::IO, os::Symbol, rows)
    println(io, "bysl deps: ", os, " ", Platform.arch())
    w = maximum(length(r[1].name) for r in rows)
    for (item, st, detail) in rows
        println(io, rpad(LABELS[st], 12), rpad(item.name, w + 2),
            item.required ? "required  " : "optional  ",
            isempty(detail) ? item.what : detail)
    end
    todo = [r for r in rows if r[2] in (:missing, :optional)]
    if !isempty(todo)
        println(io, "\nto install what is missing:")
        manager_note(io, os)
        for (item, st, detail) in todo
            plan = item.plan(os)
            println(io, "  ", item.name, ":")
            if startswith(detail, "installed at")
                println(io, "    add its folder to the PATH (a new shell may be needed)")
                continue
            end
            for (k, p) in enumerate([plan; plan.fallbacks]), c in p.commands
                println(io, "    ", k > 1 ? "if that fails: " : "", command_text(c),
                    p.admin ? "    (needs an administrator: run it yourself)" : "")
            end
            isempty(plan.route) || println(io, "    ", plan.route)
            isempty(plan.commands) && isempty(plan.route) &&
                println(io, "    ", no_route_text(item, os))
        end
    end
    return any(r -> r[2] == :missing, rows) ? 1 : 0
end

# --- installing

"""
    default_runner(cmd, dir) -> Int

Runs the argument list `cmd` in `dir` (or the current folder) with our terminal; its exit
status (0 when it succeeded). The program is looked up with `Platform.which`, which also
finds the `.cmd` scripts of Windows.
"""
function default_runner(cmd::Vector{String}, dir)::Int
    c = copy(cmd)
    exe = which_script(c[1])
    exe === nothing && return (println(stderr, WHO, ": $(c[1]) is not on the PATH"); 127)
    c[1] = exe
    return Common.with(Common.CMD_DIR => dir) do
        try
            run_cmd(c) ? 0 : 1
        catch e
            e isa ProcessFailedException ? e.procs[1].exitcode : rethrow()
        end
    end
end

# A runner answers `true` or the exit status 0 when the command succeeded.
succeeded(r) = r === true || r === 0

"""
    install!(io, item, os; runner = default_runner, probe = item.detect) -> Symbol

Installs `item` on `os` through `runner(cmd, dir)`, which returns `true` or the exit status
(0 is success). The routes of the plan are walked in order (the preferred package manager,
then its fallbacks): a route that needs an administrator is printed, not run (when it is
the first, nothing else runs; a later one is skipped), a command
that fails is reported with its exit status and the next route is tried, the walk stops at
the first route after which the item is found. Returns `:ok` (already there), `:installed`,
`:failed` (a command ran and the item is still absent), `:admin` (the first route needs an
administrator: printed, not run), `:no_route` (nothing to run; the route was printed),
`:na` or `:unavailable` (never offered).
"""
function install!(io::IO, item::Item, os::Symbol; runner = default_runner,
    probe = item.detect)::Symbol
    st, detail = state(item, os; probe)
    st == :unavailable && return (println(io, item.name, ": ", detail); :unavailable)
    st == :na && return (println(io, item.name, ": not for ", os); :na)
    st == :ok && return (println(io, item.name, ": already there"); :ok)
    startswith(detail, "installed at") && return (
        println(io, item.name, ": ", detail, "; add its folder to the PATH"); :no_route)
    plan = item.plan(os)
    routes = filter(p -> !isempty(p.commands), [plan; plan.fallbacks])
    if isempty(routes)
        println(io, item.name, ": no command for this system. ",
            isempty(plan.route) ? no_route_text(item, os) : plan.route)
        return :no_route
    end
    for (k, p) in enumerate(routes)
        if p.admin
            println(io, item.name, ": needs an administrator, run it yourself:")
            foreach(c -> println(io, "    ", command_text(c)), p.commands)
            k == 1 && return :admin  # the preferred manager cannot fail: no fallback
            continue
        end
        failed = false
        for c in p.commands
            println(io, "\$ ", command_text(c))
            r = runner(c, p.dir)
            succeeded(r) && continue
            println(io, item.name, ": the command failed",
                r isa Integer ? " (exit status $r)" : "")
            failed = true
            break
        end
        failed && continue
        isempty(plan.route) || println(io, item.name, ": ", plan.route)
        state(item, os; probe)[1] == :ok &&
            return (println(io, item.name, ": installed"); :installed)
        println(io, item.name, ": the command ran but ", item.name,
            " is still not found (a new shell may be needed for the PATH)")
    end
    return :failed
end

"""
    bootstrap!(io, os; runner = default_runner) -> Symbol

Gets a package manager when `os` has none: prints the way (`Platform.bootstrap`) and runs
its official command when there is one and it needs no administrator. `:ok` (one is there),
`:installed`, `:failed`, `:admin` (the command was printed, not run) or `:no_route` (a text
only).
"""
function bootstrap!(io::IO, os::Symbol; runner = default_runner)::Symbol
    isempty(available(os)) ||
        return (println(io, "a package manager is there: ", join(available(os), ", ")); :ok)
    b = Platform.bootstrap(os)
    println(io, "no package manager found: ", b.text)
    b.command === nothing && return :no_route
    if b.admin
        println(io, "    ", command_text(b.command), "    (run it yourself)")
        return :admin
    end
    println(io, "\$ ", command_text(b.command))
    r = runner(b.command, nothing)
    println(
        io,
        succeeded(r) ? "installed; open a new shell so the PATH is updated" :
        "the command failed" * (r isa Integer ? " (exit status $r)" : ""),
    )
    return succeeded(r) ? :installed : :failed
end

"""
    run_install(io, os, names, all; runner, probes, install_manager) -> Int

Installs the items `names`, and with `all` every missing required item that applies; with
`install_manager` first gets a package manager when there is none ([`bootstrap!`](@ref));
prints what happened and returns 1 if a required item is still missing, else 0.
"""
function run_install(io::IO, os::Symbol, names, all::Bool; items = ITEMS,
    runner = default_runner, probes = Dict(), install_manager::Bool = false)
    byname = Dict(i.name => i for i in items)
    for n in names
        haskey(byname, n) || fail(
            WHO,
            "no item named $n (one of: " *
            join(getfield.(items, :name), ", ") * ")",
        )
    end
    chosen = Item[byname[n] for n in names]
    if all
        for (item, st, _) in survey(os; items, probes)
            st == :missing && !(item in chosen) && push!(chosen, item)
        end
    end
    install_manager && bootstrap!(io, os; runner)
    for item in chosen
        install!(io, item, os; runner, probe = get(probes, item.name, item.detect))
    end
    println(io)
    return report(io, os, survey(os; items, probes))
end

"The tool's main program for the argument list `argv`; returns the exit status."
function run(argv::Vector{String})::Int
    if any(a -> a in ("--help", "-h"), argv)
        usage(USAGE)
        return 0
    end
    a = split_args(WHO, ["--install", "--manager"], ["--yes", "--install-manager"], argv)
    isempty(a.specs) || fail(WHO, "unexpected argument $(first(a.specs))")
    names = [v for (k, v) in a.opts if k == "--install"]
    os = Platform.os()
    for (k, v) in a.opts
        k == "--manager" && (PREFERRED[] = Symbol(v))
    end
    note = Platform.preference_note(os, preferred())
    isempty(note) || println(stderr, WHO, ": ", note)
    manager = "--install-manager" in a.flags
    if isempty(names) && !("--yes" in a.flags) && !manager
        return report(stdout, os, survey(os))
    end
    return run_install(stdout, os, names, "--yes" in a.flags; install_manager = manager)
end

end
