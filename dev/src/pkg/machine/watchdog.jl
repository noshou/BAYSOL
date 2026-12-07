# SPDX-License-Identifier: LGPL-3.0-or-later

# The step timeouts and the hang detector that end a stuck build step.

# --- timeouts and the hang detector

"Minutes after which one fit of the trace stage is ended (`BAYSOL_PKG_FIT_TIMEOUT_MIN`)."
const FIT_TIMEOUT_MIN = 480

"""
Minutes after which one other step of the trace
stage is ended (`BAYSOL_PKG_STEP_TIMEOUT_MIN`).
"""
const STEP_TIMEOUT_MIN = 360

"""
Minutes without output and without CPU time after which a step is ended as hung
(`BAYSOL_PKG_HANG_MIN`). The hang seen under Rosetta 2 sat at 0% CPU for hours.
"""
const HANG_MIN = 30

"""
CPU seconds the tree of a step has to gain to count as working (see [`hang_update!`](@ref)).
"""
const HANG_CPU_MIN_S = 1.0

"Seconds between two looks of the watchdog."
const WATCH_PERIOD_S = 30

"""
    minutes_setting(name, default; env = ENV) -> Float64

The minutes in the environment variable `name` (`0` turns the limit off), `default` when it
is not set.

# Exceptions
A `ToolError` for a value that is not a number of at least 0.
"""
function minutes_setting(name::AbstractString, default::Real; env = ENV)::Float64
    haskey(env, name) || return Float64(default)
    v = tryparse(Float64, strip(env[name]))
    (v === nothing || v < 0 || !isfinite(v)) &&
        throw(ToolError("$WHO: $name=$(env[name]) is not a number of minutes (0 = off)", 1))
    return v
end

fit_timeout_min(; env = ENV) =
    minutes_setting("BAYSOL_PKG_FIT_TIMEOUT_MIN", FIT_TIMEOUT_MIN; env)
step_timeout_min(; env = ENV) =
    minutes_setting("BAYSOL_PKG_STEP_TIMEOUT_MIN", STEP_TIMEOUT_MIN; env)
hang_min(; env = ENV) = minutes_setting("BAYSOL_PKG_HANG_MIN", HANG_MIN; env)

"""
The state of the hang detector: a step is hung when for `window` seconds its log did not
grow and its process tree did not gain [`HANG_CPU_MIN_S`](@ref) of CPU time.
"""
mutable struct HangState
    window::Float64
    last_active::Float64
    cpu::Union{Float64,Nothing}
    size::Int
end

HangState(window::Real, t::Real) = HangState(Float64(window), Float64(t), nothing, 0)

"""
    hang_update!(h, t, cpu, size; cpu_min = HANG_CPU_MIN_S) -> Bool

Feeds one look (time `t`, tree CPU seconds `cpu` or `nothing`, log size `size`) to `h`;
true when the step has been idle for the whole window. A CPU figure that is `nothing`
(the system gives none) never reports a hang: without it a quiet step cannot be told from
a busy one that prints nothing. A CPU sum that fell (a process ended) counts as activity.
"""
function hang_update!(
    h::HangState,
    t::Real,
    cpu::Union{Real,Nothing},
    size::Integer;
    cpu_min::Real = HANG_CPU_MIN_S,
)::Bool
    active = size > h.size
    if cpu === nothing
        active = true   # unknown: never a hang
    elseif h.cpu === nothing || cpu < h.cpu || cpu - h.cpu >= cpu_min
        active = true
    end
    h.size = Int(size)
    if active
        h.last_active = Float64(t)
        h.cpu = cpu === nothing ? nothing : Float64(cpu)
        return false
    end
    return t - h.last_active >= h.window
end

"""
    watch_verdict(elapsed_s, limit_min, hung, hang_minutes) -> String

The reason a step is to be ended, or `""`: `timeout after N min` when `limit_min` (> 0) is
used up, else `hang: no output and no CPU for N min` when `hung`.
"""
function watch_verdict(elapsed_s::Real, limit_min::Real, hung::Bool, hang_minutes::Real)
    limit_min > 0 && elapsed_s >= limit_min * 60 &&
        return "timeout after $(round(limit_min; digits = 1)) min"
    hung && return "hang: no output and no CPU for $(round(hang_minutes; digits = 1)) min"
    return ""
end

"The `(step, reason)` of the steps the watchdog ended in this run, for the build log."
const WATCHDOG_KILLS = Tuple{String,String}[]

"The log file of the step that started last (the one a running program writes to)."
current_log() = isempty(STEP_LOGS) ? "" : last(STEP_LOGS).second

"The name of the step that started last."
current_step() = isempty(STEP_LOGS) ? "" : first(last(STEP_LOGS))

"""
    watched(f; name, limit_min, hang_minutes, root = getpid(), include_root = false,
        period = WATCH_PERIOD_S, ...) -> Any

Calls `f()` while a watcher looks every `period` seconds at the processes below
`root`: past `limit_min` minutes, or after `hang_minutes` without growth of the step
log and without CPU time ([`HangState`](@ref)), it ends them by PID
([`kill_tree`](@ref)), adds a `timeout:` line to the report and a row to
[`WATCHDOG_KILLS`](@ref). The killed programs exit with an error, so `f` returns
false (a failed step or fit, which `--resume` runs again); if `f` returns anything
else after a kill, `false` is returned. A limit of 0 is off, both off runs `f` alone.

The keywords `log`, `tree_cpu`, `killer`, `clock` and `sleeper` are the system's calls,
replaced by fakes in the tests.
"""
function watched(
    f;
    name::AbstractString,
    limit_min::Real,
    hang_minutes::Real,
    root::Integer = getpid(),
    include_root::Bool = false,
    period::Real = WATCH_PERIOD_S,
    log = current_log,
    tree_cpu = r -> tree_cpu_seconds(r; include_root),
    killer = r -> kill_tree(r; include_root),
    clock = time,
    sleeper = sleep_unless,
)
    (limit_min <= 0 && hang_minutes <= 0) && return f()
    running = Ref(true)
    reason = Ref("")
    t0 = clock()
    state = HangState(hang_minutes * 60, t0)
    watcher = @async while running[]
        sleeper(running, period)
        running[] || break
        t = clock()
        path = log()
        size = isfile(path) ? filesize(path) : 0
        hung = hang_minutes > 0 && hang_update!(state, t, tree_cpu(root), size)
        why = watch_verdict(t - t0, limit_min, hung, hang_minutes)
        if !isempty(why)
            reason[] = why
            killed = killer(root)
            push!(WATCHDOG_KILLS, (String(name), why))
            note("  timeout: $name: $why; ended $(length(killed)) process(es)";
                terminal = true)
            break
        end
    end
    value = try
        f()
    finally
        running[] = false
        wait(watcher)
    end
    isempty(reason[]) || return false
    return value
end
