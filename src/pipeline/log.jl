# SPDX-License-Identifier: LGPL-3.0-or-later

# The run log: `<ID>.LOG` in the output folder of a run.

"""
A stage's name without what it carries in parentheses (`NUTS  (8k iters, 69.91k leapfrog)`)
or after a comma (`optima from the draws, 0 extra chains`). That detail is joined to the
stage's own note, with the brackets and parentheses that only set it off dropped.

# Returns
- `(stage, notes)`.
"""
function _stageAndNote(name::AbstractString, note::AbstractString)
    stage, detail = name, ""
    if (m = match(r"^(.*?)\s*\((.*)\)\s*$", name)) !== nothing
        stage, detail = m.captures
    elseif (i = findfirst(", ", name)) !== nothing
        stage, detail = name[1:(i.start-1)], name[(i.stop+1):end]
    end
    notes = join(filter(!isempty, strip.([detail, note])), "; ")
    return String(strip(stage)), replace(notes, r"[\[\]()]" => "")
end

"""
The timing table of a run: one row `(name, depth, secs, pct, jit, gc, note)` for the wall
clock (depth 0), then one for each stage (a group row sums its depth-1 stages), then
`report write` and `unaccounted`. The totals are `gc` (the process's GC time), `fit`
(everything but the plotting) and `plot`. The wall clock runs from the start of the process
(the `startup`, Linux) through `seedModel` to now. `tReport` is the
[`tick`](@ref BAYSOL.Runtime.tick) taken when the table began, so `report write` is the time
spent writing before it.
"""
function _timingTable(log::StageLog, tReport)
    nowC = Base.cumulative_compile_time_ns()[1]
    nowG = Base.gc_time_ns()
    reportS = (time_ns() - tReport[1]) / NS_PER_S
    reportC = (nowC - tReport[2]) / NS_PER_S
    reportG = (nowG - tReport[3]) / NS_PER_S

    # The run starts at `seedModel`. The wall clock also counts the startup: the
    # process from its start to `seedModel` (Julia's startup, `using BAYSOL`, anything
    # compiled before). The compile and GC counters count from the process start.
    runS = (time_ns() - log.t0) / NS_PER_S
    runC = (nowC - log.compile0) / NS_PER_S
    runG = (nowG - log.gc0) / NS_PER_S
    startupC, startupG = log.compile0 / NS_PER_S, log.gc0 / NS_PER_S
    wall = log.startup + runS
    st, stC, stG = stageSeconds(log, :static)
    sp, spC, spG = stageSeconds(log, :sampling)
    pl, plC, plG = stageSeconds(log, :plot)

    # What no stage covers: the first calls of `runModel`, `infer` and `writeLog` compile
    # before their bodies, and so their stages, begin.
    unacc = runS - st - sp - pl - reportS
    unaccC = runC - stC - spC - plC - reportC
    unaccG = runG - stG - spG - plG - reportG

    # One row per stage: name, depth (the indentation), seconds, % of the wall clock
    # (`nothing` on plain stage lines), JIT and GC seconds, and note.
    rows = NamedTuple[]

    add!(name, depth, secs, pct = nothing, jit = nothing, gc = nothing, note = "") =
        push!(rows, (; name, depth, secs, pct, jit, gc, note))
    add!("wall clock  (process start to end)", 0, wall, 100.0,
        nowC / NS_PER_S, nowG / NS_PER_S)
    add!(
        "startup",
        1,
        log.startup,
        nothing,
        startupC,
        startupG,
        "process start to seedModel",
    )
    for (group, label, tot, comp, gcs) in
        ((:static, "static build", st, stC, stG),
        (:sampling, "sampling", sp, spC, spG), (:plot, "plotting", pl, plC, plG))
        group === :plot && !any(s -> s.group === :plot, log.stages) && continue
        add!(label, 1, tot, 100 * tot / wall, comp, gcs)
        for stage in log.stages
            stage.group === group || continue
            add!(stage.name, stage.depth + 1, stage.seconds, nothing, stage.compile,
                stage.gc, stage.note)
        end
    end
    add!("report write", 1, reportS, nothing, reportC, reportG)
    add!("unaccounted", 1, unacc, nothing, max(unaccC, 0.0), max(unaccG, 0.0))
    return (; rows, gc = nowG / NS_PER_S, fit = wall - pl, plot = pl)
end

"""
Seconds as the timing table prints them: two decimals, or below 0.01 s, scientific notation
with two significant figures (`3.0e-03`), so a stage that took a few milliseconds is not
shown as a block of zeros. Exactly 0 prints as `0`.
"""
_fmtSeconds(x::Real) =
    x == 0 ? "0" : abs(x) < 0.01 ? @sprintf("%.1e", x) : @sprintf("%.2f", x)

"""
The timing table of a run (see `_timingTable`) as lines of text, for a person to read: a
header, then a row for the wall clock and each stage. Stages are indented two spaces per
level. Each row has its seconds, its share of the wall clock, and its JIT and GC seconds
(all four are always present). Its notes sit in a column of their own, short and on the
same line: what the stage's name carried in parentheses, and its own note, without brackets
(see `_stageAndNote`). The last three lines are the process's GC time, and the two halves of
the wall clock: `fit timing` (everything but the plotting) and `plot timing`.
"""
function _timingText(table)
    wall = table.rows[1].secs
    parts = [_stageAndNote(r.name, r.note) for r in table.rows]
    labels = ["  "^r.depth * first(p) for (r, p) in zip(table.rows, parts)]
    w = maximum(length, labels)
    lines = [
        @sprintf("%-*s %10s %9s %8s %8s  %s", w, "stage", "seconds", "% wall", "(JIT)",
            "(GC)", "notes"),
    ]
    for (r, p, label) in zip(table.rows, parts, labels)
        line = @sprintf("%-*s %10s %9.1f %8s %8s", w, label, _fmtSeconds(r.secs),
            100 * (r.secs / wall), @sprintf("(%.1f)", something(r.jit, 0.0)),
            @sprintf("(%.1f)", something(r.gc, 0.0)))
        push!(lines, isempty(last(p)) ? line : line * "  " * last(p))
    end
    push!(lines, "GC: " * _fmtSeconds(table.gc) * " s")
    push!(lines, "fit timing  = " * _fmtSeconds(table.fit) * " s")
    push!(lines, "plot timing = " * _fmtSeconds(table.plot) * " s")
    return lines
end

"A number as a log cell: an integer as it is, a float to 6 significant figures."
_logCell(x::Integer) = string(x)
_logCell(x::Real) = string(round(x; sigdigits = 6))
_logCell(x) = string(x)

"""
The version of BAYSOL as the log prints it, `v<version>-<release name>`
(`v0.3.0-wʋsg_n_yɩɩda`; just `v<version>` when [`RELEASE_NAME`](@ref) is empty), from the
version in `Project.toml`. `unknown` when that cannot be found.
"""
function _logVersion()
    v = pkgversion(@__MODULE__)
    v === nothing && return "unknown"
    return "v" * string(v) * (isempty(RELEASE_NAME) ? "" : "-" * RELEASE_NAME)
end

"""
The short git revision of the BAYSOL source tree, with `-dirty` when tracked files have
uncommitted changes, `unknown` when it is not a git checkout. A packaged copy of the sources
has no `.git`. The packaging writes the revision into a `REVISION` file in the package
folder, which is read instead.
"""
function _logRevision()
    try
        # a packaged app's launcher gives it
        env = String(strip(get(ENV, "BAYSOL_REVISION", "")))
        isempty(env) || return env
        dir = pkgdir(@__MODULE__)
        dir === nothing && return "unknown"
        file = joinpath(dir, "REVISION")
        isfile(file) && return String(strip(read(file, String)))
        rev = String(
            readchomp(pipeline(`git -C $dir rev-parse --short HEAD`; stderr = devnull)),
        )
        dirty = readchomp(
            pipeline(
                `git -C $dir status --porcelain --untracked-files=no`;
                stderr = devnull,
            ))
        return isempty(dirty) ? rev : rev * "-dirty"
    catch
        return "unknown"
    end
end

"""
The first stage of `log` whose name starts with `prefix` (its name and note), or `nothing`.
"""
function _logStage(log::StageLog, prefix::AbstractString)
    i = findfirst(s -> startswith(s.name, prefix), log.stages)
    return i === nothing ? nothing : log.stages[i]
end

"A count with a `k` or `M` suffix (`69.91k`) as a number."
function _logCount(tok::AbstractString)
    scale = endswith(tok, "k") ? 1e3 : endswith(tok, "M") ? 1e6 : 1.0
    return round(Int, parse(Float64, rstrip(tok, ['k', 'M'])) * scale)
end

"""
The rows of the setup, fit and sampler sections of a run's log (`[name, value]` pairs).

# Returns
- `Vector{Vector{String}}`.
"""
function _logStats(result)
    fit, divergenceRate, mapResult, _ = result
    log = fit.timing
    info = log.info
    mapParams = mapResult === nothing ? nothing : first(mapResult)
    keys_, vals = _runRows(fit, divergenceRate, mapParams, info)
    run = Dict(zip(keys_, vals))
    rows = Vector{Vector{String}}()
    # a number that is not finite (a statistic that could not be computed) is not recorded
    add!(k, v) = v isa Real && !isfinite(v) || push!(rows, [k, _logCell(v)])
    adopt!(k, from = k) = haskey(run, from) && add!(k, run[from])

    # What the stage notes say: the kind of structure, the caches and the downloads.
    cls = _logStage(log, "classify")
    kind = cls === nothing ? nothing : match(r"(protein|nucleic|mixed)", cls.note)
    kind === nothing || add!("structure", kind.captures[1])
    pq = _logStage(log, "pdb2pqr")
    pq === nothing ||
        add!("pdb2pqrCache", occursin("cache miss", pq.note) ? "miss" : "hit")
    cmp = _logStage(log, "components")
    dl = cmp === nothing ? nothing : match(r"(\d+) download", cmp.note)
    dl === nothing || add!("componentDownloads", dl.captures[1])

    # The conditions the run was given.
    for (k, from) in (
        ("temperatureC", "temperatureC"), ("ph", "ph"), ("sigmaPh", "sigmaPh"),
        ("energyEv", "energyEv"),
    )
        haskey(info, from) && add!(k, info[from])
    end
    # the data and structure choices that differ from the defaults (see `seedModel`)
    for k in (
        "qMin", "qMax", "sigmaScale", "excludeQ", "nQInput", "nQCropped",
        "nQExcluded", "structureModel", "structureChains", "addHydrogens",
        "lmaxPinned",
    )
        haskey(info, k) && add!(k, info[k])
    end
    # The memory-blocked scattering build: headroom, blocks, memory.
    for k in ("memoryHeadroom", "forwardBlocks", "forwardBlockQ", "forwardBudgetGib",
        "forwardEstGib", "forwardPeakGib")
        haskey(info, k) && add!(k, info[k])
    end
    # the settings this model was given that differ from the project's (`runProject`
    # with a `model-settings.json`): one row each, `override<Setting>`
    for k in sort!([k for k in keys(info) if startswith(k, "override")])
        add!(k, info[k])
    end

    for k in
        (
        "nAtoms", "lmax", "dmax", "nQRaw", "nQChi2", "nQ", "nSamples", "nAdapt", "rngSeed",
        "pmvFallbackUncert",
    )
        adopt!(k)
    end
    # whether the profiled c1 had a kink, so c1 was sampled (true) or profiled (false)
    haskey(info, "c1Kink") && add!("c1Kink", info["c1Kink"])
    for key in ("c1KinkFallback", "c1KinkProblems", "c1KinkFallbackFailed", "ladder",
        "ladderClass", "ladderAttempts", "ladderRungs", "ladderRung")
        haskey(info, key) && add!(key, info[key])
    end
    _attemptRows!(add!, info)
    if mapParams !== nothing
        for k in _REPORT_KEYS
            k == "logDensity" && continue
            haskey(mapParams, k) &&
                add!(k == "exclVolCorr" ? "c1" : _REPORT_LABELS[k], mapParams[k])
        end
        for k in _PRIOR_KEYS
            haskey(mapParams, "z" * uppercasefirst(k)) &&
                add!(
                    "z" * uppercasefirst(_REPORT_LABELS[k]),
                    mapParams["z"*uppercasefirst(k)],
                )
        end
        adopt!("c1Sat", "exclVolSat")
        adopt!("cavityFrac")
    end
    add!("divergenceRate", divergenceRate)
    add!("nDivergent", count(s -> s.numerical_error, fit.stats))
    for k in ("rhatMax", "essMin", "essTailMin", "ebfmi", "meanAccept",
        "treeDepthAvg", "treeDepthMax", "meanNSteps", "stepSize", "stepSizeMin",
        "iterations", "chainsPooled",
        "chainsRun", "modes", "optima", "rewhitenedNats", "retryFirstRhat",
        "retryKept",
    )
        adopt!(k)
    end
    haskey(run, "modes") || add!("modes", 1)
    d = fit.diagnostics
    if length(d.modeWeight) > 1
        add!("modeShareMax", maximum(d.modeWeight))
        add!("modeShareMin", minimum(d.modeWeight))
    end
    nuts = _logStage(log, "NUTS ")
    m =
        nuts === nothing ? nothing :
        match(r"([\d.]+[kM]?) iters, ([\d.]+[kM]?) leapfrog, ([\d.]+) ms/step", nuts.name)
    if m !== nothing
        add!("leapfrog", _logCount(m.captures[2]))
        add!("msStep", m.captures[3])
    end
    mp = _logStage(log, "MAP search")
    m = mp === nothing ? nothing : match(r"(\d+)/(\d+) starts, (\d+) modes?", mp.name)
    if m !== nothing
        add!("mapStartsOk", m.captures[1])
        add!("mapStartsTotal", m.captures[2])
        add!("mapModes", m.captures[3])
    end
    return rows
end

# The peak resident set of the process formatted by `fmt` (bytes -> text), or `unknown`.
function _logPeakRss(fmt)
    try
        rss = Sys.maxrss()
        return rss > 0 ? fmt(rss) : "unknown"
    catch
        return "unknown"
    end
end

"""
The machine the run was made on, as the last rows of its section (`[name, value]` pairs):
the system, the processor and its clock, the cores, the Julia threads, the memory, and the
load and free memory when the run started (a busy machine spoils a timing). Then the free
memory when the log is written (`machine.free_gib_end`), and the peak resident set of the
process (`machine.peak_rss_gib`, `Sys.maxrss()`; `unknown` where the system gives none).
The peak is for the whole process since its start (Julia, JIT and structure loading
included), not the fit alone. The memory rows are in GiB with one decimal, like
`machine.memory_gib`.
"""
function _logMachine(log::StageLog)
    cpu = first(Sys.cpu_info())
    gib(x) = _logCell(round(x / 2^30; digits = 1))
    # the architecture and the target of the compiled code: the same seed can end otherwise
    # on another processor
    rows = [["machine.os", Platform.describe()],
        ["machine.arch", string(Platform.arch())],
        ["machine.cpu_target", Sys.CPU_NAME],
        ["machine.cpu", cpu.model == "unknown" ? Sys.CPU_NAME : strip(cpu.model)],
        ["machine.cpu_mhz", string(cpu.speed)],
        ["machine.cpus", string(Sys.CPU_THREADS)],
        ["machine.threads", string(Threads.nthreads())],
        ["machine.memory_gib", gib(Sys.total_memory())]]
    haskey(log.info, "loadStart") &&
        push!(rows, ["machine.loadStart", _logCell(log.info["loadStart"])])
    haskey(log.info, "freeMemoryStart") &&
        push!(rows, ["machine.free_gib_start", gib(log.info["freeMemoryStart"])])
    push!(rows, ["machine.free_gib_end", gib(Platform.free_memory())])
    push!(rows, ["machine.peak_rss_gib", _logPeakRss(gib)])
    return rows
end

"""
The stamp of a write of the log: the day, the time (24 hours) and the offset from UTC (e.g.
`27-10-2026 14:09:33 +0200`).
"""
function _logStamp()
    t = time()
    return string(Libc.strftime("%d-%m-%Y %H:%M:%S", t), " ", Platform.utc_offset_text(t))
end

"""
Lays out `rows` (each a vector of cells) as tab-separated lines whose cells line up in any
viewer. A cell that has another after it is padded with spaces to the width of its column,
which is a multiple of 8 with room for the widest cell; then one tab follows. At a tab width
of 2, 4 or 8 the next cell starts in the same column on every line. A line still splits on
its tabs (the cells keep their padding, which a reader trims).
"""
function _tabLines(rows)
    ncol = maximum(length, rows; init = 0)
    stop(w) = 8 * cld(w + 1, 8)
    # only a cell that has another after it is padded, so a column is as wide as those
    widths = [
        stop(maximum(length(r[j]) for r in rows if length(r) > j; init = 0)) for
        j in 1:ncol
    ]
    return [
        join((j < length(r) ? rpad(c, widths[j]) : c for (j, c) in enumerate(r)), "\t") for
        r in rows
    ]
end

"""
Replaces the section `title` of the log file `path` with `lines` (or adds it at the end),
keeps the others as they are, and stamps the file with the time of the write on its first
line. The file is written beside its final name, then renamed.
"""
function _updateLog(path::AbstractString, title::AbstractString, lines)
    sections = Pair{String,Vector{String}}[]
    if isfile(path)
        for l in eachline(path)
            m = match(r"^=== (.*) ===$", l)
            if m !== nothing
                push!(sections, String(m.captures[1]) => String[])
            elseif !isempty(sections)
                push!(last(sections).second, l)
            end
        end
    end
    i = findfirst(p -> p.first == title, sections)
    i === nothing ? push!(sections, String(title) => collect(lines)) :
    (sections[i] = String(title) => collect(lines))
    mkpath(dirname(abspath(path)))
    tmp = path * ".part"
    open(tmp, "w") do io
        println(io, "datetime\t", _logStamp())      # of this write, once for the file
        for (name, body) in sections
            println(io)
            println(io, "=== ", name, " ===")
            while !isempty(body) && isempty(strip(last(body)))
                pop!(body)                    # the blank lines that separate sections
            end
            foreach(l -> println(io, l), body)
        end
    end
    mv(tmp, path; force = true)
    return String(path)
end

# The file and the section name of a run's log: `path` and `name` as given. Otherwise the
# `<folder>.LOG` file of the workbook's folder (or `statistics-<folder>.LOG`), and the
# section named after the workbook (`res.xlsx` gives the folder's name, `res_fit3.xlsx`
# gives `fit3`). `nothing` for a run without a workbook.
function _logTarget(log, path, name, kind)
    wb = get(log.info, "workbook", nothing)
    if path === nothing
        wb isa AbstractString || return nothing
        dir = dirname(wb)
        folder = basename(abspath(dir))
        path = joinpath(
            dir,
            kind == "statistics" ? "statistics-" * folder * ".LOG" :
            folder * ".LOG",
        )
    end
    if name === nothing
        stem = wb isa AbstractString ? replace(basename(wb), r"\.xlsx$" => "") : "res"
        name =
            stem == "res" ? basename(abspath(dirname(path))) : replace(stem, r"^res_" => "")
    end
    return path, name
end

"""
    writeStatistics(result; path = nothing, name = nothing, failure = nothing)

Writes the run's statistics: the section of the run in `statistics-<folder name>.LOG`, next
to the run log, with the same `=== <run> ===` section naming. A second call for the same run
replaces its section. The section is what `Inference` recorded while the run happened
(`Inference.StatBuffer`), in the layout and wording of the dev tool's `bysl fits diagnose`.
It has one block per attempt, in order: the base run, the retry with the longer warm-up, a
ladder rung, the restart with c1 sampled. Each block says what triggered it, and the failure
class and rung applied. The blocks hold `settings`, `problem`, `map search` (L-BFGS starts
with their stopping rules, the first-pass Hessian eigenvalues, the optima), `nuts`, the
`chains` table (divergences split warm-up and sampling, BFMI, c1 at a bound, gradient
evaluations), `posterior`, `bounds`, `axes`, `correlation`, `residuals`, `convergence` (R̂,
ESS, Monte Carlo standard error), `gate`, `modes`, `health` (cost per effective sample,
non-finite evaluations), `c1 search` (solves, Brent iterations), the `kink check`, the
`stage timings` and the `outcome`. Then come the `attempts` table and the `result`. Every
section starts with `-- <name> --`. `Inference.STAT_SECTIONS` and `src/inference/README.md`
list the names, kinds and columns, and `Inference.statParse` reads a log. Where
`bysl fits diagnose` replays the model on a grid, the section gives the same lines from the
run's own draws (the differences are in the README). Nothing is replayed or estimated: a
value that was not recorded is written as `unavailable`, with the reason. The divergent
draws are not in the log; the workbook's `divergences` sheet holds them.

# Arguments
- `result`: a `runModel` return value.
- `path`, `name`: the file and the section title instead of the ones the workbook gives.
- `failure`: the text of the error that ended the run, for a section after a failure.

# Returns
- The path of the file, or `nothing` for a run without statistics or a workbook.

# Exceptions
- `SystemError` if the file cannot be written.
"""
function writeStatistics(result; path = nothing, name = nothing, failure = nothing)
    log = result[1].timing
    log === nothing && return nothing
    return _commitStatistics(log; path, name, failure)
end

# Moves the statistics of the run in `log` into their section (replacing
# the old one of the same run in one rewrite); the scratch file stays
# until the next `runModel` or exit. `nothing` without a buffer.
function _commitStatistics(log; path = nothing, name = nothing, failure = nothing)
    buf = Inference.statBuffer(log)
    # a failure before any attempt (the script died before `runModel`) has nothing to say
    failure === nothing || Inference.statAttempts(buf) > 0 || return nothing
    target = _logTarget(log, path, name, "statistics")
    target === nothing && return nothing
    path, name = target
    _updateLog(path, name, Inference.statLines(buf; failure))
    log.info["statisticsFile"] = abspath(path)
    return String(path)
end

# The sampler runs of the fit as LOG rows. `retryCount` counts the runs after the first:
# the retry with a longer warm-up, the sampled-c1 restart, the profiled fallback, a ladder
# rung. `retryRungs` is the number of rungs the ladder defines. For each run `k` (1 is the
# first) come `attempt<k>Class` (what triggered it: none, convergence, KinkDetected or a
# ladder class), `attempt<k>Label`, `Seed`, `Delta` (the target acceptance, %), `NAdapt`,
# `NDraws`, `Rhat`, `Ess`, `Divergent` (the share) and `Seconds`. A field the run never
# reached (it was stopped by the kink watch, say) has no row.
const _ATTEMPT_FIELDS = (
    "Class" => "class", "Label" => "label", "Seed" => "seed", "Delta" => "delta",
    "NAdapt" => "nAdapt", "NDraws" => "nDraws", "Rhat" => "rhat", "Ess" => "ess",
    "Divergent" => "divergent", "Seconds" => "seconds",
)

function _attemptRows!(
    add!,
    info;
    fields = _ATTEMPT_FIELDS,
    maxAttempts::Integer = typemax(Int),
)
    haskey(info, "retryRungs") && add!("retryRungs", info["retryRungs"])
    sb = get(info, "statistics", nothing)
    sb isa Inference.StatBuffer || return nothing
    records = Inference.statRecords(sb)
    isempty(records) && return nothing
    add!("retryCount", length(records) - 1)
    for (k, r) in enumerate(records), (suffix, key) in fields
        k > maxAttempts && break
        haskey(r, key) && add!("attempt$k$suffix", r[key])
    end
    return nothing
end

"""
    writeLog(result; refChi2 = nothing, path = nothing, name = nothing)

Writes the log of a [`runModel`](@ref) result: what is worth tracking from one run to the
next. It goes in the section of the run, in the file `<folder>.LOG` of the output folder of
the workbook that [`results`](@ref) wrote. The section is named after the run: `fit3` for
`res_fit3.xlsx`, the folder for `res.xlsx`. A folder with several runs has one section for
each, and a second call replaces the run's own section. The lines are flat, tab-aligned
`name  value` rows, then the timing table and the machine:

- the run: the BAYSOL revision (`-dirty` if tracked files have uncommitted changes),
  the Julia version, the BAYSOL version with its release name (`v0.3.0-wʋsg_n_yɩɩda`), the
  reference χ² (`refChi2`) if known, the kind of structure and its
  caches, the conditions (`temperatureC`, `ph`, `sigmaPh`, `energyEv`: what `seedModel`
  was given), the data and structure choices that differ from the defaults (`qMin`,
  `qMax`, `sigmaScale`, `excludeQ`, the points before and after, `structureModel`,
  `structureChains`, `addHydrogens`, `lmaxPinned`), the atoms, the model and the data,
  the sampler's settings and the seed;
- the fit: the reduced χ² on the measured points, the MAP of the parameters and their
  z-scores from the prior, the cavity fraction;
- the sampler's health: divergences, R̂, effective sample sizes, E-BFMI, acceptance, tree
  depth, leapfrog steps, the chains, modes and optima, a retry or a re-whitening;
- the retry trail: `retryCount`, `retryRungs` and one group of rows `attempt<k>...` for
  every run of the sampler (what triggered it, its seed, δ, iterations, R̂, ESS,
  divergent share and seconds);
- `--- timing ---`: the timing table as the reports showed it, for a person to read: the
  stages indented by level with their seconds, share of the wall clock, JIT and GC and a
  `notes` column (short, on the same line, no brackets), then the process's GC and the fit
  and plot timings;
- `--- machine ---`, last: the system, the processor and its clock, the cores and Julia
  threads, the memory, the load and the free memory when the run started, the free memory
  at the write and the process's peak resident set (whole process since its start).

The first line of the file, `datetime`, stamps the last write (day, 24-hour time, offset
from UTC). The cells of a row are padded with spaces to a multiple of 8 and followed by one
tab, so they line up at any tab width.

[`results`](@ref) always writes the log, last (there is no switch). Call `writeLog` again
after `results` to include what came between. A folder's logs are tracked in git, which is
why it is small. The `report write` row of the timing table covers building the log's text.
The final write of the file itself comes after the table is formatted, so it is in no row:
a file cannot contain the time of its own last write, and that write takes a few
milliseconds. The sampler's own statistics, attempt by attempt, are in
`statistics-<folder name>.LOG` ([`writeStatistics`](@ref)).

# Arguments
- `result`: a `runModel` return value.
- `refChi2`: the reference χ², the depositor's with its method
    (`"CRYSOL 1.37"`), printed in the run's section as the `refChi2` row.
- `path`, `name`: the log file and the section's title instead of the ones the workbook
    gives.

# Returns
- The path of the log, `nothing` without a log
    of the run's stages (or a workbook or a path).

# Exceptions
- `SystemError` if the file cannot be written.
"""
function writeLog(result; refChi2 = nothing, path = nothing, name = nothing)
    tReport = tick()
    log = result[1].timing
    log === nothing && return nothing
    target = _logTarget(log, path, name, ".LOG")
    target === nothing && return nothing
    path, name = target
    meta = [["revision", _logRevision()], ["julia", string(VERSION)],
        ["baysol", _logVersion()]]
    refChi2 === nothing || push!(meta, ["refChi2", string(refChi2)])
    lines = vcat(
        _tabLines(vcat(meta, _logStats(result))),
        ["", "--- timing ---"], _timingText(_timingTable(log, tReport)),
        ["", "--- machine ---"], _tabLines(_logMachine(log)),
    )
    _updateLog(path, name, lines)
    log.info["log"] = abspath(path)
    return String(path)
end

"The stage log of the latest `seedModel` call, which `_runLogged` reads after a failure."
const _LAST_LOG = Ref{Union{Nothing,StageLog}}(nothing)

"The longest error message a failed run's log section keeps, in characters."
const _LOG_ERROR_MAX = 1000

"""
The lines of the section of a run that failed with `err`: the rows of a normal section that
are known without a result (`revision`, `julia`, `baysol`), then `status` `failed`, the
`errorType`, and the `error` message on one line (line breaks become ` | `, cut at
`_LOG_ERROR_MAX` characters). Next are the scalar run facts `log` has recorded so far (`ph`,
`nSamples`, ...), the timing block as far as the run went (when `log` is a stage log), and
the machine. There are no `fit` rows: their absence, with `status`, marks the failure.
`workbook` (the path) is a row when the run's workbook of divergent transitions was written.
`workbookError` (the text of the error) is a row when writing it failed.

# Arguments
- `err`, `log`: the error and the run's stage log; `workbook`, `workbookError`: the two
    rows above, `nothing` for none.

# Returns
- The lines of the section.

# Exceptions
- None for the usual errors; `_runLogged` guards the call anyway.
"""
function _failureLines(err, log::Union{Nothing,StageLog}; workbook = nothing,
    workbookError = nothing)
    msg = replace(sprint(showerror, err), r"\s*[\r\n]+\s*" => " | ", "\t" => " ")
    msg = strip(msg)
    length(msg) > _LOG_ERROR_MAX && (msg = first(msg, _LOG_ERROR_MAX) * "...")
    rows = [["revision", _logRevision()], ["julia", string(VERSION)],
        ["baysol", _logVersion()], ["status", "failed"],
        ["errorType", string(typeof(err))], ["error", msg]]
    workbook === nothing || push!(rows, ["workbook", string(workbook)])
    workbookError === nothing || push!(rows, ["workbookError", string(workbookError)])
    if log !== nothing
        skip = ("workbook", "log", "plots", "loadStart", "freeMemoryStart")
        for k in sort!(collect(keys(log.info)))
            v = log.info[k]
            k in skip || !(v isa Union{Number,AbstractString,Bool}) ||
                push!(rows, [k, _logCell(v)])
        end
    end
    lines = _tabLines(rows)
    log === nothing || append!(
        lines, ["", "--- timing ---"], _timingText(_timingTable(log, tick())),
    )
    machine = _tabLines(_logMachine(something(log, StageLog())))
    return vcat(lines, ["", "--- machine ---"], machine)
end

"""
    _runLogged(script; path = nothing, name = nothing)

Runs the fitting-test script `script` (`include`d in `Main`, as `julia script` would
run it). If it throws, writes the failure to the run log before rethrowing. The section
is named after the script: `SASDA52_fit1.jl` in `SASDA52/` gives `fit1`, and
`SASDA52.jl` gives the folder name. It goes in `<folder>.LOG` next to the script,
replacing that run's earlier section, with the rows of `_failureLines`. `bysl fits run`
starts every script this way. If transitions diverged before the failure, the run's
workbook is written too (`res_<run>.xlsx`, or `res.xlsx` for the folder's own run),
with the `run` (`status`, `errorType`, `error`) and `divergences` sheets. A failure
before any divergent transition writes none. A workbook that cannot be written is a
`workbookError` row of the section, and never replaces the error. Not exported.

# Returns
- Whatever the script's last expression gives.

# Exceptions
- Whatever the script throws, unchanged (the log write is guarded and never hides it).
"""
function _runLogged(script::AbstractString; path = nothing, name = nothing)
    # a script that dies before `seedModel` has no log of its own
    _LAST_LOG[] = nothing
    try
        return Base.include(Main, script)
    catch err
        try
            inner = err isa LoadError ? err.error : err
            dir = dirname(abspath(script))
            folder = basename(dir)
            if path === nothing
                path = joinpath(dir, folder * ".LOG")
            end
            if name === nothing
                stem = replace(basename(script), r"\.jl$" => "")
                name =
                    startswith(stem, folder * "_") ? stem[(length(folder)+2):end] :
                    folder
            end
            # the workbook of a failed run with divergent transitions (the `run` and
            # `divergences` sheets); a failing write is a `workbookError` row, never a
            # replacement of the error that ended the run
            wb, wbError = nothing, nothing
            try
                wb = _writeFailedWorkbook(
                    joinpath(dir, name == folder ? "res.xlsx" : "res_" * name * ".xlsx"),
                    inner, _LAST_LOG[],
                )
            catch wbErr
                wbError = replace(first(sprint(showerror, wbErr), 300), r"[\r\n\t]+" => " ")
            end
            _updateLog(
                path,
                name,
                _failureLines(
                    inner, _LAST_LOG[]; workbook = wb, workbookError = wbError,
                ),
            )
            # what the sampler recorded before it failed, in the folder's statistics file
            _LAST_LOG[] === nothing || _commitStatistics(
                _LAST_LOG[]; path = joinpath(dir, "statistics-" * folder * ".LOG"),
                name, failure = first(sprint(showerror, inner), 400),
            )
        catch logErr
            @warn "could not write the failure to the run log" exception = logErr
        end
        rethrow()
    end
end
