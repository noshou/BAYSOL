# SPDX-License-Identifier: GPL-3.0-or-later

# The install plans per system: package managers, commands, the converter plan.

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
    Item("gcc",
        "a C compiler (`bysl pkg` preflight; juliac links with it; the `pytools` " *
        "stage builds oxpy and OAT with it, on Windows with MinGW-w64: `g++` and " *
        "`mingw32-make` too)", true,
        () -> detect_program("gcc"; version = ("--version",),
            hints = Platform.tool_dirs()),
        os -> per(os;
            windows = pkg_plan(os, "gcc";
                route = "MinGW-w64 (UCRT) with MSYS2, no administrator rights: " *
                        "`C:\\msys64\\usr\\bin\\pacman -S --needed " *
                        "mingw-w64-ucrt-x86_64-gcc mingw-w64-ucrt-x86_64-make " *
                        "mingw-w64-ucrt-x86_64-cmake`; the build finds " *
                        "`C:\\msys64\\ucrt64\\bin` by itself, no PATH change",
            ),
            macos = Plan(; commands = [["xcode-select", "--install"]],
                route = "the command line tools; gcc is Apple's clang"),
            linux = pkg_plan(os, "gcc"))),
    Item("cmake", "cmake (the `pytools` stage of `bysl pkg` builds oxpy with it)", true,
        () -> detect_program("cmake"; version = ("--version",),
            hints = Platform.tool_dirs()),
        os -> per(os;
            windows = pkg_plan(os, "cmake";
                route = "or with MSYS2 (see the gcc item): " *
                        "`pacman -S mingw-w64-ucrt-x86_64-cmake`",
            ),
            macos = pkg_plan(os, "cmake"));
        oses = [:windows, :macos]),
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
    Item("xz",
        "xz, which unpacks the Linux Node download (`.tar.xz`) of the `tui` stage of " *
        "`bysl pkg` (preflight on Linux); the tests need it on every system", true,
        () -> detect_posix("xz"; version = ("--version",)),
        os -> per(os;
            windows = Plan(;
                route = "xz comes with Git for Windows (the git item): " *
                        "mingw64\\bin\\xz.exe"),
            macos = pkg_plan(os, "xz"),
            linux = pkg_plan(os, "xz"))),
    Item("makensis",
        "NSIS `makensis`, which builds the self-deleting Windows installer `.exe` " *
        "(`bysl pkg` on Windows; developers only; BAYSOL_MAKENSIS names one)",
        false,
        detect_makensis,
        os -> pkg_plan(os, "makensis";
            route = "`bysl pkg` downloads NSIS $(PkgTool.NSIS_VERSION) when none is " *
                    "found, from $(PkgTool.NSIS_URL), SHA-256 " *
                    "$(PkgTool.NSIS_SHA256) (checked). To use another one, unzip it " *
                    "and set BAYSOL_MAKENSIS to its makensis.exe",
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
