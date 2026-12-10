# SPDX-License-Identifier: LGPL-3.0-or-later

# The TeX requirements (files, fonts the plots need) and the TeX install routes.

# --- TeX: the minimum that BAYSOL's plots need (all optional)
#
# Evidence, from the code (paths from the repository root; PGFPlotsX 1.6 in the depot):
#   engine    src/pipeline/results/tex-and-axes.jl:675-691 (`_engineKwargs`): with a
#             font, `lualatex`, else `xelatex`; `pdflatex` only for `font = nothing` or
#             a compiler path that is set (tex-and-axes.jl:670); the default font is set
#             (params.jl:226-232)
#   document  PGFPlotsX `\documentclass[tikz,border=..]{standalone}` (tikzdocument.jl:135,
#             119) and its preamble `\usepackage{pgfplots}`, `\pgfplotsset{compat=newest}`
#             and the pgfplots libraries groupplots, polar, smithchart, statistics,
#             dateplot, ternary (build.jl:94-103); BAYSOL adds `\usepgfplotslibrary{
#             fillbetween}` (tex-and-axes.jl:116), `\definecolor`, `\pagecolor`, `\color`
#             (tex-and-axes.jl:119-126; xcolor, loaded by tikz) and, with a font,
#             `\usepackage{unicode-math}`, `\setmainfont`, `\setmathfont`
#             (tex-and-axes.jl:128)
#   fonts     "TeX Gyre PagellaX" and "TeX Gyre Pagella Math" (params.jl:226, 232), found
#             with `luaotfload-tool --no-reload --find=NAME` (tex-and-axes.jl:88-103,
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
