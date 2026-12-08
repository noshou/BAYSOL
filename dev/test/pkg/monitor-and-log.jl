# SPDX-License-Identifier: LGPL-3.0-or-later

# Archive name, preflight, memory monitor, build report and build log.

# Tests of `bysl pkg`: the parts that need no build (the archive name, the swap watch, the
# merge of the traced statements, the guards of the scratch folder, the plan).

using Test
using Dev: Platform
using TOML
using Dev
using JSON3
using .Main.Helpers

const P = Dev.PkgTool

@testset "archive name" begin
    @test P.archive_name("0.5.0", "linux", "arm64") == "baysol-0.5.0-linux-arm64.run"
    @test P.archive_name("1.2.3", "windows", "x64") == "baysol-1.2.3-windows-x64.exe"
    # the macOS archive is a disk image, Linux a .run script, Windows an NSIS installer
    @test P.archive_name("0.5.2", "macos", "arm64") == "baysol-0.5.2-macos-arm64.dmg"
    @test occursin(
        Regex(
            "^baysol-\\d+\\.\\d+\\.\\d+-(linux-(arm64|x64)\\.run|" *
            "windows-(arm64|x64)\\.exe|macos-(arm64|x64)\\.dmg)\$",
        ),
        P.this_archive(),
    )
end

@testset "preflight free memory and failed workload fits" begin
    info = P.parse_meminfo("MemAvailable: 8000000 kB\nSwapFree: 8000000 kB\n")
    big = (name = "VM:box", pid = 7, mib = 8700)
    ok, _, detail = P.free_memory_row(info, big)
    @test !ok
    @test occursin("VM:box (pid 7, 8700 MiB)", detail)
    info["SwapFree"] = 16_000_000
    ok, _, detail = P.free_memory_row(info, big)
    @test ok
    @test !occursin("VM:box", detail)

    mktempdir() do proc
        for (pid, name, rss, swap) in ((1, "small", 2048, 0), (2, "big one", 1024, 4096))
            mkpath(joinpath(proc, "$pid"))
            write(joinpath(proc, "$pid", "status"),
                "Name:\t$name\nVmRSS:\t$rss kB\nVmSwap:\t$swap kB\n")
        end
        mkpath(joinpath(proc, "3"))            # a process that ended: no status
        mkpath(joinpath(proc, "self"))
        @test P.largest_process(proc) == (name = "big one", pid = 2, mib = 5)
        @test P.largest_process(joinpath(proc, "none")) === nothing
    end

    log = ["statements: 3 compiled, 0 not", "model a failed: MemoryBudgetError",
        "=== model a ===", "model a failed: MemoryBudgetError", "run cannot start: x"]
    @test P.workload_failures(log) ==
          ["model a failed: MemoryBudgetError", "run cannot start: x"]
    @test isempty(P.workload_failures(["=== model a ===", "model a: chi2 1.0"]))
end

@testset "memory and swap of a stage: the OS counters, never a sample" begin
    info = P.parse_meminfo("SwapTotal: 40000000 kB\nSwapFree: 400000 kB\n")
    @test P.swap_low(info)
    info["SwapFree"] = 20_000_000
    @test !P.swap_low(info)
    @test !P.swap_low(Dict{String,Int}())      # no swap: nothing to watch
    @test sort(P.descendants(Dict(2 => 1, 3 => 2, 4 => 1, 9 => 8), 1)) == [1, 2, 3, 4]
    @test sort(
        P.descendants(Dict(2 => 1, 3 => 2, 4 => 1, 9 => 8), 1; include_root = false),
    ) == [2, 3, 4]

    # the cgroup files, read from a fake folder: a peak is the file's value, MiB
    @test P.parse_cgroup_bytes("730312704\n") == 696
    @test P.parse_cgroup_bytes("max\n") === nothing
    @test P.parse_cgroup_bytes("") === nothing
    @test P.parse_stat_bytes("anon 5\nzswap 8192\nzswapped 9\n", "zswap") == 8192
    @test P.parse_stat_bytes("anon 5\n", "zswap") === nothing
    dir = mktempdir()
    write(joinpath(dir, "memory.peak"), "1048576000\n")
    write(joinpath(dir, "memory.swap.peak"), "2097152\n")
    @test P.cgroup_peaks(dir) == (1000, 2)
    rm(joinpath(dir, "memory.swap.peak"))
    @test P.cgroup_peaks(dir) == (1000, nothing)    # a missing file is unknown, not 0
    rm(dir; recursive = true)

    # the compressed mechanisms: zswap of the cgroup first, then zram, else n/a
    files = Dict(
        "/cg/memory.stat" => "anon 1\nzswap 3145728\n",
        "/proc/swaps" => "Filename Type Size Used Priority\n/dev/zram0 partition 1 0 5\n",
        "/sys/block/zram0/mm_stat" => "1000 2097152 3000 0 4000 0 0 0 0\n",
    )
    rf(f) = files[f]
    c = P.compressed_figure("/cg"; read_file = rf)
    @test (c.value, c.kind, c.scope) == (3, "zswap", "cgroup")
    files["/cg/memory.stat"] = "anon 1\nzswap 0\n"
    c = P.compressed_figure("/cg"; read_file = rf)
    @test (c.value, c.kind, c.scope) == (2, "zram", "machine-wide")
    files["/sys/block/zram0/mm_stat"] = "1000 0 0\n"
    c = P.compressed_figure("/cg"; read_file = rf)
    @test c.value === nothing && c.kind == "none"
    @test occursin("no compressed swap backend", c.source)
    nofiles(f) = error("no file $f")
    @test P.compressed_figure("/cg"; read_file = nofiles).value === nothing
    swaps = "Filename Type Size Used Priority\n/dev/sdc partition 1 0 -2\n"
    @test P.parse_swap_devices(swaps) == ["/dev/sdc"]

    # the spike: a peak that was reached and left is still the reported peak
    dir2 = mktempdir()
    write(joinpath(dir2, "memory.peak"), string(400 * 1024^2))   # 400 MiB at the peak
    write(joinpath(dir2, "memory.swap.peak"), "0")
    acc = P.CgroupAccount("s", "h", dir2, 1)
    fig = P.finish_stage(acc; stop = _ -> nothing,
        compressed = _ -> (value = nothing, kind = "none", scope = "none",
            source = "none"))
    @test fig.ram == 400 && fig.ram_quality == "measured"
    @test fig.swap == 0 && fig.swap_quality == "measured"   # a measured 0 is a value
    rm(dir2; recursive = true)

    # no spawn: n/a, never 0
    @test P.finish_stage(P.CgroupAccount("s", "h", "/nowhere", 0);
        stop = _ -> nothing).ram === nothing

    # the fallback: a rise of the children's maximum is the partial figure; no rise is n/a
    r = P.RusageAccount(2048, 1)
    f1 = P.finish_stage(r; maxrss = () -> 102400)  # 100 MiB in KB
    @test f1.ram == 100 && f1.ram_quality == "partial" && f1.swap === nothing
    r2 = P.RusageAccount(2048, 1)
    f2 = P.finish_stage(r2; maxrss = () -> 2048)
    @test f2.ram === nothing && f2.ram_quality == "n/a"
    @test P.finish_stage(P.RusageAccount(0, 0); maxrss = () -> 9).ram === nothing

    # macOS: the machine's swap-out count rose by 300 pages of 16 KiB: 4.6875 MiB partial
    m = P.MacAccount(1000, 1)
    fm = P.finish_stage(m; swapouts = () -> 1300, pagesize = () -> 16384)
    @test fm.swapouts == 4 && fm.swapouts_quality == "partial"
    @test !haskey(fm, :ram) && !haskey(fm, :footprint)   # only what macOS has
    unread = P.MacAccount(-1, 1)
    @test P.finish_stage(unread; swapouts = () -> 5, pagesize = () -> 4096).swapouts ===
          nothing
    @test P.finish_stage(P.MacAccount(1, 0); swapouts = () -> 5).swapouts === nothing
    # the macOS line: footprint (RAM+compressed),
    # resident (sampled), swap-outs (machine-wide)
    line = P.memory_line((footprint = 812, footprint_quality = "sum of per-process peaks",
        footprint_source = "over 3 processes, RAM+compressed", resident = 500,
        resident_quality = "sampled 10 ms", resident_source = "concurrent",
        swapouts = 4,
        swapouts_quality = "partial", swapouts_source = "machine-wide swap-out volume"))
    @test line ==
          "footprint 812 MiB (sum of per-process peaks: over 3 processes, " *
          "RAM+compressed), resident 500 MiB (sampled 10 ms: concurrent), " *
          "swap-outs 4 MiB (partial: machine-wide swap-out volume)"

    # the lines of the report: each figure says what it is and its quality
    line = P.memory_line(
        P.finish_stage(
            P.CgroupAccount("s", "h", dir, 1); stop = _ -> nothing,
            compressed = _ -> (value = 3, kind = "zswap", scope = "cgroup",
                source = "zswap, cgroup, current at end")),
    )
    @test line ==
          "peak RAM n/a (no cgroup memory.peak), " *
          "compressed 3 MiB (partial: zswap, cgroup, current at end)"
    @test P.memory_line((ram = 12, ram_quality = "partial", ram_source = "x",
        swap = nothing, swap_quality = "n/a", swap_source = "y")) ==
          "peak RAM 12 MiB (partial: x)"
    @test P.memory_line((ram = nothing, ram_quality = "n/a", ram_source = "z",
        swap = nothing, swap_quality = "n/a", swap_source = "z",
        commit = 9, commit_quality = "measured", commit_source = "job")) ==
          "peak RAM n/a (z), commit 9 MiB (measured: job)"

    # the parsers of the LOG: labelled lines and the old plain shape read the same values
    @test P.parse_peak("peak RAM 812 MiB (partial: largest child), swap n/a (n/a: no)") ==
          (812, nothing)
    @test P.parse_peak("peak RAM 5350 MiB, swap 0 MiB") == (5350, 0)
    @test P.parse_peak("peak RAM unknown") == (nothing, nothing)
    @test P.parse_peak("peak RAM n/a (n/a: x), commit 1644 MiB (measured: job)") ==
          (nothing, nothing)
    @test P.job_peak_commit(vcat(zeros(UInt64, 17), UInt64(2^30))) == 2^30
    @test P.working_set_peak(vcat(UInt64[0, 3*2^20], zeros(UInt64, 8))) == 3 * 2^20
    @test P.program_env(
        ["A=1", "PATH=x", "XDG_RUNTIME_DIR=/s", "E=a=b"],
        Dict("PATH" => "x", "XDG_RUNTIME_DIR" => "/run/u", "E" => "a=b"),
    ) == ["A=1", "XDG_RUNTIME_DIR=/s"]

    # a command of a cgroup stage runs in the stage's slice, the rest of it unchanged
    acc = P.CgroupAccount("bysl_1_2.slice", "h", "/d", 0)
    wrapped = P.stage_cmd(acc, Cmd(`echo hi`; dir = "/tmp"))
    @test wrapped.exec[1:6] == ["systemd-run", "--user", "--scope", "--quiet",
        "--slice=bysl_1_2.slice", "--"]
    @test wrapped.exec[7:end] == ["echo", "hi"]
    @test wrapped.dir == "/tmp" && acc.spawned == 1
    # an environment of the command's own reaches the program through `env`, not systemd-run
    withenv = P.stage_cmd(acc, addenv(`echo hi`, "XDG_RUNTIME_DIR" => "/scratch/x"))
    @test withenv.exec[7:end] == ["env", "XDG_RUNTIME_DIR=/scratch/x", "echo", "hi"]
    @test withenv.env === nothing
    # a `systemd-run` that expands `$NAME` gets each `$` doubled; one that does not, none
    rpath = Cmd(["patchelf", "--set-rpath", "\$ORIGIN/julia:\$ORIGIN"])
    @test P.stage_cmd(acc, rpath; expands = true).exec[end] ==
          "\$\$ORIGIN/julia:\$\$ORIGIN"
    @test P.stage_cmd(acc, rpath; expands = false).exec[end] == "\$ORIGIN/julia:\$ORIGIN"
    # the probe: an empty answer means the build expands, the text back means it does not
    keep = P.SYSTEMD_EXPANDS[]
    P.SYSTEMD_EXPANDS[] = nothing
    @test P.systemd_expands(; probe = () -> "\n")
    P.SYSTEMD_EXPANDS[] = nothing
    @test !P.systemd_expands(; probe = () -> "\$BYSL_PROBE_UNSET\n")
    P.SYSTEMD_EXPANDS[] = nothing
    @test !P.systemd_expands(; probe = () -> error("no systemd-run"))
    P.SYSTEMD_EXPANDS[] = keep

    # begin_stage: a cgroup when there is one, the fallback when there is none
    @test P.begin_stage(3; os = :linux, start_cgroup = _ -> nothing,
        maxrss = () -> 5) isa P.RusageAccount
    @test P.begin_stage(3; os = :macos, swapouts = () -> 7) isa P.MacAccount
    @test P.begin_stage(3; os = :other) isa P.NoAccount
    @test P.begin_stage(3; os = :windows, start_job = () -> nothing) isa P.NoAccount

    # the real stage: a child that touches 600 MiB; its figures must show it
    if Platform.islinux() || Platform.iswindows()
        acc = P.begin_stage(9000 + rand(1:999))
        script = "x = zeros(UInt8, 600*2^20); x .= 0x01; println(sum(x[1:4096:end]) > 0)"
        child = `$(Base.julia_cmd()) --startup-file=no -e $script`
        p = P.spawn_stage(acc, child; io = devnull)
        wait(p)
        fig = P.finish_stage(acc)
        @test fig.ram !== nothing || fig.commit !== nothing
        if Platform.islinux() && fig.ram_quality == "measured"
            @test fig.ram >= 600
            @test fig.swap !== nothing
        elseif Platform.iswindows()
            @test fig.commit !== nothing && fig.commit >= 600
        end
        println("  measured stage figures: ", P.memory_line(fig))
    else
        skipped("a real stage's memory", "Linux cgroup or Windows job object only")
    end
end

@testset "macOS reader of the monitor (fake libproc, never run on a Mac)" begin
    # fake libproc: `res[pid]` is the resident size, `foot[pid]`
    # the lifetime peak footprint, `kids[pid]` the children; a
    # pid not in `res` is gone (0 bytes, as proc_pidinfo gives)
    word(buf, index, value) =
        (buf[(8*(index-1)+1):(8*index)] .= reinterpret(UInt8, [UInt64(value)]))
    function fake(; res = Dict{Int,Int}(), foot = Dict{Int,Int}(),
        kids = Dict{Int,Vector{Int}}(),
        info_size = 96, phys = Dict{Int,Int}())
        taskinfo(pid, buf) = haskey(res, pid) ? (word(buf, 2, res[pid]); info_size) : 0
        function rusage(pid, buf)
            haskey(foot, pid) || return -1
            # ri_phys_footprint (word 7 after the uuid)
            word(buf, 10, get(phys, pid, 0))
            word(buf, 31, foot[pid])              # ri_lifetime_max_phys_footprint (word 28)
            return 0
        end
        function children(pid, buf)
            ks = get(kids, pid, Int[])
            for (i, k) in enumerate(ks)
                buf[i] = Int32(k)
            end
            return length(ks)
        end
        return P.MacResidentReader(
            taskinfo = taskinfo,
            rusage = rusage,
            children = children,
        )
    end
    # the resident sum of the processes it finds, and the lifetime peak footprint of each
    r = fake(
        res = Dict(1 => 100, 2 => 50, 3 => 25),
        foot = Dict(1 => 300, 2 => 80, 3 => 40),
    )
    pids = zeros(Int, 16)
    pids[1] = 1
    @test r(pids, 1) == 100
    @test P.reader_peaks(r)[1] == 300
    # a later tick with a lower footprint keeps the peak; a process that is gone adds no
    # resident bytes but its last peak stays (a zombie keeps its lifetime figure)
    r2 = fake(res = Dict(1 => 10), foot = Dict(1 => 200, 2 => 90))
    r2.peaks[2] = 90
    @test r2((pids[1:1] .= 1; [1, 2]), 2) == 10
    @test r2.peaks == Dict(1 => 200, 2 => 90)
    r3 = fake(res = Dict(1 => 1), foot = Dict(1 => 500, 2 => 10))
    r3.peaks[1] = 700                       # an earlier tick saw more: it is kept
    r3([1], 1)
    @test r3.peaks[1] == 700
    # discovery walks the children of the children, once each
    k = fake(kids = Dict(1 => [2, 3], 2 => [4], 3 => [2], 4 => Int[]))
    list = zeros(Int, 16)
    list[1] = 1
    @test P.discover_new!(k, list, 1) == 4
    @test sort(list[1:4]) == [1, 2, 3, 4]
    @test P.discover_new!(k, list, 4) == 4  # nothing new on the next tick
    # the self-check fails the open with the exact
    # reason: a size that is not sizeof(proc_taskinfo)
    bad = fake(res = Dict(1 => 5), info_size = 88)
    err = try
        P.macos_self_check(bad; own_pid = 1)
        ""
    catch e
        sprint(showerror, e)
    end
    @test occursin("returned 88 bytes, expected 96", err)
    @test occursin("struct proc_taskinfo", err)
    # a reader that gives no resident size for this process fails the open
    nores = fake(res = Dict(1 => 0), foot = Dict(1 => 5))
    @test_throws ErrorException P.macos_self_check(nores; own_pid = 1)
    # the open reports the reason and opens nothing (the self-check runs on the first call)
    m, line = P.open_monitor(bad; own_pid = 1, timeout = 0.5)
    @test m === nothing
    @test occursin("memory monitor not opened", line)
    @test occursin("returned 88 bytes", line)
    # a footprint below the footprint of the same process is a broken layout: refused
    layout = fake(res = Dict(1 => 7), foot = Dict(1 => 10))
    @test_throws ErrorException P.macos_self_check(
        fake(res = Dict(1 => 7), foot = Dict(1 => 10), phys = Dict(1 => 20)); own_pid = 1)
    @test P.macos_self_check(layout; own_pid = 1) === nothing
    # the reader on the own stage: a process with no kids and a peak footprint
    @test P.monitor_reader(:macos) isa P.MacResidentReader
    @test P.monitor_reader(:linux) === nothing
end

@testset "report: steps log to files, the report holds the status" begin
    mktempdir() do d
        P.LOG_DIR[] = d
        empty!(P.REPORT)
        P.REAL_OUT[] = devnull
        julia = joinpath(Sys.BINDIR, Base.julia_exename())
        say(text) = `$julia --startup-file=no -e $("println(\"$text\")")`
        @test P.step("quiet", () -> (println("x"); run(say("child-output")); true))
        @test occursin("child-output", read(joinpath(d, "quiet.log"), String))
        @test !P.step("false", () -> false)
        @test !P.step("throws", () -> error("boom"))
        @test !P.step("tests", () -> (println("Test Failed at a.jl:1"); false);
            pattern = r"Test Failed")
        @test count(l -> occursin(" FAIL ", l), P.REPORT) == 3
        @test any(l -> occursin("ERROR: boom", l), P.REPORT)
        @test any(l -> occursin("Test Failed at a.jl:1", l), P.REPORT)
        @test any(l -> occursin(r"quiet\s+ok\s+\d", l), P.REPORT)
        # the terminal output of the step is not in the report
        @test !any(l -> occursin("child-output", l), P.REPORT)
        log = joinpath(d, "log.txt")
        write(log, join(["l$i" for i in 1:20], "\n") * "\nmodel a failed: x\n")
        @test P.problems(log) == ["model a failed: x"]
        @test P.problems(log, r"zzz") ==
              ["l16", "l17", "l18", "l19", "l20", "model a failed: x"]
        @test P.problems(joinpath(d, "none")) == String[]
        P.write_report(joinpath(d, "report.txt"), "a.zip")
        text = read(joinpath(d, "report.txt"), String)
        @test startswith(text, "bysl pkg") && occursin("archive    a.zip", text)
        P.REAL_OUT[] = stdout
    end
end

@testset "build log: terminal plots and noise are left out, the facts stay" begin
    plot = join(
        [
            "                 ⠀⠀⠀⠀⠀⠈⠉⠉⠑⠒⠢⠤⢄⣀⠀⠀⠀  SASDVA2_3ODQ   χ² = 1.402",
            "   log₁₀ I(q)     ⠀⠀⠀⠀⠀⠀⠀⠀⢹⠀⠀⠀⠂⠀⢀⡠⡄⠀",
            "   [1.22, 1.23)  █████████████████████▊ 11 510",
            "                 └                         ┘",
            "                                                   c1",
        ],
        "\n",
    )
    text = join(
        [
            "Fit finished: reduced χ² = 4.52 on the measured points",
            plot,
            "\e[32mcompiled\e[0m 5328 statements",
            "downloading 10%\rdownloading 50%\rdownloading 100%",
            "same",
            "same",
            "same",
            "",
            "",
            "",
            "tail",
            "x" ^ 300,
            "",
            "",
        ],
        "\n",
    )
    lines = P.clean_log(text)
    @test lines == [
        "Fit finished: reduced χ² = 4.52 on the measured points",
        "compiled 5328 statements",
        "downloading 100%",
        "same   (x 3)",
        "",
        "tail",
        "x" ^ (P.LOG_LINE_MAX - 3) * "...",
    ]
    @test P.clean_log(plot) == String[]
    many = ["line $i" for i in 1:500]
    t = P.trim_log(many)
    @test length(t) == P.LOG_KEEP_HEAD + 1 + P.LOG_KEEP_TAIL
    @test t[P.LOG_KEEP_HEAD+1] ==
          "... $(500 - P.LOG_KEEP_HEAD - P.LOG_KEEP_TAIL) lines left out ..."
    @test first(t) == "line 1" && last(t) == "line 500"
    @test P.trim_log(["a", "b"]) == ["a", "b"]

    mktempdir() do d
        log(n, body) = (f = joinpath(d, n * ".log"); write(f, body); f)
        empty!(P.REPORT)
        empty!(P.STEP_LOGS)
        P.note("stage julia ok    12.3 s   peak RAM 100 MiB, swap 5 MiB")
        push!(P.STEP_LOGS, "juliac" => log("a", text))
        push!(P.STEP_LOGS, "only a plot" => log("b", plot))
        push!(P.STEP_LOGS, "never ran" => joinpath(d, "missing.log"))
        # neither `build-logs` nor the release folder exists yet: writing makes both
        out = joinpath(d, "build-logs", "v9.9.9-test", "baysol-9.9.9-linux-arm64.LOG")
        @test !isdir(dirname(out))
        P.write_build_log(out, "/somewhere/baysol-9.9.9-linux-arm64.zip")
        @test isfile(out)
        got = read(out, String)
        @test occursin(r"^datetime\s+\t\d{4}-\d\d-\d\d \d\d:\d\d:\d\d [+-]\d{4}\n"m, got)
        @test occursin(r"^archive\s+\tbaysol-9\.9\.9-linux-arm64\.zip$"m, got)
        @test occursin("--- stages ---\nstage julia ok    12.3 s   peak RAM 100 MiB", got)
        @test occursin("--- step: juliac ---\nFit finished: reduced χ² = 4.52", got)
        @test !occursin("only a plot", got) && !occursin("never ran", got)
        @test !any(c -> '\u2800' <= c <= '\u28ff' || c == '█', got)
        @test occursin("--- machine ---", got)
        # every row's value starts at a tab stop, whatever the name's length
        @test all(l -> (i = findfirst('\t', l); i === nothing || (i - 1) % 8 == 0),
            filter(l -> occursin(r"^[a-z]+\s*\t", l), split(got, '\n')))
    end
end

@testset "the build log keeps every run of a resumed build" begin
    mktempdir() do d
        old = joinpath(d, "old.log")
        write(old, "Fit finished: reduced χ² = 1.0\n")
        P.HISTORY[] = joinpath(d, "history.tsv")
        empty!(P.REPORT)
        empty!(P.STEP_LOGS)
        P.note("trace      FAIL  12.0 s")
        P.remember("S", "stage trace", old)
        P.load_history()
        @test P.PRIOR_REPORT == ["trace      FAIL  12.0 s"]
        @test P.PRIOR_STEPS == ["stage trace" => old]
        # the next run: its own lines come after the earlier ones
        empty!(P.REPORT)
        P.note("trace      skipped (done before)")
        out = joinpath(d, "b", "x.LOG")
        P.write_build_log(out, "/s/baysol-9.9.9-linux-arm64.zip")
        got = read(out, String)
        @test occursin("trace      FAIL  12.0 s\n--- last run ---\ntrace      skipped", got)
        @test occursin("--- step: stage trace ---\nFit finished: reduced χ² = 1.0", got)
        P.HISTORY[] = ""
        empty!(P.PRIOR_REPORT)
        empty!(P.PRIOR_STEPS)
    end
end
