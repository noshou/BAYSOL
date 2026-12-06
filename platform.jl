# SPDX-License-Identifier: LGPL-3.0-or-later

"""
    Platform

Operating-system detection and the helpers that depend on it: `os`/`arch` and the
`is...` predicates, the executable name, the `PATH` separator, a `which` that sees
Windows app-execution aliases, the data, cache, config and runtime folders, the shell,
the library search variable, the user id and the package managers (detection, the
package-name table, install commands).
"""
module Platform

"""
    iswindows() -> Bool

Whether this is Windows.
"""
iswindows() = Sys.iswindows()

"""
    ismacos() -> Bool

Whether this is macOS.
"""
ismacos() = Sys.isapple()

"""
    isx64() -> Bool

Whether this Julia is an x86_64 build, on any system (Intel and AMD processors, and an Apple
Silicon Mac running the x86_64 build under Rosetta 2).
"""
isx64() = Sys.ARCH === :x86_64

"""
    ismacosx64() -> Bool

Whether this is macOS on an x86_64 Julia: an Intel Mac, or an Apple Silicon Mac running the
x86_64 build under Rosetta 2.
"""
ismacosx64() = ismacos() && isx64()

"""
    isrosetta() -> Bool

Whether this process is an x86_64 program translated by Rosetta 2 on an Apple Silicon Mac
(the kernel's `sysctl.proc_translated` is 1). `false` on every other system, and on an
Intel Mac, where the x86_64 program is native.
"""
function isrosetta()::Bool
    ismacosx64() || return false
    translated = Ref{Cint}(0)
    size = Ref{Csize_t}(sizeof(Cint))
    status = ccall(:sysctlbyname, Cint,
        (Cstring, Ref{Cint}, Ref{Csize_t}, Ptr{Cvoid}, Csize_t),
        "sysctl.proc_translated", translated, size, C_NULL, 0)
    return status == 0 && translated[] == 1
end

"""
    islinux() -> Bool

Whether this is Linux.
"""
islinux() = Sys.islinux()

"""
    islinuxx64() -> Bool

Whether this is Linux on an x86_64 Julia (the counterpart of [`ismacosx64`](@ref)).
"""
islinuxx64() = islinux() && isx64()

"""
    isarm64() -> Bool

Whether this Julia is an aarch64 build, on any system (Apple Silicon, Linux on ARM, Windows
on ARM).
"""
isarm64() = Sys.ARCH === :aarch64

"""
    iswindowsx64() -> Bool

Whether this is Windows on an x86_64 Julia: the only Windows target
that is built (Windows on ARM runs the x64 package through emulation).
"""
iswindowsx64() = iswindows() && isx64()

"""
    islinuxarm64() -> Bool

Whether this is Linux on an aarch64 Julia (the counterpart of [`islinuxx64`](@ref)).
"""
islinuxarm64() = islinux() && isarm64()

"""
    iswsl(system = os(); release = kernel_release()) -> Bool

Whether this is Linux under WSL: the kernel release says `microsoft`. `false` on every other
system. The Windows programs of a WSL machine are reached through [`wsl_exe`](@ref).
"""
function iswsl(system::Symbol = os(); release::AbstractString = kernel_release())::Bool
    return system === :linux && occursin("microsoft", lowercase(release))
end

"""
    windows_session(system = os(); query = process_session_id) -> Union{Int,Nothing}

The Windows session of this process: 0 for services, `ssh` and WMI (no desktop), 1 and up
for a logged-on desktop. `nothing` on every other system or when Windows does not say.
"""
function windows_session(system::Symbol = os(); query = process_session_id)
    return system === :windows ? query() : nothing
end

"The session id of this process (`ProcessIdToSessionId`), or `nothing`."
function process_session_id()::Union{Int,Nothing}
    id = Ref{UInt32}(0)
    ok = ccall((:ProcessIdToSessionId, "kernel32"), stdcall, Int32,
        (UInt32, Ref{UInt32}), UInt32(getpid()), id)
    return ok == 0 ? nothing : Int(id[])
end

"""
    ismacosarm64() -> Bool

Whether this is macOS on an aarch64 Julia: Apple Silicon running the native build.
"""
ismacosarm64() = ismacos() && isarm64()

"""
    isunix() -> Bool

Whether this is a Unix-like system (Linux, macOS, BSD): POSIX signals and permissions,
sockets as files, symbolic links without privileges.
"""
isunix() = Sys.isunix()

"""
    os() -> Symbol

The system: `:windows`, `:macos`, `:linux` or `:other`.
"""
os() = iswindows() ? :windows : ismacos() ? :macos : islinux() ? :linux : :other

"""
    arch() -> Symbol

The processor architecture of this Julia (`:x86_64`, `:aarch64`, ...).
"""
arch() = Sys.ARCH

"""
    describe() -> String

The system and the Julia target triple for a log (`"Linux x86_64-linux-gnu"`).
"""
describe() = string(Sys.KERNEL, " ", Sys.MACHINE)

"""
    exe(name) -> String

The file name of the executable `name`: `name.exe` on Windows, `name` elsewhere.
"""
exe(name::AbstractString) = iswindows() ? string(name, ".exe") : String(name)

"""
    program(bundle) -> String

The path of the `baysol` program in the bundle folder `bundle`: `bundle\\bin\\baysol.exe` on
Windows, `bundle/baysol` elsewhere. Julia looks for the artifact folders its libraries ask
for in `../share/julia` of the folder of libjulia; on Windows that folder is the one of the
program (there is no RUNPATH), so the program and its DLLs live in `bin` and the folders
are in `share` of the bundle (on Linux and macOS libjulia is in `julia/`).
"""
program(bundle::AbstractString, system::Symbol = os()) =
    system === :windows ? joinpath(bundle, "bin", "baysol.exe") :
    joinpath(bundle, "baysol")

"The separator of the entries of `PATH` and the like: `;` on Windows, `:` elsewhere."
const PATH_SEP = iswindows() ? ';' : ':'

"The characters that separate folders in a path as a user types it."
const DIR_SEPARATORS = iswindows() ? ['/', '\\'] : ['/']

"""
    which(name) -> Union{String,Nothing}

The path of the program `name` on the `PATH`, or `nothing`. `Sys.which` cannot see the
programs that Windows runs through an app-execution alias (juliaup's `julia.exe` in
`...\\Microsoft\\WindowsApps` is one: it is a reparse point, not a file), so on Windows a
name that `Sys.which` misses is looked up in the listing of every `PATH` folder.
"""
function which(name::AbstractString)::Union{String,Nothing}
    found = Sys.which(name)
    found === nothing || return found
    iswindows() || return nothing
    return _find_listed(split(get(ENV, "PATH", ""), PATH_SEP; keepempty = false), name)
end

# The file `name` in the listing of one of `dirs`, matched without regard to case (a Windows
# file system ignores it). A name without an extension also matches `name.exe`, `name.cmd`
# and `name.bat`, in that order, so that the `npm.cmd` beside the extensionless `npm` shell
# script (which Windows cannot start) is the one found. Windows only; `nothing` elsewhere.
function _find_listed(dirs, name::AbstractString)::Union{String,Nothing}
    iswindows() || return nothing
    basename(name) == name || return nothing
    lower = lowercase(name)
    wanted =
        any(endswith(lower, e) for e in (".exe", ".cmd", ".bat", ".com")) ? [lower] :
        [lower * ".exe", lower * ".cmd", lower * ".bat"]
    for dir in dirs
        isdir(dir) || continue
        entries = try
            readdir(dir)
        catch
            continue
        end
        for file in wanted
            i = findfirst(e -> lowercase(e) == file, entries)
            i === nothing || return joinpath(dir, entries[i])
        end
    end
    return nothing
end

"""
    tool_dirs(; env = ENV) -> Vector{String}

The folders in which an installer puts a developer tool without adding the folder to the
`PATH`, the ones that exist: on Windows the `7-Zip` and `LLVM/bin` folders of the Program
Files folders (`ProgramFiles`, `ProgramW6432` and `ProgramFiles(x86)`), on macOS Homebrew's
`bin` folders and its `llvm` one; none on Linux (the package managers there use the `PATH`).
"""
function tool_dirs(; env = ENV)::Vector{String}
    dirs = String[]
    if iswindows()
        for var in ("ProgramFiles", "ProgramW6432", "ProgramFiles(x86)")
            base = get(env, var, "")
            isempty(base) && continue
            append!(dirs, (joinpath(base, "7-Zip"), joinpath(base, "LLVM", "bin")))
        end
    elseif ismacos()
        append!(
            dirs,
            ("/opt/homebrew/bin", "/usr/local/bin", "/opt/homebrew/opt/llvm/bin",
                "/usr/local/opt/llvm/bin"),
        )
    end
    return unique(filter(isdir, dirs))
end

"""
    find_tool(names...; dirs = tool_dirs()) -> Union{String,Nothing}

The path of the first of the programs `names` that is on the `PATH` (see [`which`](@ref)),
else the first found in `dirs` (see [`tool_dirs`](@ref)); `nothing` if none. For the
tools the developer tools run by their full path, so that an installed 7-Zip or LLVM that
is not on the `PATH` still works. Use `which` where being on the `PATH` is the question.
"""
function find_tool(names::AbstractString...; dirs = tool_dirs())::Union{String,Nothing}
    for name in names
        found = which(name)
        found === nothing || return found
    end
    for name in names, dir in dirs
        for candidate in (exe(name), name)
            path = joinpath(dir, candidate)
            isfile(path) && return path
        end
    end
    return nothing
end

"""
    posix_tool_dirs(system = os(); env = ENV, git = which("git")) -> Vector{String}

The folders of the POSIX tools (`bash`, `zsh`, `sh`, `tar`, `xz`, `awk`, `sed`, ...) that
exist. On Windows: `usr\\bin` and `mingw64\\bin` of Git for Windows (found from `git`, else
in the Program Files folders) and `usr\\bin` of MSYS2 (`C:\\msys64`). The System32
`bash.exe` (a WSL launcher) and `tar.exe` (bsdtar) are not among them. None elsewhere:
the `PATH` holds them.
"""
function posix_tool_dirs(
    system::Symbol = os();
    env = ENV,
    git = which("git"),
)::Vector{String}
    system == :windows || return String[]
    roots = String[]
    git === nothing || push!(roots, dirname(dirname(git)))
    for var in ("ProgramFiles", "ProgramW6432", "ProgramFiles(x86)")
        base = get(env, var, "")
        isempty(base) || push!(roots, joinpath(base, "Git"))
    end
    dirs = String[]
    for root in roots
        push!(dirs, joinpath(root, "usr", "bin"), joinpath(root, "mingw64", "bin"))
    end
    push!(dirs, joinpath("C:\\", "msys64", "usr", "bin"))
    return unique(filter(isdir, dirs))
end

"""
    posix_tool(name, system = os(); dirs = posix_tool_dirs(system)) -> Union{String,Nothing}

The path of the POSIX program `name`: on Windows the first match in `dirs` (see
[`posix_tool_dirs`](@ref)), elsewhere [`which`](@ref); `nothing` if there is none.
"""
function posix_tool(
    name::AbstractString,
    system::Symbol = os();
    dirs = posix_tool_dirs(system),
)::Union{String,Nothing}
    if system == :windows
        for dir in dirs
            path = joinpath(dir, string(name, ".exe"))
            isfile(path) && return path
        end
        return nothing
    end
    return which(name)
end

"""
    posix_path(path, system = os()) -> String

`path` as the POSIX tools of `system` write it: `C:\\a\\b` is `/c/a/b` on Windows (Git
Bash and MSYS2), unchanged elsewhere.
"""
function posix_path(path::AbstractString, system::Symbol = os())::String
    system == :windows || return String(path)
    p = replace(String(path), '\\' => '/')
    m = match(r"^([A-Za-z]):(/.*)?$", p)
    return m === nothing ? p : string('/', lowercase(m[1]), something(m[2], ""))
end

"""
    native_path(path, system = os()) -> String

The inverse of [`posix_path`](@ref): `/c/a/b` is `C:/a/b` on Windows, unchanged elsewhere.
"""
function native_path(path::AbstractString, system::Symbol = os())::String
    system == :windows || return String(path)
    m = match(r"^/([A-Za-z])(/.*)?$", path)
    return m === nothing ? String(path) : string(uppercase(m[1]), ":", something(m[2], "/"))
end

"""
    utc_offset(t = time()) -> Int

The offset of this machine's time zone from UTC, in seconds (east is positive), at the Unix
time `t`, daylight saving included. It is worked out here and not asked of the C library,
whose `strftime` `%z` prints the NAME of the zone on Windows ("Eastern Standard Time"), not
`-0500`: the local calendar fields of `t` (`Libc.TmStruct`), read as if they were UTC,
minus `t` itself (days from the civil date: Howard Hinnant's algorithm). The same on every
system.
"""
function utc_offset(t::Real = time())::Int
    ft = floor(Int, t)
    tm = Libc.TmStruct(ft)
    m = Int(tm.month) + 1
    y = Int(tm.year) + 1900 - (m <= 2)
    era = fld(y, 400)
    yoe = y - 400era
    doy = fld(153 * (m > 2 ? m - 3 : m + 9) + 2, 5) + Int(tm.mday) - 1
    days = 146097era + 365yoe + fld(yoe, 4) - fld(yoe, 100) + doy - 719468
    return 86400days + 3600Int(tm.hour) + 60Int(tm.min) + Int(tm.sec) - ft
end

"""
    utc_offset_text(t = time()) -> String

[`utc_offset`](@ref) as `+HHMM` or `-HHMM` (such as `-0500`), to the minute, the form the
logs and reports stamp their times with.
"""
function utc_offset_text(t::Real = time())::String
    minutes = round(Int, utc_offset(t) / 60)
    return string(minutes < 0 ? '-' : '+', lpad(abs(minutes) ÷ 60, 2, '0'),
        lpad(abs(minutes) % 60, 2, '0'))
end

# An absolute value of an environment variable, else `nothing`.
function _abs(env, name)
    v = strip(get(env, name, ""))
    return isabspath(v) ? String(v) : nothing
end

"""
    data_home(; env = ENV, home = homedir()) -> String

The folder of the system for application data: `%LOCALAPPDATA%` on Windows,
`~/Library/Application Support` on macOS, `\$XDG_DATA_HOME` or `~/.local/share` elsewhere.
A variable that is not an absolute path counts as unset.
"""
function data_home(; env = ENV, home = homedir(), system::Symbol = os())::String
    system === :windows && return something(_abs(env, "LOCALAPPDATA"),
        joinpath(home, "AppData", "Local"))
    system === :macos && return joinpath(home, "Library", "Application Support")
    return something(_abs(env, "XDG_DATA_HOME"), joinpath(home, ".local", "share"))
end

"""
    cache_home(; env = ENV, home = homedir()) -> String

The cache folder of the system: `%LOCALAPPDATA%` on Windows, `~/Library/Caches` on macOS,
`\$XDG_CACHE_HOME` or `~/.cache` elsewhere.
"""
function cache_home(; env = ENV, home = homedir(), system::Symbol = os())::String
    system === :windows && return something(_abs(env, "LOCALAPPDATA"),
        joinpath(home, "AppData", "Local"))
    system === :macos && return joinpath(home, "Library", "Caches")
    return something(_abs(env, "XDG_CACHE_HOME"), joinpath(home, ".cache"))
end

"""
    within(path, dir) -> Bool

Whether `path` is `dir` or inside it (compared on normal paths, any case on Windows).
"""
function within(path::AbstractString, dir::AbstractString)
    fold(s) = iswindows() ? lowercase(s) : String(s)
    p = rstrip(fold(normpath(path)), DIR_SEPARATORS)
    d = rstrip(fold(normpath(dir)), DIR_SEPARATORS)
    return p == d || startswith(p, d * Base.Filesystem.path_separator)
end

"""
    cache_dir(; env = ENV, home = homedir()) -> String

THE folder that holds BAYSOL's caches (`_structures`, and `_cache` for the developer tools;
see [`structure_cache`](@ref) and [`default_cache`](@ref)): `baysol` in the cache folder of
the system. Where the system has one folder for data and caches (Windows: `%LOCALAPPDATA%`)
that would lie inside the projects folder (`<data folder>/baysol`) and be swept up with the
work, so the caches go to the sibling `<data folder>/baysol-cache`. The TypeScript twin is
`cacheFolder` in `tui/src/core/environment.ts`; both tests pin the same paths.
"""
function cache_dir(; env = ENV, home = homedir(), system::Symbol = os())::String
    caches = joinpath(cache_home(; env, home, system), "baysol")
    projects = joinpath(data_home(; env, home, system), "baysol")
    return within(caches, projects) ? projects * "-cache" : caches
end

"""
    default_cache(; env = ENV, home = homedir()) -> String

The cache of the developer tools: `<cache_dir>/_cache`, where the unpacked test
fixtures live (its `fixtures` folder). Not read by the app, and not in
`install.json` (which has no `cache` field any more). Not changed by `BAYSOL_CACHE`.
"""
default_cache(; kw...)::String = joinpath(cache_dir(; kw...), "_cache")

"""
    default_structure_cache(; env = ENV, home = homedir()) -> String

The default cache: `<cache_dir>/_structures` (what `install.json`
calls `structureCache` and the setup wizard calls the cache
folder). Ignores `BAYSOL_CACHE`; see [`structure_cache`](@ref).
"""
default_structure_cache(; kw...)::String = joinpath(cache_dir(; kw...), "_structures")

"""
    structure_cache(; env = ENV, home = homedir()) -> String

The folder the fit reads as `BAYSOL_CACHE` (downloaded and generated structures,
components): `\$BAYSOL_CACHE` when that is an absolute path, else
[`default_structure_cache`](@ref). The launcher exports `install.json`'s `structureCache`
as `BAYSOL_CACHE`, which is this same folder for a default install.
"""
function structure_cache(; env = ENV, home = homedir(), system::Symbol = os())::String
    return something(_abs(env, "BAYSOL_CACHE"),
        default_structure_cache(; env, home, system))
end

"""
    tmp_dir(; base = tempdir()) -> String

THE folder of every temporary file BAYSOL makes: `baysol` in the temporary folder of the
system (the system wipes that on its own schedule; nothing in it must matter after the
program ends). One folder per process lies below it, see [`tmp_process_dir`](@ref); the
TUI sweeps the folders of dead processes at start. The TypeScript twin is `tmpFolder` in
`tui/src/core/environment.ts`; both tests pin the same names.
"""
tmp_dir(; base::AbstractString = tempdir())::String = joinpath(base, "baysol")

"""
    tmp_process_dir(pid = getpid(); base = tempdir()) -> String

The folder of one process below [`tmp_dir`](@ref): `<tmp_dir>/<pid>`. Not made here.
"""
tmp_process_dir(pid::Integer = getpid(); kw...)::String =
    joinpath(tmp_dir(; kw...), string(pid))

"""
    config_home(; env = ENV, home = homedir()) -> String

The configuration folder of the system: `%APPDATA%` on Windows,
`~/Library/Application Support` on macOS, `\$XDG_CONFIG_HOME` or `~/.config` elsewhere.
"""
function config_home(; env = ENV, home = homedir())::String
    iswindows() && return something(_abs(env, "APPDATA"),
        joinpath(home, "AppData", "Roaming"))
    ismacos() && return joinpath(home, "Library", "Application Support")
    return something(_abs(env, "XDG_CONFIG_HOME"), joinpath(home, ".config"))
end

"""
    runtime_home(; env = ENV, home = homedir()) -> String

Where a program keeps what lives as long as a login session (a daemon's state and
socket): `%LOCALAPPDATA%` on Windows, `\$TMPDIR` (else `/tmp`) on macOS,
`\$XDG_RUNTIME_DIR` (else `/tmp`) elsewhere.
"""
function runtime_home(; env = ENV, home = homedir())::String
    iswindows() && return data_home(; env, home)
    ismacos() && return get(env, "TMPDIR", "/tmp")
    return get(env, "XDG_RUNTIME_DIR", "/tmp")
end

"""
    user_id() -> String

An identifier of the current user that is safe in a file name: `%USERNAME%` on Windows,
the numeric user id elsewhere.
"""
user_id()::String =
    iswindows() ? get(ENV, "USERNAME", "user") : string(ccall(:getuid, Cuint, ()))

"""
    shell(; env = ENV) -> String

The user's command interpreter: `%COMSPEC%` (else `cmd.exe`) on Windows, `\$SHELL` (else
`/bin/sh`) elsewhere. A variable that is not an absolute path counts as unset.
"""
function shell(; env = ENV)::String
    iswindows() && return something(_abs(env, "COMSPEC"), "cmd.exe")
    return something(_abs(env, "SHELL"), "/bin/sh")
end

"""
    free_memory() -> Int

The memory, in bytes, that a program can still take without the system swapping out others.
`Sys.free_memory()`, except on macOS: there it counts only the pages that hold nothing at
all, a few per cent of the memory of any machine that has been up for a while, because
the system keeps the contents of files until someone asks for the memory. The macOS value
adds the inactive pages, but no more of them than there are file-backed pages
(`host_statistics64`): an anonymous page is only freed by compressing or swapping it.
`Sys.free_memory()` when the call fails.

Under Rosetta 2 (see [`isrosetta`](@ref)) the page counts are the Apple Silicon kernel's
16384-byte pages while `getpagesize()` says 4096; the page size therefore comes from
`host_page_size`, or from the header of `vm_stat` when that fails, and the result is capped
at the machine's memory. Only the pure parts (`_parse_vm_stat`, `_mac_available_bytes`) are
tested off macOS.

# Returns
Bytes, an `Int`.

# Exceptions
None: a failing kernel call falls back to `Sys.free_memory()`.
"""
function free_memory()::Int
    ismacos() && return something(_mac_available_memory(), Int(Sys.free_memory()))
    return Int(Sys.free_memory())
end

# The pages of macOS that a program can take, in bytes: the empty pages plus the inactive
# ones, but no more inactive pages than there are file-backed (non-speculative) pages.
# Pure, so canned counts test it on any system. Never more than `total` (when given).
function _mac_available_bytes(free::Integer, inactive::Integer, speculative::Integer,
    external::Integer, pageSize::Integer; total::Integer = typemax(Int))::Int
    files = max(Int(external) - Int(speculative), 0)
    pages = Int(free) + min(Int(inactive), files)
    return min(pages * Int(pageSize), Int(total))
end

# Reads the text of `vm_stat` ("Mach Virtual Memory Statistics: (page size of N bytes)" and
# one "Pages ...: N." row per counter). The page size in that header is the kernel's, also
# for a program translated by Rosetta 2, whose `getpagesize()` says 4096 while the kernel
# counts in 16384-byte pages. Returns the available bytes (as `_mac_available_bytes`), or
# `nothing` when the header or a counter is missing. Pure.
function _parse_vm_stat(
    text::AbstractString;
    total::Integer = typemax(Int),
)::Union{Int,Nothing}
    m = match(r"page size of (\d+) bytes", text)
    m === nothing && return nothing
    pageSize = parse(Int, m.captures[1])
    count(name) = begin
        r = match(Regex("^" * name * ":\\s+(\\d+)\\.?\\s*\$", "m"), text)
        r === nothing ? nothing : parse(Int, r.captures[1])
    end
    free = count("Pages free")
    inactive = count("Pages inactive")
    speculative = count("Pages speculative")
    external = count("File-backed pages")
    any(isnothing, (free, inactive, speculative, external)) && return nothing
    # `vm_stat` prints free_count minus speculative_count;
    # host_statistics64 has them together
    return _mac_available_bytes(free + speculative, inactive, speculative, external,
        pageSize; total)
end

# Whether an available figure is implausible: under 3 % of the memory of the machine,
# which a healthy macOS (it keeps file contents until asked) hardly ever shows. Pure.
_mac_implausibly_low(available::Integer, total::Integer) =
    total > 0 && available < 0.03 * total

# The kernel's page size in bytes, `nothing` when the call fails.
function _mac_kernel_page_size(host)::Union{Int,Nothing}
    size = Ref{Csize_t}(0)
    ccall(:host_page_size, Cint, (Cuint, Ref{Csize_t}), host, size) == 0 || return nothing
    return Int(size[])
end

# Free plus reclaimable memory of macOS in bytes; `nothing` when the kernel
# call fails. The counts of `host_statistics64` are in the kernel's pages; the
# size comes from `host_page_size`, never `getpagesize()` (4096 under Rosetta
# 2, where the counts are in 16384). When that call fails, the text of
# `vm_stat` (its header names the kernel's page size) is read. The result is
# capped at the machine's memory, and a figure under 3 % of it is logged once.
function _mac_available_memory()::Union{Int,Nothing}
    ismacos() || return nothing
    total = Int(Sys.total_memory())
    available = _mac_available_host(total)
    if available === nothing
        try
            available = _parse_vm_stat(read(`vm_stat`, String); total)
        catch
            return nothing
        end
    end
    available === nothing && return nothing
    if _mac_implausibly_low(available, total)
        rosetta = isrosetta()
        @warn "macOS reports very little free memory" available total rosetta maxlog = 1
    end
    return available
end

function _mac_available_host(total::Integer)::Union{Int,Nothing}
    # vm_statistics64 in 32-bit words (from 1): free_count 1, inactive_count 3,
    # speculative_count 24 (file-backed, and part of free_count already),
    # external_page_count 35
    info = zeros(UInt32, 64)
    count = Ref{Cuint}(38)                      # HOST_VM_INFO64_REV1_COUNT
    host = ccall(:mach_host_self, Cuint, ())
    status = ccall(:host_statistics64, Cint, (Cuint, Cint, Ptr{UInt32}, Ref{Cuint}),
        host, 4, info, count)                   # HOST_VM_INFO64
    status == 0 || return nothing
    pageSize = _mac_kernel_page_size(host)
    pageSize === nothing && return nothing
    return _mac_available_bytes(info[1], info[3], info[24], info[35], pageSize; total)
end

"""
    swap_usage() -> Union{NTuple{2,Int},Nothing}

The `(total, used)` swap in bytes of macOS (`vm.swapusage`); `nothing` on another system or
when the call fails (Linux reads `/proc/meminfo`, which the caller parses).
"""
function swap_usage()::Union{NTuple{2,Int},Nothing}
    ismacos() || return nothing
    # struct xsw_usage: total, avail, used (UInt64), page size (UInt32), encrypted (Bool)
    buf = zeros(UInt64, 4)
    size = Ref{Csize_t}(sizeof(buf))
    status = ccall(:sysctlbyname, Cint,
        (Cstring, Ptr{UInt64}, Ref{Csize_t}, Ptr{Cvoid}, Csize_t),
        "vm.swapusage", buf, size, C_NULL, 0)
    status == 0 || return nothing
    return (Int(buf[1]), Int(buf[3]))
end

"""
    library_path_variable() -> String

The environment variable the system's dynamic loader searches for shared libraries:
`PATH` on Windows, `DYLD_FALLBACK_LIBRARY_PATH` on macOS, `LD_LIBRARY_PATH` elsewhere.
"""
library_path_variable() =
    iswindows() ? "PATH" : ismacos() ? "DYLD_FALLBACK_LIBRARY_PATH" : "LD_LIBRARY_PATH"


# ---- package managers ------------------------------------------------------------------

"""
The package managers per system, in the order of preference. On Linux the distribution's
native manager is one of the first eleven (`brew` is Linuxbrew); `flatpak` and `snap` are
never the native one: they serve a tool that has no native package, `flatpak` first.
"""
const MANAGERS = Dict(
    :linux => [:apt, :dnf, :yum, :pacman, :zypper, :apk, :xbps, :emerge, :guix, :nix,
        :brew, :flatpak, :snap],
    :macos => [:brew, :port],
    :windows => [:winget, :choco, :scoop],
)

# The program whose presence shows a manager is installed.
const MANAGER_PROGRAMS = Dict(
    :apt => "apt-get", :dnf => "dnf", :yum => "yum", :pacman => "pacman",
    :zypper => "zypper", :apk => "apk", :xbps => "xbps-install", :emerge => "emerge",
    :guix => "guix", :nix => "nix", :brew => "brew", :snap => "snap",
    :flatpak => "flatpak", :port => "port", :winget => "winget", :choco => "choco",
    :scoop => "scoop",
)

# `ID` and `ID_LIKE` words of os-release and the native manager of that family; a word
# that is not here is skipped, so the next word of `ID_LIKE` decides.
const OSRELEASE_MANAGERS = Dict(
    "debian" => :apt, "ubuntu" => :apt, "fedora" => :dnf, "rhel" => :dnf,
    "centos" => :dnf, "arch" => :pacman, "opensuse" => :zypper,
    "opensuse-leap" => :zypper, "opensuse-tumbleweed" => :zypper, "suse" => :zypper,
    "sles" => :zypper, "alpine" => :apk, "void" => :xbps, "gentoo" => :emerge,
    "guix" => :guix, "nixos" => :nix,
)

"The text of `/etc/os-release` (else `/usr/lib/os-release`), or `\"\"` when there is none."
function read_osrelease()::String
    for file in ("/etc/os-release", "/usr/lib/os-release")
        isfile(file) && return try
            read(file, String)
        catch
            ""
        end
    end
    return ""
end

"The kernel release (`/proc/sys/kernel/osrelease`), or `\"\"` when there is none."
function kernel_release()::String
    file = "/proc/sys/kernel/osrelease"
    isfile(file) || return ""
    return try
        strip(read(file, String))
    catch
        ""
    end
end

"The folder of the Windows programs of a WSL machine (interop: `wsl.exe`, `cmd.exe`)."
const WSL_WINDOWS_FOLDER = "/mnt/c/Windows/System32"

"""
    wsl_exe(; which = which, folder = WSL_WINDOWS_FOLDER) -> Union{String,Nothing}

The path of the Windows `wsl.exe` that a WSL machine reaches through interop: the one on
the `PATH`, else the one in `folder` (a WSL shell does not always have the Windows folders
on its `PATH`). `nothing` when neither is there.
"""
function wsl_exe(; which = which, folder = WSL_WINDOWS_FOLDER)::Union{String,Nothing}
    found = which("wsl.exe")
    found === nothing || return found
    file = joinpath(folder, "wsl.exe")
    return isfile(file) ? file : nothing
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
    package_managers(system = os(); preferred, osrelease, which, env) -> Vector{Symbol}

The package managers usable on `system`, preferred first, those whose program `which`
finds. `preferred` is the user's choice (default: `env["BAYSOL_PACKAGE_MANAGER"]`): when
it is one of the managers found it comes first, any other value is ignored.
Windows: `winget`, `choco`, `scoop` (the others follow the preferred one in this order);
macOS: `brew`, `port`. Linux: the one native manager of the distribution, then `flatpak`
and `snap` when installed (`preferred` can only order those two); no other native manager
is listed. The native one is named by the first word of `ID`, then of `ID_LIKE`, in the
os-release text `osrelease` that names a family (a Fedora family without `dnf` but with
`yum` gives `yum`); an unknown family gives the first of `apt`, `dnf`, `yum`, `pacman`,
`zypper`, `apk`, `xbps`, `emerge`, `guix`, `nix`, `brew` that is found (`nix` and `brew`
come last, so they are chosen only when no other is there). Empty when there is none.
"""
function package_managers(system::Symbol = os();
    env = ENV, preferred::Union{Symbol,Nothing} = preference(env),
    osrelease::AbstractString = system == :linux ? read_osrelease() : "",
    which = which)::Vector{Symbol}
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
    native = nothing
    for id in osrelease_ids(osrelease)
        native === nothing || break
        native = get(OSRELEASE_MANAGERS, id, nothing)
        native == :dnf && !(:dnf in natives) && :yum in natives && (native = :yum)
    end
    native === nothing && !isempty(natives) && (native = first(natives))
    return native === nothing ? apps : [native; apps]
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
    package_manager(system = os(); osrelease, which, env) -> Symbol

The preferred manager of [`package_managers`](@ref), `:unknown` when there is none.
"""
function package_manager(system::Symbol = os(); kw...)::Symbol
    managers = package_managers(system; kw...)
    return isempty(managers) ? :unknown : first(managers)
end

"The managers whose install command needs administrator rights (`choco`: elevated shell)."
const ADMIN_MANAGERS =
    (:apt, :dnf, :yum, :pacman, :zypper, :apk, :xbps, :emerge, :snap, :port, :choco)

"The user id on Unix, `nothing` on Windows."
uid() = iswindows() ? nothing : Int(ccall(:getuid, Cuint, ()))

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
    # from memory, not verified against the indexes; xbps, emerge, guix and nix: none yet.
    "libatomic" =>
        "apt=libatomic1; dnf=libatomic; yum=libatomic; zypper=libatomic1; " *
        "pacman=gcc-libs; apk=libatomic",
    "zsh" => "linux=zsh; emerge=app-shells/zsh; brew=zsh; port=zsh",
    "awk" => "linux=gawk; emerge=sys-apps/gawk; brew=gawk; port=gawk",
    "bash" => "linux=bash; emerge=app-shells/bash; brew=bash; port=bash",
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
const RHEL_EPEL = ("7z", "uv", "latex")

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

# The install command of a manager around the package names: the words before and after.
const INSTALL_SHAPES = Dict(
    :apt => (["apt-get", "install", "-y"], String[]),
    :dnf => (["dnf", "install", "-y"], String[]),
    :yum => (["yum", "install", "-y"], String[]),
    :pacman => (["pacman", "-S", "--needed", "--noconfirm"], String[]),
    :zypper => (["zypper", "--non-interactive", "install"], String[]),
    :apk => (["apk", "add"], String[]),
    :xbps => (["xbps-install", "-Sy"], String[]),
    :emerge => (["emerge", "--ask=n", "--noreplace"], String[]),
    :guix => (["guix", "install"], String[]),
    :nix => (["nix", "profile", "install"], String[]),
    :snap => (["snap", "install"], String[]),
    :flatpak =>
        (["flatpak", "install", "--user", "-y", "--noninteractive", "flathub"],
            String[]),
    :brew => (["brew", "install"], String[]),
    :port => (["port", "-N", "install"], String[]),
    :winget => (["winget", "install", "--id"],
        ["-e", "--silent", "--accept-package-agreements", "--accept-source-agreements"]),
    :choco => (["choco", "install", "-y"], String[]),
    :scoop => (["scoop", "install"], String[]),
)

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

# ---- the install hint of the Linux `.run` header (POSIX sh, generated from the tables)

# The managers the sh text knows: those with a package for the tools of a Linux header.
const SH_MANAGERS = (:apt, :dnf, :yum, :pacman, :zypper, :apk, :xbps, :emerge, :guix,
    :nix, :brew)

"""
The programs a table tool is found by when they are not named like the tool; the tool is
there when one of them is on the `PATH` (`fuse3`: its helper `fusermount3`).
"""
const TOOL_PROGRAMS = Dict("fuse3" => ["fusermount3"])

"""
The shared libraries a table tool needs besides its programs, as `grep -E` patterns of the
file names (`fuse3`: the `libfuse3` of the `squashfuse` the `.run` carries, whichever
major version the distribution has; `libatomic`: the library of `baysol-tui`). The tool
is there when its programs are on the `PATH` and one pattern is found by `have_lib`.
"""
const TOOL_LIBRARIES =
    Dict("fuse3" => ["libfuse3\\.so\\.[34]"], "libatomic" => ["libatomic\\.so\\.1"])

"""
The managers whose command the header offers to run (root, no build, no profile of its
own); every other manager only prints the command.
"""
const SH_OFFER_MANAGERS = (:apt, :dnf, :yum, :pacman, :zypper, :apk, :xbps)

const SH_MISSING_TEMPLATE = raw"""
have_lib() {
    PATH="$PATH:/sbin:/usr/sbin" ldconfig -p 2>/dev/null | grep -q -E "$1" && return 0
    for d in /lib /lib64 /usr/lib /usr/lib64 /usr/lib/*-linux-gnu /lib/*-linux-gnu; do
        ls "$d" 2>/dev/null | grep -q -E "^$1" && return 0
    done
    return 1
}
have_tool() {
    case $1 in
@ALIASES@
        *) command -v "$1" >/dev/null 2>&1 ;;
    esac
}
find_missing() {
    missing=
    for t in @TOOLS@; do have_tool "$t" || missing="$missing $t"; done
}
find_missing
if [ -n "$missing" ]; then
    manager=
    for id in $(. @OSRELEASE@ >/dev/null 2>&1; echo "$ID $ID_LIKE"); do
        case $id in
@IDS@
        esac
        [ -n "$manager" ] && break
    done
    if [ -z "$manager" ]; then
@PROGRAMS@
        fi
    fi
    if [ "$manager" = dnf ] && ! command -v dnf >/dev/null 2>&1 &&
        command -v yum >/dev/null 2>&1; then manager=yum; fi
    pkgs=; cmd=; admin=0
    for t in $missing; do
        case $manager:$t in
@PACKAGES@
        esac
    done
    case $manager in
@COMMANDS@
    esac
    echo "missing:$missing (@NEEDS@)" >&2
    if [ -n "$cmd" ] && [ -n "$pkgs" ]; then
        sudo=
        if [ "$admin" = 1 ] && [ "$(id -u 2>/dev/null)" != 0 ]; then
            if command -v sudo >/dev/null 2>&1; then sudo="sudo "
            elif command -v doas >/dev/null 2>&1; then sudo="doas "
            else sudo="sudo "; fi
        fi
        echo "install them with: $sudo$cmd$pkgs" >&2
@OFFER@
    else
        echo "install the packages that provide:$missing" >&2
    fi
    if [ -n "$missing" ]; then
        echo "still missing:$missing" >&2
        @LEAVE@
    fi
fi
"""

# The offer to run the install command: only at a terminal, only for `SH_OFFER_MANAGERS`,
# the answer Enter takes yes; afterwards the tools are looked for again.
const SH_OFFER_TEMPLATE = raw"""
        case $manager in
            @OFFERED@)
                if [ -t 0 ] && [ -t 2 ]; then
                    printf 'Install them now with that command? [Y/n] ' >&2
                    read -r reply
                    case $reply in
                        ""|y|Y|yes|Yes|YES) if $sudo$cmd$pkgs; then find_missing; fi ;;
                    esac
                fi ;;
        esac"""

"""
    sh_missing_tools(tools; osrelease = "/etc/os-release", leave = "exit 1") -> String

POSIX `sh` text that checks that the programs `tools` (ids of [`package_tools`](@ref))
are on the `PATH` and, when some are not, prints their names and the install command of
the detected manager (the decision of [`package_managers`](@ref): the `ID` and `ID_LIKE`
of the file `osrelease`, else the manager programs on the `PATH`) and runs `leave`. A tool
whose program is named otherwise is found by [`TOOL_PROGRAMS`](@ref) (`fuse3`:
`fusermount3`). `needs` is the reason in the message. With `offer`, at a
terminal and for the managers of [`SH_OFFER_MANAGERS`](@ref), the text asks "Install them
now with that command? [Y/n]" (Enter is yes), runs the printed command, and looks for the
tools again: `leave` runs only when some are still missing (the answer no, no terminal, a
failed command, any other manager).
"""
function sh_missing_tools(tools; osrelease::AbstractString = "/etc/os-release",
    leave::AbstractString = "exit 1", offer::Bool = false,
    needs::AbstractString = "the unpack needs " * join(tools, " "))::String
    aliases = String[]
    for t in tools
        parts = String[]
        haskey(TOOL_PROGRAMS, t) && push!(parts,
            join(["command -v $p >/dev/null 2>&1" for p in TOOL_PROGRAMS[t]], " || "))
        haskey(TOOL_LIBRARIES, t) && push!(parts,
            join(["have_lib '$r'" for r in TOOL_LIBRARIES[t]], " || "))
        isempty(parts) || push!(aliases, "        $t) " * join(parts, " && ") * " ;;")
    end
    ids = String[]
    for m in SH_MANAGERS
        words = sort!([w for (w, x) in OSRELEASE_MANAGERS if x == m])
        isempty(words) || push!(ids, "            " * join(words, "|") * ") manager=$m ;;")
    end
    programs = String[]
    for (i, m) in enumerate(filter(!=(:yum), SH_MANAGERS))
        push!(
            programs,
            "        $(i == 1 ? "if" : "elif") command -v " *
            "$(MANAGER_PROGRAMS[m]) >/dev/null 2>&1; then manager=$m",
        )
    end
    packages = String[]
    for m in SH_MANAGERS, t in tools
        names = package_names(t, m)
        names === nothing && continue
        names = m == :nix ? "nixpkgs#" .* names : names
        push!(packages, "            $m:$t) pkgs=\"\$pkgs $(join(names, " "))\" ;;")
    end
    commands = String[]
    for m in SH_MANAGERS
        head = join(INSTALL_SHAPES[m][1], " ")
        push!(
            commands,
            "        $m) cmd=\"$head\"; " *
            "admin=$(m in ADMIN_MANAGERS ? 1 : 0) ;;",
        )
    end
    offered = replace(SH_OFFER_TEMPLATE, "@OFFERED@" => join(SH_OFFER_MANAGERS, "|"))
    return replace(SH_MISSING_TEMPLATE,
        "@OFFER@" => offer ? offered : "", "@ALIASES@" => join(aliases, "\n"),
        "@NEEDS@" => needs,
        "@TOOLS@" => join(tools, " "), "@OSRELEASE@" => osrelease, "@LEAVE@" => leave,
        "@IDS@" => join(ids, "\n"), "@PROGRAMS@" => join(programs, "\n"),
        "@PACKAGES@" => join(packages, "\n"), "@COMMANDS@" => join(commands, "\n"))
end

# ---- the package managers of the macOS installer (zsh, generated from the tables)

"Where a macOS manager lives when it is not on the `PATH` (an app started from Finder)."
const MACOS_MANAGER_HOMES = Dict(
    :brew => ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"],
    :port => ["/opt/local/bin/port"],
)

"The folder of Homebrew's official scripts, read from the command of `bootstrap(:macos)`."
function homebrew_scripts_url()::String
    command = join(bootstrap(:macos).command, " ")
    m = match(r"https://[^\s)]*/HEAD(?=/install\.sh)", command)
    m === nothing && error("no Homebrew script URL in bootstrap(:macos)")
    return m.match
end

# A word of a command in zsh text: as it is when it has no special character.
zsh_word(w::AbstractString) =
    occursin(r"^[A-Za-z0-9_./=+@:-]+$", w) ? String(w) :
    "'" * replace(w, "'" => "'\\''") * "'"

"""
    zsh_macos_managers(tools) -> String

zsh text for the macOS installer: `pm_known` (the managers of macOS in the order of
preference), `brew_url` (the folder of Homebrew's official scripts), `pm_path MANAGER`
(prints where the manager is, on the `PATH` or in its usual folders) and
`pm_command MANAGER TOOL` (sets the array `pm_cmd` to the install command of the table
for `tool`, `sudo` first for a manager that needs administrator rights, the program as
`"\$brew_bin"`, `"\$port_bin"`; fails when the manager has no package for `tool`).
"""
function zsh_macos_managers(tools)::String
    managers = MANAGERS[:macos]
    out = ["pm_known=($(join(managers, ' ')))", "brew_url=\"$(homebrew_scripts_url())\"",
        "pm_path() {", "    local b", "    case \$1 in"]
    for m in managers
        push!(
            out,
            "        $m) set -- $(MANAGER_PROGRAMS[m]) " *
            join(MACOS_MANAGER_HOMES[m], ' ') * " ;;",
        )
    end
    append!(
        out,
        ["    esac",
            "    b=\$(command -v \$1) && [[ -n \$b ]] && { print -r -- \"\$b\"; return 0 }",
            "    shift", "    for b in \"\$@\"; do",
            "        [[ -e \$b ]] && { print -r -- \"\$b\"; return 0 }", "    done",
            "    return 1", "}", "pm_command() {", "    pm_cmd=()", "    case \$1:\$2 in"],
    )
    for m in managers, t in tools
        cmds = install_commands(t, m)
        isempty(cmds) && continue
        cmd = only(cmds)
        words = [["\"\$$(m)_bin\""]; zsh_word.(cmd[2:end])]
        m in ADMIN_MANAGERS && pushfirst!(words, "sudo")
        push!(out, "        $m:$t) pm_cmd=($(join(words, ' '))) ;;")
    end
    append!(
        out,
        ["    esac", "    (( \$#pm_cmd )) || return 1",
            "    (( EUID == 0 )) && [[ \$pm_cmd[1] == sudo ]] && shift pm_cmd",
            "    return 0", "}"],
    )
    return join(out, "\n")
end

end # module Platform
