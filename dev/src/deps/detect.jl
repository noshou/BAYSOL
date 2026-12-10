# SPDX-License-Identifier: LGPL-3.0-or-later

# The usage text and the detectors: programs, versions, modules, memory, RDKit.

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

# The NSIS compiler `makensis`, which `bysl pkg` uses to build the Windows installer. It is
# the file named by `BAYSOL_MAKENSIS`, else on the PATH, else in an `NSIS` folder of
# Program Files (`hints`; `env` is the environment).
function detect_makensis(;
    env = ENV,
    which = Platform.which,
    hints = [
        joinpath(get(ENV, "ProgramFiles(x86)", ""), "NSIS"),
        joinpath(get(ENV, "ProgramFiles", ""), "NSIS"),
    ],
    store = PkgTool.nsis_store(),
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
    f = joinpath(store, "unpacked", PkgTool.NSIS_PROGRAM)
    isfile(f) && return true, f
    return false,
    "makensis is not on the PATH, in Program Files\\NSIS, or named by " *
    "BAYSOL_MAKENSIS; `bysl pkg` downloads it when it is missing"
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
