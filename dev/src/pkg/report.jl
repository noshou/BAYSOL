# SPDX-License-Identifier: GPL-3.0-or-later

# The run report and the build log: notes, step logs, problem lines and the log file.

# --- the report

"The terminal the tool was started with (`step` points `stdout` and `stderr` elsewhere)."
const REAL_OUT = Ref{IO}(stdout)

"The lines of the report file, in order: stages, steps, problems."
const REPORT = String[]

"""
The folder of the step logs (`<work>/logs`): the
whole output of each step, never the report.
"""
const LOG_DIR = Ref("")

"""
The steps run so far as `name => log path`, in the order they started: what the build log
([`write_build_log`](@ref)) is made from. Emptied at the start of a build.
"""
const STEP_LOGS = Pair{String,String}[]

"True while a stage shows the time of each of its steps (the trace stage: its units)."
const STEP_TERMINAL = Ref(false)

"""
The file `<work>/history.tsv` that keeps the report lines (`R<TAB>line`) and steps
(`S<TAB>name<TAB>log`) of every run of one work folder, so that the build log of a resumed
build has the whole build and not only its last run. Empty outside a build.
"""
const HISTORY = Ref("")

"The report lines and steps of the earlier runs of this work folder (`--resume`)."
const PRIOR_REPORT = String[]
const PRIOR_STEPS = Pair{String,String}[]

"Appends one row to [`HISTORY`](@ref); never an error (the history is a record only)."
function remember(fields::AbstractString...)::Nothing
    isempty(HISTORY[]) && return nothing
    try
        open(io -> println(io, join(fields, '\t')), HISTORY[], "a")
    catch
    end
    return nothing
end

"Loads the rows of [`HISTORY`](@ref) into [`PRIOR_REPORT`](@ref) and [`PRIOR_STEPS`](@ref)."
function load_history()::Nothing
    empty!(PRIOR_REPORT)
    empty!(PRIOR_STEPS)
    isfile(HISTORY[]) || return nothing
    for l in eachline(HISTORY[])
        f = split(l, '\t')
        f[1] == "R" && length(f) >= 2 && push!(PRIOR_REPORT, join(f[2:end], '\t'))
        f[1] == "S" && length(f) == 3 && push!(PRIOR_STEPS, f[2] => f[3])
    end
    return nothing
end

"Lines of a step log that `problems` reports for a failed step."
const PROBLEM_LINE =
    r"Test Failed|Error During Test|Some tests did not pass|^ERROR|[Ee]xception|" *
    r"FAILED|failed:"

"""
    note(line; terminal = false)

Adds `line` to the report (and shows it on the terminal the tool was started with when
`terminal`).
"""
function note(line::AbstractString; terminal::Bool = false)
    push!(REPORT, line)
    remember("R", line)
    if terminal
        println(REAL_OUT[], line)
        flush(REAL_OUT[])
    end
    return nothing
end

"""
    problems(path, pattern = PROBLEM_LINE; limit = 12) -> Vector{String}

The lines of the log `path` that match `pattern`, trimmed to 160 characters, at most `limit`
(the last ones when there are more); the last 6 lines of the log when none matches, and
none when the file does not exist.
"""
function problems(path::AbstractString, pattern = PROBLEM_LINE; limit = 12)::Vector{String}
    isfile(path) || return String[]
    lines = [strip(l) for l in eachline(path)]
    cut(l) = length(l) > 160 ? first(l, 157) * "..." : String(l)
    hits = [cut(l) for l in lines if occursin(pattern, l)]
    isempty(hits) && return [cut(l) for l in lines[max(1, end-5):end] if !isempty(l)]
    return hits[max(1, end-limit+1):end]
end

"The log file of the step `name` (`<work>/logs/<name with odd characters as ->.log`)."
step_log(name::AbstractString) =
    joinpath(LOG_DIR[], replace(name, r"[^A-Za-z0-9._-]+" => "-") * ".log")

"""
    logged(f, path)

Calls `f()` with `stdout` and `stderr` (also those of the programs it starts) written to
the file `path`; returns what `f` returns.
"""
function logged(f, path::AbstractString)
    mkpath(dirname(path))
    return open(path, "w") do io
        redirect_stdio(f; stdout = io, stderr = io)
    end
end

"The figures of the steps finished inside each step still running (one list per level)."
const STEP_KIDS = Vector{Any}[]

"The number of steps begun by this driver (the `seq` of their [`begin_stage`](@ref))."
const STAGE_SEQ = Ref(0)

"""
    step(name, f; top = false, pattern = PROBLEM_LINE) -> Bool

Runs `f()` with its output in `<LOG_DIR>/<name>.log`, timing it, and adds one line to the
report: `name`, `ok` or `FAIL`, the wall time, and the memory of the processes `f` spawns
([`begin_stage`](@ref), read by [`finish_stage`](@ref) when `f` has returned: the OS
high-water marks, never a sample). A step fails when `f` returns `false` or throws; the
lines of its log that matter ([`problems`](@ref)) follow the report line, and a failure is
also shown on the terminal, as every `top` step (a stage) is. True when it did not fail.
"""
function step(name::AbstractString, f; top::Bool = false, pattern = PROBLEM_LINE)::Bool
    path = step_log(name)
    push!(STEP_LOGS, name => path)
    remember("S", name, path)
    t0 = time()
    STAGE_SEQ[] += 1
    acc = begin_stage(STAGE_SEQ[])
    push!(STAGE_ACCOUNTS, acc)
    push!(STEP_KIDS, Any[])
    mon = MONITOR[]
    mon === nothing || monitor_begin!(mon)
    ok = try
        logged(f, path) !== false
    catch e
        open(path, "a") do io
            println(io, "ERROR: ", sprint(showerror, e))
        end
        false
    finally
        pop!(STAGE_ACCOUNTS)
    end
    fig, mfig = finish_with_monitor(acc)
    fig = rollup(fig, pop!(STEP_KIDS))
    isempty(STEP_KIDS) || push!(last(STEP_KIDS), fig)
    mem = "   " * memory_line(fig)
    mfig === nothing || haskey(fig, :concurrent) || haskey(fig, :resident) ||
        (mem *= ", " * monitor_text(mfig, mon.period))
    line = string(top ? "" : "  ", rpad(name, top ? 10 : 36), ok ? " ok    " : " FAIL  ",
        lpad(round(time() - t0; digits = 1), 8), " s", mem)
    note(line; terminal = top || !ok || STEP_TERMINAL[])
    if !ok
        for l in problems(path, pattern)
            note("      " * l; terminal = true)
        end
        note("      log: $path"; terminal = true)
    end
    return ok
end

"""
    write_report(path, archive)

Writes the report file: the date, the revision, the machine, then [`REPORT`](@ref).
"""
function write_report(path::AbstractString, archive::AbstractString)
    m = machine_memory()
    open(path, "w") do io
        println(io, "bysl pkg   ", Dates.format(Dates.now(), "yyyy-mm-dd HH:MM"))
        println(io, "revision   ", build_revision())
        println(io, "machine    ", Platform.arch(), ", ", logical_cores(),
            " logical cores (build: ", juliac_threads(), " threads), RAM ",
            mib_or_unknown(m.ram), ", swap ", mib_or_unknown(m.swap))
        println(io, "archive    ", archive)
        println(
            io,
            "peaks      the child processes of the step only (RSS and swapped-out " *
            "memory; macOS: swap in use over its level at the start of the step, " *
            "machine-wide)",
        )
        println(io)
        foreach(l -> println(io, l), REPORT)
    end
    return nothing
end

# --- the build log (tracked in the repository)

"The folder of the build logs below the repository root."
const BUILD_LOG_DIR = ("dev", "build-logs")

"Lines of a step log kept at its start and at its end (the middle is progress output)."
const LOG_KEEP_HEAD = 40
const LOG_KEEP_TAIL = 120

"The longest line of a step log kept; a longer one is cut."
const LOG_LINE_MAX = 160

"""
A line of a terminal plot: Braille cells (the scatter plots), block characters (the
histograms) or the frame characters. Such lines are left out of the build log.
"""
const PLOT_CHARS = r"[\u2800-\u28ff\u2580-\u259f\u2502\u250c\u2510\u2514\u2518]"

"A terminal colour or cursor sequence."
const ANSI_SEQUENCE = r"\e\[[0-9;?]*[ -/]*[@-~]"

"""
    clean_log(text) -> Vector{String}

The lines of one step log worth keeping: no terminal colours, a progress bar redrawn with
`\\r` counts as its last drawing, terminal plots and their centred titles and labels are
left out ([`PLOT_CHARS`](@ref); a line indented 30 columns or more), trailing blanks and
runs of blank lines are removed, a line is cut at [`LOG_LINE_MAX`](@ref) characters and a
line repeated right after itself becomes one line with `(x N)`.
"""
function clean_log(text::AbstractString)::Vector{String}
    kept = String[]
    for raw in split(text, '\n')
        parts = filter(!isempty, split(raw, '\r'))
        line =
            rstrip(replace(isempty(parts) ? "" : String(parts[end]), ANSI_SEQUENCE => ""))
        (occursin(PLOT_CHARS, line) || occursin(r"^\s{30,}\S", line)) && continue
        isempty(line) && (isempty(kept) || isempty(last(kept))) && continue
        length(line) > LOG_LINE_MAX && (line = first(line, LOG_LINE_MAX - 3) * "...")
        push!(kept, line)
    end
    while !isempty(kept) && isempty(last(kept))
        pop!(kept)
    end
    out = String[]
    i = 1
    while i <= length(kept)
        n = 1
        while i + n <= length(kept) && kept[i+n] == kept[i] && !isempty(kept[i])
            n += 1
        end
        push!(out, n == 1 ? kept[i] : "$(kept[i])   (x $n)")
        i += n
    end
    return out
end

"""
    trim_log(lines; head = LOG_KEEP_HEAD, tail = LOG_KEEP_TAIL) -> Vector{String}

`lines` when there are at most `head + tail` of them, else the first `head`, one line that
says how many were left out, and the last `tail`.
"""
function trim_log(
    lines::Vector{String};
    head::Int = LOG_KEEP_HEAD,
    tail::Int = LOG_KEEP_TAIL,
)
    length(lines) <= head + tail && return lines
    gone = length(lines) - head - tail
    return vcat(lines[1:head], ["... $gone lines left out ..."], lines[(end-tail+1):end])
end

"""
The processor model: `Sys.cpu_info` when it knows it, else the `Model name` of `lscpu`
(Asahi reports `unknown` there), else `unknown`.
"""
function cpu_model()::String
    model = Sys.cpu_info()[1].model
    model == "unknown" || return model
    try
        m = match(r"^Model name:\s*(.+)$"m, read(`lscpu`, String))
        m === nothing || return String(strip(m[1]))
    catch
    end
    return model
end

"The pretty name of the operating system (Linux: `PRETTY_NAME` of `os-release`)."
function os_description()::String
    if Platform.islinux()
        m = match(r"^PRETTY_NAME=\"?([^\"\n]*)"m, Platform.read_osrelease())
        m === nothing || return String(m[1])
    end
    return string(Sys.KERNEL)
end

"""
    write_build_log(path, archive)

Writes the build log of a finished full build: flat `name<TAB>value` rows (version,
archive, revision, tools, machine), the stages as the report has them (time and peak memory
of each), the cleaned log of every step ([`clean_log`](@ref), [`trim_log`](@ref); a step
with nothing left is not listed) and the machine. It is the only record of a build kept
in the repository; the step logs themselves go with the scratch folder.
"""
function write_build_log(path::AbstractString, archive::AbstractString)
    m = machine_memory()
    os, arch = system_names()
    # Before the file is opened. This log is tracked, and rewriting it would make the
    # revision read `-dirty` on a build that started from a clean tree.
    revision = build_revision()
    mkpath(dirname(path))
    open(path, "w") do io
        row(k, v) = println(io, rpad(k, cld(length(k) + 1, 8) * 8), "\t", v)
        row(
            "datetime",
            string(Libc.strftime("%Y-%m-%d %H:%M:%S", time()), " ",
                Platform.utc_offset_text()),
        )
        row("version", version_line())
        row("archive", basename(archive))
        row("revision", revision)
        row("julia", VERSION)
        row("juliacStrip", juliac_strip())
        foreach(r -> row(r...), size_header_rows(archive))    # pkg/size.jl
        row("macosDeploymentTarget", something(macos_deployment_target(), "none"))
        row("node", NODE_VERSION)
        row("python", PY_VERSION)
        row("system", "$os-$arch, $(os_description())")
        foreach(r -> row(r...), machine_log_rows())    # pkg/machine/
        println(io, "\n--- stages ---")
        if !isempty(PRIOR_REPORT)
            println(io, "(the runs before the last one of this build, then the last run)")
            foreach(l -> println(io, l), PRIOR_REPORT)
            println(io, "--- last run ---")
        end
        foreach(l -> println(io, l), REPORT)
        # A step of an earlier run keeps its log in the work folder. A step run again keeps
        # only the log of its last run.
        again = Set(first.(STEP_LOGS))
        for (name, log) in vcat(filter(p -> !(first(p) in again), PRIOR_STEPS), STEP_LOGS)
            isfile(log) || continue
            lines = trim_log(clean_log(read(log, String)))
            isempty(lines) && continue
            println(io, "\n--- step: ", name, " ---")
            foreach(l -> println(io, l), lines)
        end
        foreach(l -> println(io, l), size_block_lines(archive))    # pkg/size.jl
        println(io, "\n--- machine ---")
        row("cpu", cpu_model())
        row("threads", logical_cores())
        row("buildThreads", juliac_threads())
        row("ram", mib_or_unknown(m.ram))
        row("swap", mib_or_unknown(m.swap))
    end
    return nothing
end
