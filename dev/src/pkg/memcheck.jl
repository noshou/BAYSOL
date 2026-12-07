# SPDX-License-Identifier: LGPL-3.0-or-later

# The memcheck command: a synthetic stage with known allocations through the tracker.

# --- `bysl pkg memcheck`: a synthetic stage with known allocations, through the tracker

"The megabytes each synthetic child allocates and touches (`bysl pkg memcheck`)."
const MEMCHECK_MIB = 400

"The lowest share of a known allocation a figure may show and still pass."
const MEMCHECK_TOLERANCE = 0.9

"""
    memcheck_checks(os, tree, spike) -> Vector{NamedTuple}

The checks of `bysl pkg memcheck` on the figures `tree` (two sequential children and a
grandchild of 400, 200 and 300 MiB: the tree holds 500 MiB at its concurrent peak and 900
MiB summed over its processes) and `spike` (one child of 400 MiB for 150 ms). A check
passes when the figure is at least [`MEMCHECK_TOLERANCE`](@ref) of the known value (a
lower bound: the runtime of each Julia process adds to every figure, never subtracts).
Linux checks the cgroup RAM peak, Windows the job commit peak and the summed working sets
(the owner's rule), macOS none (never run there). A missing figure fails its check.
"""
function memcheck_checks(os::Symbol, tree, spike; tree_mon = nothing, spike_mon = nothing)
    ok(v, bound) = v !== nothing && v >= MEMCHECK_TOLERANCE * bound
    m = MEMCHECK_MIB
    checks = NamedTuple[]
    if os === :linux
        push!(
            checks,
            (stage = "tree", figure = "peak RAM", value = tree.ram,
                known = 500, pass = ok(tree.ram, 500)),
        )
        push!(
            checks,
            (stage = "spike", figure = "peak RAM", value = spike.ram,
                known = m, pass = ok(spike.ram, m)),
        )
    elseif os === :windows
        push!(
            checks,
            (stage = "tree", figure = "commit", value = tree.commit,
                known = 500, pass = ok(tree.commit, 500)),
        )
        push!(
            checks,
            (stage = "tree", figure = "processes tracked",
                value = tree.processes, known = 3, unit = "processes",
                pass = tree.processes !== nothing && tree.processes >= 3),
        )
        push!(
            checks,
            (stage = "tree", figure = "sum of per-process peaks",
                value = tree.ram, known = 900, pass = ok(tree.ram, 900)),
        )
        push!(
            checks,
            (stage = "spike", figure = "commit", value = spike.commit,
                known = m, pass = ok(spike.commit, m)),
        )
        # the sampled concurrent figures: the 10 ms sampler must see the 150 ms spike
        tree_mon === nothing || push!(
            checks,
            (stage = "tree",
                figure = "concurrent, sampled", value = tree_mon.peak, known = 500,
                pass = ok(tree_mon.peak, 500)),
        )
        spike_mon === nothing || push!(
            checks,
            (stage = "spike",
                figure = "concurrent, sampled", value = spike_mon.peak, known = m,
                pass = ok(spike_mon.peak, m)),
        )
        # the pagefile gauge: it must answer (a level, in MiB; how much swap the machine
        # uses is not ours to know, so the check is that there is a figure at all)
        tree_mon !== nothing && hasproperty(tree_mon, :swap_peak) &&
            push!(
                checks,
                (stage = "tree", figure = "swap gauge readable", value = tree_mon.swap_peak,
                    known = 0,
                    pass = tree_mon.swap_peak !== nothing && tree_mon.swap_peak >= 0),
            )
    elseif os === :macos
        # the footprint is RAM plus compressed memory, summed over the processes' lifetime
        # peaks (the owner's rule); the resident size is the concurrent sample
        push!(
            checks,
            (stage = "tree", figure = "footprint (RAM+compressed) sum",
                value = tree.footprint, known = 900,
                pass = ok(tree.footprint, 900)),
        )
        push!(
            checks,
            (stage = "tree", figure = "processes tracked",
                value = tree.processes, known = 3, unit = "processes",
                pass = tree.processes !== nothing && tree.processes >= 3),
        )
        push!(
            checks,
            (stage = "tree", figure = "resident, sampled",
                value = tree.resident, known = 500, pass = ok(tree.resident, 500)),
        )
        push!(
            checks,
            (stage = "spike", figure = "resident, sampled",
                value = spike.resident, known = m, pass = ok(spike.resident, m)),
        )
    end
    return checks
end

"""
    memcheck_command(argv) -> Int

`bysl pkg memcheck`: runs the synthetic stages of [`memcheck_checks`](@ref) through the
tracker of this system, prints each figure against its known value, and returns 1 when a
check fails (0 when all pass; 0 with a note on macOS, where nothing is checked).
"""
function memcheck_command(argv::Vector{String})::Int
    isempty(argv) || fail(WHO, "unexpected argument $(first(argv))")
    os = Platform.os()
    dir = mktempdir()
    REAL_OUT[] = stdout
    open_build_monitor()   # the same monitor a build opens: once, before the first stage
    try
        touch =
            "x = zeros(UInt8, $(MEMCHECK_MIB)*2^20); x .= 0x01; " *
            "println(sum(x[1:4096:end]) > 0)"
        julia = Base.julia_cmd()
        write(joinpath(dir, "touch.jl"), touch)
        write(joinpath(dir, "grand.jl"),
            "x = zeros(UInt8, 300*2^20); x .= 0x03; sleep(1); println(x[1])")
        # the grandchild's command as an argument vector with forward slashes: a `Cmd`
        # interpolated into a string brings its own backticks, and a Windows path in a
        # command literal loses its backslashes; either way the grandchild would not start
        slash(p) = replace(p, '\\' => '/')
        exe = slash(joinpath(Sys.BINDIR, Base.julia_exename()))
        grand = slash(joinpath(dir, "grand.jl"))
        write(joinpath(dir, "mid.jl"),
            "g = run(Cmd([\"$exe\", \"--startup-file=no\", \"$grand\"]); wait = false); " *
            "y = zeros(UInt8, 200*2^20); y .= 0x02; wait(g); println(y[1])")
        write(joinpath(dir, "spike.jl"),
            "x = zeros(UInt8, $(MEMCHECK_MIB)*2^20); x .= 0x04; x = nothing; " *
            "GC.gc(); sleep(0.15); println(\"spike\")")
        child(file) = `$julia --startup-file=no $file`
        tree = memcheck_stage(
            () -> begin
                spawned = [child(joinpath(dir, "touch.jl")), child(joinpath(dir, "mid.jl"))]
                return spawned
            end,
        )
        spike = memcheck_stage(() -> [child(joinpath(dir, "spike.jl"))])
        println(
            "memcheck on $os: tree = two sequential children (400 and 200 MiB) " *
            "and a grandchild (300 MiB)",
        )
        println("  tree   ", memory_line(tree.fig),
            tree.mon === nothing || haskey(tree.fig, :concurrent) ? "" :
            ", " * monitor_text(tree.mon))
        println("  spike  ", memory_line(spike.fig),
            spike.mon === nothing || haskey(spike.fig, :concurrent) ? "" :
            ", " * monitor_text(spike.mon))
        checks = memcheck_checks(os, tree.fig, spike.fig;
            tree_mon = tree.mon, spike_mon = spike.mon)
        failed = 0
        for c in checks
            unit = haskey(c, :unit) ? c.unit : "MiB"
            shown = c.value === nothing ? "n/a" : "$(c.value) $unit"
            need = haskey(c, :unit) ? c.known : round(Int, MEMCHECK_TOLERANCE * c.known)
            println(rpad("  check $(c.stage) $(c.figure)", 46), rpad(shown, 16),
                "known $(c.known) $unit, needs >= $need $unit",
                c.pass ? "  ok" : "  OUT OF TOLERANCE")
            c.pass || (failed += 1)
        end
        return failed == 0 ? 0 : 1
    finally
        close_build_monitor()
        rm(dir; recursive = true, force = true)
    end
end

"""
    memcheck_stage(spawn) -> NamedTuple

Runs the commands `spawn()` returns one after another in one stage (a fresh account of the
system's tracker), and returns the stage's figures in `fig`.
"""
function memcheck_stage(spawn)
    acc = begin_stage(next_stage_seq())
    mon = MONITOR[]
    mon === nothing || monitor_begin!(mon)
    for c in spawn()
        p = spawn_stage(acc, c; io = devnull)
        wait(p)
    end
    fig, mfig = finish_with_monitor(acc)
    return (fig = fig, mon = mfig)
end
