# SPDX-License-Identifier: LGPL-3.0-or-later

# Pausing Julia's garbage collector around the allocation-heavy stretches of a fit, with
# a byte budget so memory stays bounded.
#
# Julia collects whenever the heap has grown by an adaptive amount. With a small live heap
# and large temporary arrays (the `Y_lm` blocks of the static build) that is often: GC was
# a fifth of the wall clock of the fitting tests. [`withGcPaused`](@ref) turns automatic
# collection off for the duration of a call. Pauses nest: the collector comes back on when
# the outermost one ends, also on an exception, and only if it was on before.
# [`gcCheckpoint`](@ref), called in the allocating loops, runs one cheap young collection
# (`GC.gc(false)`) once more than the budget has been allocated since the last one. So
# garbage piles up at most `budget` bytes beyond the live data, and is cleared in a few
# large young collections, not many small ones.

export withGcPaused, gcCheckpoint, GC_PAUSE_BUDGET, gcBudgetFor, gcPauseBudget

"""
    gcBudgetFor(free) -> Int

The byte budget of [`withGcPaused`](@ref) for a machine with `free` bytes of free memory:
a quarter of it, but at least 128 MiB and at most [`GC_PAUSE_BUDGET`](@ref). A machine with
4 GiB or more free keeps the full budget. A smaller one collects more often, so the garbage
the pause may leave stays small (the result is the same, the run is a little slower).
"""
gcBudgetFor(free::Integer)::Int = clamp(Int(free) ÷ 4, 128 << 20, GC_PAUSE_BUDGET)

"""
    gcPauseBudget() -> Int

The byte budget in force: that of the open [`withGcPaused`](@ref), else
[`GC_PAUSE_BUDGET`](@ref) (outside a pause no garbage piles up beyond what the collector
leaves).
"""
gcPauseBudget()::Int = _DEPTH[] > 0 ? _BUDGET[] : GC_PAUSE_BUDGET

"""
Runs `f()` with automatic garbage collection off, and returns its value.

Pauses nest (a depth counter, under a lock): the collector is switched off by
the outermost call and back on, if it was on before, when that call ends, whether
`f` returned or threw. Nested calls keep the smallest budget given.

# Arguments
- `f`: a zero-argument function.

# Keywords
- `budget::Integer = GC_PAUSE_BUDGET`: bytes of heap growth that
    [`gcCheckpoint`](@ref) tolerates before collecting.

# Returns
- Whatever `f()` returns.
"""
function withGcPaused(f; budget::Integer = GC_PAUSE_BUDGET)
    lock(_LOCK) do
        if _DEPTH[] == 0
            _WAS_ENABLED[] = GC.enable(false)
            _OWNER[] = Threads.threadid()
            _LAST_ALLOC[] = Base.gc_bytes()
            _BUDGET[] = budget
        else
            _BUDGET[] = min(_BUDGET[], budget)
        end
        Threads.atomic_add!(_DEPTH, 1)
    end
    try
        return f()
    finally
        lock(_LOCK) do
            Threads.atomic_sub!(_DEPTH, 1)
            if _DEPTH[] == 0
                # GC.enable is per thread: only the thread that
                # disabled the collector can enable it again
                Threads.threadid() == _OWNER[] ||
                    @warn "withGcPaused ended on another thread than it began on: " *
                          "the collector stays off"
                _WAS_ENABLED[] && GC.enable(true)
            end
        end
    end
end

"""
Inside [`withGcPaused`](@ref): if more than the budget in bytes has been allocated since
the last collection, runs one young collection (`GC.gc(false)`) and resets the baseline.
The count is over all threads (`Base.gc_bytes()`). The live-heap counter does not see
what worker threads allocated until a collection. Does nothing outside a pause. It is
cheap (atomic reads and a compare), so call it once per iteration of a hot loop.

Safe from several threads, but only the thread that began the pause collects.
`GC.enable` is a per-thread switch (the collector is off while any thread has it off).
A worker's `GC.enable(true)` does nothing, and its `GC.enable(false)` would leave the
collector off for good. Workers return at once. The owning thread calls this while it
waits for them ([`tmapItems`](@ref BAYSOL.Runtime.tmapItems)).
"""
function gcCheckpoint()
    _DEPTH[] > 0 || return nothing
    Threads.threadid() == _OWNER[] || return nothing
    Base.gc_bytes() - _LAST_ALLOC[] > _BUDGET[] || return nothing
    trylock(_LOCK) || return nothing
    try
        if _DEPTH[] > 0 && Base.gc_bytes() - _LAST_ALLOC[] > _BUDGET[]
            # a collection requested while the collector is off would be skipped
            GC.enable(true)
            GC.gc(false)
            GC.enable(false)
            _LAST_ALLOC[] = Base.gc_bytes()
        end
    finally
        unlock(_LOCK)
    end
    return nothing
end
