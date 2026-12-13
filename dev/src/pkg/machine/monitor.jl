# SPDX-License-Identifier: LGPL-3.0-or-later

# The memory monitor of `bysl pkg`: one sampler on its own thread, opened ONCE at the start
# of a build and closed at its end. It samples the figures that no OS keeps a high-water
# mark of (the sum of the stage's processes' resident sizes at one moment), and finds the
# descendants of the stage's processes. The OS does keep the other figures (cgroup peaks,
# job and handle peaks, the footprint peak at exit). They are read at the end of the stage
# by [`finish_stage`](@ref). Included from `pkg.jl`.

"Seconds between two samples: every tick, the finest practical interval."
const MONITOR_PERIOD = 0.010

"A stage is `degraded` when the 99th percentile of its interval exceeds this many periods."
const MONITOR_DEGRADED_FACTOR = 5

"Samples taken at open, before the first stage: they warm the loop and measure the tick."
const MONITOR_WARMUP = 200

"Seconds the open waits for the monitor to answer before the build goes on without it."
const MONITOR_OPEN_TIMEOUT = 10.0

"Achieved intervals kept per stage (a ring; the oldest are overwritten)."
const MONITOR_RING = 2^16

"The most processes one stage registers."
const MONITOR_MAX_PIDS = 4096

"""
The tree walk (`discover_new!`) runs every this many ticks: a walk
costs several milliseconds on a machine with hundreds of processes
(3 ms measured with 237), the walk is only the safety net, and a new
process of a job is reported at once by the job's completion port.
"""
const MONITOR_WALK_EVERY = 5

"""
The monitor: the `reader` (`(pids, n) -> Int`, the bytes resident in the first `n`
of `pids`; it may also answer [`swap_used`](@ref), a machine-level gauge the
sampler keeps the stage's peak of in `swap_peak`, from the level `swap_start` at
the stage's start), the processes of the open stage (`pids`, `npids`, both changed
only under `lock`), the highest sample of the stage (`peak`, bytes) and the
intervals between its samples (`gaps`, ms). `busy` is set while the sampler reads.
"""
mutable struct MemoryMonitor{R}
    reader::R
    period::Float64
    pids::Vector{Int}
    npids::Threads.Atomic{Int}
    lock::Threads.SpinLock
    running::Threads.Atomic{Bool}
    window::Threads.Atomic{Bool}
    busy::Threads.Atomic{Bool}
    peak::Threads.Atomic{Int}
    samples::Threads.Atomic{Int}
    gaps::Vector{Float32}
    task::Union{Task,Nothing}
    own_thread::Bool
    swap_start::Threads.Atomic{Int}
    swap_peak::Threads.Atomic{Int}
    swap_os_start::Threads.Atomic{Int}
    commit_peak::Threads.Atomic{Int}
end

"""
The monitor of the running build, or `nothing`
(Linux needs none, a failed open leaves none).
"""
const MONITOR = Ref{Union{Nothing,MemoryMonitor}}(nothing)

"""
    discover_new!(reader, pids, n) -> Int

Finds the descendants of the processes `pids[1:n]` that are not in the
list yet, appends them and returns the new count. The default finds
none: a system that keeps the tree itself (a cgroup) needs no walk.
"""
discover_new!(::Any, pids::Vector{Int}, n::Int) = n

"""
    swap_used(reader) -> Int

The bytes of the machine's swap (pagefile) in use now, or -1 for a reader that has no such
gauge. The sampler reads it every tick; the figure is machine-wide.
"""
swap_used(::Any) = -1

"""
    swap_os_peak(reader) -> Int

The highest swap level (bytes) the OS itself has kept since it started (not
resettable), or -1 for a reader that has none. Read at the start and at the end of a
stage: when it rose, the new value is the exact highest level of the stage, spikes
between two ticks included; when it did not, the stage stayed at or below it.
"""
swap_os_peak(::Any) = -1

"""
    last_commit(reader) -> Int

The commit charge (bytes) of the processes the reader read at its last call, or -1 for a
reader that has none. The sampler keeps the highest one of the stage.
"""
last_commit(::Any) = -1

"""
Forgets what a reader kept for the previous stage
(handles and peaks); the default keeps none.
"""
monitor_reset!(::Any) = nothing

"""
    reader_peaks(reader) -> Dict{Int,Int}

The peak resident bytes the reader saw for each process
of the stage (empty for a reader that keeps none).
"""
reader_peaks(::Any) = Dict{Int,Int}()

"The C `struct kevent` of macOS."
struct KEvent
    ident::UInt
    filter::Int16
    flags::UInt16
    fflags::UInt32
    data::Int
    udata::UInt
end

"""
Waits `ns` nanoseconds on a one-shot `kevent` timer with `NOTE_CRITICAL`. It returns early
only when the system refuses the timer. A loaded system can wake it late (see
[`deadline_wait`](@ref)).
"""
function critical_timer(ns::Int)
    kq = ccall(:kqueue, Cint, ())
    # EVFILT_TIMER; EV_ADD and EV_ONESHOT; NOTE_NSECONDS and NOTE_CRITICAL
    change = Ref(KEvent(1, -7, 0x0011, 0x00000024, ns, 0))
    event = Ref(KEvent(0, 0, 0, 0, 0, 0))
    ccall(:kevent, Cint, (Cint, Ref{KEvent}, Cint, Ref{KEvent}, Cint, Ptr{Cvoid}),
        kq, change, 1, event, 1, C_NULL)
    ccall(:close, Cint, (Cint,), kq)
    return nothing
end

"The rest of a tick that is too short to wait for, in nanoseconds."
const TICK_REST_NS = 250_000

"""
    deadline_wait(ns; wait = critical_timer, clock = time_ns)

Waits `ns` nanoseconds with timers that may fire late. A loaded `macos-15` runner woke a
timer after up to 1.5 times its time (4 ms took 6.1 ms, 5 ms took 7.6 ms), critical timer or
not. So each timer asks for two thirds of the time that is left: a late one then ends at the
deadline, and an exact one is followed by a shorter one, until `TICK_REST_NS` is left.
"""
function deadline_wait(ns::Int; wait = critical_timer, clock = time_ns)
    deadline = Int(clock()) + ns
    left = ns
    while left > TICK_REST_NS
        wait(2 * left ÷ 3)
        left = deadline - Int(clock())
    end
    return nothing
end

"""
Waits one tick of `period` seconds. macOS coalesces timers: a 5 ms `Libc.systemsleep`
took 12 to 32 ms on the hosted runners, and `poll` with a timeout took 9 ms (median) in the
tool tests on `macos-15`. macOS therefore uses [`deadline_wait`](@ref). A period under 1 ms
keeps `systemsleep`.
"""
function tick_sleep(period::Real; os::Symbol = Platform.os())
    if os === :macos && period >= 0.001
        deadline_wait(round(Int, period * 1.0e9))
    else
        Libc.systemsleep(period)
    end
    return nothing
end

"""
The sampler loop: while the monitor runs and a stage window is open, finds the
descendants of the registered processes, reads the resident bytes of all of them and
keeps the highest sum; the achieved interval between two samples goes into the ring.
It allocates nothing in the loop, and runs on a thread of its own (the default pool:
the main thread of this Julia is its interactive thread, so a task spawned there
would share it) so that a CPU-bound task of the build cannot starve it.
"""
function monitor_loop(m::MemoryMonitor)
    last = time_ns()
    k = 0
    while m.running[]
        now = time_ns()
        if m.window[]
            m.busy[] = true
            n = m.npids[]
            if k % MONITOR_WALK_EVERY == 0
                lock(m.lock)
                n = discover_new!(m.reader, m.pids, m.npids[])
                m.npids[] = n
                unlock(m.lock)
            end
            v = n == 0 ? 0 : m.reader(m.pids, n)
            v > m.peak[] && (m.peak[] = v)
            sw = swap_used(m.reader)
            sw > m.swap_peak[] && (m.swap_peak[] = sw)
            cm = last_commit(m.reader)
            cm > m.commit_peak[] && (m.commit_peak[] = cm)
            k += 1
            @inbounds m.gaps[(k-1)%MONITOR_RING+1] = Float32((now - last) / 1.0e6)
            Threads.atomic_add!(m.samples, 1)
            m.busy[] = false
        end
        last = now
        # a loop that allocates nothing never reaches a safepoint by itself, and a garbage
        # collection of the main thread would wait for it forever
        GC.safepoint()
        # an OS sleep, not `sleep`: Julia's timers are served by the main thread, which a
        # CPU-bound task of the build keeps busy; this thread is the sampler's alone
        tick_sleep(m.period)
    end
    return nothing
end

"""
Windows only: the timer resolution is asked for 1 ms while a monitor runs (the default of
about 15.6 ms would make a 10 ms tick coarse); a count, so nested opens pair up.
"""
const WINDOWS_TIMER_REFS = Ref(0)

function windows_timer!(on::Bool)
    Platform.iswindows() || return nothing
    if on
        WINDOWS_TIMER_REFS[] += 1
        WINDOWS_TIMER_REFS[] == 1 &&
            ccall((:timeBeginPeriod, "winmm"), UInt32, (UInt32,), 1)
    elseif WINDOWS_TIMER_REFS[] > 0
        WINDOWS_TIMER_REFS[] -= 1
        WINDOWS_TIMER_REFS[] == 0 && ccall((:timeEndPeriod, "winmm"), UInt32, (UInt32,), 1)
    end
    return nothing
end

"""
    percentile(sorted, p) -> Float64

The `p` (0 to 1) percentile of the sorted list `sorted` (nearest rank); 0 for an empty list.
"""
percentile(sorted::AbstractVector, p::Real) =
    isempty(sorted) ? 0.0 :
    Float64(sorted[clamp(ceil(Int, p * length(sorted)), 1, length(sorted))])

"Waits (at most 0.5 s) until the sampler is not in the middle of a read."
function wait_idle(m::MemoryMonitor)
    t0 = time()
    while m.busy[] && time() - t0 < 0.5
        sleep(0.001)
    end
    return nothing
end

"""
    open_monitor(reader; period = MONITOR_PERIOD, timeout = MONITOR_OPEN_TIMEOUT,
        own_pid = getpid()) -> (monitor or nothing, line)

Starts the sampler on its own thread, takes [`MONITOR_WARMUP`](@ref) samples of this very
process (the self-check: a reader that gives nothing sane for it fails the open) and answers
with the monitor and the one line to print (`memory monitor ready: ...`). When it cannot
open within `timeout` the answer is `nothing` and the exact reason, and the build goes on
without the sampled figures.
"""
function open_monitor(
    reader;
    period::Real = MONITOR_PERIOD,
    timeout::Real = MONITOR_OPEN_TIMEOUT,
    own_pid::Integer = getpid(),
)
    m = MemoryMonitor(reader, Float64(period), zeros(Int, MONITOR_MAX_PIDS),
        Threads.Atomic{Int}(0), Threads.SpinLock(), Threads.Atomic{Bool}(true),
        Threads.Atomic{Bool}(true), Threads.Atomic{Bool}(false), Threads.Atomic{Int}(0),
        Threads.Atomic{Int}(0), zeros(Float32, MONITOR_RING), nothing,
        Threads.nthreads(:default) > 0, Threads.Atomic{Int}(-1),
        Threads.Atomic{Int}(-1),
        Threads.Atomic{Int}(-1), Threads.Atomic{Int}(-1))
    # the self-check: the reader must see this process, with the window open (the warm-up)
    m.pids[1] = Int(own_pid)
    m.npids[] = 1
    first = try
        reader(m.pids, 1)
    catch e
        m.running[] = false
        return nothing,
        "memory monitor not opened: the reader failed (" * sprint(showerror, e) * ")"
    end
    if first <= 0
        m.running[] = false
        return nothing,
        "memory monitor not opened: the reader gave no figure for this process"
    end
    windows_timer!(true)
    m.task = Threads.@spawn(:default, monitor_loop(m))
    t0 = time()
    while m.samples[] < MONITOR_WARMUP && time() - t0 < timeout
        sleep(0.01)
    end
    if m.samples[] < MONITOR_WARMUP
        close_monitor!(m)
        return nothing,
        "memory monitor not opened: " * string(m.samples[]) * " of " *
        string(MONITOR_WARMUP) * " warm-up samples in " * string(timeout) * " s"
    end
    gaps = sort!(m.gaps[1:min(m.samples[], MONITOR_RING)])
    m.window[] = false
    wait_idle(m)
    m.npids[] = 0
    m.peak[] = 0
    m.samples[] = 0
    m.swap_start[] = -1
    m.swap_peak[] = -1
    m.swap_os_start[] = -1
    m.commit_peak[] = -1
    monitor_reset!(reader)
    line =
        "memory monitor ready: $(round(Int, period * 1000)) ms tick (achieved p50 " *
        "$(round(percentile(gaps, 0.5); digits = 1)) ms, p99 " *
        "$(round(percentile(gaps, 0.99); digits = 1)) ms)" *
        (m.own_thread ? "" : "; no thread of its own: a busy task can starve it")
    return m, line
end

"Stops the sampler and waits for it (at most 2 s); the monitor is not used afterwards."
function close_monitor!(m::MemoryMonitor)
    m.running[] = false
    m.task === nothing && return nothing
    t0 = time()
    while !istaskdone(m.task) && time() - t0 < 2.0
        sleep(0.005)
    end
    windows_timer!(false)
    return nothing
end

"""
    monitor_begin!(m)

Opens the window of a new stage: the highest sample, the interval ring, the registered
processes and what the reader kept are cleared, and the sampler starts counting.
"""
function monitor_begin!(m::MemoryMonitor)
    m.window[] = false
    wait_idle(m)
    lock(m.lock)
    m.npids[] = 0
    unlock(m.lock)
    m.peak[] = 0
    m.samples[] = 0
    # the swap gauge: the level at the start of the stage, from which its peak is kept
    start = swap_used(m.reader)
    m.swap_start[] = start
    m.swap_peak[] = start
    m.swap_os_start[] = swap_os_peak(m.reader)
    m.commit_peak[] = -1
    monitor_reset!(m.reader)
    m.window[] = true
    return nothing
end

"""
    monitor_register!(m, pid)

Adds the process `pid` of the open stage (a child it spawned; its descendants are found by
the sampler). Safe while the sampler runs.
"""
function monitor_register!(m::MemoryMonitor, pid::Integer)
    lock(m.lock)
    try
        n = m.npids[]
        n >= MONITOR_MAX_PIDS && return nothing
        for i in 1:n
            m.pids[i] == pid && return nothing
        end
        m.pids[n+1] = Int(pid)
        m.npids[] = n + 1
    finally
        unlock(m.lock)
    end
    return nothing
end

"""
    monitor_end!(m) -> NamedTuple

Closes the window and returns what the sampler saw: `peak` (MiB, the highest sum of
the resident sizes of the stage's processes at one moment), `processes` (how many it
saw), `peaks` (the peak resident bytes of each process, by pid, where the reader
keeps them), `samples`, `swap_start` and `swap_peak` (MiB, the machine's swap in use
at the start of the stage and its highest level during it; `nothing` for a reader
with no such gauge), `commit_peak` (MiB, the highest sum of the commit charge of the
stage's processes at one moment), `swap_exact` (the OS's own peak counter rose, so
`swap_peak` is exact), `swap_upper` (the OS's peak since it started, when it did not
rise: the stage stayed at or below it), the achieved interval `p50`, `p99` and `max`
in ms, and `degraded` (the 99th percentile above [`MONITOR_DEGRADED_FACTOR`](@ref)
periods). It waits for two more ticks first, so the end of the stage is in a sample.
"""
function monitor_end!(m::MemoryMonitor)
    s0 = m.samples[]
    t0 = time()
    while m.samples[] < s0 + 2 && time() - t0 < max(0.2, 10 * m.period)
        sleep(m.period / 2)
    end
    m.window[] = false
    wait_idle(m)
    n = min(m.samples[], MONITOR_RING)
    gaps = sort!(m.gaps[1:n])
    p99 = percentile(gaps, 0.99)
    peaks = copy(reader_peaks(m.reader))
    # the sampler is idle now: the OS's own high-water mark of the swap, read once more
    os_end = m.swap_os_start[] < 0 ? -1 : swap_os_peak(m.reader)
    swap_exact = os_end > m.swap_os_start[] && m.swap_os_start[] >= 0
    swap_peak = swap_exact ? max(m.swap_peak[], os_end) : m.swap_peak[]
    swap_upper = os_end >= 0 && !swap_exact ? max(os_end, m.swap_peak[]) : -1
    return (
        peak = m.peak[] ÷ 1024^2,
        processes = max(m.npids[], length(peaks)),
        peaks = peaks,
        samples = m.samples[],
        swap_start = m.swap_start[] < 0 ? nothing : m.swap_start[] ÷ 1024^2,
        swap_peak = swap_peak < 0 ? nothing : swap_peak ÷ 1024^2,
        commit_peak = m.commit_peak[] < 0 ? nothing : m.commit_peak[] ÷ 1024^2,
        swap_exact = swap_exact,
        swap_upper = swap_upper < 0 ? nothing : swap_upper ÷ 1024^2,
        p50 = percentile(gaps, 0.5),
        p99 = p99,
        max = isempty(gaps) ? 0.0 : Float64(last(gaps)),
        degraded = p99 > MONITOR_DEGRADED_FACTOR * m.period * 1000,
    )
end

"""
    monitor_text(fig, period = MONITOR_PERIOD) -> String

The report fragment of a stage's sampled figure:
`concurrent X MiB (sampled N ms, p99 Y ms)`, with `degraded`
when the sampler's own interval was too coarse to trust it.
"""
function monitor_text(fig, period::Real = MONITOR_PERIOD)::String
    base =
        "concurrent $(fig.peak) MiB (sampled $(round(Int, period * 1000)) ms, " *
        "p99 $(round(fig.p99; digits = 1)) ms"
    return base * (fig.degraded ? "; degraded)" : ")")
end

# --- the Windows reader: resident bytes and peaks of a list of processes, and the tree walk

"""
The Windows reader, a callable object. Called with `(pids, n)` it reads every process with
`GetProcessMemoryInfo` on a handle opened once per process (kept until the stage's reset),
returns the sum of the working sets (the concurrent figure), and keeps the highest
`PeakWorkingSetSize` seen for each process in `peaks` (a lifetime counter of the OS, so a
process found a few milliseconds late still gives its whole peak). [`discover_new!`](@ref)
finds the descendants of the registered processes from a snapshot of the process list (the
parent process id), each tick: a process that lives for less than one tick can be missed.
"""
mutable struct WindowsResidentReader
    handles::Dict{Int,Ptr{Cvoid}}
    peaks::Dict{Int,Int}
    buf::Vector{UInt64}
    entry::Vector{UInt8}
    snap_pid::Vector{UInt32}
    snap_ppid::Vector{UInt32}
    known::Vector{Bool}
    pagefile::Vector{UInt8}
    pagefile_len::Base.RefValue{UInt32}
    commit_sum::Int
end
WindowsResidentReader() = WindowsResidentReader(
    Dict{Int,Ptr{Cvoid}}(), Dict{Int,Int}(), zeros(UInt64, 12), zeros(UInt8, 568),
    zeros(UInt32, 8192), zeros(UInt32, 8192), zeros(Bool, 8192),
    zeros(UInt8, 4096), Ref{UInt32}(0), 0,
)

"""
The pagefile bytes in use on this machine (`NtQuerySystemInformation`,
`SystemPageFileInformation`: one entry per pagefile with its size, pages in use and peak, in
pages of 4 KiB); -1 when the call fails. No administrator right is needed.
"""
swap_used(r::WindowsResidentReader)::Int = pagefile_bytes(r, 8)

"The highest pagefile level the OS has kept since it started (the `PeakUsage` field)."
swap_os_peak(r::WindowsResidentReader)::Int = pagefile_bytes(r, 12)

# the sum over the pagefiles of the 4-byte field at `field` (8: pages in use, 12: peak)
function pagefile_bytes(r::WindowsResidentReader, field::Int)::Int
    st = ccall((:NtQuerySystemInformation, "ntdll"), Int32,
        (UInt32, Ptr{UInt8}, UInt32, Ptr{UInt32}), 18, r.pagefile, 4096, r.pagefile_len)
    st == 0 || return -1
    pages = 0
    off = 0
    GC.@preserve r begin
        while off + 16 <= length(r.pagefile)
            p = pointer(r.pagefile) + off
            pages += Int(unsafe_load(Ptr{UInt32}(p + field)))
            next = Int(unsafe_load(Ptr{UInt32}(p)))
            next == 0 && break
            off += next
        end
    end
    return pages * 4096
end

function (r::WindowsResidentReader)(pids::Vector{Int}, n::Int)::Int
    total = 0
    commit = 0
    @inbounds for i in 1:n
        pid = pids[i]
        h = get(r.handles, pid, C_NULL)
        if h == C_NULL
            # PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_VM_READ
            h = ccall((:OpenProcess, "kernel32"), Ptr{Cvoid}, (UInt32, Cint, UInt32),
                0x1000 | 0x0010, 0, pid % UInt32)
            h == C_NULL && continue
            r.handles[pid] = h
        end
        r.buf[1] = 96
        ok = ccall((:K32GetProcessMemoryInfo, "kernel32"), Cint,
            (Ptr{Cvoid}, Ptr{UInt64}, UInt32), h, r.buf, 96)
        # PROCESS_MEMORY_COUNTERS: cb + PageFaultCount, PeakWorkingSetSize, WorkingSetSize
        if ok != 0
            total += Int(r.buf[3])
            commit += Int(r.buf[8])    # PagefileUsage: the commit charge
            peak = Int(r.buf[2])
            peak > get(r.peaks, pid, 0) && (r.peaks[pid] = peak)
        end
    end
    r.commit_sum = commit
    return total
end

last_commit(r::WindowsResidentReader) = r.commit_sum

function discover_new!(r::WindowsResidentReader, pids::Vector{Int}, n::Int)::Int
    n == 0 && return n
    # TH32CS_SNAPPROCESS; PROCESSENTRY32W: dwSize at
    # 0, th32ProcessID at 8, th32ParentProcessID at 32
    snap = ccall((:CreateToolhelp32Snapshot, "kernel32"), Ptr{Cvoid},
        (UInt32, UInt32), 0x2, 0)
    snap == Ptr{Cvoid}(-1) && return n
    count = 0
    entry = pointer(r.entry)
    GC.@preserve r begin
        unsafe_store!(Ptr{UInt32}(entry), 568)
        ok = ccall((:Process32FirstW, "kernel32"), Cint, (Ptr{Cvoid}, Ptr{UInt8}),
            snap, entry)
        while ok != 0 && count < length(r.snap_pid)
            count += 1
            @inbounds r.snap_pid[count] = unsafe_load(Ptr{UInt32}(entry + 8))
            @inbounds r.snap_ppid[count] = unsafe_load(Ptr{UInt32}(entry + 32))
            ok = ccall((:Process32NextW, "kernel32"), Cint, (Ptr{Cvoid}, Ptr{UInt8}),
                snap, entry)
        end
    end
    ccall((:CloseHandle, "kernel32"), Cint, (Ptr{Cvoid},), snap)
    # a process whose parent is in the list joins it; repeat until
    # no one joins (the snapshot is not ordered by parentage)
    @inbounds for i in 1:count
        r.known[i] = false
    end
    grew = true
    while grew && n < length(pids)
        grew = false
        @inbounds for i in 1:count
            r.known[i] && continue
            parent = Int(r.snap_ppid[i])
            parent == 0 && continue
            inlist = false
            for j in 1:n
                pids[j] == parent && (inlist = true; break)
            end
            inlist || continue
            pid = Int(r.snap_pid[i])
            r.known[i] = true
            dup = false
            for j in 1:n
                pids[j] == pid && (dup = true; break)
            end
            if !dup && n < length(pids)
                n += 1
                pids[n] = pid
                grew = true
            end
        end
    end
    return n
end

monitor_reset!(r::WindowsResidentReader) = (release!(r); empty!(r.peaks); nothing)
reader_peaks(r::WindowsResidentReader) = r.peaks

"Closes the handles of a [`WindowsResidentReader`](@ref)."
function release!(r::WindowsResidentReader)
    for h in values(r.handles)
        ccall((:CloseHandle, "kernel32"), Cint, (Ptr{Cvoid},), h)
    end
    empty!(r.handles)
    return nothing
end
release!(::Any) = nothing

"""
    merge_swap(fig, mfig) -> NamedTuple

`fig` with the machine's swap peak of the stage when the monitor's reader has the
gauge ([`swap_used`](@ref)); the figure is machine-wide, so every other program's
swapping counts in it, and its source names the level at the start of the stage.
"""
function merge_swap(fig, mfig)
    hasproperty(mfig, :swap_peak) && mfig.swap_peak !== nothing || return fig
    exact = hasproperty(mfig, :swap_exact) && mfig.swap_exact
    upper = hasproperty(mfig, :swap_upper) ? mfig.swap_upper : nothing
    what =
        "machine-wide pagefile in use; $(mfig.swap_start) MiB at the start of the stage; " *
        (
            exact ? "the OS peak counter rose, so this is the exact highest level" :
            "sampled $(round(Int, MONITOR_PERIOD * 1000)) ms" *
            (upper === nothing ? "" : ", at most $upper MiB (the OS peak, not exceeded)")
        )
    return merge(
        fig,
        (swap = mfig.swap_peak, swap_quality = exact ? "measured" : "partial",
            swap_source = what),
    )
end

"""
    merge_commit(fig, mfig) -> NamedTuple

`fig` with the sampled commit peak where it is higher than the account's own figure (the
job's `PeakJobMemoryUsed`): a stage whose heavy processes were not inside the job (they left
it, or started before they were assigned) would otherwise report a commit far below its
resident memory. The sampled figure is a concurrent peak over every process found.
"""
function merge_commit(fig, mfig)
    hasproperty(fig, :commit) && hasproperty(mfig, :commit_peak) || return fig
    sampled = mfig.commit_peak
    sampled === nothing && return fig
    fig.commit !== nothing && sampled <= fig.commit && return fig
    ms = round(Int, MONITOR_PERIOD * 1000)
    part = fig.commit !== nothing ? "; the job held only part of them" : ""
    return merge(
        fig,
        (commit = sampled, commit_quality = "partial",
            commit_source = "sampled $ms ms over the stage's processes" * part),
    )
end

"""
    merge_monitor(fig, mfig) -> NamedTuple

The stage figure `fig` (of [`finish_stage`](@ref)) completed with what the monitor `mfig`
saw ([`monitor_end!`](@ref)): where both know the peak of a process the larger counts (the
account's handles are exact for the processes it started; the monitor found the descendants
by their parent), and the physical figure is the SUM over every process of the stage, those
that already exited included. A figure without per-process peaks is returned as it is.
"""
function merge_monitor(fig, mfig)
    fig = merge_commit(merge_swap(fig, mfig), mfig)
    hasproperty(fig, :pid_peaks) && !isempty(mfig.peaks) || return fig
    merged = copy(fig.pid_peaks)
    for (pid, v) in mfig.peaks
        merged[pid] = max(get(merged, pid, 0), v)
    end
    n = length(merged)
    return merge(
        fig,
        (
            pid_peaks = merged,
            processes = n,
            # the peak of the stage is the sampled concurrent
            # one; the sum over the processes (one after another,
            # a stage can have hundreds) is named for what it is
            concurrent = mfig.peak,
            concurrent_source = "sampled $(round(Int, MONITOR_PERIOD * 1000)) ms, p99 " *
                                "$(round(mfig.p99; digits = 1)) ms" *
                                (mfig.degraded ? "; degraded" : ""),
            ram = sum(values(merged)) ÷ 1024^2,
            ram_label = "per-process peaks summed",
            ram_quality = "partial",
            ram_source = "over $n processes, not simultaneous",
        ),
    )
end

"The figures of a stage that hold the highest value of a stage and its nested steps."
const ROLLUP_PEAKS =
    (:ram, :swap, :commit, :concurrent, :footprint, :resident, :compressed)

"""
    rollup(fig, kids) -> NamedTuple

The figure of a step with the figures `kids` of the steps nested in it. A spawn belongs to
the innermost step only, so a stage that runs its programs through steps of its own would
otherwise report almost nothing (a stage of arm64 showed 4 MiB and 0 swap above an inner
step with 12549 MiB and 10016 MiB of swap). For each peak the highest value of the step
and its kids counts, with the quality and source of the figure it came from (the nested
steps run one after another, so the highest is the stage's peak). Where a system's RAM
figure is a sum over processes, it is summed over the kids too, as are the process counts
and the swap-out volume of macOS; the per-process peaks are merged, the larger of each.
"""
function rollup(fig::NamedTuple, kids)
    isempty(kids) && return fig
    all = Any[fig; kids...]
    out = fig
    summed = any(f -> haskey(f, :ram_label), all)
    nproc =
        sum((f.processes for f in all if haskey(f, :processes) && f.processes isa Number);
            init = 0)
    for key in ROLLUP_PEAKS
        have = [f for f in all if haskey(f, key) && getfield(f, key) isa Number]
        isempty(have) && continue
        qual, src = Symbol(key, "_quality"), Symbol(key, "_source")
        if key === :ram && summed
            out = merge(
                out,
                (ram = sum(f.ram for f in have), ram_label = "per-process peaks summed",
                    ram_quality = "partial",
                    ram_source = "over $nproc processes, not simultaneous"),
            )
            continue
        end
        best = have[argmax([Float64(getfield(f, key)) for f in have])]
        best === fig && continue
        change = Pair{Symbol,Any}[key=>getfield(best, key)]
        haskey(best, qual) && push!(change, qual => getfield(best, qual))
        haskey(best, src) && push!(
            change,
            src => string(getfield(best, src),
                "; highest of the nested steps"),
        )
        out = merge(out, (; change...))
    end
    haskey(out, :processes) && nproc > 0 && (out = merge(out, (processes = nproc,)))
    if any(f -> haskey(f, :pid_peaks), all)
        merged = Dict{Int,Int}()
        for f in all
            haskey(f, :pid_peaks) && mergewith!(max, merged, f.pid_peaks)
        end
        out = merge(out, (pid_peaks = merged,))
    end
    counted = [f for f in all if haskey(f, :swapouts) && f.swapouts isa Number]
    if !isempty(counted)
        out = merge(out, (swapouts = sum(f.swapouts for f in counted),))
        # a stage with no process of its own takes the quality and source of the nested
        # steps that counted (not its own "n/a: no process spawned")
        if !(haskey(fig, :swapouts) && fig.swapouts isa Number)
            src = first(counted)
            for k in (:swapouts_quality, :swapouts_source)
                haskey(src, k) && (out = merge(out, (; k => getfield(src, k))))
            end
        end
    end
    return out
end

"""
    finish_with_monitor(acc) -> (fig, mfig or nothing)

The figures of the stage `acc` ([`finish_stage`](@ref)) and, when a monitor
runs, what it saw ([`monitor_end!`](@ref)), merged by [`merge_monitor`](@ref).
"""
function finish_with_monitor(acc)
    mon = MONITOR[]
    fig = finish_stage(acc)
    mon === nothing && return fig, nothing
    mfig = monitor_end!(mon)
    return merge_monitor(fig, mfig), mfig
end

"""
    open_build_monitor(; os = Platform.os(), reader = monitor_reader(os))

Opens the monitor of the build that starts now ([`MONITOR`](@ref)): any monitor of an
earlier build in this process is closed first, the one-line answer
(`memory monitor ready: ...`, or the exact reason it could not open) is printed, and the
build goes on in both cases. A system with no reader needs no monitor and prints nothing.
"""
function open_build_monitor(; os::Symbol = Platform.os(), reader = monitor_reader(os))
    close_build_monitor()
    reader === nothing && return nothing
    m, line = open_monitor(reader)
    note(line; terminal = true)
    MONITOR[] = m
    return nothing
end

"Closes the monitor of the build and releases the handles of its reader."
function close_build_monitor()
    m = MONITOR[]
    MONITOR[] = nothing
    m === nothing && return nothing
    close_monitor!(m)
    release!(m.reader)
    return nothing
end

"Registers the process `pid` (found by an event, such as a job's new-process message)."
function monitor_register_pid(pid::Integer)
    m = MONITOR[]
    m === nothing || monitor_register!(m, pid)
    return nothing
end

"Registers the process `p` (a child the open stage spawned) with the monitor, if one runs."
function monitor_register_process(p::Base.Process)
    m = MONITOR[]
    m === nothing || monitor_register!(m, getpid(p))
    return nothing
end

"""
    monitor_reader(os = Platform.os()) -> reader or nothing

The reader of the system's sampled figure; `nothing` where the system keeps every figure it
needs as a high-water mark (Linux) or has no reader yet.
"""
function monitor_reader(os::Symbol = Platform.os())
    os === :windows && return WindowsResidentReader()
    os === :macos && return MacResidentReader()
    return nothing
end
