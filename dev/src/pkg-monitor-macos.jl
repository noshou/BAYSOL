# SPDX-License-Identifier: LGPL-3.0-or-later

# The macOS reader of the memory monitor (`pkg-monitor.jl`): the resident bytes of the
# processes of a stage each tick (`proc_pidinfo` PROC_PIDTASKINFO), their children
# (`proc_listchildpids`), and each process's lifetime peak footprint (`proc_pid_rusage`
# RUSAGE_INFO_V4, `ri_lifetime_max_phys_footprint`). The footprint is RAM plus compressed
# memory, so it is never reported as physical memory. Included into `PkgTool` after
# `pkg-monitor.jl`.
#
# NEVER RUN ON A MAC: the struct sizes and field offsets below come from the XNU
# headers. They are checked when the monitor opens ([`macos_self_check`](@ref)), and a
# mismatch fails the open with the exact reason. The libproc calls are injected (keywords),
# so the tests run on any system with fake readers.

"`sizeof(struct proc_taskinfo)`: the size `proc_pidinfo(PROC_PIDTASKINFO)` must return."
const MAC_TASKINFO_SIZE = 96

"`PROC_PIDTASKINFO`, the flavor of `proc_pidinfo` that gives the resident size."
const MAC_PROC_PIDTASKINFO = 4

"`sizeof(rusage_info_v4)` (`RUSAGE_INFO_V4`): the buffer the footprint is read into."
const MAC_RUSAGE_V4_SIZE = 304

"`RUSAGE_INFO_V4`, the flavor of `proc_pid_rusage` with the lifetime footprint peak."
const MAC_RUSAGE_V4 = 4

"""
    MacResidentReader(; taskinfo, rusage, children)

The macOS reader, a callable object. Called with `(pids, n)`, it returns the resident bytes
of the first `n` processes (the concurrent figure of the monitor) and keeps, in `peaks`, the
highest `ri_lifetime_max_phys_footprint` read for each process: a lifetime maximum of the
kernel, so the last read while a process lives is its peak. `taskinfo(pid, buf)`,
`rusage(pid, buf)` and `children(pid, buf)` are the libproc calls (the defaults call
`libSystem`), injected by the tests.
"""
mutable struct MacResidentReader{T,R,C}
    taskinfo::T
    rusage::R
    children::C
    peaks::Dict{Int,Int}
    info::Vector{UInt8}
    usage::Vector{UInt8}
    kids::Vector{Int32}
    checked::Bool
end

function MacResidentReader(;
    taskinfo = libproc_taskinfo,
    rusage = libproc_rusage,
    children = libproc_children,
)
    return MacResidentReader(taskinfo, rusage, children, Dict{Int,Int}(),
        zeros(UInt8, MAC_TASKINFO_SIZE), zeros(UInt8, MAC_RUSAGE_V4_SIZE),
        zeros(Int32, 256), false)
end

"""
`proc_pidinfo(pid, PROC_PIDTASKINFO, 0, buf)`: the bytes written (0 if the process is gone).
"""
function libproc_taskinfo(pid::Integer, buf::Vector{UInt8})::Int
    return Int(
        ccall((:proc_pidinfo, "libSystem"), Cint,
            (Cint, Cint, UInt64, Ptr{UInt8}, Cint),
            pid, MAC_PROC_PIDTASKINFO, 0, buf, length(buf)),
    )
end

"`proc_pid_rusage(pid, RUSAGE_INFO_V4, buf)`: 0 on success."
function libproc_rusage(pid::Integer, buf::Vector{UInt8})::Int
    return Int(
        ccall((:proc_pid_rusage, "libSystem"), Cint,
            (Cint, Cint, Ptr{UInt8}), pid, MAC_RUSAGE_V4, buf),
    )
end

"`proc_listchildpids(pid, buf, size)`: the number of child pids written to `buf`."
function libproc_children(pid::Integer, buf::Vector{Int32})::Int
    return Int(
        ccall((:proc_listchildpids, "libSystem"), Cint,
            (Cint, Ptr{Int32}, Cint), pid, buf, sizeof(buf)),
    )
end

"""
    macos_self_check(r; own_pid = getpid()) -> nothing

Checks the layouts the reader relies on, on this very process, before any sample: the
`proc_pidinfo` call must return exactly [`MAC_TASKINFO_SIZE`](@ref) bytes, the resident size
must be positive, the footprint read must succeed, and its lifetime peak must not be
the current footprint. Throws with the reason otherwise (the open reports it).
"""
function macos_self_check(r::MacResidentReader; own_pid::Integer = getpid())::Nothing
    got = r.taskinfo(own_pid, r.info)
    got == MAC_TASKINFO_SIZE || error(
        "proc_pidinfo(PROC_PIDTASKINFO) returned $got bytes, expected " *
        "$MAC_TASKINFO_SIZE (struct proc_taskinfo)")
    resident = Int(reinterpret(UInt64, r.info)[2])
    resident > 0 || error("proc_taskinfo gave no resident size for this process")
    r.rusage(own_pid, r.usage) == 0 || error(
        "proc_pid_rusage(RUSAGE_INFO_V4) failed for this process")
    words = reinterpret(UInt64, r.usage)
    phys = Int(words[10])     # ri_phys_footprint: after the 16-byte uuid and 7 words
    lifetime = Int(words[31]) # ri_lifetime_max_phys_footprint: word 28 after the uuid
    lifetime >= phys || error(
        "rusage_info_v4 layout: the lifetime peak footprint is below the footprint")
    return nothing
end

function (r::MacResidentReader)(pids::Vector{Int}, n::Int)::Int
    if !r.checked
        macos_self_check(r; own_pid = pids[1])
        r.checked = true
    end
    total = 0
    @inbounds for i in 1:n
        pid = pids[i]
        if r.taskinfo(pid, r.info) == MAC_TASKINFO_SIZE
            total += Int(unsafe_load(Ptr{UInt64}(pointer(r.info)), 2))
        end
        # the footprint is read whether or not the process still shows a task: a zombie
        # keeps its lifetime figure until it is reaped, so the last read is the peak
        if r.rusage(pid, r.usage) == 0
            foot = Int(unsafe_load(Ptr{UInt64}(pointer(r.usage)), 31))
            foot > get(r.peaks, pid, 0) && (r.peaks[pid] = foot)
        end
    end
    return total
end

"""
    discover_new!(r::MacResidentReader, pids, n) -> Int

Adds to `pids[1:n]` the children (from `proc_listchildpids`) of every listed process, and
the children of those, each tick. A child that lives for less than one tick is missed.
"""
function discover_new!(r::MacResidentReader, pids::Vector{Int}, n::Int)::Int
    n == 0 && return n
    i = 1
    while i <= n && n < length(pids)
        cnt = r.children(pids[i], r.kids)
        for j in 1:min(max(cnt, 0), length(r.kids))
            kid = Int(r.kids[j])
            kid > 0 || continue
            dup = false
            for k in 1:n
                pids[k] == kid && (dup = true; break)
            end
            if !dup && n < length(pids)
                n += 1
                pids[n] = kid
            end
        end
        i += 1
    end
    return n
end

monitor_reset!(r::MacResidentReader) = (empty!(r.peaks); nothing)
reader_peaks(r::MacResidentReader) = r.peaks

"""
    finish_with_monitor(acc::MacAccount) -> (fig, mfig or nothing)

The macOS stage figures: the machine's swap-outs ([`finish_stage`](@ref)) and, when the
monitor runs, the footprint peak summed over every process it followed (RAM plus compressed,
labelled as such) and the concurrent resident size it sampled. Replaces the generic merge,
which would call the sum physical memory.
"""
function finish_with_monitor(acc::MacAccount)
    fig = finish_stage(acc)
    mon = MONITOR[]
    mon === nothing && return fig, nothing
    mfig = monitor_end!(mon)
    n = length(mfig.peaks)
    foot = n == 0 ? nothing : sum(values(mfig.peaks)) ÷ 1024^2
    resident = mfig.peak > 0 ? mfig.peak : nothing
    merged = merge(
        fig,
        (
            processes = max(n, mfig.processes),
            footprint = foot,
            footprint_quality = "sum of per-process peaks",
            footprint_source = "over $n processes, RAM+compressed",
            resident = resident,
            resident_quality = "sampled $(round(Int, MONITOR_PERIOD * 1000)) ms",
            resident_source = "concurrent",
        ),
    )
    return merged, mfig
end
