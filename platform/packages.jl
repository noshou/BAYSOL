# SPDX-License-Identifier: GPL-3.0-or-later

# `Platform`: the package managers, the package names and the install commands.

# ---- package managers ------------------------------------------------------------------

"""
Everything about each package manager, one row each, in the order of preference:

- `systems`: where it is looked for (`brew` on Linux is Linuxbrew); `flatpak` and `snap`
  are never the native one: they serve a tool that has no native package.
- `program`: its presence shows the manager is installed.
- `admin`: its install command needs administrator rights (`choco`: an elevated shell).
- `refresh`: what the Linux `.run` header runs first, for a manager that cannot install
  from the empty or stale index of a fresh system. (Not `pacman`: refreshing without
  upgrading everything is unsupported there.)
- `install`, `after`: the command's words before and after the package names.
- `owner`: how its database says it installed a file, asked about the shell when a machine
  has several managers, so that the system says which one is its own. No distribution is
  named. (`dnf` and `zypper` share the rpm database: there the row order decides.)
- `offer`: the Linux `.run` header offers to run the command (root, no build, no profile of
  its own); otherwise it only prints it.
"""
const MANAGER_TABLE = let
    row(manager, systems, program, install; admin = false, owner = "", offer = false,
        after = "", refresh = "") =
        (; manager, systems, program, install = split(install), after = split(after),
            admin, owner = split(owner), offer, refresh)
    linux, rpm = (:linux,), "rpm -qf"
    root = (; admin = true, offer = true)
    (
        row(:apt, linux, "apt-get", "apt-get install -y"; root..., owner = "dpkg -S",
            refresh = "apt-get update"),
        row(:dnf, linux, "dnf", "dnf install -y"; root..., owner = rpm),
        row(:yum, linux, "yum", "yum install -y"; root..., owner = rpm),
        row(:pacman, linux, "pacman", "pacman -S --needed --noconfirm"; root...,
            owner = "pacman -Qo"),
        row(:zypper, linux, "zypper", "zypper --non-interactive install"; root...,
            owner = rpm),
        row(:apk, linux, "apk", "apk add"; root..., owner = "apk info -W",
            refresh = "apk update"),
        row(:xbps, linux, "xbps-install", "xbps-install -Sy"; root...,
            owner = "xbps-query -o"),
        row(:emerge, linux, "emerge", "emerge --ask=n --noreplace"; admin = true,
            owner = "portageq owners /"),
        row(:guix, linux, "guix", "guix install"),
        row(:nix, linux, "nix", "nix profile install"),
        row(:brew, (:linux, :macos), "brew", "brew install"),
        row(:flatpak, linux, "flatpak",
            "flatpak install --user -y --noninteractive flathub"),
        row(:snap, linux, "snap", "snap install"; admin = true),
        row(:port, (:macos,), "port", "port -N install"; admin = true),
        row(:winget, (:windows,), "winget", "winget install --id";
            after = "-e --silent --accept-package-agreements --accept-source-agreements",
        ),
        row(:choco, (:windows,), "choco", "choco install -y"; admin = true),
        row(:scoop, (:windows,), "scoop", "scoop install"),
    )
end

# The columns of the table, as the code asks for them.
const MANAGERS = Dict(
    s => [r.manager for r in MANAGER_TABLE if s in r.systems] for
    s in (:linux, :macos, :windows)
)
const MANAGER_PROGRAMS = Dict(r.manager => r.program for r in MANAGER_TABLE)
const ADMIN_MANAGERS = Tuple(r.manager for r in MANAGER_TABLE if r.admin)
const INSTALL_SHAPES =
    Dict(r.manager => (String.(r.install), String.(r.after)) for r in MANAGER_TABLE)
const REFRESH_COMMANDS =
    Dict(r.manager => r.refresh for r in MANAGER_TABLE if !isempty(r.refresh))
const OWNER_QUERIES =
    Dict(r.manager => String.(r.owner) for r in MANAGER_TABLE if !isempty(r.owner))

"""
    owns_shell(manager; which = which, run) -> Bool

Whether the package database of `manager` lists the shell `sh` among its files, which makes
it the manager the system was installed with (see `OWNER_QUERIES`).

# Returns
`false` also when there is no query for the manager or its program is missing.

# Exceptions
None.
"""
function owns_shell(manager::Symbol; which = which,
    run = cmd -> success(pipeline(ignorestatus(cmd); stdout = devnull, stderr = devnull)),
)::Bool
    query = get(OWNER_QUERIES, manager, nothing)
    shell = which("sh")
    (query === nothing || shell === nothing || which(query[1]) === nothing) && return false
    file = ispath(shell) ? realpath(shell) : shell
    # a database can know the file without the `/usr` of a merged system
    return any(f -> run(`$query $f`), unique([file, replace(file, r"^/usr" => "")]))
end

"The words of `ID` and then of `ID_LIKE` in the os-release `text`, lower case."
function osrelease_ids(text::AbstractString)::Vector{String}
    ids = String[]
    for key in ("ID", "ID_LIKE")
        m = match(Regex("^$key=(.*)\$", "m"), text)
        m === nothing && continue
        words = strip(strip(m[1]), ['"', '\''])
        append!(ids, split(lowercase(words), ' '; keepempty = false))
    end
    return ids
end

"""
    package_managers(system = os(); preferred, which, owns, env) -> Vector{Symbol}

The package managers usable on `system`, preferred first, those whose program `which`
finds. `preferred` is the user's choice (default: `env["BAYSOL_PACKAGE_MANAGER"]`): when
it is one of the managers found it comes first, any other value is ignored.
Windows: `winget`, `choco`, `scoop` (the others follow the preferred one in this order);
macOS: `brew`, `port`. Linux: the one native manager of the system, then `flatpak` and
`snap` when installed (`preferred` can only order those two). The native one is the manager
found; of several, the first whose database `owns` the shell ([`owns_shell`](@ref)), else
the first in the order of `MANAGERS` (`nix` and `brew` come last, so they are chosen only
when no other is there). Empty when there is none.

# Returns
The managers, the one to use first.
"""
function package_managers(system::Symbol = os();
    env = ENV, preferred::Union{Symbol,Nothing} = preference(env),
    which = which, owns = m -> owns_shell(m; which))::Vector{Symbol}
    haskey(MANAGERS, system) || return Symbol[]
    found = [m for m in MANAGERS[system] if which(MANAGER_PROGRAMS[m]) !== nothing]
    if system != :linux
        preferred in found && return unique([preferred; found])
        return found
    end
    apps = [m for m in (:flatpak, :snap) if m in found]
    preferred in apps && (apps = unique([preferred; apps]))
    natives = filter(!in(apps), found)
    :dnf in natives && filter!(!=(:yum), natives)
    isempty(natives) && return apps
    i = length(natives) > 1 ? findfirst(owns, natives) : nothing
    return [natives[something(i, 1)]; apps]
end

"The preference of `env[\"BAYSOL_PACKAGE_MANAGER\"]`, or `nothing`."
function preference(env = ENV)::Union{Symbol,Nothing}
    name = get(env, "BAYSOL_PACKAGE_MANAGER", "")
    return isempty(name) ? nothing : Symbol(name)
end

"""
    preference_note(system, preferred; kw...) -> String

One line that says why `preferred` (a manager name the user set) is not used on `system`:
empty when it is `nothing` or in effect; `kw` as for [`package_managers`](@ref).
"""
function preference_note(system::Symbol, preferred; kw...)::String
    preferred === nothing && return ""
    managers = package_managers(system; preferred, kw...)
    !isempty(managers) &&
        (system == :linux ? preferred in managers :
         first(managers) == preferred) && return ""
    known = get(MANAGERS, system, Symbol[])
    return preferred in known ?
           "the package manager $preferred is not installed; ignored" :
           "$preferred is not a package manager of $system (one of: " *
           join(known, ", ") * "); ignored"
end

"""
    package_manager(system = os(); which, owns, env) -> Symbol

The preferred manager of [`package_managers`](@ref), `:unknown` when there is none.
"""
function package_manager(system::Symbol = os(); kw...)::Symbol
    managers = package_managers(system; kw...)
    return isempty(managers) ? :unknown : first(managers)
end

"Whether the install command of `manager` needs administrator rights for the user `uid`."
needs_admin(manager::Symbol; uid = uid())::Bool = manager in ADMIN_MANAGERS && uid != 0

"""
    admin_prefix(system = os(); which, uid) -> Vector{String}

The words that put a command in front of administrator rights: none on Windows (an elevated
shell) and for root, else `["sudo"]`, or `["doas"]` when only `doas` is found.
"""
function admin_prefix(system::Symbol = os(); which = which, uid = uid())::Vector{String}
    (system == :windows || uid == 0) && return String[]
    which("sudo") === nothing && which("doas") !== nothing && return ["doas"]
    return ["sudo"]
end

# One row per tool, one cell per manager: `manager=names` (names separated by blanks,
# the words after `apt-get install -y`); `linux=` sets the nine native Linux managers apt,
# dnf, pacman, zypper, apk, xbps, emerge, guix and nix at once, later cells override earlier
# ones; `yum` takes the names of `dnf`. A manager without a cell has no package for the
# tool. The names were read from the package indexes of the managers on 2026-12-01 (Debian
# 13, Ubuntu 24.04, Fedora 44, Rocky 10, Arch, openSUSE Tumbleweed/Leap 16, Alpine 3.24,
# Void, nixpkgs unstable, Gentoo, Guix, Homebrew, MacPorts, winget, Chocolatey, Scoop,
# Flathub); not verified: the files a package installs on Void and Gentoo, `llvm-strip` in
# the nix and Guix packages, `7zz` in the Void and Homebrew packages. A `scoop` name with a
# bucket (`extras/NAME`) needs `scoop bucket add extras` first (see `install_commands`).
const PACKAGE_ROWS = [
    "git" =>
        "linux=git; emerge=dev-vcs/git; brew=git; port=git; winget=Git.Git; " *
        "choco=git; scoop=git",
    "curl" =>
        "linux=curl; emerge=net-misc/curl; brew=curl; port=curl; " *
        "winget=cURL.cURL; choco=curl; scoop=curl",
    "tar" => "linux=tar; nix=gnutar; emerge=app-arch/tar; port=gnutar",
    "tail" =>
        "linux=coreutils; emerge=sys-apps/coreutils; brew=coreutils; " *
        "port=coreutils",
    "gzip" => "linux=gzip; emerge=app-arch/gzip; brew=gzip; port=gzip",
    "xz" => "linux=xz; apt=xz-utils; emerge=app-arch/xz-utils; brew=xz; port=xz",
    "gcc" =>
        "apt=build-essential; dnf=gcc make; pacman=base-devel; zypper=gcc make; " *
        "apk=build-base; xbps=base-devel; nix=gcc gnumake; " *
        "emerge=sys-devel/gcc dev-build/make; guix=gcc-toolchain make; " *
        "winget=BrechtSanders.WinLibs.POSIX.UCRT; choco=mingw; scoop=gcc",
    "llvm-strip" =>
        "linux=llvm; emerge=llvm-core/llvm; brew=llvm; port=llvm-22; " *
        "winget=LLVM.LLVM; choco=llvm; scoop=llvm",
    "7z" =>
        "linux=7zip; nix=_7zz; emerge=app-arch/7zip; brew=sevenzip; port=7zip; " *
        "winget=7zip.7zip; choco=7zip; scoop=7zip",
    "pdftocairo" =>
        "linux=poppler-utils; pacman=poppler; zypper=poppler-tools; " *
        "emerge=app-text/poppler; guix=poppler; brew=poppler; port=poppler; " *
        "winget=oschwartz10612.Poppler; choco=poppler; scoop=poppler",
    "node" =>
        "dnf=nodejs24 nodejs24-npm; pacman=nodejs-lts-krypton npm; " *
        "zypper=nodejs24 npm24; apk=nodejs npm; xbps=nodejs; nix=nodejs_24; " *
        "brew=node; port=nodejs24 npm11; winget=OpenJS.NodeJS",
    "uv" => "brew=uv; port=uv; winget=astral-sh.uv; choco=uv; scoop=uv",
    "makensis" => "apt=nsis; winget=NSIS.NSIS; choco=nsis; scoop=extras/nsis; port=nsis",
    "foot" => "linux=foot; emerge=gui-terms/foot; flatpak=page.codeberg.dnkl.foot",
    "wezterm" =>
        "pacman=wezterm; zypper=wezterm; apk=wezterm; xbps=wezterm; " *
        "nix=wezterm; emerge=x11-terms/wezterm; guix=wezterm; " *
        "flatpak=org.wezfurlong.wezterm; brew=--cask wezterm; port=wezterm; " *
        "winget=wez.wezterm; choco=wezterm; scoop=extras/wezterm",
    "windows-terminal" =>
        "winget=Microsoft.WindowsTerminal; " *
        "choco=microsoft-windows-terminal; " *
        "scoop=extras/windows-terminal",
    "iterm2" => "brew=--cask iterm2; port=iTerm2",
    "applesauce" => "brew=Dr-Emann/homebrew-tap/applesauce",
    "flatpak" =>
        "apt=flatpak; dnf=flatpak; pacman=flatpak; zypper=flatpak; " *
        "apk=flatpak; xbps=flatpak; emerge=sys-apps/flatpak; guix=flatpak",
    "snap" => "apt=snapd; dnf=snapd; emerge=app-containers/snapd",
    # fuse3: `fusermount3`, the helper the `squashfs` .run needs at every start. Names read
    # from Repology (libfuse) on 2026-12-04: fuse3 in Debian 13, Ubuntu 24.04, Fedora, Arch,
    # openSUSE, Alpine, Void and nixpkgs; sys-fs/fuse (slot 3) in Gentoo; fuse in Guix. Not
    # verified: Rocky/RHEL 10 (fuse3 assumed), the setuid bit of fusermount3 on Guix.
    "fuse3" => "linux=fuse3; emerge=sys-fs/fuse; guix=fuse",
    # libatomic: the library `baysol-tui` needs; apt, dnf, zypper, pacman and apk names are
    # from memory, not verified against the indexes (xbps: found missing by the Void clean
    # room); emerge, guix and nix: none yet.
    "libatomic" =>
        "apt=libatomic1; dnf=libatomic; yum=libatomic; zypper=libatomic1; " *
        "pacman=gcc-libs; apk=libatomic; xbps=libatomic",
    "zsh" => "linux=zsh; emerge=app-shells/zsh; brew=zsh; port=zsh",
    "awk" => "linux=gawk; emerge=sys-apps/gawk; brew=gawk; port=gawk",
    "bash" => "linux=bash; emerge=app-shells/bash; brew=bash; port=bash",
    "cmake" => "winget=Kitware.CMake; choco=cmake; scoop=cmake; brew=cmake; port=cmake",
    "opencl" =>
        "apt=ocl-icd-libopencl1 mesa-opencl-icd; dnf=ocl-icd mesa-libOpenCL; " *
        "pacman=ocl-icd opencl-mesa",
    "latex" =>
        "apt=texlive-latex-recommended texlive-latex-extra texlive-pictures " *
        "texlive-luatex texlive-xetex; " *
        "dnf=texlive-scheme-basic texlive-luahbtex texlive-xetex " *
        "texlive-standalone texlive-pgfplots texlive-xcolor texlive-fontspec " *
        "texlive-unicode-math; " *
        "pacman=texlive-bin texlive-basic texlive-latex texlive-luatex " *
        "texlive-latexextra texlive-pictures texlive-latexrecommended " *
        "texlive-xetex; " *
        "zypper=texlive-scheme-basic texlive-latex-bin texlive-luatex-bin " *
        "texlive-xetex-bin texlive-standalone texlive-pgf texlive-pgfplots " *
        "texlive-xcolor texlive-fontspec texlive-unicode-math; " *
        "apk=texlive texlive-luatex texlive-xetex texmf-dist-latexextra " *
        "texmf-dist-pictures texmf-dist-latexrecommended; xbps=texlive; " *
        "nix=texliveMedium; " *
        "emerge=dev-texlive/texlive-latex dev-texlive/texlive-latexextra " *
        "dev-texlive/texlive-pictures dev-texlive/texlive-latexrecommended " *
        "dev-texlive/texlive-luatex dev-texlive/texlive-xetex; " *
        "guix=texlive-bin texlive-scripts texlive-luatex texlive-xetex " *
        "texlive-luaotfload texlive-standalone texlive-pgf texlive-pgfplots " *
        "texlive-xcolor texlive-fontspec texlive-unicode-math " *
        "texlive-lualatex-math; " *
        "port=texlive-latex texlive-latex-extra texlive-latex-recommended " *
        "texlive-pictures texlive-luatex texlive-xetex",
]

"""
The tools that RHEL-likes (Rocky, Alma, RHEL 10) have no package for in their
repositories (`foot`): its install route is text only.
"""
const RHEL_NONE = ("foot",)

"""
The tools that RHEL-likes have only in EPEL 10 (`dnf install epel-release`): `7z`, `uv` and
the LaTeX packages.
"""
const RHEL_EPEL = ("7z", "uv", "latex", "opencl")

const NATIVE_LINUX = (:apt, :dnf, :pacman, :zypper, :apk, :xbps, :emerge, :guix, :nix)

# manager => package names, per tool.
const PACKAGES = let table = Dict{String,Dict{Symbol,Vector{String}}}()
    for (tool, cells) in PACKAGE_ROWS
        row = Dict{Symbol,Vector{String}}()
        for cell in split(cells, ';')
            key, names = split(strip(cell), '='; limit = 2)
            for m in (key == "linux" ? NATIVE_LINUX : (Symbol(key),))
                row[m] = split(names)
            end
        end
        haskey(row, :dnf) && (row[:yum] = row[:dnf])
        table[tool] = row
    end
    table
end

"The tool ids of the package table."
package_tools() = first.(PACKAGE_ROWS)

"""
    package_names(tool, manager) -> Union{Vector{String},Nothing}

The package names that bring `tool` in with `manager`; `nothing` when it has no package.
"""
package_names(tool::AbstractString, manager::Symbol) =
    get(get(PACKAGES, tool, Dict{Symbol,Vector{String}}()), manager, nothing)

"""
    app_note(system, tool, managers; which) -> String

On Linux, for a `tool` that is a flatpak or snap app: the note that it is there, with the
command that installs the missing manager (`flatpak`, `snap`) through the native one (the
first of `managers`); shown, never run. Empty elsewhere and for a tool without such an app.
"""
function app_note(system::Symbol, tool::AbstractString, managers; which = which)::String
    system == :linux || return ""
    notes = String[]
    for m in (:flatpak, :snap)
        (m in managers || package_names(tool, m) === nothing) && continue
        text = "$tool is also on $m"
        native = isempty(managers) ? nothing : first(managers)
        cmd = native === nothing ? nothing : install_command(string(m), native)
        if cmd !== nothing
            needs_admin(native) && (cmd = vcat(admin_prefix(system; which), cmd))
            text *= "; to use it install $m first: " * join(cmd, " ")
        end
        push!(notes, text)
    end
    return join(notes, "\n    ")
end

"""
    rhel_like(osrelease) -> Bool

Whether the os-release text `osrelease` is that of a RHEL-like (`rhel`, `centos`, `rocky`,
`almalinux`, `ol` in `ID` or `ID_LIKE`): its repositories lack some packages
([`RHEL_NONE`](@ref), [`RHEL_EPEL`](@ref)).
"""
rhel_like(osrelease::AbstractString)::Bool =
    any(in(("rhel", "centos", "rocky", "almalinux", "ol")), osrelease_ids(osrelease))

"""
    install_command(tool, manager; rhel = false) -> Union{Vector{String},Nothing}

The argument vector that installs `tool` with `manager`, without an administrator prefix
(see [`needs_admin`](@ref) and [`admin_prefix`](@ref)); `nothing` when the tool has no
package for `manager`, or, with `rhel` (see [`rhel_like`](@ref)), when RHEL-likes lack it.
"""
function install_command(tool::AbstractString, manager::Symbol; rhel::Bool = false)
    names = package_names(tool, manager)
    names === nothing && return nothing
    rhel && tool in RHEL_NONE && manager in (:dnf, :yum) && return nothing
    return install_words(manager, names)
end

"""
    install_commands(tool, manager; rhel = false) -> Vector{Vector{String}}

The commands that install `tool` with `manager`: [`install_command`](@ref), preceded by
`scoop bucket add extras` for a Scoop package of that bucket. Empty without a package.
"""
function install_commands(tool::AbstractString, manager::Symbol; rhel::Bool = false)
    cmd = install_command(tool, manager; rhel)
    cmd === nothing && return Vector{String}[]
    bucket = manager == :scoop && any(startswith("extras/"), cmd)
    return bucket ? [["scoop", "bucket", "add", "extras"], cmd] : [cmd]
end

"""
    repo_note(tool, manager; rhel = false) -> String

The note for a package that needs more than the manager's default repositories: on a
RHEL-like, EPEL 10. Empty otherwise.
"""
repo_note(tool::AbstractString, manager::Symbol; rhel::Bool = false)::String =
    rhel && manager in (:dnf, :yum) && tool in RHEL_EPEL ?
    "RHEL-likes: enable EPEL 10 first (dnf install epel-release); $tool is there" : ""

"The install command of `manager` for the package `names` (no administrator prefix)."
function install_words(manager::Symbol, names)
    head, tail = INSTALL_SHAPES[manager]
    return vcat(head, manager == :nix ? "nixpkgs#" .* names : names, tail)
end

"""
    bootstrap(system = os()) -> NamedTuple

How to get a package manager on `system` when there is none: the `manager`, its official
install `command` (`nothing` when there is no command to run), whether it needs `admin`
rights and a `text`. Homebrew on macOS and Scoop on Windows are installed by their
official scripts, run as the user; every other manager comes with the system or is
installed by hand, as the text says. Nothing is built from source.
"""
function bootstrap(system::Symbol = os())
    if system == :macos
        return (manager = :brew, admin = false,
            command = ["/bin/bash", "-c",
                "script=\$(curl -fsSL " *
                "https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh) " *
                "&& exec /bin/bash -c \"\$script\""],
            text = "Homebrew (https://brew.sh): its installer asks for your password; " *
                   "MacPorts (https://www.macports.org/install.php) is the alternative")
    elseif system == :windows
        return (manager = :scoop, admin = false,
            command = ["powershell", "-NoProfile", "-Command",
                "Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope " *
                "CurrentUser -Force; Invoke-RestMethod -Uri https://get.scoop.sh | " *
                "Invoke-Expression"],
            text = "winget comes with Windows (App Installer): update App Installer in " *
                   "the Microsoft Store; Scoop (https://scoop.sh) installs for the " *
                   "user; Chocolatey (https://chocolatey.org/install) needs an " *
                   "elevated shell")
    elseif system == :linux
        return (manager = :unknown, admin = false, command = nothing,
            text = "the package manager comes with the distribution (apt, dnf, " *
                   "pacman, zypper, apk, xbps, emerge, guix, nix); snap: install " *
                   "snapd with it (https://snapcraft.io/docs/installing-snapd); " *
                   "flatpak: install the package flatpak (https://flatpak.org/setup/)")
    end
    return (manager = :unknown, admin = false, command = nothing,
        text = "no package manager is known for this system")
end
