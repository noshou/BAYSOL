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
