# SPDX-License-Identifier: GPL-3.0-or-later

# `Platform`: the operating system, the processor, WSL, programs, folders, memory.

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
    wsl_x64(system = os(); release = kernel_release(), processor = arch()) -> Bool

Whether this is x86-64 Linux under WSL: the one host whose clean-room runs may go through
the Windows `wsl.exe` (see [`wsl_exe`](@ref)). Every WSL-specific path of the dev tools is
gated on it; the rest of the logic is the same on any Linux.
"""
function wsl_x64(system::Symbol = os(); release::AbstractString = kernel_release(),
    processor::Symbol = arch())::Bool
    return iswsl(system; release) && processor === :x86_64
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
    # No `stdcall`: 64-bit Windows has one calling convention, and LLVM aborts the compile
    # of the whole app ("Unsupported calling convention") on arm64 Linux and macOS, where
    # this function is compiled although it never runs.
    ok = ccall((:ProcessIdToSessionId, "kernel32"), Int32,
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

"What `uname -m` may answer on the processor `a`."
uname_machines(a::Symbol = arch())::Vector{String} =
    a === :aarch64 ? ["aarch64", "arm64"] :
    a === :x86_64 ? ["x86_64", "amd64"] : [string(a)]

"""
    glibc_loader(a = arch()) -> Union{String,Nothing}

Where a Linux program built for glibc looks for its dynamic loader on the processor `a`.
A system without a working loader there (NixOS keeps its own elsewhere) cannot start the
packaged app.

# Returns
`nothing` for a processor BAYSOL is not packaged for.

# Exceptions
None.
"""
glibc_loader(a::Symbol = arch())::Union{String,Nothing} =
    a === :x86_64 ? "/lib64/ld-linux-x86-64.so.2" :
    a === :aarch64 ? "/lib/ld-linux-aarch64.so.1" : nothing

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
`PATH`, the ones that exist. On Windows: the `7-Zip`, `LLVM/bin`, `CMake/bin` and
`mingw64/bin` folders of the Program Files folders (`ProgramFiles`, `ProgramW6432` and
`ProgramFiles(x86)`), and `ucrt64/bin` of MSYS2 (`C:\\msys64`), which holds MinGW-w64.
On macOS: Homebrew's `bin` folders and its `llvm` one. None on Linux (the package
managers there use the `PATH`).
"""
function tool_dirs(; env = ENV)::Vector{String}
    dirs = String[]
    if iswindows()
        for var in ("ProgramFiles", "ProgramW6432", "ProgramFiles(x86)")
            base = get(env, var, "")
            isempty(base) && continue
            append!(
                dirs,
                (joinpath(base, "7-Zip"), joinpath(base, "LLVM", "bin"),
                    joinpath(base, "CMake", "bin"), joinpath(base, "mingw64", "bin")),
            )
        end
        drive = get(env, "SystemDrive", "C:") * "\\"
        push!(dirs, joinpath(drive, "msys64", "ucrt64", "bin"))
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

"The user id on Unix, `nothing` on Windows."
uid() = iswindows() ? nothing : Int(ccall(:getuid, Cuint, ()))

"""
The name of the uninstall entry of BAYSOL: its key under [`uninstall_key`](@ref), read by
Settings > Apps. The installer writes it and the setup wizard removes it.
"""
const UNINSTALL_KEY_NAME = "BAYSOL"

"""
    uninstall_key(name = UNINSTALL_KEY_NAME) -> String

The registry key of an uninstall entry for the current user (`HKCU`, no administrator
rights): `HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\<name>`, as
`reg.exe` takes it.
"""
uninstall_key(name::AbstractString = UNINSTALL_KEY_NAME)::String =
    "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\" * name

"""
    registry_value(key, name; run = _reg_run) -> Union{String,Nothing}

The data of the value `name` of the registry `key` (`reg query`), as text (`0x1` for a
DWORD), or `nothing` when the key or the value is absent. Windows only: `nothing` on any
other system.
"""
function registry_value(key::AbstractString, name::AbstractString;
    run = _reg_run)::Union{String,Nothing}
    iswindows() || return nothing
    out = run(`reg query $key /v $name`)
    out === nothing && return nothing
    for line in eachline(IOBuffer(out))
        m = match(r"^\s+(\S+)\s+REG_\w+\s+(.*?)\s*$", line)
        m === nothing && continue
        m[1] == name && return String(m[2])
    end
    return nothing
end

"""
    registry_dword(key, name) -> Union{Int,Nothing}

A DWORD value as an integer (`0x1` reads as 1), or `nothing`: see [`registry_value`](@ref).
"""
function registry_dword(key::AbstractString, name::AbstractString; run = _reg_run)
    text = registry_value(key, name; run)
    text === nothing && return nothing
    startswith(text, "0x") || return nothing
    return tryparse(Int, text[3:end]; base = 16)
end

"""
    registry_export(key, file; run = _reg_run) -> Bool

Writes the key `key` and its values to `file` (`reg export`, which replaces `file`). Whether
the key existed and was written. Windows only.
"""
function registry_export(key::AbstractString, file::AbstractString; run = _reg_run)::Bool
    iswindows() || return false
    return run(`reg export $key $file /y`) !== nothing
end

"""
    registry_import(file; run = _reg_run) -> Bool

Reads back the `file` of [`registry_export`](@ref) (`reg import`). Windows only.
"""
function registry_import(file::AbstractString; run = _reg_run)::Bool
    iswindows() || return false
    return run(`reg import $file`) !== nothing
end

"""
    registry_delete(key; run = _reg_run) -> Bool

Deletes the registry `key` with everything in it (`reg delete /f`). Whether the key was
there and is gone. Nothing happens and `false` comes back on any other system.
"""
function registry_delete(key::AbstractString; run = _reg_run)::Bool
    iswindows() || return false
    return run(`reg delete $key /f`) !== nothing
end

"""
    _reg_run(cmd) -> Union{String,Nothing}

Runs a `reg.exe` command and returns its standard output, or `nothing` when it fails (a key
or value that is absent is a failure of `reg`).
"""
function _reg_run(cmd::Cmd)::Union{String,Nothing}
    out = IOBuffer()
    ok = success(pipeline(cmd; stdout = out, stderr = devnull))
    return ok ? String(take!(out)) : nothing
end
