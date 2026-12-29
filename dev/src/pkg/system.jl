# SPDX-License-Identifier: GPL-3.0-or-later

# The host's names and tools: icons, launchers, archive names, 7-Zip, makensis, Node.

# --- the system

"The `(os, arch)` names Node and the notes use: `(\"linux\", \"arm64\")` and the like."
function system_names()
    os = Platform.islinux() ? "linux" : Platform.ismacos() ? "darwin" : "win"
    a = Platform.arch()
    arch = a === :aarch64 ? "arm64" : a === :x86_64 ? "x64" : string(a)
    return os, arch
end

"The URL and archive name of the official Node.js build for this system."
function node_download(version = NODE_VERSION)
    os, arch = system_names()
    ext = os == "win" ? "zip" : os == "darwin" ? "tar.gz" : "tar.xz"
    name = "node-v$version-$os-$arch"
    return "https://nodejs.org/dist/v$version/$name.$ext", name, ext
end

exe(name) = Platform.exe(name)

"""
The icon of the bundle on this system, at its root: `baysol.ico` (Windows), `baysol.icns`
(macOS) or the folder `icons` (Linux: `icons/hicolor/<size>/baysol.png`, which the setup
wizard copies into the user's `hicolor` theme). [`pack_icon`](@ref) writes it: on macOS it
is the hand-made `icons/icon.icns` verbatim, on Windows an `.ico` and on Linux the PNG
sizes of `icons/` as they are.
"""
icon_file(os::Symbol = Platform.os()) =
    os === :windows ? "baysol.ico" : os === :macos ? "baysol.icns" : "icons"

"""
    bundle_icon_problems(bundle, os = Platform.os()) -> Vector{String}

What is wrong with the icon entries at the root of the unpacked bundle folder `bundle` of
the system `os`: its own icon ([`icon_file`](@ref)) must exist and not be empty (Linux:
at least one `icons/hicolor/<size>/baysol.png`, every one non-empty), and the icon
entries of the other systems (`baysol.ico`, `baysol.icns`, `icons`) must be absent. Only
these root-level entries are looked at, never a folder inside the bundle (`julia/`,
`lib/pytools`), whose third-party files may carry any icon.

# Returns
One line per problem; empty when the bundle is right.
"""
function bundle_icon_problems(bundle::AbstractString,
    os::Symbol = Platform.os())::Vector{String}
    os in (:windows, :macos, :linux) || return ["no icon rule for the system $os"]
    problems = String[]
    own = icon_file(os)
    path = joinpath(bundle, own)
    if os === :linux
        pngs = String[]
        hicolor = joinpath(path, "hicolor")
        folders = isdir(hicolor) ? sort(readdir(hicolor)) : String[]
        for size in folders
            png = joinpath(hicolor, size, "baysol.png")
            isfile(png) && push!(pngs, png)
        end
        isempty(pngs) &&
            push!(problems, "the bundle has no icon: no $own/hicolor/<size>/baysol.png")
        for png in pngs
            filesize(png) > 0 || push!(problems, "the icon is empty: $png")
        end
    elseif !isfile(path)
        push!(problems, "the bundle has no icon: $path is missing")
    elseif filesize(path) == 0
        push!(problems, "the icon is empty: $path")
    end
    for other in (:windows, :macos, :linux)
        other === os && continue
        entry = icon_file(other)
        entry == own && continue
        ispath(joinpath(bundle, entry)) &&
            push!(problems, "the $os bundle carries the icon of $other: $entry")
    end
    return problems
end

"""
    check_bundle_icons(bundle, os = this_os()) -> Bool

Fails with every problem of [`bundle_icon_problems`](@ref) in the message.

# Exceptions
`ToolError` when the bundle is wrong.
"""
function check_bundle_icons(bundle::AbstractString, os::Symbol = this_os())::Bool
    problems = bundle_icon_problems(bundle, os)
    need(isempty(problems), "icon check of $bundle: " * join(problems, "; "))
    return true
end

"The largest side of an `.ico` entry (the directory byte is 0 for 256)."
const ICO_MAX = 256

"""
    icon_sizes(dir) -> Vector{Pair{Int,String}}

The hand-made PNG sizes in the root of `dir`, named `icon_NxN.png` (N pixels) or
`icon_NxN@2x.png` (2N pixels), as `pixels => path`, smallest first. Nothing is resized: a
size that has both names takes the plain one. The pixel size in the file name must match
the PNG header.

# Returns
The sizes found, empty if there are none.

# Exceptions
`ErrorException` for a file that is not a PNG of the size its name says.
"""
function icon_sizes(dir::AbstractString)::Vector{Pair{Int,String}}
    found = Dict{Int,String}()
    isdir(dir) || return Pair{Int,String}[]
    for f in sort(readdir(dir))
        m = match(r"^icon_(\d+)x\1(@2x)?\.png$", f)
        m === nothing && continue
        px = parse(Int, m[1]) * (m[2] === nothing ? 1 : 2)
        (haskey(found, px) && m[2] !== nothing) && continue
        path = joinpath(dir, f)
        png_pixels(read(path)) == px || error("icon: $f is not a $(px)x$(px) PNG")
        found[px] = path
    end
    return sort!(collect(found); by = first)
end

"The width of a PNG (and `0` if it is not square or not a PNG), from its header."
function png_pixels(bytes::AbstractVector{UInt8})::Int
    sig = UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
    (length(bytes) >= 24 && bytes[1:8] == sig) || return 0
    w = Int(ntoh(only(reinterpret(UInt32, bytes[17:20]))))
    h = Int(ntoh(only(reinterpret(UInt32, bytes[21:24]))))
    return w == h ? w : 0
end

_le16(n) = collect(reinterpret(UInt8, [htol(UInt16(n))]))
_le32(n) = collect(reinterpret(UInt8, [htol(UInt32(n))]))

"""
    ico_bytes(sizes) -> Vector{UInt8}

An `.ico` file with a PNG entry for each size up to 256 pixels (PNG inside `.ico` is read
by Windows since Vista).

# Returns
The file's bytes.

# Exceptions
`ErrorException` if no size is small enough.
"""
function ico_bytes(sizes)::Vector{UInt8}
    use = [(px, read(path)) for (px, path) in sizes if px <= ICO_MAX]
    isempty(use) && error("icon: no size fits an .ico entry")
    out = UInt8[0, 0, 1, 0]
    append!(out, _le16(length(use)))
    offset = 6 + 16 * length(use)
    for (px, data) in use
        side = px == ICO_MAX ? 0 : px
        append!(out, UInt8[side, side, 0, 0], _le16(1), _le16(32),
            _le32(length(data)), _le32(offset))
        offset += length(data)
    end
    for (_, data) in use
        append!(out, data)
    end
    return out
end

"The hand-made macOS icon in the root of `icons/`, shipped as it is on macOS."
const MAC_ICNS = "icon.icns"

"""
    check_icns(path) -> String

Checks the hand-made `.icns` of macOS: the file exists, starts with `icns`, its length
field matches the file and it holds at least one entry (each entry has a four-letter type
and a length that fits).

# Returns
`path`.

# Exceptions
`ErrorException` naming the problem, for a missing or malformed file.
"""
function check_icns(path::AbstractString)::String
    isfile(path) || error("icon: the macOS icon $path is missing")
    d = read(path)
    (length(d) >= 16 && d[1:4] == codeunits("icns")) ||
        error("icon: $path is not an .icns file (no `icns` header)")
    be(at) = Int(ntoh(only(reinterpret(UInt32, d[at:(at+3)]))))
    be(5) == length(d) ||
        error("icon: $path says $(be(5)) bytes but has $(length(d))")
    entries, i = 0, 9
    while i <= length(d)
        (i + 7 <= length(d) && be(i + 4) >= 8 && i + be(i + 4) - 1 <= length(d)) ||
            error("icon: $path has a broken entry at byte $i")
        entries += 1
        i += be(i + 4)
    end
    entries > 0 || error("icon: $path has no entries")
    return path
end

"""
    icon_bytes(system, dir) -> Vector{UInt8}

The bytes of the icon file for `system` (`:macos`, `:windows` or `:linux`) from the root of
`dir`: on `:macos` the hand-made `icon.icns` of `dir`, checked ([`check_icns`](@ref)) and
otherwise untouched (never replaced by one built from the PNGs); on `:windows` an `.ico` of
the PNG sizes. Linux has no single file (its PNGs go in as they are, see
[`pack_icon`](@ref)).

# Returns
The file's bytes.

# Exceptions
`ErrorException` for a bad macOS icon, no usable PNG size, or a `system` that is not
`:macos` or `:windows`.
"""
function icon_bytes(system::Symbol, dir::AbstractString)::Vector{UInt8}
    system in (:macos, :windows) || error("icon: no single icon file for $system")
    system === :macos && return read(check_icns(joinpath(dir, MAC_ICNS)))
    sizes = icon_sizes(dir)
    isempty(sizes) && error("icon: no icon_NxN.png files in $dir")
    return ico_bytes(sizes)
end

"""
The folder of the `hicolor` theme for a pixel size (the `@2` of 512 is 1024 pixels),
the name the setup wizard looks for under `icons/hicolor` in the bundle.
"""
hicolor_folder(px::Integer) = px == 1024 ? "512x512@2" : "$(px)x$(px)"

"The icon system of this machine, as [`icon_bytes`](@ref) takes it."
icon_system() = Platform.iswindows() ? :windows : Platform.ismacos() ? :macos : :linux

"Whether the icon source of `system` in `dir` is usable (the preflight check)."
function _icon_ready(system::Symbol, dir::AbstractString)::Bool
    system === :macos && return try
        check_icns(joinpath(dir, MAC_ICNS))
        true
    catch
        false
    end
    return !isempty(icon_sizes(dir))
end

"""
    pack_icon(dest, dir; system) -> String

Writes the icon of `system` (default this one) to `dest`: on macOS the hand-made
`icons/icon.icns` of `dir` verbatim, on Windows an `.ico` built from the PNG sizes in the
root of `dir` ([`icon_bytes`](@ref)); on Linux `dest` is a folder that gets those PNGs as
they are, `dest/hicolor/<size>/baysol.png` ([`hicolor_folder`](@ref)).

# Returns
`dest`.

# Exceptions
`ErrorException` as [`icon_bytes`](@ref), and for no PNG size on Linux; nothing is
written then.
"""
function pack_icon(
    dest::AbstractString,
    dir::AbstractString;
    system::Symbol = icon_system(),
)::String
    if system === :linux
        sizes = icon_sizes(dir)
        isempty(sizes) && error("icon: no icon_NxN.png files in $dir")
        for (px, path) in sizes
            folder = mkpath(joinpath(dest, "hicolor", hicolor_folder(px)))
            cp(path, joinpath(folder, "baysol.png"); force = true)
        end
        return dest
    end
    write(dest, icon_bytes(system, dir))
    return dest
end

"The zsh text of the macOS launcher (`BAYSOL.command`), see [`launcher`](@ref)."
const MACOS_LAUNCHER = raw"""
#!/bin/zsh
cd "${0:A:h}" || exit 1
# The Terminal window this script runs in, empty in another terminal or with more tabs.
# Terminal reports stale ttys, so the window is found by a unique title this script sets
# on its own tab (an escape sequence), never by its tty.
window=""
if [[ $TERM_PROGRAM == Apple_Terminal && -t 1 ]]; then
    mark="baysol-launch-$$-$RANDOM"
    printf '\033]0;%s\007' "$mark"
    sleep 0.3
    window=$(/usr/bin/osascript - "$mark" 2>/dev/null <<'END'
on run argv
    tell application "Terminal"
        repeat with w in windows
            try
                if (count of tabs of w) is 1 and name of w contains (item 1 of argv) then
                    return id of w
                end if
            end try
        end repeat
    end tell
    return ""
end run
END
)
    printf '\033]0;BAYSOL\007'
fi
./baysol "$@"
code=$?
# Finder and BAYSOL.app open a window only for this: close it after a clean end, once its
# shell is gone (a shell the user works in stays, and so does its window)
if [[ $window == <-> && ( $code == 0 || $code == 130 || $code == 22 ) ]]; then
    (
        trap "" HUP
        for _ in {1..50}; do
            sleep 0.2
            kill -0 $PPID 2>/dev/null && continue
            sleep 0.5
            /usr/bin/osascript - "$window" <<'END'
on run argv
    tell application "Terminal"
        set w to window id ((item 1 of argv) as integer)
        if (count of tabs of w) is 1 then close w saving no
    end tell
end run
END
            break
        done
    ) </dev/null >/dev/null 2>&1 &!
fi
exit $code
"""

"""
    launcher() -> (file name, text)

The script of this system that starts `baysol` (it opens what the setup wizard
chose, TUI or CLI) from the unpacked folder (a double click on macOS, the menu
entry or a terminal elsewhere): a bash script on Linux, a zsh `.command` file
on macOS, a `.cmd` file on Windows (untested). The macOS one closes the Terminal window that
was opened for it after a clean end; an error, or a shell of the user, keeps it.
"""
function launcher()
    if Platform.iswindows()
        return "baysol.cmd", "@echo off\r\n\"%~dp0bin\\baysol.exe\" %*\r\n"
    elseif Platform.ismacos()
        return "BAYSOL.command", MACOS_LAUNCHER
    end
    return "baysol.sh", POSIX_LAUNCHER
end

"The launcher of Linux (`baysol.sh`): the folder of the script, then the program."
const POSIX_LAUNCHER = raw"""
    #!/usr/bin/env bash
    cd "$(dirname "$(readlink -f "$0")")" || exit 1
    exec ./baysol "$@"
    """

"The semantic version of the root `Project.toml` (`0.5.0`)."
function semver()
    toml = read(joinpath(Common.root(), "Project.toml"), String)
    return match(r"^version\s*=\s*\"([^\"]*)\""m, toml)[1]
end

"""
    archive_name(version, os, arch) -> String

The name of the archive: `baysol-<semver>-<os>-<architecture>.<ext>`, `os` one of `linux`,
`macos`, `windows` and `arch` one of `arm64`, `x64`. The extension is `run` on Linux (a
self-extracting shell script), `exe` on Windows (an NSIS installer) and `dmg` on macOS (an
LZMA-compressed disk image).
"""
archive_name(version, os, arch) =
    "baysol-$version-$os-$arch." * (os == "macos" ? "dmg" : os == "windows" ? "exe" : "run")

"The name of this system (`linux`, `macos` or `windows`) as the archives name it."
function archive_os()
    os, _ = system_names()
    return os == "darwin" ? "macos" : os == "win" ? "windows" : os
end

"The archive name of this system for the version in `Project.toml`."
function this_archive()
    _, arch = system_names()
    return archive_name(semver(), archive_os(), arch)
end

"""
The 7-Zip program that starts: `7zz`, `7z` or `7za` on the PATH first, then the `7za` of the
npm package `7zip-bin` ([`archiver_candidates`](@ref), [`pick_archiver`](@ref); each is
started once to see that it runs: the x64 one cannot start on Intel macOS under Rosetta 2).
The package ships `mac/x64/7za` without the execute bit (only `mac/arm64/7za` has it), so it
is made executable here. `nothing` when none starts; the choice is kept for the run and
logged as `archiver`.
"""
function find_7z()
    ARCHIVER_PATH[] === nothing || return ARCHIVER_PATH[]
    os, arch = system_names()
    bundled = joinpath(Common.root(), "node_modules", "7zip-bin",
        os == "win" ? "win" : os == "darwin" ? "mac" : "linux", arch, exe("7za"))
    if isfile(bundled) && !Platform.iswindows() && !Sys.isexecutable(bundled)
        try
            chmod(bundled, 0o755)
        catch
            # a read-only tree: it then fails the start probe and the chain goes on
        end
    end
    pick =
        pick_archiver(archiver_candidates(; bundled = isfile(bundled) ? bundled : nothing))
    ARCHIVER_PATH[] = pick
    ARCHIVER[] = pick === nothing ? nothing : "7-Zip $pick"
    return pick
end

"""
    find_makensis(; env = ENV, which = Platform.which, program_dirs = ...)
        -> Union{String,Nothing}

The NSIS compiler `makensis` the Windows installer is made with. In order: the file named
by the environment variable `BAYSOL_MAKENSIS` (when it exists), `makensis` on the PATH
(`which`), then the folders `program_dirs` (default: `NSIS` in `ProgramFiles(x86)` and
`ProgramFiles`; a portable unpacked NSIS can be named with the variable). `nothing` when
there is none, which the caller reports; there is no other fallback.
"""
function find_makensis(;
    env = ENV,
    which = Platform.which,
    program_dirs = _nsis_dirs(),
)::Union{String,Nothing}
    named = get(env, "BAYSOL_MAKENSIS", "")
    isempty(named) || isfile(named) && return String(named)
    p = which("makensis")
    p === nothing || return String(p)
    for d in program_dirs
        f = joinpath(d, "makensis.exe")
        isfile(f) && return f
    end
    return nothing
end

"The `NSIS` folders of `ProgramFiles(x86)` and `ProgramFiles` (those that are set)."
_nsis_dirs() = [
    joinpath(ENV[v], "NSIS") for
    v in ("ProgramFiles(x86)", "ProgramFiles") if haskey(ENV, v)
]

"""
    node_tool(name; modules = joinpath(Common.root(), "node_modules")) -> String

The program `name` of the npm packages (`node_modules/.bin/name`). On Windows `.bin/name`
is a shell script that cannot be spawned, and `name.cmd` is the shim that can, so that one
is taken when it exists (npm writes it only on Windows).
"""
function node_tool(name::AbstractString; modules = joinpath(Common.root(), "node_modules"))
    shim = joinpath(modules, ".bin", name * ".cmd")
    return isfile(shim) ? shim : joinpath(modules, ".bin", name)
end

"""
    node_program(node_dir) -> String

The `node` program of an unpacked official Node.js build: `node.exe` in the top folder on
Windows (the archive is a zip), `bin/node` elsewhere.
"""
node_program(node_dir::AbstractString) =
    Platform.iswindows() ? joinpath(node_dir, exe("node")) :
    joinpath(node_dir, "bin", exe("node"))

"""
    unpack_command(archive, dir) -> Union{Cmd,Nothing}

The command that unpacks the Node.js `archive` into `dir`: 7-Zip for a `.zip` (the `tar`
on a Windows PATH may be Git's GNU tar, which cannot read a zip), `tar` otherwise; `nothing`
for a zip when no 7-Zip is found.
"""
function unpack_command(archive::AbstractString, dir::AbstractString)
    if endswith(archive, ".zip")
        seven = find_7z()
        seven === nothing && return nothing
        return `$seven x -y $("-o" * dir) $archive`
    end
    return `tar -xf $archive -C $dir`
end

"""
    download_retry(url, dest; tries = 3)

Downloads `url` to the file `dest`. A failed
download runs again, up to `tries` times in all.

# Exceptions
The last error of `Downloads.download` when every try fails.
"""
function download_retry(url::AbstractString, dest::AbstractString; tries::Int = 3)
    for attempt in 1:tries
        try
            return Downloads.download(url, dest)
        catch
            attempt == tries && rethrow()
            rm(dest; force = true)
            sleep(5attempt)
        end
    end
end
