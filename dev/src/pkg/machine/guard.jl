# SPDX-License-Identifier: LGPL-3.0-or-later

# The disk-backed memory guard of macOS and Windows: free disk, usable swap, verdict.

# The machine side of `bysl pkg`, kept apart from the stages. It holds the memory guard for
# systems whose swap is not a fixed size (macOS, Windows), the Windows process probes, the
# scan for build paths in the bundle, the choice of archiver, the step timeouts and hang
# detector, and the opt-in parallel jobs. Each decision is a pure function of its inputs,
# so canned input tests it on any system. The few functions that ask the machine (`/proc`,
# `ps`, `powershell`, `diskstat`) are small and named for it. Only Linux (and macOS arm64
# on a real Mac for the owner) has run this code. The macOS and Windows probes are written
# from the documented output of the tools and are untested on a real
# machine. Included into `PkgTool`.

# --- the disk-backed memory guard (macOS and Windows)

"""
Free space (MiB) of the volume that holds the swap files under which a build is stopped on
macOS and Windows, where the swap grows on demand on the system volume and is not a size
fixed up front (Linux: [`MIN_FREE_SWAP_MIB`](@ref)).
"""
const MIN_FREE_DISK_MIB = 4096

"""
RAM plus usable swap (MiB) the build needs: the juliac stage is the peak, and what is
resident and what is swapped depends on the machine. On macOS and Windows the usable
swap is the free space of the system volume above [`MIN_FREE_DISK_MIB`](@ref).
"""
const NEED_MEMORY_MIB = 20_480

"Whether the swap of `os` is made on demand on the disk (so the disk is what to watch)."
disk_backed_swap(os::Symbol = Platform.os()) = os === :macos || os === :windows

"""
    swap_volume(os = Platform.os(); env = ENV, isdir = Base.isdir) -> String

A path on the volume the swap files of `os` are made on: `/private/var/vm` on macOS
(`/` when it is not there), the system drive on Windows (`SystemDrive`, else `C:`), `/`
elsewhere.
"""
function swap_volume(os::Symbol = Platform.os(); env = ENV, isdir = Base.isdir)::String
    os === :macos && return isdir("/private/var/vm") ? "/private/var/vm" : "/"
    os === :windows && return string(get(env, "SystemDrive", "C:"), "\\")
    return "/"
end

"""
    free_disk_mib(path; stat = diskstat) -> Union{Int,Nothing}

The free space in MiB of the volume that holds `path` (the nearest folder that exists, when
`path` itself does not); `nothing` when the system does not say. `stat` is `diskstat`.
"""
function free_disk_mib(path::AbstractString; stat = diskstat)::Union{Int,Nothing}
    p = String(path)
    while !ispath(p) && dirname(p) != p
        p = dirname(p)
    end
    try
        return Int(stat(p).available) ÷ 1024^2
    catch
        return nothing
    end
end

"""
    memory_preflight(os; ram_mib, free_disk_mib, floor = MIN_FREE_DISK_MIB,
        need = NEED_MEMORY_MIB) -> Union{Tuple{Bool,String,String},Nothing}

The preflight row `(ok, what, detail)` for a system whose swap grows on the disk: RAM plus
the free disk space above `floor` must reach `need` MiB. `nothing` for Linux (its own
row, RAM + `SwapTotal`, stays in `preflight`). An unknown free disk passes with a detail
saying it was not checked: unknown is not a failure.
"""
function memory_preflight(
    os::Symbol;
    ram_mib::Integer,
    free_disk_mib::Union{Integer,Nothing},
    floor::Integer = MIN_FREE_DISK_MIB,
    need::Integer = NEED_MEMORY_MIB,
)::Union{Tuple{Bool,String,String},Nothing}
    disk_backed_swap(os) || return nothing
    what =
        "RAM + free disk >= $(need ÷ 1024) GiB (swap files grow on the system volume; " *
        "$floor MiB stay free)"
    free_disk_mib === nothing &&
        return (true, what, "$ram_mib MiB RAM, free disk unknown (not checked)")
    usable = max(free_disk_mib - floor, 0)
    return (
        ram_mib + usable >= need,
        what,
        "$ram_mib MiB RAM + $usable MiB of $free_disk_mib MiB free disk",
    )
end

"""
    guard_reason(os; swap_info = nothing, free_disk_mib = nothing,
        swap_floor = MIN_FREE_SWAP_MIB, disk_floor = MIN_FREE_DISK_MIB)
        -> Union{String,Nothing}

Why a running build is to be stopped, or `nothing`. Linux: the free swap of the
[`parse_meminfo`](@ref) result `swap_info` is under `swap_floor` MiB ([`swap_low`](@ref)).
macOS and Windows: the free disk space is under `disk_floor` MiB. A value that is not
given is not checked.
"""
function guard_reason(
    os::Symbol;
    swap_info = nothing,
    free_disk_mib::Union{Integer,Nothing} = nothing,
    swap_floor::Integer = MIN_FREE_SWAP_MIB,
    disk_floor::Integer = MIN_FREE_DISK_MIB,
)::Union{String,Nothing}
    if os === :linux
        swap_info !== nothing && swap_low(swap_info; floor = swap_floor) &&
            return "free swap under $swap_floor MiB"
    elseif disk_backed_swap(os)
        free_disk_mib !== nothing && free_disk_mib < disk_floor &&
            return "free disk under $disk_floor MiB (the swap files fill the system volume)"
    end
    return nothing
end

"The lowest free disk space (MiB) the guard has seen in this run, `nothing` before one."
const MIN_FREE_DISK_SEEN = Ref{Union{Int,Nothing}}(nothing)

"Records `mib` in [`MIN_FREE_DISK_SEEN`](@ref) when it is a new low."
function note_free_disk(mib::Union{Integer,Nothing})::Nothing
    mib === nothing && return nothing
    cur = MIN_FREE_DISK_SEEN[]
    (cur === nothing || mib < cur) && (MIN_FREE_DISK_SEEN[] = Int(mib))
    return nothing
end

"""
    current_guard_reason(os = Platform.os()) -> Union{String,Nothing}

[`guard_reason`](@ref) for the machine as it is now: Linux reads `/proc/meminfo`, macOS and
Windows the free disk space of [`swap_volume`](@ref) (also noted for the report).
"""
function current_guard_reason(os::Symbol = Platform.os())::Union{String,Nothing}
    if os === :linux
        return guard_reason(os; swap_info = parse_meminfo(read("/proc/meminfo", String)))
    elseif disk_backed_swap(os)
        free = free_disk_mib(swap_volume(os))
        note_free_disk(free)
        return guard_reason(os; free_disk_mib = free)
    end
    return nothing
end

"""
    parse_swapusage(text) -> Union{NTuple{3,Int},Nothing}

`(total, used, free)` in MiB from the text `sysctl vm.swapusage` prints on macOS
(`vm.swapusage: total = 2048.00M  used = 1024.25M  free = 1023.75M  (encrypted)`);
`nothing` for a text that does not have them.
"""
function parse_swapusage(text::AbstractString)::Union{NTuple{3,Int},Nothing}
    m = match(
        r"total\s*=\s*([\d.]+)([MGK])\s+used\s*=\s*([\d.]+)([MGK])" *
        r"\s+free\s*=\s*([\d.]+)([MGK])",
        text,
    )
    m === nothing && return nothing
    mib(v, u) = round(Int, parse(Float64, v) * (u == "G" ? 1024 : u == "K" ? 1 / 1024 : 1))
    return (mib(m[1], m[2]), mib(m[3], m[4]), mib(m[5], m[6]))
end

"""
    parse_memory_pressure(text) -> Union{Int,Nothing}

The `System-wide memory free percentage` of the text `memory_pressure` prints on macOS;
`nothing` when it is not there.
"""
function parse_memory_pressure(text::AbstractString)::Union{Int,Nothing}
    m = match(r"System-wide memory free percentage:\s*(\d+)\s*%", text)
    return m === nothing ? nothing : parse(Int, m[1])
end
