# SPDX-License-Identifier: LGPL-3.0-or-later

"""
The lock of the memory-heavy tools. A daemon runs at most one heavy command at a time: the
others wait in the order they came. The sub processes of the running command (a nested
`bysl` call that carries its token) inherit the lock and never wait for it.
"""
module Jobs

"The tools that start long, memory-heavy programs (one at a time per daemon)."
const HEAVY =
    ("fits", "docs", "unit", "test", "precommit", "vis", "assets", "pkg", "cleanroom",
        "gh-ci")

"The tools of which one command at most runs or waits per daemon: a second is refused."
const SINGLE = ("gh-ci",)

"A command that holds, or waits for, the lock."
struct Job
    token::String
    tool::String
    root::String
    started::Float64
    "when the command last wrote output (the time it started, until then)"
    activity::Base.RefValue{Float64}
    "the sub process while it runs, to end it by `cancel_place!`"
    proc::Base.RefValue{Any}
end

Job(token, tool, root, started::Float64) =
    Job(token, tool, root, started, Ref(started), Ref{Any}(nothing))

"Thrown by [`acquire!`](@ref) when a tool of [`SINGLE`](@ref) already runs or waits."
struct Duplicate <: Exception
    job::Job
end

"The lock, its queue and the number of sub processes that run."
mutable struct Registry
    lock::ReentrantLock
    holder::Union{Nothing,Job}
    queue::Vector{Tuple{Job,Channel{Nothing}}}
    running::Int
end

Registry() = Registry(ReentrantLock(), nothing, Tuple{Job,Channel{Nothing}}[], 0)

"A token no other command has."
new_token() =
    string(
        getpid(),
        "-",
        string(time_ns(); base = 16),
        "-",
        string(rand(UInt32); base = 16),
    )

Job(tool::AbstractString, root::AbstractString) =
    Job(new_token(), String(tool), String(root), time())

"The command of `tool` that holds the lock or waits for it, or `nothing`."
function find_tool(reg::Registry, tool::AbstractString)
    return lock(reg.lock) do
        reg.holder !== nothing && reg.holder.tool == tool && return reg.holder
        i = findfirst(q -> q[1].tool == tool, reg.queue)
        return i === nothing ? nothing : reg.queue[i][1]
    end
end

"""
    acquire!(reg, job; single = false, waiting = (holder, place) -> nothing) -> Bool

Takes the lock for `job`, or waits for it in a plain first-in, first-out queue: nothing
polls and nothing is timed, the one that releases hands the lock straight to the next in
line. `waiting(holder, place)` is called once when the job has to queue (`place` 1 is
next). The result is `false` when [`cancel!`](@ref) took the job out of the queue.
"""
function acquire!(reg::Registry, job::Job; single::Bool = false,
    waiting = (holder, place) -> nothing)
    ready = Channel{Nothing}(1)
    holder, place = lock(reg.lock) do
        if single
            dup = find_tool(reg, job.tool)
            dup === nothing || throw(Duplicate(dup))
        end
        if reg.holder === nothing && isempty(reg.queue)
            reg.holder = job
            return (nothing, 0)
        end
        push!(reg.queue, (job, ready))
        return (reg.holder, length(reg.queue))
    end
    place == 0 && return true
    waiting(holder, place)
    try
        take!(ready)
        return true
    catch
        return false
    end
end

"Takes a waiting `job` out of the queue (its client went away); false if it is not in it."
function cancel!(reg::Registry, job::Job)
    ready = lock(reg.lock) do
        i = findfirst(q -> q[1] === job, reg.queue)
        i === nothing ? nothing : popat!(reg.queue, i)[2]
    end
    ready === nothing && return false
    close(ready)
    return true
end

"Releases the lock if `job` holds it; the first in the queue, if any, gets it."
function release!(reg::Registry, job::Job)
    lock(reg.lock) do
        reg.holder === job || return nothing
        if isempty(reg.queue)
            reg.holder = nothing
        else
            reg.holder, ready = popfirst!(reg.queue)
            put!(ready, nothing)
        end
    end
    return nothing
end

"Notes that the running command wrote output now (a hung command stops writing)."
function touch!(reg::Registry)
    lock(reg.lock) do
        reg.holder === nothing || (reg.holder.activity[] = time())
    end
    return nothing
end

"""
    cancel_place!(reg, place; kill) -> Union{Nothing,Job}

Ends the command at `place`: 0 is the running one (`kill` ends its sub process tree), 1 and
up wait in the queue (first in line is 1) and leave it. The result is the job, or `nothing`
when no command is at that place.
"""
function cancel_place!(reg::Registry, place::Integer; kill = proc -> nothing)
    if place == 0
        job = lock(() -> reg.holder, reg.lock)
        job === nothing && return nothing
        proc = job.proc[]
        proc === nothing || kill(proc)
        return job
    end
    entry = lock(reg.lock) do
        1 <= place <= length(reg.queue) ? reg.queue[place] : nothing
    end
    entry === nothing && return nothing
    cancel!(reg, entry[1])
    return entry[1]
end

"Does the running command have this token? Then a call that carries it inherits the lock."
inherits(reg::Registry, token::AbstractString) =
    lock(() -> reg.holder !== nothing && reg.holder.token == token, reg.lock)

"Counts a sub process that starts (`+1`) or ends (`-1`)."
count_run!(reg::Registry, delta::Int) = lock(() -> reg.running += delta, reg.lock)

"Is something running or waiting? A busy daemon is neither stopped nor restarted."
busy(reg::Registry) =
    lock(() -> reg.holder !== nothing || reg.running > 0 || !isempty(reg.queue), reg.lock)

"The lines `bysl daemon status` prints: the holder, then the queue."
function describe(reg::Registry; now = time())
    lock(reg.lock) do
        lines = String[]
        line(tag, j) =
            string(tag, j.tool, " (", j.root, "), ", round(Int, now - j.started), " s")
        if reg.holder !== nothing
            h = reg.holder
            push!(
                lines,
                string(line("running: ", h), ", last output ",
                    round(Int, now - h.activity[]), " s ago"),
            )
        end
        for (i, q) in enumerate(reg.queue)
            push!(lines, string(line("waiting: ", q[1]), " (place ", i, ")"))
        end
        return lines
    end
end

end
