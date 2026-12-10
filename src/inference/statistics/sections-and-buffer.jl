# SPDX-License-Identifier: LGPL-3.0-or-later

# The run statistics, part 1: the size of the buffer (`statisticsCap`), the grammar of
# the sections (`STAT_SECTIONS`), and the `StatBuffer` itself: its lines, its flushes
# to the scratch file, and the recorders of rows, tables, text and attempt blocks.

"The share of the memory budget a [`StatBuffer`](@ref) may hold before it flushes."
const STATISTICS_MEMORY_SHARE = 1.0e-4

"The smallest flush size (bytes), whatever the budget says. A few attempts fit in it."
const STATISTICS_BUFFER_MIN = 65_536

"The largest flush size (bytes): the buffer is a guard, never a cache."
const STATISTICS_BUFFER_MAX = 67_108_864

"""
    statisticsCap(headroom = MEMORY_HEADROOM; memory = Scattering._systemMemory) -> Int

The size, in bytes, at which a [`StatBuffer`](@ref) flushes to its scratch file between two
phases. It is `STATISTICS_MEMORY_SHARE` of the memory budget, held between
`STATISTICS_BUFFER_MIN` and `STATISTICS_BUFFER_MAX`. A run's statistics take a few kilobytes
per attempt, so this is a guard and in practice is never reached.

# Arguments
- `headroom`: percent of the total memory left free (the run's `memoryHeadroom`).
- `memory`: a function returning `(free, total)` bytes, as for the forward cache.

# Returns
- The cap in bytes, an `Int`.

# Exceptions
- None.
"""
function statisticsCap(headroom::Real = MEMORY_HEADROOM; memory = _systemMemory)
    free, total = memory()
    budget = max(free - round(Int, headroom / 100 * total), 0)
    return clamp(round(Int, STATISTICS_MEMORY_SHARE * budget),
        STATISTICS_BUFFER_MIN, STATISTICS_BUFFER_MAX)
end
"The width of the name column of a statistics row. It is a multiple of 8, so rows align."
const _STAT_NAME_WIDTH = 32

"The width of a table cell of the statistics (a multiple of 8)."
const _STAT_CELL_WIDTH = 16

"The gap in c1 between two neighbouring draws of an axis that counts as a jump."
const STAT_C1_JUMP = 0.05

"How far from a c1 bound (absolute) a draw's c1 still counts as pinned at it."
const STAT_C1_PIN_TOL = 1.0e-6

"The fewest draws a bin of the axis shape needs for its median to be reported."
const STAT_BIN_MIN = 5

"""
    STAT_SECTIONS

The sections of the statistics log. Each entry has a `name`, a `kind` (`:scalars`, `:table`
or `:text`), and `columns`. `columns` holds the row names of a scalars section, the header
of a table, or `String[]` for text. `level` is `:run` (once per run) or `:attempt` (in each
attempt's block). `open` marks a table whose header may continue past `columns`, with one
column per sampled parameter. Every section a run writes is listed here, with its names and
header exactly as given. A scalar row may be left out when it does not apply.
`src/inference/README.md` lists the same table, and the unit test checks the writer against
it. [`statParse`](@ref) reads a log using this table.
"""
const STAT_SECTIONS = [
    (name = "settings", kind = :scalars, level = :attempt, open = false,
        columns = ["triggeredBy", "triggerClass", "rung", "targetAccept", "nChains",
            "nSamples", "nAdapt", "nDraws", "rngSeed", "chainStartRadii", "c1Mode",
            "kinkWatch", "mapNStarts", "mapMaxIter"]),
    (name = "problem", kind = :text, level = :attempt, open = false, columns = String[]),
    (name = "map search", kind = :text, level = :attempt, open = false,
        columns = String[]),
    (name = "map search again", kind = :text, level = :attempt, open = false,
        columns = String[]),
    (name = "nuts", kind = :text, level = :attempt, open = false, columns = String[]),
    (name = "chains", kind = :table, level = :attempt, open = false,
        columns = CHAIN_COLUMNS),
    (name = "chain totals", kind = :scalars, level = :attempt, open = false,
        columns = ["chainsRun", "chainsPooled", "pooledDraws", "divergentDraws",
            "warmupDivergentDraws"]),
    (name = "posterior", kind = :text, level = :attempt, open = false,
        columns = String[]),
    (name = "bounds", kind = :table, level = :attempt, open = false,
        columns = ["coordinate", "median", "sd", "distanceSd", "shareNearBound"]),
    (name = "axes", kind = :text, level = :attempt, open = false, columns = String[]),
    (name = "correlation", kind = :table, level = :attempt, open = true,
        columns = ["parameter"]),
    (name = "residuals", kind = :scalars, level = :attempt, open = false,
        columns = ["residualSource", "residualCount", "durbinWatson", "runsCount",
            "runsExpected", "runsZ", "runsP"]),
    (name = "convergence", kind = :table, level = :attempt, open = false,
        columns = ["parameter", "rhat", "essBulk", "essTail", "sd", "mcse"]),
    (name = "gate", kind = :scalars, level = :attempt, open = false,
        columns = ["rhatMax", "essMin", "essTailMin", "nDivergent", "divergentShare",
            "gate"]),
    (name = "modes", kind = :scalars, level = :attempt, open = false,
        columns = ["modes", "modeWeights", "modeLogMass", "modeLogMassErr",
            "weightsUncertain", "rewhitenedNats"]),
    (name = "health", kind = :scalars, level = :attempt, open = false,
        columns = ["stepSizeInitial", "stepSizeReached", "leapfrogTotal",
            "leapfrogSampling", "leapfrogPerEss", "gradientEvals", "nonFiniteEvals",
            "curvatureSamples", "c1AtLowerBound", "c1AtUpperBound"]),
    (name = "c1 search", kind = :scalars, level = :attempt, open = false,
        columns = ["c1Solves", "c1BrentIterations", "c1BrentPerSolve", "c1ScanAtEdge",
            "c1WlsErrors"]),
    (name = "kink check", kind = :table, level = :attempt, open = false,
        columns = ["chain", "checks", "drawsExamined", "drawsTwoBasins", "firedAtDraw"],
    ),
    (name = "stage timings", kind = :table, level = :attempt, open = false,
        columns = ["stage", "seconds", "jit", "gc", "notes"]),
    (name = "outcome", kind = :scalars, level = :attempt, open = false,
        columns = ["stopped", "next"]),
    (name = "statistics error", kind = :text, level = :attempt, open = false,
        columns = String[]),
    (name = "attempts", kind = :table, level = :run, open = false,
        columns = ["attempt", "label", "outcome"]),
    (name = "result", kind = :scalars, level = :run, open = false,
        columns = ["attempts", "keptAttempt", "keptLabel", "keptBecause", "failed",
            "statisticsFlushes", "statisticsFlushSeconds"]),
]

# The entry of STAT_SECTIONS for a section name
# (`map search again 2` is `map search again`).
function _statSection(name::AbstractString)
    base = replace(name, r" \d+$" => "")
    i = findfirst(s -> s.name == base, STAT_SECTIONS)
    return i === nothing ? nothing : STAT_SECTIONS[i]
end

"""
    StatBuffer

The statistics of one run, in the order they were recorded. It holds the lines not yet
flushed (`lines`, at most `cap` bytes), the scratch file the flushed lines went to (`spill`,
made at the first flush), and the bookkeeping of the attempts. There is one per run, shared
by the threads that record into it. Every method takes `lock`.

# Fields
- `lock`: held by every method.
- `lines`, `bytes`, `cap`: the pending lines, their size and the flush size.
- `spill`: the scratch file (`nothing` until the first flush with something to write).
- `flushSeconds`, `nFlushes`: the time and number of the flushes (their cost is part of the
    timing table).
- `attempts`: the labels of the attempts started so far, in order.
- `pending`: the label, trigger, trigger class and rung the next attempt will carry (see
    [`statLabel!`](@ref)).
- `kept`, `keptWhy`: the attempt kept and why (the last [`statKeep!`](@ref)).
- `stage0`: the number of stages the run's timing log had when the current attempt began.
- `again`: how many `map search again` sections the current attempt has.
- `outcome`, `errors`: the `outcome` rows and `statistics error` lines of the current
    attempt, written when the attempt ends.
- `kink`: what the chains' kink watch did in the current attempt, a row per chain.
- `divergences`: one row per divergent draw, for every attempt (see
    [`statDivergences`](@ref)).
- `c1base`: the c1 search tallies when the current attempt began.
- `records`: one row per attempt in order, `name => value` (`label`, `class`, `seed`,
    `delta`, `nAdapt`, `nDraws`, `rhat`, `ess`, `divergent`, `seconds`; a field the attempt
    never reached is absent), see [`statAttemptInfo!`](@ref); they become the LOG rows
    `attempt<k>...`.
"""
mutable struct StatBuffer
    const lock::ReentrantLock
    lines::Vector{String}
    bytes::Int
    cap::Int
    spill::Union{Nothing,String}
    flushSeconds::Float64
    nFlushes::Int
    attempts::Vector{String}
    pending::NamedTuple{(:label, :trigger, :class, :rung),NTuple{4,String}}
    kept::Int
    keptWhy::String
    stage0::Int
    again::Int
    outcome::Vector{Tuple{String,String}}
    errors::Vector{String}
    kink::Vector{NTuple{5,Int}}
    divergences::Vector{Any}
    c1base::Any
    records::Vector{Dict{String,Any}}
end

const _NO_PENDING = (label = "", trigger = "", class = "", rung = "")

StatBuffer(; cap::Integer = statisticsCap()) = StatBuffer(
    ReentrantLock(), String[], 0, cap, nothing, 0.0, 0, String[], _NO_PENDING, 0, "", 0,
    0,
    Tuple{String,String}[], String[], NTuple{5,Int}[], Any[], nothing,
    Dict{String,Any}[],
)

"""
The [`StatBuffer`](@ref) of a run, made on the first call and kept in the run's stage log.
For a run without a stage log it is `nothing`, and every `stat*` function does nothing.

# Returns
- `Union{Nothing,StatBuffer}`.

# Exceptions
- None.
"""
statBuffer(::Nothing) = nothing
function statBuffer(timing::StageLog)
    lock(timing.lock) do
        b = get(timing.info, "statistics", nothing)
        b isa StatBuffer && return b
        headroom = get(timing.info, "memoryHeadroom", MEMORY_HEADROOM)
        return timing.info["statistics"] = StatBuffer(; cap = statisticsCap(headroom))
    end
end

"""
Forgets what the buffer holds, and its scratch file, at the start of a new run on the same
stage log. A `runModel` call starts its statistics afresh.

# Returns
- `nothing`.

# Exceptions
- None.
"""
statReset!(::Nothing) = nothing
function statReset!(b::StatBuffer)
    lock(b.lock) do
        b.spill === nothing || rm(b.spill; force = true)
        b.spill = nothing
        empty!(b.lines)
        empty!(b.attempts)
        b.bytes = 0
        b.flushSeconds = 0.0
        b.nFlushes = 0
        b.pending = _NO_PENDING
        b.kept = 0
        b.keptWhy = ""
        b.stage0 = 0
        b.again = 0
        empty!(b.outcome)
        empty!(b.errors)
        empty!(b.kink)
        empty!(b.divergences)
        b.c1base = nothing
        empty!(b.records)
    end
    return nothing
end

"A value as a statistics cell: an integer as it is, a float to 6 significant figures."
_statCell(x::Integer) = string(x)
_statCell(x::Bool) = string(x)
_statCell(x::Real) =
    isfinite(x) ? string(round(x; sigdigits = 6)) : "unavailable (not finite: $x)"
_statCell(::Missing) = "unavailable"
_statCell(x::AbstractVector) = join(_statCell.(x), ", ")
_statCell(x) = replace(string(x), r"[\t\r\n]+" => " ")

# Appends one line; the caller holds the lock. Flushes when the cap is reached.
function _statPush!(b::StatBuffer, line::AbstractString)
    push!(b.lines, String(line))
    b.bytes += ncodeunits(line) + 1
    b.bytes ≥ b.cap && _statFlush!(b)
    return nothing
end

# Writes the pending lines to the scratch file (made on the first call).
function _statFlush!(b::StatBuffer)
    isempty(b.lines) && return nothing
    t = time_ns()
    if b.spill === nothing
        # in this process's folder under BAYSOL's one temporary root (`Platform.tmp_dir`)
        dir = mkpath(Platform.tmp_process_dir())
        path = joinpath(dir, basename(tempname()) * ".statistics")
        b.spill = path
        atexit() do                              # our own scratch file and folder
            rm(path; force = true)
            try
                rm(dir)                          # only while it is empty
            catch
            end
        end
    end
    open(b.spill, "a") do io
        foreach(l -> println(io, l), b.lines)
    end
    empty!(b.lines)
    b.bytes = 0
    b.nFlushes += 1
    b.flushSeconds += (time_ns() - t) / NS_PER_S
    return nothing
end

"""
Flushes the pending lines of the buffer to its scratch file: a phase boundary.

# Returns
- `nothing`.

# Exceptions
- `SystemError` if the scratch file cannot be written.
"""
statPhase!(::Nothing) = nothing
statPhase!(b::StatBuffer) = lock(() -> _statFlush!(b), b.lock)

# The heading line of a section, after the blank line that ends the one before. The caller
# holds the lock.
function _statHeading!(b::StatBuffer, name::AbstractString)
    _statPush!(b, "")
    _statPush!(b, "-- $name --")
    return nothing
end

"""
    statSection!(buf, name)

Opens the section `name`: a blank line, then `-- name --`. The rows, table, or text lines
recorded next belong to it, up to the next section.

# Returns
- `nothing`.

# Exceptions
- None.
"""
statSection!(::Nothing, ::AbstractString) = nothing
statSection!(b::StatBuffer, name::AbstractString) =
    (lock(() -> _statHeading!(b, name), b.lock); nothing)

"""
    statRow!(buf, name, value)

Records the row `name`, then spaces, a tab, and the value. A name of at most 31 characters
keeps the rows aligned as in the run log. A reader strips the spaces. A non-finite number is
written as `unavailable (not finite: ...)`, and `missing` as `unavailable`. Never as zero.

# Returns
- `nothing`.

# Exceptions
- `ArgumentError` if `name` is longer than 31 characters.
"""
statRow!(::Nothing, ::AbstractString, value) = nothing
function statRow!(b::StatBuffer, name::AbstractString, value)
    length(name) < _STAT_NAME_WIDTH ||
        throw(ArgumentError("a statistics row name has at most 31 characters: $name"))
    lock(b.lock) do
        _statPush!(b, rpad(name, _STAT_NAME_WIDTH) * "\t" * _statCell(value))
    end
    return nothing
end

"""
Records that a value is not available, with the reason: `name`, tab, `unavailable: why`.

# Returns
- `nothing`.

# Exceptions
- As [`statRow!`](@ref).
"""
statUnavailable!(b, name::AbstractString, why::AbstractString) =
    statRow!(b, name, "unavailable: " * why)

"""
Records a line of text as it is (one item of a `text` section).

# Returns
- `nothing`.

# Exceptions
- None.
"""
statText!(::Nothing, ::AbstractString) = nothing
statText!(b::StatBuffer, text::AbstractString) =
    (lock(() -> _statPush!(b, text), b.lock); nothing)

"""
Records a table: a header line, then a line for each row. The cells are tab-separated. Each
cell but the last on a line is padded with spaces to 16 characters. A reader strips them.

# Returns
- `nothing`.

# Exceptions
- None.
"""
statTable!(::Nothing, header, rows) = nothing
function statTable!(b::StatBuffer, header, rows)
    line(cells) = join(
        (
            j < length(cells) ? rpad(c, _STAT_CELL_WIDTH) : c for
            (j, c) in enumerate(_statCell.(cells))
        ),
        "\t",
    )
    lock(b.lock) do
        _statPush!(b, line(header))
        foreach(r -> _statPush!(b, line(r)), rows)
    end
    return nothing
end

"""
Sets the label of the next attempt, and what led to it. `trigger` is the text of the cause,
`class` is the failure class (`convergence`, `KinkDetected`, or a ladder class), and `rung`
is the change applied. The next [`statAttempt!`](@ref) uses the label and clears it. An
attempt with no label is the `"base run"`, with class and rung `none`.

# Returns
- `nothing`.

# Exceptions
- None.
"""
statLabel!(::Nothing, ::AbstractString, ::AbstractString = ""; kw...) = nothing
function statLabel!(b::StatBuffer, label::AbstractString, trigger::AbstractString = "";
    class::AbstractString = "", rung::AbstractString = "")
    lock(b.lock) do
        b.pending = (label = String(label), trigger = String(trigger),
            class = String(class), rung = String(rung))
    end
    return nothing
end

# Writes the `outcome` and `statistics error` sections of the attempt that ends; the
# caller holds the lock.
function _statEnd!(b::StatBuffer)
    if !isempty(b.outcome)
        _statHeading!(b, "outcome")
        for (n, v) in b.outcome
            _statPush!(b, rpad(n, _STAT_NAME_WIDTH) * "\t" * _statCell(v))
        end
        empty!(b.outcome)
    end
    if !isempty(b.errors)
        _statHeading!(b, "statistics error")
        foreach(e -> _statPush!(b, e), b.errors)
        empty!(b.errors)
    end
    return nothing
end

"""
Starts the block of an attempt. It ends the one before and flushes. Then it
writes `--- attempt <k>: <label> ---` and the `settings` section, with the
trigger rows `triggeredBy`, `triggerClass`, and `rung`. `timing` is the run's
stage log. Its stage count marks where the attempt's stage timings begin.

# Returns
- The attempt's number `k` (1 for the first).

# Exceptions
- None.
"""
statAttempt!(::Nothing, ::Any) = 0
function statAttempt!(b::StatBuffer, timing)
    lock(b.lock) do
        _statEnd!(b)
        _statFlush!(b)
        p = b.pending
        label = isempty(p.label) ? "base run" : p.label
        b.pending = _NO_PENDING
        push!(b.attempts, label)
        k = length(b.attempts)
        b.again = 0
        empty!(b.kink)
        _statPush!(b, "")
        _statPush!(b, "--- attempt $k: $label ---")
        _statHeading!(b, "settings")
        row(n, v) = _statPush!(b, rpad(n, _STAT_NAME_WIDTH) * "\t" * _statCell(v))
        isempty(p.trigger) || row("triggeredBy", p.trigger)
        row("triggerClass", isempty(p.class) ? "none" : p.class)
        row("rung", isempty(p.rung) ? "none" : p.rung)
        b.stage0 = timing === nothing ? 0 : length(timing.stages)
        b.c1base = nothing
        push!(
            b.records,
            Dict{String,Any}("label" => label,
                "class" => isempty(p.class) ? "none" : p.class),
        )
        return k
    end
end

# Runs `f`. If it throws, the error goes into the attempt's `statistics error` section
# instead: the statistics never fail a run.
function _safely(f, b::StatBuffer)
    try
        return f()
    catch err
        try
            msg = replace(first(sprint(showerror, err), 300), r"[\t\r\n]+" => " ")
            lock(() -> push!(b.errors, "statisticsError: " * msg), b.lock)
        catch
        end
        return nothing
    end
end
