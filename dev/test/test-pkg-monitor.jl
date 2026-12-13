# SPDX-License-Identifier: LGPL-3.0-or-later

# Tests of `pkg-monitor.jl`: the sampler that is opened once per build. The logic runs on
# fake readers (any system); the real reader is exercised on Windows with real children.

using Test
using Dev
using Dev: Platform
using .Main.Helpers

const P = Dev.PkgTool

P.REAL_OUT[] = devnull

# a fake reader: the bytes `value[]` for any registered process
fake_reader(value) = (pids, n) -> n == 0 ? 0 : value[]

@testset "the monitor opens once, answers ready, and the self-check can fail" begin
    value = Ref(10 * 2^20)
    m, line = P.open_monitor(fake_reader(value); period = 0.005)
    try
        @test m isa P.MemoryMonitor
        @test startswith(line, "memory monitor ready: 5 ms tick (achieved p50 ")
        @test occursin("p99", line)
        # a reader that sees nothing sane for this very process: no monitor, the reason
        bad, why = P.open_monitor((pids, n) -> 0)
        @test bad === nothing && occursin("gave no figure for this process", why)
        thrower, why2 = P.open_monitor((pids, n) -> error("no handle"))
        @test thrower === nothing && occursin("the reader failed (no handle)", why2)
    finally
        P.close_monitor!(m)
    end
    @test istaskdone(m.task)
end

@testset "a stage window: the highest sample of its processes, reset per stage" begin
    value = Ref(1 * 2^20)   # the self-check needs a figure for this process
    m, _ = P.open_monitor((pids, n) -> n == 0 ? 0 : value[] * n; period = 0.005)
    try
        P.monitor_begin!(m)
        P.monitor_register!(m, 4242)
        P.monitor_register!(m, 4242)          # twice: counted once
        @test m.npids[] == 1
        value[] = 100 * 2^20
        sleep(0.06)
        P.monitor_register!(m, 4243)           # two processes now: the reader sums them
        sleep(0.06)
        value[] = 20 * 2^20
        sleep(0.03)
        fig = P.monitor_end!(m)
        @test fig.peak == 200                  # 2 processes x 100 MiB, the peak not the end
        @test fig.samples >= 5 && fig.p50 > 0 && fig.max >= fig.p99 >= fig.p50
        @test !fig.degraded
        @test occursin("concurrent 200 MiB (sampled 5 ms, p99 ",
            P.monitor_text(fig, 0.005))
        # the next stage starts clean: no process, no peak
        P.monitor_begin!(m)
        @test m.npids[] == 0 && m.peak[] == 0
        sleep(0.03)
        @test P.monitor_end!(m).peak == 0
    finally
        P.close_monitor!(m)
    end
end

@testset "the sampler is not starved by a CPU-bound main task" begin
    if Threads.nthreads(:default) == 0
        skipped("a CPU-bound task and the sampler", "no default-pool thread in this Julia")
    else
        value = Ref(5 * 2^20)
        m, _ = P.open_monitor(fake_reader(value); period = 0.005)
        try
            P.monitor_begin!(m)
            P.monitor_register!(m, 1)
            t_end = time() + 0.4
            x = 0.0
            while time() < t_end         # a tight loop that never yields
                x += sin(x) + 1.0
            end
            fig = P.monitor_end!(m)
            @test x > 0
            # 400 ms at 5 ms is 80 ticks: far more than the few a starved task would take
            @test fig.samples >= 30
        finally
            P.close_monitor!(m)
        end
    end
end

@testset "a coarse sampler marks the stage degraded" begin
    # a reader that takes 60 ms: the achieved interval is far above 5 periods of 5 ms
    m, _ = P.open_monitor((pids, n) -> (sleep(0.06); n == 0 ? 0 : 1);
        period = 0.005, timeout = 30.0)
    isnothing(m) && error("the slow reader did not open")
    try
        P.monitor_begin!(m)
        P.monitor_register!(m, 1)
        sleep(0.8)
        fig = P.monitor_end!(m)
        @test fig.degraded
        @test endswith(P.monitor_text(fig, 0.005), "; degraded)")
    finally
        P.close_monitor!(m)
    end
end

@testset "the build opens the monitor only where a reader exists" begin
    P.REAL_OUT[] = devnull
    P.open_build_monitor(; os = :linux)          # Linux keeps every figure as a peak
    @test P.MONITOR[] === nothing
    P.open_build_monitor(; reader = fake_reader(Ref(1 * 2^20)))
    @test P.MONITOR[] isa P.MemoryMonitor
    mon = P.MONITOR[]
    P.close_build_monitor()
    @test P.MONITOR[] === nothing && istaskdone(mon.task)
end

@testset "the Windows reader sees real children and a 150 ms spike" begin
    if !Platform.iswindows()
        skipped("the Windows resident reader", "reads kernel32: Windows only")
    else
        reader = P.WindowsResidentReader()
        pids = zeros(Int, 4)
        pids[1] = getpid()
        @test reader(pids, 1) > 10 * 2^20            # this process holds more than 10 MiB
        pids[1] = 4_000_000                           # no such process: adds nothing
        @test reader(pids, 1) == 0
        P.release!(reader)
        @test isempty(reader.handles)
        # a child that touches 400 MiB for 150 ms (a
        # spike), registered right after the spawn
        julia = joinpath(Sys.BINDIR, Base.julia_exename())
        code = "x = zeros(UInt8, 400*2^20); x .= 0x01; sleep(0.15); println(x[end])"
        m, _ = P.open_monitor(P.WindowsResidentReader(); period = 0.01)
        try
            P.monitor_begin!(m)
            p = run(pipeline(`$julia --startup-file=no -e $code`; stdout = devnull);
                wait = false)
            P.monitor_register!(m, getpid(p))
            wait(p)
            fig = P.monitor_end!(m)
            @test fig.peak >= 360            # the spike was caught: no OS keeps this one
            @test fig.p99 > 0
        finally
            P.close_monitor!(m)
            P.release!(m.reader)
        end
    end
end

@testset "the stage figure is completed with the monitor: the sum over every process" begin
    mib = 2^20
    fig = (pid_peaks = Dict(10 => 100 * mib, 11 => 200 * mib), processes = 2, ram = 300,
        ram_quality = "partial", ram_source = "x", commit = 5,
        commit_quality = "measured", commit_source = "job")
    # the monitor saw a grandchild (pid 12) and a larger peak of process 11
    mfig = (peaks = Dict(11 => 250 * mib, 12 => 300 * mib), peak = 400, processes = 3,
        p99 = 12.0, degraded = false)
    merged = P.merge_monitor(fig, mfig)
    @test merged.processes == 3
    @test merged.ram == 100 + 250 + 300          # the larger per process, summed over all
    @test merged.pid_peaks == Dict(10 => 100 * mib, 11 => 250 * mib, 12 => 300 * mib)
    @test merged.commit == 5 && merged.ram_quality == "partial"
    @test merged.ram_label == "per-process peaks summed"
    @test occursin("over 3 processes, not simultaneous", merged.ram_source)
    @test merged.concurrent == 400
    # the line: the sampled concurrent figure is the peak RAM, the sum has its own name
    line = P.memory_line(merged)
    @test startswith(line, "peak RAM 400 MiB (sampled 10 ms, p99 ")
    @test occursin("per-process peaks summed 650 MiB (partial: over 3 processes", line)
    @test !occursin("peak RAM 650", line)
    # without per-process peaks on either side the figure stays as it is
    @test P.merge_monitor(fig, (peaks = Dict{Int,Int}(),)) === fig
    @test P.merge_monitor((ram = 1,), mfig) == (ram = 1,)
end

@testset "memcheck checks: Windows adds the sampled concurrent figures" begin
    tree = (ram = 1539, commit = 1435, processes = 3)
    spike = (ram = 605, commit = 867, processes = 1)
    checks = P.memcheck_checks(:windows, tree, spike;
        tree_mon = (peak = 916,), spike_mon = (peak = 605,))
    names = [c.stage * " " * c.figure for c in checks]
    @test "tree processes tracked" in names && "spike concurrent, sampled" in names
    @test all(c -> c.pass, checks)
    # a spike the sampler missed fails its check; so does a missing grandchild
    miss = P.memcheck_checks(:windows, merge(tree, (processes = 2,)), spike;
        tree_mon = (peak = 916,), spike_mon = (peak = 12,))
    @test count(c -> !c.pass, miss) == 2
    # Linux has no sampled figure: only the kernel's peaks
    @test length(P.memcheck_checks(:linux, (ram = 502,), (ram = 496,))) == 2
end

@testset "a stage that starts many processes in a row never stalls" begin
    if !Platform.iswindows()
        skipped("many sequential spawns in a job-object stage", "Windows only")
    else
        # a blocking wait for job events on a libuv thread once stalled the next process
        # start of a build: the stage must finish, in time, with every process counted
        P.REAL_OUT[] = devnull
        P.STAGE_SEQ[] += 1
        figure = Ref{Any}(nothing)
        task = @async P.step(
            "regression-many-spawns",
            () -> begin
                for _ in 1:40
                    P.rc(`cmd /c exit 0`) || error("a child failed")
                end
                return true
            end;
            top = true,
        )
        @test timedwait(() -> istaskdone(task), 120.0) == :ok
        istaskdone(task) && @test fetch(task) === true
    end
end

@testset "the job watcher polls: it ends when told, with no thread-pool call" begin
    if !Platform.iswindows()
        skipped("the job watcher", "Windows only")
    else
        acc = P.begin_stage(1)
        julia = joinpath(Sys.BINDIR, Base.julia_exename())
        p = P.spawn_stage(acc, `$julia --startup-file=no -e "sleep(0.1)"`)
        wait(p)
        t0 = time()
        P.finish_stage(acc)               # stops the watcher and waits for it
        @test time() - t0 < 5
        @test istaskdone(acc.watcher)
    end
end

# a fake reader with a swap gauge and the OS's own peak of it
struct SwapReader
    swap::Base.RefValue{Int}
    os_peak::Base.RefValue{Int}
end
SwapReader(swap) = SwapReader(swap, Ref(typemax(Int) ÷ 4))
(r::SwapReader)(pids, n) = n == 0 ? 0 : 5 * 2^20
P.swap_used(r::SwapReader) = r.swap[]
P.swap_os_peak(r::SwapReader) = r.os_peak[]

@testset "the swap gauge: the level at the start of the stage and its peak" begin
    swap = Ref(100 * 2^20)
    m, _ = P.open_monitor(SwapReader(swap); period = 0.005)
    try
        P.monitor_begin!(m)
        P.monitor_register!(m, 1)
        sleep(0.05)
        swap[] = 700 * 2^20
        sleep(0.05)
        swap[] = 300 * 2^20           # back down: the peak stays
        sleep(0.05)
        fig = P.monitor_end!(m)
        @test fig.swap_start == 100 && fig.swap_peak == 700
        # the next stage starts from the level of that moment
        P.monitor_begin!(m)
        sleep(0.03)
        fig2 = P.monitor_end!(m)
        @test fig2.swap_start == 300 && fig2.swap_peak == 300
    finally
        P.close_monitor!(m)
    end
    # a reader with no gauge: no swap figure, and nothing is added to the stage figure
    m2, _ = P.open_monitor(fake_reader(Ref(1 * 2^20)); period = 0.005)
    try
        P.monitor_begin!(m2)
        P.monitor_register!(m2, 1)
        sleep(0.03)
        fig3 = P.monitor_end!(m2)
        @test fig3.swap_start === nothing && fig3.swap_peak === nothing
        @test P.merge_swap((ram = 1,), fig3) == (ram = 1,)
    finally
        P.close_monitor!(m2)
    end
end

@testset "the OS's own swap peak closes the gap between two ticks" begin
    swap = Ref(100 * 2^20)
    reader = SwapReader(swap, Ref(500 * 2^20))      # the OS peak since it started
    m, _ = P.open_monitor(reader; period = 0.005)
    try
        # the OS peak does not rise: the stage stayed at or below it
        P.monitor_begin!(m)
        P.monitor_register!(m, 1)
        sleep(0.04)
        fig = P.monitor_end!(m)
        @test !fig.swap_exact && fig.swap_upper == 500 && fig.swap_peak == 100
        # the OS peak rises to 900 MiB while no tick saw it (a spike between two ticks)
        P.monitor_begin!(m)
        P.monitor_register!(m, 1)
        sleep(0.02)
        reader.os_peak[] = 900 * 2^20
        sleep(0.02)
        fig2 = P.monitor_end!(m)
        @test fig2.swap_exact && fig2.swap_peak == 900 && fig2.swap_upper === nothing
        base = (ram = 1, ram_quality = "partial", ram_source = "x")
        line = P.memory_line(P.merge_swap(base, fig2))
        @test occursin("swap 900 MiB (measured: machine-wide pagefile in use", line)
        @test occursin("the OS peak counter rose, so this is the exact highest level", line)
        line1 = P.memory_line(P.merge_swap(base, fig))
        @test occursin("swap 100 MiB (partial:", line1) &&
              occursin("at most 500 MiB (the OS peak, not exceeded)", line1)
    finally
        P.close_monitor!(m)
    end
end

@testset "the swap figure of a stage is machine-wide and says so" begin
    fig = (ram = 5, ram_quality = "partial", ram_source = "x", swap = nothing,
        swap_quality = "n/a", swap_source = "no per-stage swap counter on Windows")
    mfig = (swap_start = 151, swap_peak = 3210)
    merged = P.merge_swap(fig, mfig)
    @test merged.swap == 3210 && merged.swap_quality == "partial"
    line = P.memory_line(merged)
    @test occursin(
        "swap 3210 MiB (partial: machine-wide pagefile in use; 151 MiB at the " *
        "start of the stage; sampled 10 ms)", line)
end

@testset "the Windows swap gauge reads the pagefile" begin
    if !Platform.iswindows()
        skipped("the Windows pagefile gauge", "reads ntdll: Windows only")
    else
        r = P.WindowsResidentReader()
        v = P.swap_used(r)
        @test v >= 0                              # a call that failed would give -1
        @test v % 4096 == 0                       # whole pages
        @test P.swap_os_peak(r) >= v              # the OS peak is never below the level
        @test v <= 256 * 2^30                     # not larger than any pagefile
    end
end

@testset "the commit of a stage: the job's figure, unless the sampler saw more" begin
    job = (
        commit = 1472,
        commit_quality = "measured",
        commit_source = "job PeakJobMemoryUsed",
    )
    # the sampled commit is lower: the job's figure stays
    kept = P.merge_commit(job, (commit_peak = 900,))
    @test kept === job
    # the job held a tiny part of a big stage (1 MiB against 1745 MiB sampled)
    small = merge(job, (commit = 1,))
    fixed = P.merge_commit(small, (commit_peak = 1745,))
    @test fixed.commit == 1745 && fixed.commit_quality == "partial"
    @test occursin("the job held only part of them", fixed.commit_source)
    # no job figure at all: the sampled one, without that remark
    none = merge(job, (commit = nothing, commit_quality = "n/a"))
    @test !occursin("job held", P.merge_commit(none, (commit_peak = 300,)).commit_source)
    # a monitor without a gauge, or a figure without commit: nothing changes
    @test P.merge_commit(job, (commit_peak = nothing,)) === job
    @test P.merge_commit((ram = 1,), (commit_peak = 5,)) == (ram = 1,)
end

@testset "the Windows reader keeps the commit charge of the processes it read" begin
    if !Platform.iswindows()
        skipped("the Windows commit sum", "reads kernel32: Windows only")
    else
        r = P.WindowsResidentReader()
        pids = zeros(Int, 4)
        pids[1] = getpid()
        resident = r(pids, 1)
        @test P.last_commit(r) > 10 * 2^20       # this process has committed memory
        @test resident > 0
        P.release!(r)
    end
end

@testset "a stage's figure holds its nested steps (Linux shape)" begin
    own = (ram = nothing, ram_quality = "n/a", ram_source = "no process spawned",
        swap = nothing, swap_quality = "n/a", swap_source = "no process spawned")
    k1 = (ram = 1298, ram_quality = "measured", ram_source = "cgroup memory.peak",
        swap = 0, swap_quality = "measured", swap_source = "cgroup memory.swap.peak")
    k2 = (ram = 12549, ram_quality = "measured", ram_source = "cgroup memory.peak",
        swap = 10016, swap_quality = "measured", swap_source = "cgroup memory.swap.peak",
    )
    r = P.rollup(own, [k1, k2])
    @test r.ram == 12549 && r.swap == 10016
    @test r.ram_quality == "measured" && r.swap_quality == "measured"
    @test occursin("cgroup memory.swap.peak; highest of the nested steps", r.swap_source)
    # a figure that is already the highest keeps its own source
    top = (ram = 20000, ram_quality = "measured", ram_source = "own", swap = 5,
        swap_quality = "measured", swap_source = "own")
    r2 = P.rollup(top, [k2])
    @test r2.ram == 20000 && r2.ram_source == "own" && r2.swap == 10016
    # nothing nested: the figure as it is
    @test P.rollup(own, []) === own
end

@testset "a stage's figure holds its nested steps (Windows shape)" begin
    own = (pid_peaks = Dict{Int,Int}(), processes = 0, ram = nothing, ram_quality = "n/a",
        ram_source = "no process spawned", commit = nothing, commit_quality = "n/a",
        commit_source = "no process spawned")
    k1 = (pid_peaks = Dict(1 => 100, 2 => 50), processes = 2, ram = 150,
        ram_quality = "partial",
        ram_label = "per-process peaks summed", ram_source = "x", concurrent = 120,
        concurrent_source = "sampled 10 ms", commit = 400, commit_quality = "measured",
        commit_source = "job")
    k2 = (pid_peaks = Dict(2 => 80, 3 => 70), processes = 2, ram = 150,
        ram_quality = "partial",
        ram_label = "per-process peaks summed", ram_source = "x", concurrent = 300,
        concurrent_source = "sampled 10 ms", commit = 900, commit_quality = "measured",
        commit_source = "job")
    r = P.rollup(own, [k1, k2])
    @test r.processes == 4 && r.ram == 300                # summed over the processes
    @test r.concurrent == 300 && r.commit == 900          # the highest of the steps
    @test r.pid_peaks == Dict(1 => 100, 2 => 80, 3 => 70)
    @test r.ram_label == "per-process peaks summed"
    @test occursin("over 4 processes", r.ram_source)
end

@testset "a stage's figure holds its nested steps (macOS shape)" begin
    own = (swapouts = nothing, swapouts_quality = "n/a", swapouts_source = "no process")
    k1 = (footprint = 700, footprint_quality = "partial", footprint_source = "x",
        resident = 500, resident_quality = "partial", resident_source = "y",
        swapouts = 3,
        swapouts_quality = "partial", swapouts_source = "machine-wide")
    k2 = (footprint = 900, footprint_quality = "partial", footprint_source = "x",
        resident = 400, resident_quality = "partial", resident_source = "y",
        swapouts = 4,
        swapouts_quality = "partial", swapouts_source = "machine-wide")
    r = P.rollup(own, [k1, k2])
    @test r.footprint == 900 && r.resident == 500 && r.swapouts == 7
end

@testset "nested steps: the outer line shows the inner step's memory" begin
    io = IOBuffer()
    P.REAL_OUT[] = io
    julia = joinpath(Sys.BINDIR, Base.julia_exename())
    code = "x = zeros(UInt8, 300*2^20); x .= 0x01; sleep(0.2); println(sum(x[1:4096:end]))"
    P.STAGE_SEQ[] += 1
    oldLogs = P.LOG_DIR[]
    P.LOG_DIR[] = mktempdir()   # the step logs go here, not into the working folder
    P.open_build_monitor()      # macOS and Windows: figures only while a monitor runs
    ok = P.step("outer-step",
        () -> begin
            inner = () -> P.rc(`$julia --startup-file=no -e $code`)
            P.step("inner-step", inner; top = true)
        end; top = true)
    P.close_build_monitor()
    P.LOG_DIR[] = oldLogs
    P.REAL_OUT[] = devnull
    text = String(take!(io))
    lines = split(text, '\n')
    inner = first(filter(l -> occursin("inner-step", l), lines))
    outer = first(filter(l -> occursin("outer-step", l), lines))
    first_mib(l) = (
        m = match(r"(?:peak RAM|footprint) (\d+) MiB", l);
        m === nothing ? nothing : parse(Int, m[1])
    )
    @test ok === true
    @test first_mib(inner) !== nothing && first_mib(inner) >= 250
    @test first_mib(outer) !== nothing && first_mib(outer) >= first_mib(inner)
    @test !occursin("no process spawned", outer)
end

@testset "the tick wait ends at its deadline with exact and with late timers" begin
    # a clock that only the fake timer moves; `late` is the factor of each timer
    for late in (1.0, 1.25, 1.5)
        now = Ref(0)
        asked = Int[]
        wait = ns -> (push!(asked, ns); now[] += round(Int, late * ns))
        P.deadline_wait(5_000_000; wait, clock = () -> now[])
        @test 5_000_000 - P.TICK_REST_NS <= now[] <= 5_000_000
        @test length(asked) <= 8
    end
end

@testset "the tick sleep keeps a 5 ms tick (macOS: critical timers)" begin
    @test P.tick_sleep(0.001; os = :linux) === nothing
    @test P.tick_sleep(0.0001; os = :macos) === nothing   # under 1 ms: systemsleep
    if Platform.ismacos()
        gaps = [(t = time_ns(); P.tick_sleep(0.005); (time_ns() - t) / 1.0e6) for _ in 1:60]
        # measured on the hosted runners: one critical timer up to 7.6 ms under load,
        # poll up to 9.4 ms, usleep 12 to 32 ms
        @test sort(gaps)[30] < 7.5   # the median
    else
        skipped("the macOS tick sleep", "the critical timer is the macOS route")
    end
end
