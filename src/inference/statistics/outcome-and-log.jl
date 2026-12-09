# SPDX-License-Identifier: LGPL-3.0-or-later

# The run statistics, part 3: how an attempt ended and what came next (`statStopped!`,
# `statNext!`, `statKeep!`), the attempt's extra fields, the text of the buffer
# (`statLines`), and `statParse`, which reads a statistics log back.

"""
Records how an attempt ended when it did not reach its gate (`KinkDetected`, or an error).
This is the `stopped` row of its `outcome` section. The kink check's table is written first.

# Returns
- `nothing`.

# Exceptions
- None.
"""
statStopped!(::Nothing, ::AbstractString) = nothing
function statStopped!(b::StatBuffer, why::AbstractString)
    _safely(() -> _statKinkSection!(b), b)
    lock(() -> push!(b.outcome, ("stopped", String(why))), b.lock)
    return nothing
end

"""
Records what the run does next after an attempt: the `next` row of its `outcome` section.

# Returns
- `nothing`.

# Exceptions
- None.
"""
statNext!(::Nothing, ::AbstractString) = nothing
function statNext!(b::StatBuffer, what::AbstractString)
    lock(() -> push!(b.outcome, ("next", String(what))), b.lock)
    return nothing
end

"""
Names the attempt that is the result, and why. The last call wins. The attempt number is the
one [`statAttempt!`](@ref) returned.

# Returns
- `nothing`.

# Exceptions
- None.
"""
statKeep!(::Nothing, ::Integer, ::AbstractString) = nothing
function statKeep!(b::StatBuffer, k::Integer, why::AbstractString)
    lock(b.lock) do
        b.kept = k
        b.keptWhy = String(why)
    end
    return nothing
end

"""
Adds fields to the record of the attempt in progress, the last one started. They become the
LOG rows `attempt<k>...`. A name given again overwrites the old value.

# Returns
- `nothing`.

# Exceptions
- None.
"""
statAttemptInfo!(::Nothing; kw...) = nothing
function statAttemptInfo!(b::StatBuffer; kw...)
    lock(b.lock) do
        isempty(b.records) && return nothing
        for (k, v) in kw
            b.records[end][String(k)] = v
        end
    end
    return nothing
end

"""
The records of the attempts so far, in order (copies, `name => value` each).

# Returns
- `Vector{Dict{String,Any}}`, empty for `nothing`.

# Exceptions
- None.
"""
statRecords(::Nothing) = Dict{String,Any}[]
statRecords(b::StatBuffer) = lock(() -> copy.(b.records), b.lock)

"The number of attempts the buffer has started."
statAttempts(::Nothing) = 0
statAttempts(b::StatBuffer) = lock(() -> length(b.attempts), b.lock)

"""
The text of the buffer, in order, for the run's section. It holds every flushed line (the
scratch file is read back line by line), then the end of the last attempt. Next come the
`attempts` table (each attempt, kept or dropped) and the `result` section. The result
section says which attempt is the result and why, or that there is none (`failure`). It also
gives the cost of the statistics: the flushes.

# Arguments
- `failure`: `nothing`, or the text of the error that ended the run.

# Returns
- `Vector{String}`: the lines.

# Exceptions
- `SystemError` if the scratch file cannot be read.
"""
function statLines(b::StatBuffer; failure::Union{Nothing,AbstractString} = nothing)
    lock(b.lock) do
        _statEnd!(b)
        _statFlush!(b)
        out = String[]
        b.spill === nothing || append!(out, eachline(b.spill))
        cell(v) = _statCell(v)
        push!(out, "", "-- attempts --")
        push!(
            out,
            join(vcat(rpad.(["attempt", "label"], _STAT_CELL_WIDTH), "outcome"), "\t"),
        )
        for (k, l) in enumerate(b.attempts)
            push!(
                out,
                join(
                    vcat(rpad.([cell(k), l], _STAT_CELL_WIDTH),
                        (
                            failure !== nothing && k == length(b.attempts) ? "failed" :
                            k == b.kept ? "kept" : "dropped"
                        )), "\t"),
            )
        end
        push!(out, "", "-- result --")
        row(n, v) = push!(out, rpad(n, _STAT_NAME_WIDTH) * "\t" * cell(v))
        row("attempts", length(b.attempts))
        if failure !== nothing
            row("keptAttempt", "none")
            row("failed", failure)
        elseif b.kept > 0
            row("keptAttempt", b.kept)
            row("keptLabel", b.attempts[b.kept])
            row("keptBecause", b.keptWhy)
        else
            row("keptAttempt", "unavailable: no attempt reported its outcome")
        end
        row("statisticsFlushes", b.nFlushes)
        row("statisticsFlushSeconds", b.flushSeconds)
        return out
    end
end

"""
    StatSection

One section of a statistics log, as [`statParse`](@ref) reads it. It has the `attempt` it
belongs to (`0` for the run's own sections), its `label`, its `name` and `kind`, and its
content. The content is the `scalars` of a scalars section as `name => value` strings, the
`header` and `rows` of a table, and the `text` lines of a text section.
"""
struct StatSection
    attempt::Int
    label::String
    name::String
    kind::Symbol
    scalars::Vector{Pair{String,String}}
    header::Vector{String}
    rows::Vector{Vector{String}}
    text::Vector{String}
end

"""
    statParse(lines) -> Vector{StatSection}

Reads the lines of a statistics log, by its grammar. The input is the body of a run's
section: what [`statLines`](@ref) returns, or the lines of the file between its
`=== run ===` heading and the next. `--- attempt N: label ---` starts an attempt's
block. `-- name --` starts a section whose kind comes from [`STAT_SECTIONS`](@ref),
and an unknown name is read as text. A scalars row is `name`, spaces, a tab, and the
value. A table is a tab-separated header and its rows. A text section keeps its
lines. Padding spaces in names and cells are stripped, and blank lines are skipped.

# Returns
- `Vector{StatSection}`, in file order.

# Exceptions
- None.
"""
function statParse(lines)
    out = StatSection[]
    attempt = 0
    label = ""
    cur = nothing
    for line in lines
        m = match(r"^--- attempt (\d+): (.*) ---$", line)
        if m !== nothing
            attempt = parse(Int, m[1])
            label = String(m[2])
            cur = nothing
            continue
        end
        m = match(r"^-- (.+) --$", line)
        if m !== nothing
            def = _statSection(m[1])
            lvl = def === nothing ? :attempt : def.level
            cur = StatSection(lvl == :run ? 0 : attempt, lvl == :run ? "" : label,
                String(m[1]), def === nothing ? :text : def.kind, Pair{String,String}[],
                String[], Vector{String}[], String[])
            push!(out, cur)
            continue
        end
        (cur === nothing || isempty(strip(line))) && continue
        if cur.kind == :scalars
            i = findfirst('\t', line)
            i === nothing ? push!(cur.scalars, rstrip(line) => "") :
            push!(cur.scalars, rstrip(line[1:(i-1)]) => String(line[(i+1):end]))
        elseif cur.kind == :table
            cells = String[rstrip(c) for c in split(line, '\t')]
            isempty(cur.header) ? append!(cur.header, cells) : push!(cur.rows, cells)
        else
            push!(cur.text, String(line))
        end
    end
    return out
end
