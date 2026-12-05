# SPDX-License-Identifier: LGPL-3.0-or-later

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

@testset "the machine memory is given on every system" begin
    m = P.machine_memory()
    @test m.ram > 0
    @test m.swap === nothing || m.swap >= 0
    @test P.mib_or_unknown(nothing) == "unknown" && P.mib_or_unknown(8) == "8 MiB"
end

@testset "merged statements" begin
    lines = [
        "precompile(Tuple{typeof(BAYSOL.f), Int64})",
        "precompile(Tuple{typeof(BAYSOL.f), Int64})",     # twice
        "not a statement",
        "precompile(Tuple{typeof(Main.g), Int64})",       # a script's closure
        "precompile(Tuple{typeof(Test.@test), Int64})",
        "precompile(Tuple{typeof(BAYSOL.h), Float64})",
    ]
    @test P.merge_statements(lines) == [
        "precompile(Tuple{typeof(BAYSOL.f), Int64})",
        "precompile(Tuple{typeof(BAYSOL.h), Float64})",
    ]
end

@testset "statements of modules the app does not hold are dropped" begin
    allowed = Set(["Base", "Core", "BAYSOL", "BAYSOLRun", "Printf"])
    lines = [
        "precompile(Tuple{typeof(BAYSOL.f), Int64})",
        "precompile(Tuple{typeof(BAYSOL.f), NtTest_x.T})",
        "precompile(Tuple{typeof(JET.report), Int64})",
        "precompile(Tuple{typeof(BAYSOLRun.runProjectCli), Vector{String}})",
        "precompile(Tuple{typeof(Base.string), Base.SubString{String}})",
    ]
    kept = P.merge_statements(lines; allowed)
    @test length(kept) == 3
    @test all(l -> !occursin(r"NtTest_|JET", l), kept)
    @test any(occursin("BAYSOLRun", l) for l in kept)
    @test "BAYSOLRun" in P.app_modules() && "Base" in P.app_modules()
end

@testset "the Platform module in the statements" begin
    # every app package holds its own copy of platform.jl:
    # BAYSOL.Platform, SetupWizard.Platform, BAYSOLRun.Platform;
    # Dev.Platform belongs to the development tools only
    app = [
        "precompile(Tuple{typeof(BAYSOL.Platform.exe), String})",
        "precompile(Tuple{typeof(BAYSOL.Platform.which), String})",
        "precompile(Tuple{typeof(SetupWizard.Platform.data_home)})",
        "precompile(Tuple{typeof(SetupWizard.Platform.iswindows)})",
        "precompile(Tuple{typeof(BAYSOLRun.Platform.exe), String})",
        "precompile(Tuple{typeof(BAYSOLRun.Platform.shell)})",
        "precompile(Tuple{typeof(SetupWizard.Platform.which), String})",
    ]
    dev = [
        "precompile(Tuple{typeof(Dev.Platform.exe), String})",
        "precompile(Tuple{typeof(Dev.Platform.which), String})",
        "precompile(Tuple{typeof(Dev.PkgTool.find_7z)})",
        "precompile(Tuple{typeof(Dev.Common.run_cmd), Cmd})",
        # an app function with a Dev-only argument type, and a script's alias
        "precompile(Tuple{typeof(BAYSOL.Platform.exe), Dev.Common.ToolError})",
        "precompile(Tuple{typeof(Main.Platform.exe), String})",
        "precompile(Tuple{typeof(Main.SetupWizard.Platform.exe), String})",
    ]
    allowed = Set(["Base", "Core", "BAYSOL", "SetupWizard", "BAYSOLRun"])
    @test P.merge_statements(vcat(dev, app, dev)) == app
    @test P.merge_statements(vcat(dev, app); allowed) == app
    @test P.merge_statements(dev; allowed) == String[]
    # the modules an app statement names are the first one only: `Platform` is a submodule
    @test all(l -> [m[1] for m in eachmatch(P._MODULE_NAME, l)] ⊆ allowed, app)
    # the manifest of the app lists the three packages
    @test issubset(["BAYSOL", "SetupWizard", "BAYSOLRun"], P.app_modules())
end

@testset "a printed Char literal becomes evaluable" begin
    l = "precompile(Tuple{Printf.Spec{Base.Val{Char(0x67000000)}}})"
    out = only(P.merge_statements([l]))
    @test occursin("reinterpret(Char, 0x67000000)", out)
    @test !occursin(r"\bChar\(0x", out)
    @test Meta.parse(out) isa Expr
end

@testset "the scratch folder is removed only when it is ours" begin
    @test_throws Dev.Common.ToolError P.remove_work(mktempdir())
    dir = mkpath(joinpath(mktempdir(), "baysol-pkg-work"))
    @test_throws Dev.Common.ToolError P.remove_work(dir)       # no marker
    P.finish(dir, "pytools")
    P.remove_work(dir)
    @test !ispath(dir)
end

@testset "a folder with paths over 260 characters is removed (Windows)" begin
    base = mkpath(joinpath(mktempdir(), "baysol-pkg-work", "depot"))
    deep = base
    while length(deep) < 300
        deep = joinpath(deep, "a_long_folder_name_" * "x"^30)
    end
    # Windows creates and fills such a path only by its prefixed name
    full = Platform.iswindows() ? P.LONG_PATH_PREFIX * abspath(deep) : deep
    mkpath(full)
    write(joinpath(full, "f.hpp"), "1")
    P.rm_tree(base)
    @test !ispath(base)
end

# A 64-bit little-endian ELF header with the given
# PT_LOAD segments `(offset, vaddr, align)`.
function fake_elf64(segments)
    io = IOBuffer()
    write(io, UInt8[0x7f, 0x45, 0x4c, 0x46, 2, 1, 1, 0])
    write(io, zeros(UInt8, 8))                       # e_ident padding
    write(io, UInt16(3), UInt16(62), UInt32(1))      # type, machine, version
    write(io, UInt64(0), UInt64(64), UInt64(0))      # entry, phoff, shoff
    write(io, UInt32(0), UInt16(64), UInt16(56), UInt16(length(segments)))
    write(io, UInt16(64), UInt16(0), UInt16(0))      # shentsize, shnum, shstrndx
    for (offset, vaddr, align) in segments
        write(io, UInt32(1), UInt32(5), UInt64(offset), UInt64(vaddr), UInt64(vaddr))
        write(io, UInt64(0x100), UInt64(0x100), UInt64(align))
    end
    return take!(io)
end

@testset "a file the strip tool left unloadable is put back" begin
    dir = mktempdir()
    good = joinpath(dir, "good.so")
    # libunwind.so.8 of Julia: the third segment at offset 0x7d000 for address 0x233000
    write(
        good,
        fake_elf64([(0, 0, 0x200000), (0x27e78, 0x227e78, 0x200000),
            (0x7d000, 0x233000, 0x1000)]),
    )
    bad = joinpath(dir, "bad.so")                    # after llvm-strip 18.1.3: 0x285f8
    write(
        bad,
        fake_elf64([(0, 0, 0x200000), (0x27e78, 0x227e78, 0x200000),
            (0x285f8, 0x233000, 0x1000)]),
    )
    text = joinpath(dir, "script.sh")
    write(text, "#!/bin/sh\n")
    @test P.elf_load_ok(good) && !P.elf_load_ok(bad) && P.elf_load_ok(text)
    # the "strip" replaces good.so by the broken layout and shrinks the script
    original = read(good)
    runner(l) = (write(good, read(bad)); write(text, "#"); true)
    r = P.strip_checked([["strip", good, text]], [good, text]; os = :linux, runner)
    @test r.restored == [good] && r.failed == String[]
    @test read(good) == original && read(text) == codeunits("#")
    @test !any(endswith(".pre-strip"), readdir(dir))
    # no check (and no copy) on the other systems
    r = P.strip_checked([["strip", good]], [good]; os = :windows, runner)
    @test isempty(r.restored) && read(good) == read(bad)
    # the fallback strip program gets a library the first tool broke; if it breaks it too,
    # the original is put back
    write(good, original)
    calls = String[]
    function both(l)
        push!(calls, first(l))
        l[1] == "gnu-strip" ? write(good, original) : write(good, read(bad))
        return true
    end
    r = P.strip_checked(
        [["llvm-strip", good]], [good]; os = :linux, runner = both,
        fallback = "gnu-strip",
    )
    @test isempty(r.restored) && calls == ["llvm-strip", "gnu-strip"]
    @test !any(endswith(".pre-strip"), readdir(dir))
    write(good, original)
    r = P.strip_checked(
        [["llvm-strip", good]], [good]; os = :linux,
        runner = l -> (write(good, read(bad)); true),
        fallback = "gnu-strip",
    )
    @test r.restored == [good] && read(good) == original
    # a read-only file is made writable before it is stripped
    ro = joinpath(dir, "ro.so")
    write(ro, "x")
    chmod(ro, 0o444)
    seen = Ref(false)
    P.strip_checked(
        [["strip", ro]],
        [ro];
        os = :windows,
        runner = l -> (seen[] = filemode(ro) & 0o200 != 0; true),
    )
    @test seen[]
end

@testset "pe_drop_debug cuts the trailing debug sections of a PE file" begin
    # a minimal PE32+ file: headers (0x200), .text (0x200, address 0x1000, 0x100 long),
    # a debug section named `dbg` (0x300, address 0x2000)
    function pe_bytes(names)
        d = zeros(UInt8, 0x200 + 0x200 + 0x300)
        put(o, v, n) =
            for i in 0:(n-1)
                d[o+i+1] = UInt8((v >> 8i) & 0xff)
            end
        put(0x3c, 0x40, 4)
        d[0x41:0x44] = UInt8[0x50, 0x45, 0, 0]
        put(0x40 + 6, 2, 2)                          # sections
        put(0x40 + 12, 0x400, 4)                     # symbol table
        put(0x40 + 16, 3, 4)
        put(0x40 + 20, 240, 2)                       # optional header size
        opt = 0x40 + 24
        put(opt, 0x20b, 2)
        put(opt + 32, 0x1000, 4)                     # SectionAlignment
        put(opt + 56, 0x5000, 4)                     # SizeOfImage
        put(opt + 64, 0x1234, 4)                     # CheckSum
        secs = opt + 240
        rows = [
            (names[1], 0x100, 0x1000, 0x200, 0x200),
            (names[2], 0x300, 0x2000, 0x300, 0x400),
        ]
        for (i, (name, vsz, va, rsz, rptr)) in enumerate(rows)
            o = secs + 40 * (i - 1)
            d[(o+1):(o+length(name))] = Vector{UInt8}(name)
            put(o + 8, vsz, 4)
            put(o + 12, va, 4)
            put(o + 16, rsz, 4)
            put(o + 20, rptr, 4)
        end
        return d
    end
    dir = mktempdir()
    f = joinpath(dir, "a.dll")
    write(f, pe_bytes([".text", ".debug_info"]))
    @test P.pe_drop_debug(f)
    d = read(f)
    @test length(d) == 0x400
    @test d[0x40+6+1] == 1 && d[0x40+12+1] == 0 && d[0x40+16+1] == 0
    @test d[0x40+24+56+1] == 0x00 && d[0x40+24+56+2] == 0x20     # SizeOfImage 0x2000
    @test d[0x40+24+64+1] == 0 && d[0x40+24+64+2] == 0           # CheckSum
    @test !P.pe_drop_debug(f)                                    # nothing left to drop
    # a long section name (`/4`) is a debug section as well
    write(f, pe_bytes([".text", "/4"]))
    @test P.pe_drop_debug(f) && length(read(f)) == 0x400
    # debug first, code last: not trailing, so the file is left alone
    write(f, pe_bytes([".debug_info", ".text"]))
    before = read(f)
    @test !P.pe_drop_debug(f) && read(f) == before
    write(f, "not a PE file at all")
    @test !P.pe_drop_debug(f)
    @test !P.pe_drop_debug(joinpath(dir, "missing.dll"))
end

@testset "juliac links with -lm" begin
    w = mktempdir()
    p = P.link_wrapper(w)
    @test isfile(p) && endswith(read(p, String), "exec gcc \"\$@\" -lm\n")
    if Platform.iswindows()
        skipped("the executable bit of the link wrapper",
            "Windows files carry no Unix mode")
    else
        @test Sys.isexecutable(p)
    end
end

@testset "the threads of the juliac build process" begin
    GiB = 1024^3
    @test P.build_cores(8) == 7
    @test P.build_cores(2) == 1
    @test P.build_cores(1) == 1                          # never below 1
    @test P.auto_juliac_threads(8, 16GiB; rosetta = true) == 1
    @test P.auto_juliac_threads(6, 13GiB) == 5           # cores - 1, RAM is plenty
    @test P.auto_juliac_threads(16, 16GiB) == 8          # free RAM gates it
    @test P.auto_juliac_threads(32, 128GiB) == 31        # no fixed cap
    @test P.auto_juliac_threads(2, 64GiB) == 1
    @test P.auto_juliac_threads(1, 1GiB) == 1
    @test P.auto_juliac_threads(8, 0) == 1               # never below 1
    # the default is within [1, cores - 1] whatever the free RAM is
    default = P.juliac_threads()
    withenv("BAYSOL_JULIAC_THREADS" => nothing) do
        @test 1 <= P.juliac_threads() <= P.build_cores()
    end
    withenv("BAYSOL_JULIAC_THREADS" => "6") do
        @test P.juliac_threads() == 6
    end
    for bad in ("0", "-2", "many", "")
        withenv("BAYSOL_JULIAC_THREADS" => bad) do
            @test 1 <= P.juliac_threads() <= P.build_cores()
        end
    end
    # a copy of juliac.jl whose build process takes its threads from the environment
    root = mktempdir()
    bin = mkpath(joinpath(root, "bin"))
    juliac = mkpath(joinpath(root, "share", "julia", "juliac"))
    line = "cmd = addenv(`x`, \"OPENBLAS_NUM_THREADS\" => 1, \"JULIA_NUM_THREADS\" => 1)
"
    write(joinpath(juliac, "juliac.jl"), "# juliac
" * line * "run(cmd)
")
    write(
        joinpath(juliac, "Artifacts.toml"),
        "# artifacts
",
    )
    write(
        joinpath(root, "share", "julia", "julia-config.jl"),
        "# config
",
    )
    work = mktempdir()
    path = P.patched_juliac(work; bindir = bin)
    text = read(path, String)
    @test occursin("get(ENV, \"BAYSOL_JULIAC_THREADS\", \"1\")", text)
    @test occursin("\"OPENBLAS_NUM_THREADS\" => 1", text)
    @test !occursin("\"JULIA_NUM_THREADS\" => 1)", text)
    @test isfile(joinpath(dirname(path), "Artifacts.toml"))
    @test isfile(joinpath(dirname(dirname(path)), "julia-config.jl"))
    @test read(joinpath(juliac, "juliac.jl"), String) == "# juliac
" * line * "run(cmd)
"
    P.patched_juliac(work; bindir = bin)             # a second call replaces the copy
    # another juliac.jl (no such line, or two): the stage stops instead of running unpatched
    write(
        joinpath(juliac, "juliac.jl"),
        "run(cmd)
",
    )
    @test_throws Dev.Common.ToolError P.patched_juliac(work; bindir = bin)
    write(joinpath(juliac, "juliac.jl"), line * line)
    @test_throws Dev.Common.ToolError P.patched_juliac(work; bindir = bin)
end

@testset "the strip mode of the juliac compile command" begin
    text = "strip_args = String[]\ncmd = addenv(`x`, \"JULIA_NUM_THREADS\" => 1)\n"
    threaded = "\"JULIA_NUM_THREADS\" => get(ENV, \"BAYSOL_JULIAC_THREADS\", \"1\"))"
    @test P.patch_juliac_text(text) ==
          replace(text, "\"JULIA_NUM_THREADS\" => 1)" => threaded)
    @test occursin(
        "strip_args = String[\"--strip-metadata\"]",
        P.patch_juliac_text(text, "metadata"),
    )
    ir = P.patch_juliac_text(text, "ir")
    @test occursin("String[\"--strip-metadata\", \"--strip-ir\"]", ir)
    @test_throws Dev.Common.ToolError P.patch_juliac_text(text, "bogus")
    nostrip = replace(text, "strip_args = String[]" => "x = 1")
    @test P.patch_juliac_text(nostrip) isa String
    @test_throws Dev.Common.ToolError P.patch_juliac_text(nostrip, "ir")
    @test_throws Dev.Common.ToolError P.patch_juliac_text(text * text, "ir")
    # fixed: no variable changes what a build strips
    for v in (nothing, "none", "ir", "all")
        withenv("BAYSOL_JULIAC_STRIP" => v) do
            @test P.juliac_strip() == "metadata"
        end
    end
end

@testset "a stage line without a swap figure still parses" begin
    b = P.parse_build_log("--- stages ---\nstage x ok   1.0 s   peak RAM 5 MiB\n")
    @test b.stages[1].ram == 5 && b.stages[1].swap === nothing
end

@testset "cold caches" begin
    env = P.cold_env("/w/baysol-pkg-work")
    @test env["JULIA_DEPOT_PATH"] == joinpath("/w/baysol-pkg-work", "depot")
    @test startswith(env["BAYSOL_CACHE"], "/w/baysol-pkg-work")
    @test startswith(env["UV_CACHE_DIR"], "/w/baysol-pkg-work")
    dir = mkpath(joinpath(mktempdir(), "baysol-pkg-work"))
    @test_throws Dev.Common.ToolError P.remove_caches(dir)        # not ours yet
    mkpath(joinpath(dir, "logs"))
    for c in P.COLD_CACHES
        write(joinpath(mkpath(joinpath(dir, c)), "x"), "1")
    end
    mkpath(joinpath(dir, "pytools"))
    @test P.remove_caches(dir) == length(P.COLD_CACHES)
    @test !any(c -> ispath(joinpath(dir, c)), P.COLD_CACHES)
    @test isdir(joinpath(dir, "pytools"))                          # only the caches
    @test !P.looks_like_work(mktempdir())
end

@testset "plan" begin
    @test P.STAGES == ["pytools", "tui", "trace", "julia", "bundle"]
    @test P.WORKLOAD == unique(P.WORKLOAD)
end

@testset "the program of a bundle and the user of a smoke test" begin
    @test Platform.program("/b") ==
          (
        Platform.iswindows() ? joinpath("/b", "bin", "baysol.exe") :
        joinpath("/b", P.exe("baysol"))
    )
    withenv("JULIA_DEPOT_PATH" => "/depot-of-the-build") do
        c = P.fresh_user(`prog x`, "/h")
        @test !any(startswith("JULIA_DEPOT_PATH="), c.env)
        @test "HOME=/h" in c.env && "USERPROFILE=/h" in c.env
        @test c.exec == ["prog", "x"]
    end
end

@testset "launcher and icon of this system" begin
    name, text = P.launcher()
    @test occursin(r"baysol(\.exe\"|\s)", text) && !occursin("baysol-tui", text)
    mktempdir() do dir      # the real icons of the repository pack into this system's file
        dest =
            P.pack_icon(joinpath(dir, P.icon_file()), joinpath(Dev.Common.root(), "icons"))
        @test Platform.islinux() ? isdir(joinpath(dest, "hicolor")) : filesize(dest) > 1000
    end
    @test startswith(text, Platform.iswindows() ? "@echo off" : "#!")
end

@testset "the embedded Python entry is valid and complete" begin
    @test occursin("def main() -> int:", P.PYTOOLS_ENTRY)
    @test occursin("m.REPAIR_LIMIT = float(\"inf\")", P.PYTOOLS_ENTRY)
    # a `python3` that is only a Windows app-execution alias does not run: ask it
    python_runs = try
        success(`python3 --version`)
    catch
        false
    end
    if python_runs
        f = tempname() * ".py"
        write(f, P.PYTOOLS_ENTRY)
        @test success(
            `python3 -I -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" $f`,
        )
    end
end

@testset "the reduced trace list names real, distinct entries" begin
    @test allunique(P.TRACE_FITS)
    @test all(in(Dev.Common.ids()), P.TRACE_FITS)
    # the real runs' projects are traced too
    @test all(in(P.TRACE_FITS), P.WORKLOAD)
    @test P.TRACE_FITS == [e.id for e in P.TRACE_ENTRIES]
    @test length(P.TRACE_FITS) < length(Dev.Common.ids()) ÷ 10
    @test Meta.parse("begin\n" * P.OUTPUT_DRIVER * "\nend") isa Expr
end

@testset "mirror_entry copies an entry into a scratch tree" begin
    root = Dev.Common.root()
    for id in (first(P.TRACE_FITS), first(Dev.Common.synthetic_ids()))
        scratch = mktempdir()
        script = Dev.Fits.Fit.mirror_entry(id, scratch)
        tree =
            id in Dev.Common.synthetic_ids() ? Dev.Common.SYNTHETIC_DIR :
            Dev.Common.FIT_DIR
        @test script == joinpath(scratch, tree, id, basename(Dev.Common.script_of(id)))
        @test isfile(script)
        @test isfile(joinpath(scratch, Dev.Common.FIT_DIR, "common.jl"))
        @test ispath(joinpath(scratch, "test", "fixtures"))
        names = readdir(joinpath(scratch, tree, id))
        @test !("plots" in names)
        @test !any(n -> endswith(n, ".xlsx") || endswith(n, ".LOG"), names)
        # everything else of the source folder is there
        kept = filter(
            n -> n != "plots" && !endswith(n, ".xlsx") && !endswith(n, ".LOG"),
            readdir(joinpath(root, tree, id)),
        )
        @test sort(names) == sort(kept)
    end
end

@testset "sea_config: every asset goes into the executable" begin
    assets = joinpath(Dev.Common.root(), "tui", "assets")
    config = JSON3.read(P.sea_config(assets), Dict{String,Any})     # valid JSON
    @test config["main"] == "baysol-tui.mjs"
    keys_ = sort!(collect(keys(config["assets"])))
    # keyed by the path below assets/ with `/`, the way `readAssetText` asks
    @test "data/default_settings.json" in keys_
    @test "logo/logo-large.txt" in keys_
    @test all(k -> isfile(config["assets"][k]), keys_)
    n = sum(length(names) for (_, _, names) in walkdir(assets))
    @test length(keys_) == n
end

@testset "native_assets: the files of the system being built on" begin
    mktempdir() do dir
        mk(parts...) = (p = joinpath(dir, parts...); mkpath(dirname(p)); write(p, "x"); p)
        mk("@resvg", "resvg-js-linux-arm64-gnu", "resvgjs.linux-arm64-gnu.node")
        mk("pdf-raster-linux-arm64-gnu", "pdf-raster.linux-arm64-gnu.node")
        mk("pdf-raster-linux-arm64-gnu", "libpdfium.so")
        mk("7zip-bin", "linux", "arm64", "7za")
        got = P.native_assets(dir; os = "linux", arch = "arm64")
        @test sort!(collect(keys(got))) ==
              ["native/7za", "native/pdf-raster.node", "native/pdfium", "native/resvg.node"]
        @test all(isfile, values(got))
        # another system has other files, and a missing one is named
        err = try
            P.native_assets(dir; os = "win", arch = "x64")
        catch e
            sprint(showerror, e)
        end
        @test occursin("resvg-js-win32-x64-msvc", err)
        mk("@resvg", "resvg-js-darwin-arm64", "resvgjs.darwin-arm64.node")
        mk("pdf-raster-darwin-arm64", "pdf-raster.darwin-arm64.node")
        mk("pdf-raster-darwin-arm64", "libpdfium.dylib")
        mk("7zip-bin", "mac", "arm64", "7za")
        mac = P.native_assets(dir; os = "darwin", arch = "arm64")
        @test endswith(mac["native/pdfium"], "libpdfium.dylib")
    end
end

@testset "jll_search_env: bare names resolve while the build runs" begin
    mktempdir() do d
        src = joinpath(d, "hash", "lib")
        mkpath(src)
        write(joinpath(src, "libearcut.so"), "e")
        libs = [("EarCut_jll", "u", "libearcut_path", joinpath(src, "libearcut.so"))]
        var, value = P.jll_search_env(joinpath(d, "jll-lib"), libs)
        @test var in ("LD_LIBRARY_PATH", "DYLD_FALLBACK_LIBRARY_PATH", "PATH")
        @test startswith(value, joinpath(d, "jll-lib"))
        @test read(joinpath(d, "jll-lib", "libearcut.so"), String) == "e"
    end
end

@testset "icon: the hand-made sizes are packed as they are" begin
    mktempdir() do dir
        be(n) = collect(reinterpret(UInt8, [hton(UInt32(n))]))
        png(px) = vcat(UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], be(13),
            codeunits("IHDR"), be(px), be(px), zeros(UInt8, 5))
        for (name, px) in ("icon_16x16.png" => 16, "icon_16x16@2x.png" => 32,
            "icon_22x22.png" => 22, "icon_32x32.png" => 32, "icon_256x256.png" => 256,
            "icon_512x512@2x.png" => 1024, "notes.txt" => 0)
            write(joinpath(dir, name), px == 0 ? UInt8[1] : png(px))
        end
        sizes = P.icon_sizes(dir)
        @test first.(sizes) == [16, 22, 32, 256, 1024]           # @2x only where no plain
        @test endswith(last(sizes[3]), "icon_32x32.png")
        # Linux: the PNGs go into the folder as they are, one hicolor folder per size
        dest = P.pack_icon(joinpath(dir, "icons"), dir; system = :linux)
        @test sort(readdir(joinpath(dest, "hicolor"))) ==
              sort(["16x16", "22x22", "32x32", "256x256", "512x512@2"])
        @test read(joinpath(dest, "hicolor", "32x32", "baysol.png")) ==
              read(joinpath(dir, "icon_32x32.png"))
        @test P.hicolor_folder(1024) == "512x512@2" && P.hicolor_folder(48) == "48x48"
        ico = P.ico_bytes(sizes)
        # 4 entries: 1024 is left out
        @test ico[1:6] == UInt8[0, 0, 1, 0, 4, 0]
        @test ico[6+16*3+1] == 0                            # the 256 entry's side byte
        write(joinpath(dir, "icon_64x64.png"), png(32))           # name and header disagree
        @test_throws ErrorException P.icon_sizes(dir)
        @test isempty(P.icon_sizes(joinpath(dir, "nowhere")))
    end
end

@testset "icon: macOS ships the hand-made icns verbatim, the others are built" begin
    mktempdir() do dir
        be(n) = collect(reinterpret(UInt8, [hton(UInt32(n))]))
        png(px) = vcat(UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], be(13),
            codeunits("IHDR"), be(px), be(px), zeros(UInt8, 5))
        for (name, px) in ("icon_16x16.png" => 16, "icon_22x22.png" => 22,
            "icon_256x256.png" => 256)
            write(joinpath(dir, name), png(px))
        end
        icns(entries) = (
            body = reduce(vcat,
                [vcat(codeunits(t), be(8 + length(d)), d) for (t, d) in entries];
                init = UInt8[]);
            vcat(codeunits("icns"), be(8 + length(body)), body)
        )
        # no hand-made icns: macOS is an error, never the PNG-built file
        @test_throws ErrorException P.icon_bytes(:macos, dir)
        @test_throws ErrorException P.pack_icon(joinpath(dir, "x"), dir; system = :macos)
        @test !isfile(joinpath(dir, "x"))
        @test !P._icon_ready(:macos, dir) && P._icon_ready(:linux, dir)
        # an unusual but valid file (TOC, ARGB, mask and PNG entries) is copied as it is
        mac = icns([
            "TOC " => zeros(UInt8, 8),
            "ic04" => vcat(codeunits("ARGB"), zeros(UInt8, 9)),
            "s8mk" => zeros(UInt8, 5), "ic11" => png(32), "ic10" => png(1024),
        ])
        write(joinpath(dir, "icon.icns"), mac)
        @test P.icon_bytes(:macos, dir) == mac
        dest = P.pack_icon(joinpath(dir, "baysol.icns"), dir; system = :macos)
        @test read(dest) == mac && P._icon_ready(:macos, dir)
        # broken files: bad header, wrong length field, truncated entry, no entry
        for bad in (vcat(codeunits("junk"), mac[5:end]),
            vcat(mac[1:4], be(length(mac) + 1), mac[9:end]),
            mac[1:(end-3)],
            icns([]))
            write(joinpath(dir, "icon.icns"), bad)
            @test_throws ErrorException P.icon_bytes(:macos, dir)
            @test !P._icon_ready(:macos, dir)
        end
        write(joinpath(dir, "icon.icns"), mac)
        # Windows and Linux ignore it and use the PNG sizes (Linux has no single file)
        sizes = P.icon_sizes(dir)
        @test P.icon_bytes(:windows, dir) == P.ico_bytes(sizes)
        @test_throws ErrorException P.icon_bytes(:linux, dir)
        @test_throws ErrorException P.icon_bytes(:plan9, dir)
    end
end

@testset "runtime_files: one real file per library, no symlinks" begin
    mktempdir() do dir
        write(joinpath(dir, "libjulia.so.1.12.7"), "j")
        symlink("libjulia.so.1.12.7", joinpath(dir, "libjulia.so.1.12"))
        symlink("libjulia.so.1.12.7", joinpath(dir, "libjulia.so"))
        write(joinpath(dir, "libblastrampoline.so.5"), "b")
        symlink("libblastrampoline.so.5", joinpath(dir, "libblastrampoline.so.5.15.0"))
        symlink("libblastrampoline.so.5", joinpath(dir, "libblastrampoline.so"))
        write(joinpath(dir, "libgcc_s.so"), "linker script")   # left out: link time only
        write(joinpath(dir, "sys.so"), "system image")        # left out: never loaded
        write(joinpath(dir, "README"), "not a library")
        for n in ("libccalltest.so", "libccalltest.so.debug", "libllvmcalltest.so")
            write(joinpath(dir, n), "test library")      # the app never loads these
        end
        files = P.runtime_files(dir)
        @test first.(files) == ["libblastrampoline.so.5", "libjulia.so.1.12"]
        out = joinpath(dir, "out")
        for (n, from) in files
            mkpath(out)
            cp(from, joinpath(out, n); follow_symlinks = true)
        end
        @test read(joinpath(out, "libjulia.so.1.12"), String) == "j"
        @test !any(islink, readdir(out; join = true))
    end
end

@testset "copy_runtime: libjulia beside, the rest nested, bare names real" begin
    mktempdir() do d
        P.copy_runtime(d)
        nested = joinpath(d, "julia")
        all = [joinpath(r, f) for (r, _, fs) in walkdir(d) for f in fs]
        @test !any(islink, all)
        @test isfile(joinpath(d, "libjulia.so.1.12")) || !Platform.islinux()
        if Platform.islinux()
            @test isfile(joinpath(nested, "libjulia-internal.so.1.12"))
            @test isfile(joinpath(nested, "libopenlibm.so"))
            @test isfile(joinpath(nested, "libopenblas64_.so"))
            @test !isfile(joinpath(nested, "libopenblas64_.so.0"))
            @test isfile(joinpath(nested, "libpcre2-8.so"))
        end
    end
end

@testset "baked_artifacts: the hashes inside a binary, across chunk borders" begin
    h1, h2 = "a"^40, "0123456789abcdef0123456789abcdef01234567"
    h3 = "b"^40
    mktempdir() do d
        f = joinpath(d, "exe")
        write(
            f,
            vcat(rand(UInt8, 100), Vector{UInt8}("/home/u/.julia/artifacts/$h1/lib/x.so"),
                zeros(UInt8, 50), Vector{UInt8}("/artifacts/$h2"),
                Vector{UInt8}("/artifacts/short"),
                Vector{UInt8}("C:\\u\\.julia\\artifacts\\$h3\\bin"),    # a Windows exe
                Vector{UInt8}("\\artifacts\\short")),
        )
        @test P.baked_artifacts(f) == sort([h1, h2, h3])
    end
end

@testset "jll preferences: the library of each JLL by its bare name" begin
    libs = [
        (
            "A_jll",
            "11111111-1111-1111-1111-111111111111",
            "libA_path",
            "/d/artifacts/h/lib/libA.so",
        ),
        (
            "A_jll",
            "11111111-1111-1111-1111-111111111111",
            "libB_path",
            "/d/artifacts/h/lib/libB.so",
        )]
    mktempdir() do d
        lp = P.write_jll_preferences(d, libs)
        @test occursin(d, lp) && endswith(lp, "@stdlib")
        prefs = TOML.parsefile(joinpath(d, "LocalPreferences.toml"))
        @test prefs["A_jll"] == Dict("libA_path" => "libA.so", "libB_path" => "libB.so")
        @test TOML.parsefile(joinpath(d, "Project.toml"))["extras"]["A_jll"] ==
              "11111111-1111-1111-1111-111111111111"
        exe = joinpath(d, "exe")
        write(exe, "xx/artifacts/" * "b"^40 * "/lib/libA.so")
        lib = joinpath(d, "libA.so")
        write(lib, "so")
        out = joinpath(d, "out")
        @test P.install_jll_libraries(exe, [("A_jll", "u", "k", lib)], out) == ["b"^40]
        @test isfile(joinpath(P.runtime_layout(out).private, "libA.so"))
        @test isdir(joinpath(out, "share", "julia", "artifacts", "b"^40))
    end
end

@testset "pkg: the runtime layout per system" begin
    @test P.runtime_layout("/o", :linux) ==
          (; libjulia = joinpath("/o", "julia"), private = joinpath("/o", "julia", "julia"))
    @test P.runtime_layout("/o", :macos) == P.runtime_layout("/o", :linux)
    # Windows: every DLL beside the exe, in bin (no RUNPATH, `juliac --relative-rpath` is
    # refused; Julia looks for the artifact folders in ../share of the folder of libjulia)
    bin = joinpath("/o", "bin")
    @test P.runtime_layout("/o", :windows) == (; libjulia = bin, private = bin)
    @test P.juliac_flags(:windows) == String[]
    @test P.juliac_flags(:linux) == ["--relative-rpath"]
    @test P.juliac_flags(:macos) == ["--relative-rpath"]
    @test P.juliac_flags() == P.juliac_flags(Platform.os())
    # the bare names carry the extension of this system
    @test all(endswith("." * Base.BinaryPlatforms.platform_dlext()), P.BARE_RUNTIME_NAMES)
    @test "libopenblas64_." * Base.BinaryPlatforms.platform_dlext() in P.BARE_RUNTIME_NAMES
end

@testset "pkg: what a Windows runtime folder ships and prunes" begin
    # the DLLs of Julia's `bin` (1.12, Windows): the test libraries, libgit2, libdSFMT and
    # libgmpxx go; libuv-2.dll and every mingw runtime DLL the others import stay
    mktempdir() do dir
        keep = ["libjulia.dll", "libjulia-internal.dll", "libjulia-codegen.dll",
            "libLLVM-18jl.dll", "libopenblas64_.dll", "libopenlibm.dll",
            "libgcc_s_seh-1.dll",
            "libgfortran-5.dll", "libquadmath-0.dll", "libstdc++-6.dll",
            "libwinpthread-1.dll", "libgmp-10.dll", "libmpfr-6.dll", "libpcre2-8-0.dll",
            "libuv-2.dll", "libatomic-1.dll", "libssp-0.dll", "libz.dll"]
        skip = ["libccalltest.dll", "libccalllazyfoo.dll", "libccalllazybar.dll",
            "libllvmcalltest.dll", "libgit2.dll", "libdSFMT.dll", "libgmpxx.dll"]
        for n in vcat(keep, skip, ["julia.exe", "README.txt"])
            write(joinpath(dir, n), "x")
        end
        @test first.(P.runtime_files(dir)) == sort(keep)
        out = mkpath(joinpath(dir, "out"))
        bin = mkpath(P.runtime_layout(out, :windows).libjulia)
        for (name, from) in P.runtime_files(dir)
            cp(from, joinpath(bin, name))
        end
        @test sort(readdir(bin)) == sort(keep)
    end
end

@testset "pkg: Windows and Python details of the stages" begin
    # numpy without its OpenBLAS: Linux only
    mktempdir() do venv
        site = joinpath(venv, "lib", "python$(P.PY_VERSION)", "site-packages")
        mkpath(joinpath(site, "numpy"))
        mkpath(joinpath(site, "numpy.libs"))
        cmd(; kw...) = P.numpy_noblas_command("py", venv; kw...)
        c = string(cmd(os = :linux))
        @test occursin("--no-binary", c) && occursin("-Dblas=none", c)
        @test occursin("-Dlapack=none", c) && occursin("--reinstall-package", c)
        @test cmd(os = :macos) === nothing
        @test cmd(os = :windows) === nothing
        rm(joinpath(site, "numpy.libs"))     # already the source build: nothing to do
        @test cmd(os = :linux) === nothing
    end
    @test "patchelf" in P.py_packages(:linux)
    @test !("patchelf" in P.py_packages(:windows)) && !("patchelf" in P.py_packages(:macos))
    @test all(p -> p in P.py_packages(:linux), P.py_packages(:windows))
    @test "nuitka==4.3.5" in P.py_packages(:windows)
    # a C compiler is a Linux and macOS requirement: juliac downloads MinGW-w64 on Windows
    @test !("gcc" in P.preflight_programs(:windows))
    @test "gcc" in P.preflight_programs(:linux) && "gcc" in P.preflight_programs(:macos)
    mktempdir() do d
        bin = mkpath(joinpath(d, ".bin"))
        write(joinpath(bin, "esbuild"), "#!/bin/sh")
        @test P.node_tool("esbuild"; modules = d) == joinpath(bin, "esbuild")
        write(joinpath(bin, "esbuild.cmd"), "@echo off")       # npm writes it on Windows
        @test P.node_tool("esbuild"; modules = d) == joinpath(bin, "esbuild.cmd")
        @test P.node_tool("postject"; modules = d) == joinpath(bin, "postject")
    end
    nd = joinpath("x", "node-v26-win-x64")
    @test P.node_program(nd) ==
          (Platform.iswindows() ? joinpath(nd, "node.exe") : joinpath(nd, "bin", "node"))
    @test P.unpack_command("a.tar.xz", "d") == `tar -xf a.tar.xz -C d`
    zipcmd = P.unpack_command("a.zip", "d")
    @test zipcmd === nothing || any(==("-od"), zipcmd.exec)
    # a trailing separator of the work folder is no reason to refuse it
    mktempdir() do d
        work = mkpath(joinpath(d, "baysol-pkg-work"))
        mkpath(joinpath(work, "logs"))
        @test P.looks_like_work(work)
        @test P.looks_like_work(work * "/")
        Platform.iswindows() ? @test(P.looks_like_work(work * "\\")) :
        skipped("a work folder with a trailing backslash",
            "a backslash separates folders on Windows only")
    end
end

@testset "pkg: a refused strip is reported, not fatal" begin
    files = ["/b/a.dll", "/b/bad.dll", "/b/c.dll"]
    lines = P.strip_windows("s", files, String[])
    ran = Vector{String}[]
    runner(l) = (push!(ran, l); !("/b/bad.dll" in l))
    @test P.run_strip(lines, files; runner) == ["/b/bad.dll"]
    @test ran[1] == lines[1]
    @test ran[2:end] == [
        ["s", "--strip-all", "/b/a.dll"], ["s", "--strip-all", "/b/bad.dll"],
        ["s", "--strip-all", "/b/c.dll"],
    ]
    @test P.run_strip(lines, files; runner = _ -> true) == String[]
end

@testset "pkg: libraries and frozen files the app never loads" begin
    for n in ("libgit2.so.1.9", "libuv.so.2", "libdSFMT.so", "libgmpxx.so.4", "sys.so")
        @test occursin(P.RUNTIME_SKIP, n)
    end
    for n in ("libgmp.so.10", "libjulia.so.1.12", "libopenblas64_.so")
        @test !occursin(P.RUNTIME_SKIP, n)
    end
    mktempdir() do dir
        mkpath(joinpath(dir, "numpy", "random"))
        mkpath(joinpath(dir, "numpy", "_core"))
        write(joinpath(dir, "numpy", "random", "mtrand.so"), "12345")
        write(joinpath(dir, "numpy", "random", "note.txt"), "x")
        write(joinpath(dir, "numpy", "_core", "_multiarray_umath.so"), "y")
        write(joinpath(dir, "numpy", "_core", "_multiarray_tests.so"), "abc")
        write(joinpath(dir, "libscipy_openblas64_-1b7162d6.so"), "z")
        @test P.prune_pytools(dir) == 8
        @test !isfile(joinpath(dir, "numpy", "_core", "_multiarray_tests.so"))
        @test !isfile(joinpath(dir, "numpy", "random", "mtrand.so"))
        @test isfile(joinpath(dir, "numpy", "random", "note.txt"))
        @test isfile(joinpath(dir, "numpy", "_core", "_multiarray_umath.so"))
        @test isfile(joinpath(dir, "libscipy_openblas64_-1b7162d6.so"))
    end
end

@testset "pkg: the app is built for the generic CPU" begin
    @test P.CPU_TARGET == "generic"
end

@testset "pkg: strip command lines per platform" begin
    libs = ["/b/a.so", "/b/c.so.1"]
    exes = ["/b/baysol"]
    @test P.strip_linux("strip", libs, exes) == [
        ["strip", "--strip-all", "/b/a.so", "/b/c.so.1"],
        ["strip", "--strip-all", "/b/baysol"],
    ]
    @test P.strip_macos("strip", ["/b/a.dylib"], exes) ==
          [["strip", "-x", "/b/a.dylib"], ["strip", "-S", "-x", "/b/baysol"]]
    @test P.strip_windows("strip", ["/b/a.dll"], exes) ==
          [["strip", "--strip-all", "/b/a.dll"], ["strip", "--strip-all", "/b/baysol"]]
    @test P.strip_command_lines(:windows, "s", libs, exes) ==
          P.strip_windows("s", libs, exes)
    @test P.STRIP_TOOL == "llvm-strip"
    @test_throws P.ToolError P.strip_command_lines(:plan9, "strip", libs, exes)
    @test P.strip_command_lines(:linux, "s", libs, exes) == P.strip_linux("s", libs, exes)
    @test P.strip_command_lines(:macos, "s", libs, exes) == P.strip_macos("s", libs, exes)
    many = ["/b/l$i.so" for i in 1:(2*P.STRIP_CHUNK+1)]
    lines = P.strip_linux("strip", many, String[])
    @test length(lines) == 3
    @test all(l -> length(l) <= P.STRIP_CHUNK + 2, lines)
    @test reduce(vcat, [l[3:end] for l in lines]) == many
    @test P.strip_linux("strip", String[], String[]) == []
end

@testset "pkg: strip targets and the bundle step" begin
    mktempdir() do dir
        elf = UInt8[0x7f, 0x45, 0x4c, 0x46, 1, 2, 3]
        write(joinpath(dir, "libx.so"), elf)
        write(joinpath(dir, "libx.so.1.2"), elf)
        write(joinpath(dir, "libLLVM.so.18.1jl"), elf)    # Julia's LLVM: a non-numeric tail
        write(joinpath(dir, "libscript.so"), "GROUP ( libgcc_s.so.1 )")
        write(joinpath(dir, "readme.txt"), elf)
        write(joinpath(dir, "baysol"), elf)
        write(joinpath(dir, "baysol-tui"), elf)
        try
            symlink("libx.so", joinpath(dir, "liblink.so"))
        catch e
            Platform.iswindows() || rethrow()
            skipped("the symbolic link among the strip targets",
                "creating a link needs a Windows privilege: $(sprint(showerror, e))")
        end
        libs, exes = P.strip_targets(dir, [joinpath(dir, "baysol"), joinpath(dir, "nope")])
        @test basename.(libs) == ["libLLVM.so.18.1jl", "libx.so", "libx.so.1.2"]
        @test basename.(exes) == ["baysol"]
        @test P.tree_bytes(dir) > 0

        empty!(P.REPORT)
        P.REAL_OUT[] = devnull
        before = read(joinpath(dir, "libx.so"))
        # a system without a command: reported, not a failure
        empty!(P.REPORT)
        @test !P.strip_bundle(dir, [joinpath(dir, "baysol")]; os = :plan9, tool = "x")
        @test any(l -> occursin("left unstripped", l) && occursin("plan9", l), P.REPORT)
        @test read(joinpath(dir, "libx.so")) == before
    end
end

@testset "reference fits of the trace projects" begin
    mktempdir() do dir
        @test P.unpack_references(dir) == 0       # no archive: nothing to unpack
        sz = P.find_7z()
        sz === nothing && error("install 7z: run `bysl deps`")
        begin
            stage = mkpath(joinpath(dir, "stage"))
            write(joinpath(stage, "CRYSOL_fit1.tsv"), "0.1\t1.0\t0.1\n")
            archive = joinpath(dir, "reference-fit.7z")
            run(
                pipeline(`$sz a $archive $(joinpath(stage, "CRYSOL_fit1.tsv"))`;
                    stdout = devnull),
            )
            @test P.unpack_references(dir) == 1
            @test isfile(joinpath(dir, "reference-fit", "CRYSOL_fit1.tsv"))
            @test P.unpack_references(dir) == 0   # the folder is there: left alone
        end
    end
    mktempdir() do logs
        old = P.LOG_DIR[]
        P.LOG_DIR[] = logs
        try
            write(joinpath(logs, "run-a.log"), "fine\n")
            @test P.check_no_skipped_reference("run a") === nothing
            write(joinpath(logs, "run-b.log"), "model x: the reference fit was skipped\n")
            @test_throws Dev.Common.ToolError P.check_no_skipped_reference("run b")
        finally
            P.LOG_DIR[] = old
        end
    end
end

@testset "build log reader: stages, peaks and the short view" begin
    text = join(
        [
            "datetime        \t2026-11-24 23:06:42 -0500",
            "version \tv0.5.1 pẽnegda",
            "revision        \tf0f169c4-dirty",
            "julia   \t1.12.7",
            "node    \t26.13.1",
            "python  \t3.12",
            "system  \tlinux-arm64, Fedora Linux Asahi Remix 45",
            "",
            "--- stages ---",
            "pytools skipped (done before)",
            "stage julia ok      2020.3 s   peak RAM 11961 MiB, swap 16019 MiB",
            "  juliac              ok     1500.0 s   peak RAM 11000 MiB, swap 15000 MiB",
            "stage bundle FAIL      13.2 s   peak RAM 1403 MiB, swap 0 MiB",
            "  pytools: 4.0 MiB of unused numpy files left out",
            "total      33.7 min",
            "",
            "--- step: stage julia ---",
            "datetime\tnot a row of the head",
            "",
            "--- machine ---",
            "cpu     \tBlizzard-M2",
            "threads \t8",
            "ram     \t15624 MiB",
            "swap    \t49147 MiB",
        ],
        "\n",
    )
    b = P.parse_build_log(text)
    @test b.rows["version"] == "v0.5.1 pẽnegda"
    @test b.rows["datetime"] == "2026-11-24 23:06:42 -0500"    # not the step's row
    @test b.rows["cpu"] == "Blizzard-M2"
    @test [(s.name, s.top, s.ok) for s in b.stages] ==
          [("stage julia", true, true), ("juliac", false, true),
        ("stage bundle", true, false)]
    @test b.stages[1].seconds == 2020.3
    @test (b.stages[1].ram, b.stages[1].swap) == (11961, 16019)
    @test b.skipped == ["pytools"]
    @test b.total == 33.7
    short = P.format_build_log(b)
    @test any(l -> occursin("total", l) && occursin("33.7 min", l), short)
    @test any(l -> occursin("julia", l) && occursin("11.7 GiB", l), short)
    @test any(l -> occursin("bundle FAIL", l), short)
    @test !any(l -> occursin("juliac", l), short)
    @test any(l -> occursin("juliac", l), P.format_build_log(b; steps = true))
    @test any(l -> occursin("Blizzard-M2", l) && occursin("RAM 15.3 GiB", l), short)
    summary = P.format_build_summary(["a.LOG" => b])
    @test occursin("11.7 GiB", summary[2]) && occursin("15.6 GiB", summary[2])
    @test endswith(summary[2], "FAIL")
    # the reader copes with a log that has no stage table
    @test P.parse_build_log("").total === nothing
    @test P.duration_text(59.6) == "60 s" && P.duration_text(180) == "3.0 min"
    @test P.size_text(nothing) == "-" && P.size_text(512) == "512 MiB"
    mktempdir() do dir
        write(joinpath(dir, "baysol-0.5.1-linux-arm64.LOG"), text)
        write(joinpath(dir, "baysol-0.5.1-windows-x64.LOG"), text)
        write(joinpath(dir, "notes.txt"), "")
        @test length(P.build_log_files(dir, String[])) == 2
        @test basename.(P.build_log_files(dir, ["WINDOWS"])) ==
              ["baysol-0.5.1-windows-x64.LOG"]
        @test isempty(P.build_log_files(joinpath(dir, "none"), String[]))
    end
    # one folder per release: `v<version>-<release name>/`, found whatever its name
    mktempdir() do dir
        for (folder, name) in ("v0.5.1-pẽnegda" => "baysol-0.5.1-linux-arm64.LOG",
            "v0.5.2-yãoonda" => "baysol-0.5.2-windows-x64.LOG")
            mkpath(joinpath(dir, folder))
            write(joinpath(dir, folder, name), text)
        end
        write(joinpath(dir, "FINDINGS.md"), "")
        @test basename.(P.all_build_logs(dir)) ==
              ["baysol-0.5.1-linux-arm64.LOG", "baysol-0.5.2-windows-x64.LOG"]
        @test basename.(P.build_log_files(dir, ["windows"])) ==
              ["baysol-0.5.2-windows-x64.LOG"]
        @test length(P.earlier_peaks(dir)) >= 0
    end
    # the release folder of this checkout: version, a hyphen, the release name
    @test occursin(r"^v\d+\.\d+\.\d+-.+", P.build_log_folder())
end

@testset "macOS: the Mach-O files of a bundle and their signatures" begin
    mktempdir() do dir
        mkpath(joinpath(dir, "lib"))
        macho = [0xcf, 0xfa, 0xed, 0xfe, 0x00]
        for f in ("baysol", joinpath("lib", "b.dylib"), joinpath("lib", "a.so"))
            write(joinpath(dir, f), macho)
        end
        write(joinpath(dir, "note.txt"), "text")
        write(joinpath(dir, "empty.so"), "")
        # the libraries before the executable, nothing else
        files = P.macho_files(dir)
        @test relpath.(files, dir) ==
              [joinpath("lib", "a.so"), joinpath("lib", "b.dylib"), "baysol"]
        ran = Vector{String}[]
        P.sign_macos(files; runner = c -> (push!(ran, collect(c.exec)); true))
        @test length(ran) == 6
        @test ran[1] == ["codesign", "--force", "--sign", "-", files[1]]
        @test ran[2] == ["codesign", "--verify", "--strict", files[1]]
        # a refused signature stops the build
        @test_throws Exception P.sign_macos(files; runner = _ -> false)
    end
end

@testset "macOS: the names the runtime libraries are shipped under" begin
    names(file, bare, id) = P.macos_names(file, bare; id)
    @test names("libz.1.3.1.dylib", nothing, "@rpath/libz.1.dylib") == ["libz.1.dylib"]
    @test names("libopenlibm.4.0.dylib", "libopenlibm.dylib",
        "@rpath/libopenlibm.4.dylib") == ["libopenlibm.4.dylib", "libopenlibm.dylib"]
    v = "$(VERSION.major).$(VERSION.minor)"
    # one name only: two copies would be two runtimes
    @test names("libjulia-internal.$v.7.dylib", nothing,
        "@rpath/libjulia-internal.dylib") == ["libjulia-internal.$v.dylib"]
    @test names("/x/libfoo.dylib", nothing, nothing) == ["libfoo.dylib"]
    ran = Vector{String}[]
    P.relink_macos(["/b/libjulia-codegen.$v.dylib", "/b/baysol"];
        runner = c -> (push!(ran, collect(c.exec)); true))
    @test "@rpath/libjulia-internal.$v.dylib" in ran[2] && !("-id" in ran[2])
    @test "-id" in ran[1] && ran[1][end] == "/b/libjulia-codegen.$v.dylib"
    @test_throws Exception P.relink_macos(["/b/x"]; runner = _ -> false)
end

@testset "trace fits: resume reruns a fit with no marker or no workbook" begin
    mktempdir() do d
        fits, results = mkpath(joinpath(d, "fits")), mkpath(joinpath(d, "results"))
        @test P.fit_pending(fits, results, "A")             # no marker
        write(joinpath(fits, "A.done"), "")
        @test P.fit_pending(fits, results, "A")             # marker, no workbook
        mkpath(joinpath(results, "test", "fitting_tests", "A"))
        write(joinpath(results, "test", "fitting_tests", "A", "res.xlsx"), "")
        @test !P.fit_pending(fits, results, "A")            # both: done
        @test P.fit_pending(fits, results, "B")
    end
end

@testset "trace fits: a failed fit fails the stage unless it is allowed" begin
    allowed = P.TRACE_MAY_FAIL
    @test P.trace_failures(String[]) == (String[], String[])
    @test P.trace_failures(["SASDX52", "SASDAP8"]; tolerated = allowed) ==
          (String[], ["SASDX52", "SASDAP8"])
    @test P.trace_failures(["SASDJ66", "SASDX52"]; tolerated = allowed) ==
          (["SASDJ66"], ["SASDX52"])
    # a workload fit and a synthetic fit are never allowed, even when listed
    @test P.trace_failures(["SASDMJ9"]; tolerated = ["SASDMJ9"]) == (["SASDMJ9"], String[])
    @test P.trace_failures(["SYN-1"]; tolerated = allowed) == (["SYN-1"], String[])
    # macOS tolerates nothing (no seed may fail there); every other system the list
    @test P.trace_tolerated() == (Sys.isapple() ? String[] : allowed)
    @test P.trace_failures(["SASDX52"]) ==
          (Sys.isapple() ? (["SASDX52"], String[]) : (String[], ["SASDX52"]))
    # a fit that ended with a saturated c1 is a warning on every system, not a workload fit
    @test P.trace_failures(["SASDJ66"]; tolerated = String[], saturated = ["SASDJ66"]) ==
          (String[], ["SASDJ66"])
    @test P.trace_failures(["SASDMJ9"]; tolerated = String[], saturated = ["SASDMJ9"]) ==
          (["SASDMJ9"], String[])
    mktempdir() do d
        log = joinpath(d, "fit.log")
        @test P.c1_saturated(log) === nothing
        write(
            log,
            "ERROR: C1SaturatedError: the excluded-volume correction c1 is " *
            "saturated at the upper sampling bound (c1 = 1.212, range 0.8 to 1.3)",
        )
        @test P.c1_saturated(log) == "1.212"
        write(log, "NotConvergedError: the run did not converge")
        @test P.c1_saturated(log) === nothing
    end
    # the allowlist names real, non-workload entries
    @test all(id -> id in P.TRACE_FITS && !(id in P.WORKLOAD), P.TRACE_MAY_FAIL)
end

@testset "logical cores, macOS deployment target, MiB rows" begin
    @test P.logical_cores(; os = :macos, sysctl = () -> "8\n") == 8
    @test P.logical_cores(; os = :macos, sysctl = () -> "x") == Sys.CPU_THREADS
    @test P.logical_cores(; os = :macos, sysctl = () -> error("no")) == Sys.CPU_THREADS
    @test P.logical_cores(; os = :linux, sysctl = () -> "8") == Sys.CPU_THREADS
    withenv("MACOSX_DEPLOYMENT_TARGET" => nothing) do
        @test P.macos_deployment_target(:macos) == "14.0"
        @test P.macos_deployment_target(:linux) === nothing
    end
    withenv("MACOSX_DEPLOYMENT_TARGET" => "15.2") do
        @test P.macos_deployment_target(:macos) == "15.2"
    end
    macos = Platform.ismacos()
    @test haskey(P.cold_env("/w"), "MACOSX_DEPLOYMENT_TARGET") == macos
end

@testset "smoke test of the built program" begin
    julia = joinpath(Sys.BINDIR, Base.julia_exename())
    ok, text = P.smoke_run(`$julia --startup-file=no -e "println(\"v1.2 hello\")"`)
    @test ok && occursin("v1.2", text)
    ok, text = P.smoke_run(`$julia --startup-file=no -e "exit(1)"`)
    @test !ok
    ok, text = P.smoke_run(Cmd(["/nonexistent/baysol-xyz"]))
    @test !ok && occursin("cannot start", text)
    t = @elapsed (r = P.smoke_run(`$julia --startup-file=no -e "sleep(8)"`; timeout = 0.3))
    @test !r[1] && t < 6 && occursin("no answer", r[2])
    mktempdir() do d
        @test_throws Dev.Common.ToolError P.smoke_test(d)       # no program there
    end
end

@testset "smoke of baysol-tui --help" begin
    help = "BAYSOL v0.5.1 name: Bayesian CRYSOL, terminal interface

Usage:
    baysol-tui
"
    @test P.tui_help_ok(help)
    @test !P.tui_help_ok("")
    @test !P.tui_help_ok("Usage: only")
    @test !P.tui_help_ok("BAYSOL v0.5.1 and no heading")
    @test !P.tui_help_ok("error: the blob is missing")
    mktempdir() do d
        @test_throws Dev.Common.ToolError P.smoke_tui(d)        # no interface there
        write(joinpath(d, Dev.PkgTool.exe("baysol-tui")), "x")
        # the program is run by a stand-in: nothing is spawned here
        asked = Ref("")
        say(text, ok = true) =
            (cmd; timeout) -> (asked[] = join(cmd.exec, " "); (ok, text, 0))
        @test P.smoke_tui(d; run = say(help))
        @test endswith(asked[], "--help")
        for (text, ok) in ((help, false), ("", true), ("error: no blob", true))
            err = try
                P.smoke_tui(d; run = say(text, ok))
                nothing
            catch e
                e
            end
            @test err isa Dev.Common.ToolError &&
                  occursin("baysol-tui does not start", err.message)
        end
    end
end

@testset "the macOS disk image commands" begin
    c = string(P.dmg_create_command("/o/a.dmg", "/w/bundle"))
    @test occursin("hdiutil create", c) && occursin("-format ULMO", c) &&
          occursin("-srcfolder /w/bundle", c) && occursin("-ov /o/a.dmg", c)
    a = string(P.dmg_attach_command("/o/a.dmg", "/m"))
    @test occursin("hdiutil attach -readonly -nobrowse -mountpoint /m", a)
    @test !occursin("-force", string(P.dmg_detach_command("/m")))
    @test occursin("-force", string(P.dmg_detach_command("/m"; force = true)))
    # make_archive on macOS runs hdiutil and needs the image to exist
    mktempdir() do d
        asked = String[]
        archive = joinpath(d, "a.dmg")
        ok(cmd) = (push!(asked, string(cmd)); write(archive, "x"); true)
        mkpath(joinpath(d, "bundle"))
        P.make_archive(d, archive; os = :macos, run = ok)
        @test length(asked) == 1 && startswith(asked[1], "`hdiutil create")
        # the image carries the installer: compressed copy, the three executables, setup
        inst = joinpath(d, "bundle", P.MACOS_INSTALLER_NAME)
        @test isfile(inst) && Sys.isexecutable(inst)
        text = read(inst, String)
        @test startswith(text, "#!/bin/zsh") && occursin("applesauce compress", text) &&
              occursin("ditto --hfsCompression", text)
        @test all(
            occursin(n, text) for
            n in ("baysol-tui", "lib/pytools/baysol-pytools", "BAYSOL.command")
        )
        rm(archive)
        @test_throws Dev.Common.ToolError P.make_archive(
            d, archive; os = :macos, run = _ -> true,
        )
        @test_throws Dev.Common.ToolError P.make_archive(
            d, archive; os = :macos, run = _ -> false,
        )
    end
    # unpack_shipped on macOS: mount, copy the folder out, unmount (also after a failure)
    mktempdir() do d
        work = mkpath(joinpath(d, "work"))
        log = String[]
        copy_ok(cmd) = begin
            s = string(cmd)
            push!(log, s)
            if startswith(s, "`ditto")
                out = joinpath(work, "shipped", "baysol")
                mkpath(out)
                write(Platform.program(out, :macos), "b")
            end
            true
        end
        out = P.unpack_shipped("/o/a.dmg", work; os = :macos, run = copy_ok)
        @test out == joinpath(work, "shipped", "baysol") &&
              isfile(Platform.program(out, :macos))
        @test occursin("hdiutil attach", log[1]) && occursin("ditto", log[2]) &&
              occursin("hdiutil detach", log[3]) && length(log) == 3
        # a failed copy still unmounts, then reports
        log2 = String[]
        failing(cmd) = (push!(log2, string(cmd)); !startswith(string(cmd), "`ditto"))
        @test_throws Dev.Common.ToolError P.unpack_shipped(
            "/o/a.dmg", work; os = :macos, run = failing,
        )
        @test any(occursin("hdiutil detach", x) for x in log2)
        # a failed mount is an error and nothing is copied
        @test_throws Dev.Common.ToolError P.unpack_shipped(
            "/o/a.dmg", work; os = :macos, run = _ -> false,
        )
        # an image without the program
        empty_ok(cmd) = begin
            startswith(string(cmd), "`ditto") && mkpath(joinpath(work, "shipped", "baysol"))
            true
        end
        @test_throws Dev.Common.ToolError P.unpack_shipped(
            "/o/a.dmg", work; os = :macos, run = empty_ok,
        )
    end
end

@testset "the macOS package route is taken only for :macos" begin
    @test P.macos_package_tools() == ["hdiutil", "ditto"]
    # make_archive and unpack_shipped never run hdiutil or ditto for another system
    for os in (:linux, :windows)
        asked = String[]
        rec(cmd) = (push!(asked, string(cmd)); true)
        mktempdir() do d
            mkpath(joinpath(d, "bundle"))
            try
                P.make_archive(
                    d, joinpath(d, "a.pkg"); os, run = rec, makensis = () -> nothing,
                )
            catch
            end
            try
                P.unpack_shipped(joinpath(d, "a.pkg"), d; os, run = rec)
            catch
            end
        end
        @test !any(occursin(t, c) for c in asked for t in P.macos_package_tools())
    end
    asked = String[]
    mktempdir() do d
        mkpath(joinpath(d, "bundle"))
        try
            P.make_archive(
                d, joinpath(d, "a.dmg"); os = :macos,
                run = c -> (push!(asked, string(c)); true),
            )
        catch
        end
    end
    @test any(occursin("hdiutil", c) for c in asked)
end

@testset "macOS installer: the Homebrew URL is the one of the setup wizard" begin
    wizard = join(Platform.bootstrap(:macos).command, " ")
    m = match(r"(https://\S+/Homebrew/install/HEAD)/install\.sh", wizard)
    @test m !== nothing
    m === nothing || @test occursin("brew_url=\"$(m.captures[1])\"", P.MACOS_INSTALLER)
    @test occursin("run_official install.sh", P.MACOS_INSTALLER)
    @test !occursin("NONINTERACTIVE", P.MACOS_INSTALLER)
    # iTerm2: the same Homebrew route as the wizard's
    @test Dev.Platform.install_command("iterm2", :brew) ==
          ["brew", "install", "--cask", "iterm2"]
    @test occursin("\"\$brew_bin\" install --cask iterm2", P.MACOS_INSTALLER)
end

@testset "macOS installer: the commands are generated from the package table" begin
    text = P.MACOS_INSTALLER
    @test occursin("@MANAGERS@", P.MACOS_INSTALLER_TEMPLATE)
    @test !occursin("@MANAGERS@", text)
    @test occursin(Dev.Platform.zsh_macos_managers(P.MACOS_INSTALLER_TOOLS), text)
    @test occursin("pm_known=(brew port)", text)
    @test Dev.Platform.homebrew_scripts_url() ==
          match(r"https://\S+/Homebrew/install/HEAD", text).match
    # every macOS command of the rows used here is in the text, once, and nowhere typed
    # by hand: the template has none of them
    for tool in P.MACOS_INSTALLER_TOOLS, m in Dev.Platform.MANAGERS[:macos]
        cmd = Dev.Platform.install_command(tool, m)
        cmd === nothing && continue
        words = join(cmd[2:end], " ")
        @test count(words, text) == 1
        @test !occursin(words, P.MACOS_INSTALLER_TEMPLATE)
        @test occursin(
            "$m:$tool) pm_cmd=(" *
            (m in Dev.Platform.ADMIN_MANAGERS ? "sudo " : "") *
            "\"\$$(m)_bin\" $words)", text)
    end
    # applesauce is Homebrew only; MacPorts has no package of it
    @test Dev.Platform.install_command("applesauce", :port) === nothing
    @test !occursin("port:applesauce", text) && occursin("brew:applesauce", text)
    # the order of the managers is the table's
    @test Dev.Platform.MANAGERS[:macos] == [:brew, :port]
end

@testset "macOS installer: the eject of the image and the delete of the .dmg" begin
    text = P.MACOS_INSTALLER
    exec_at = findfirst("rc=0\nif (( ! nosetup ))", text)
    start_at = findfirst("# The image is found from its mount point", text)
    @test exec_at !== nothing && start_at !== nothing
    @test !occursin("exec \"\$dest", text)   # a child, never a hand-over
    block = text[start_at.start:(exec_at.start-1)]
    # the pieces, in order: after the copy, the wizard as a child, then the eject
    pieces = [
        "[[ \$(uname) != Darwin ]]",
        "keep=0\nnosetup=0\nargs=()",
        "--keep) keep=1",
        "--no-setup) nosetup=1",
        "set -- \"\${args[@]}\"",
        "src=\"\${0:A:h}/baysol\"",
        "had_brew=0\nhad_applesauce=0\napplesauce_here=0",
        "typeset -r had_brew had_applesauce",
        "du -sk",
        "df -k",
        "ask \"Install Homebrew",
        "ask \"Install applesauce",
        "ditto --hfsCompression",
        "ask \"Remove applesauce again",
        "ask \"Install iTerm2",
        "ask \"Remove Homebrew again",
        "xattr -dr com.apple.quarantine",
        "mount=\"\${0:A:h}\"",
        "hdiutil info 2>/dev/null",
        "ENVIRON[\"M\"]",
        "rc=0\nif (( ! nosetup ))",
        "\"\$dest/BAYSOL.command\" setup --installer \"\$@\"\n    rc=\$?",
        "if (( rc == 0 && ! keep ))",
        "if [[ -n \$img && -e \$img ]]",
        "echo \"Ejecting the BAYSOL image and deleting \$img ...\"",
        "while kill -0 \$me",
        "hdiutil detach \"\$mount\" -force",
        "rm -f \"\$img\"",
        "The disk image file was not found",
        "fi\nexit \$rc",
    ]
    at = [first(findfirst(p, text)) for p in pieces]
    @test issorted(at) && allunique(at)
    @test endswith(strip(text), "fi\nexit \$rc")
    # no fixed delay orders the eject: the job waits until this process has exited
    @test !occursin("sleep 3", text) && occursin("kill -0 \$me", text)
    @test all(length(l) <= 92 for l in split(text, '\n'))

    info(img, mount; first = true, decoy = true) = begin
        dev = "/dev/disk4s2        \tApple_HFS                      \t"
        real = [
            "image-path      : $img",
            "image-alias     : $img",
            "shadow-path     : <none>",
            "image-type      : read-only disk image",
            "writeable       : FALSE",
            "/dev/disk4          \tApple_partition_scheme         \t",
            "/dev/disk4s1        \tApple_partition_map            \t",
            dev * mount,
        ]
        first || (real = [real[(end-2):end]; real[1:(end-3)]])
        other = [
            "image-path      : /Users/x/Downloads/other.dmg",
            "image-type      : read-only disk image",
            "/dev/disk5s1        \tApple_HFS                      \t" * mount * " 1",
        ]
        sep = "================================================"
        head = ["framework       : 654.60.1", "driver          : 10.0.0", "images"]
        blocks = decoy ? [other, real] : [real]
        join([head; vcat([[sep; b] for b in blocks]...)], "\n") * "\n"
    end
    # the awk program alone
    awk_text = match(r"awk '\n(.*?)'\)\n"s, block).captures[1]
    awk = need_tool("awk")
    mktempdir() do d
        prog = joinpath(d, "p.awk")
        write(prog, awk_text)
        run_awk(inf, mount) = begin
            f = joinpath(d, "info.txt")
            write(f, inf)
            cmd = addenv(`$awk -f $prog`, "M" => mount, "MSYS2_ENV_CONV_EXCL" => "M")
            chomp(read(pipeline(cmd; stdin = f), String))
        end
        img = "/Users/x/Down loads/baysol 0.5.2 macos.dmg"
        for m in ("/Volumes/BAYSOL", "/Volumes/BAYSOL 1", "/Volumes/a b/BAYSOL")
            for first in (true, false), decoy in (true, false)
                @test run_awk(info(img, m; first, decoy), m) == img
            end
        end
        # no match: another mount point, a longer one, a shorter one, nothing at all
        @test run_awk(info(img, "/Volumes/BAYSOL 1"), "/Volumes/BAYSOL") == ""
        @test run_awk(
            info(img, "/Volumes/BAYSOL"; decoy = false), "/Volumes/BAYSOL 1",
        ) == ""
        @test run_awk(info(img, "/Volumes/X/BAYSOL"), "/Volumes/BAYSOL") == ""
        @test run_awk("", "/Volumes/BAYSOL") == ""
        # a mount point with regex characters is compared as text
        @test run_awk(info(img, "/Volumes/B.YSOL"), "/Volumes/BAYSOL") == ""
    end
    # the script run for real by zsh, with fake programs (Julia shims, see shell-tools.jl)
    # for the tools that only macOS (or Homebrew) has; all log into one file
    zsh = need_tool("zsh")
    mktempdir() do d0
        d = realpath(d0)
        installer = joinpath(d, "Install BAYSOL.command")
        write(installer, text)
        @test success(`$zsh -n $(Platform.posix_path(installer))`)
        # one case: the installer runs from a folder that stands for the mounted image
        n = Ref(0)
        run_case(;
            args = String[], answers = "", listed = true, present = true,
            free = 1_000_000, need = 1000, sauce = false, brew = :present,
            ditto_fail = false, dest_exists = false, formulae = "", casks = "",
            deps = "", port = false, port_fail = false,
            sauce_fail = false, uname = "Darwin", iterm_app = true, cask_fail = false,
            child_rc = 0, child_signal = false, env = Pair{String,String}[],
        ) = begin
            n[] += 1
            case = mkpath(joinpath(d, "case$(n[])"))
            mount = slash(mkpath(joinpath(case, "Volumes", "BAYSOL 1")))
            folder = mkpath(joinpath(mount, "baysol"))
            dest = slash(joinpath(case, "Apps", "baysol"))
            dest_exists && (mkpath(dest); write(joinpath(dest, "mine.txt"), "m"))
            iterm_app && mkpath(joinpath(case, "Applications", "iTerm.app"))
            img = slash(joinpath(mkpath(joinpath(case, "Down loads")), "baysol 0.5.2.dmg"))
            present && write(img, "x")
            inf = joinpath(case, "info.txt")
            # hdiutil lists the mount point as the script (the zsh of the system) writes it
            listed_at = listed ? mount : joinpath(case, "elsewhere")
            write(inf, info(img, Platform.posix_path(listed_at)))
            fake = mkpath(joinpath(case, "fakebin"))
            sauce_dir = mkpath(joinpath(case, "sauce"))
            logfile = joinpath(case, "log.txt")
            sh = Shims(joinpath(case, "shim"); log = logfile)
            lines(text, rest...) =
                isempty(text) ? Any[rest...] : Any[["print", text * "\n"], rest...]
            # brew: the answers of the queries (no log), then what it is asked to do
            brew_rules = [
                rule(; args = ["--version"]),
                rule(["print", "true\n"]; args = ["shellenv"]),
                rule(["print", "/opt/fakebrew\n"]; args = ["--prefix"]),
                rule(
                    lines(formulae,
                        ["print_if_exists", joinpath(sauce_dir, "applesauce"),
                            "applesauce\n"])...; args = ["list", "--formula"]),
                rule(lines(casks)...; args = ["list", "--cask"]),
                rule(lines(deps)...; args = ["deps"]),
                rule(["log"]; args = ["install", "--cask"], rc = cask_fail ? 1 : 0),
                rule(["log"],
                    (sauce_fail ? Any[] : Any[["launcher", sauce_dir, "applesauce"]])...;
                    args = ["install"], rc = sauce_fail ? 1 : 0),
                rule(["log"], ["remove", joinpath(sauce_dir, "applesauce")];
                    args = ["uninstall"]),
                rule(["log"]),
            ]
            sauce_rules =
                [rule(["print", "1.0\n"]; args = ["--version"]), rule(["log"])]
            sauce ? fake!(sh, sauce_dir, "applesauce", sauce_rules) :
            rules!(sh, "applesauce", sauce_rules)
            # brew: :present (on the PATH), :install (absent; the fake official
            # installer creates it), :fail (absent; the fake installer fails)
            brew === :present ? fake!(sh, fake, "brew", brew_rules) :
            rules!(sh, "brew", brew_rules)
            ni = "homebrew-install NI={env:NONINTERACTIVE}"
            fake!(
                sh,
                fake,
                "homebrew-install",
                [
                    brew === :fail ? rule(["log", ni]; rc = 1) :
                    rule(["log", ni], ["launcher", fake, "brew"])],
            )
            fake!(sh, fake, "homebrew-uninstall",
                [rule(["log", "homebrew-uninstall"], ["remove", joinpath(fake, "brew")])])
            fake!(
                sh,
                fake,
                "curl",
                [
                    rule(["log"], ["print", "homebrew-uninstall\n"]; has = "uninstall.sh"),
                    rule(["log"], ["print", "homebrew-install\n"]; has = "install.sh"),
                    rule(["log"])],
            )
            fake!(sh, fake, "ditto",
                [
                    ditto_fail ? rule(["log"], ["mkdir_last"]; rc = 1) :
                    rule(["log"], ["copy_args"]),
                ])
            fake!(
                sh,
                fake,
                "hdiutil",
                [rule(["print_file", inf]; args = ["info"]),
                    rule(["log"]; args = ["detach"])],
            )
            fake!(
                sh,
                fake,
                "df",
                [
                    rule(["print",
                        "Filesystem 1024-blocks Used Available Capacity Mounted on\n" *
                        "/dev/disk1s1 9999999 1 $free 1% /\n"]),
                ],
            )
            fake!(sh, fake, "du", [rule(["print", "$need\t{arg2}\n"])])
            fake!(sh, fake, "uname", [rule(["print", "$uname\n"])])
            # MacPorts is there only with port = true; sudo logs, then runs its command
            port && fake!(sh, fake, "port", [rule(["log"]; rc = port_fail ? 1 : 0)])
            # sudo logs and stands for the port command it runs (its fake logs nothing)
            fake!(
                sh,
                fake,
                "sudo",
                [
                    rule(["log"], ["log", "port {arg2} {arg3} {arg4}"];
                        rc = port_fail ? 1 : 0),
                ],
            )
            # the stand-in wizard: logs when it starts and ends and whether the image
            # file is still there, prints its arguments, ends with its status or is
            # killed by a signal
            fake!(
                sh,
                folder,
                "BAYSOL.command",
                [
                    rule(["log", "child-start"],
                        ["log_exists", img, "child-image-present", "child-image-gone"],
                        ["print", "ARGS\n"], ["print_args"],
                        (child_signal ? Any[["kill", 9]] : Any[])...,
                        ["log", "child-end"]; rc = child_rc),
                ],
            )
            script = joinpath(mount, "Install BAYSOL.command")
            write(script, text)
            ans = joinpath(case, "answers.txt")
            write(ans, answers)
            outf = joinpath(case, "out.txt")
            cmd = addenv(
                Cmd([zsh, Platform.posix_path(script), args...]),
                # the tools of the zsh's own installation first: the awk of Git for Windows
                # run by the zsh of MSYS2 gets no environment variables
                "PATH" => tools_path(fake, sauce_dir, dirname(zsh)),
                "HOME" => case,
                "BAYSOL_INSTALL_DIR" => dest,
                # an iTerm2 in the real /Applications of this machine must not count
                "BAYSOL_SYSTEM_APPLICATIONS" => joinpath(case, "SystemApplications"),
                env...,
            )
            piped = pipeline(ignorestatus(cmd); stdin = ans, stdout = outf)
            proc = run(pipeline(piped; stderr = devnull))
            # the detached job is short (a 0.2 s poll); give it time to finish
            started =
                proc.exitcode == 0 && listed && present && !("--keep" in args) &&
                !("--help" in args) && !dest_exists && uname == "Darwin"
            # Windows reports a file whose delete is pending as `EACCES`: that is gone
            there(p) =
                try
                    isfile(p)
                catch e
                    e isa Base.IOError ? false : rethrow()
                end
            # up to 30 s: a loaded machine runs the detached job late, a quiet one at once
            for _ in 1:600
                started && !there(img) && occursin("hdiutil", read(logfile, String)) &&
                    break
                sleep(0.05)
            end
            !started && sleep(0.3)
            (;
                out = read(outf, String), code = proc.exitcode, img, mount, dest,
                log = read(logfile, String), gone = !there(img),
                src = slash(joinpath(mount, "baysol")),
            )
        end
        at_(r, s) = (i = findfirst(s, r.log); i === nothing ? 0 : first(i))
        has(r, s) = occursin(s, r.log)
        said(r, s) = occursin(s, r.out)
        # Homebrew's usual homes are looked up too: the cases that start without
        # Homebrew need a machine that has none there
        no_home =
            !isfile("/opt/homebrew/bin/brew") && !isfile("/usr/local/bin/brew") &&
            !isfile("/opt/local/bin/port")
        # THE RULE (the matrix below): its cases do not depend on any other case, so they
        # run in the background, four at a time. A fake
        # program is a Julia start (0.2 s), and one case calls about 15 of them.
        # Where applesauce is there nothing is asked (the answers and a failing install
        # change nothing): one case per Homebrew state. Where it is absent, a failing
        # `brew install` matters only when applesauce is asked for and accepted: not for
        # the answer no, not when Homebrew itself failed.
        states = no_home ? (:present, :install, :fail) : (:present,)
        combos = [
            (brew, sauce, mode, sfail) for brew in states, sauce in (false, true),
            mode in (:enter, :yes, :no), sfail in (false, true) if
            !(sauce && (mode !== :enter || sfail)) &&
                !(sfail && (mode === :no || brew === :fail))
        ]
        gate = Base.Semaphore(4)
        matrix = Dict(
            c => @async(
                Base.acquire(gate) do
                    brew, sauce, mode, sfail = c
                    answers = mode === :enter ? "" : mode === :yes ? "y\n"^8 : "n\n"^8
                    run_case(; brew, sauce, sauce_fail = sfail, answers)
                end
            ) for c in combos
        )
        # the cases are independent: they run in the background, four at a time. A task
        # does not inherit the test set of its parent, so it is handed this one.
        jobs = Task[]
        stack = task_local_storage(:__BASETESTNEXT__)
        section(f) = push!(jobs, @async begin
            task_local_storage(:__BASETESTNEXT__, stack)
            Base.acquire(f, gate)
        end)
        cask = "brew install --cask iterm2\n"
        section() do
            # not macOS: refuses, does nothing
            r = run_case(; uname = "Linux")
            @test r.code == 1 && said(r, "macOS only") && r.log == "" && !isdir(r.dest)
            # default (Homebrew there, applesauce not): copy, compress, remove what was
            # installed here, then eject
            r = run_case(; need = 1000, free = 1100)       # exactly the margin: enough
            @test r.code == 0 && isfile(joinpath(r.dest, "BAYSOL.command"))
            @test !said(r, "Only")
            @test 0 < at_(r, "brew install Dr-Emann/homebrew-tap/applesauce") <
                  at_(r, "ditto $(r.src) $(r.dest)") <
                  at_(r, "applesauce compress -c zlib -l 9 $(r.dest)") <
                  at_(r, "brew uninstall applesauce") < at_(r, "hdiutil detach")
            @test !has(r, "hfsCompression") && !has(r, "curl")
            @test has(r, "hdiutil detach $(r.mount) -force\n") && r.gone
            @test said(r, "Ejecting the BAYSOL image and deleting $(r.img) ...")
            @test occursin("ARGS\nsetup\n--installer\n", r.out)
            # applesauce declined: ditto compresses, nothing installed or removed
            r = run_case(; answers = "n\n")
            @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)")
            @test !has(r, "brew") && !has(r, "applesauce") && r.code == 0
            @test !said(r, "Remove")
            # installed here, removal declined: it stays, with the way to remove it
            r = run_case(; answers = "y\nn\n")
            @test has(r, "brew install") && has(r, "applesauce compress")
            @test !has(r, "brew uninstall") && said(r, "brew uninstall applesauce")
            # a copy fails: partial copy removed, exit 1, no hand-over, no eject
            r = run_case(; ditto_fail = true)
            @test r.code == 1 && !isdir(r.dest) && said(r, "enough room")
            @test !said(r, "ARGS") && !has(r, "hdiutil") && !r.gone
            # an existing folder is never touched
            r = run_case(; dest_exists = true)
            @test r.code == 1 && read(joinpath(r.dest, "mine.txt"), String) == "m"
            @test r.log == "" && !r.gone
            # too little room for copy-then-compress: ditto route, one line why, and no
            # question, no download, no install, whatever is installed
            r = run_case(; need = 1000, free = 1099, sauce = true)
            @test said(r, "Only 1099 KiB free for 1000 KiB")
            @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)")
            @test !has(r, "applesauce") && !has(r, "brew")
            @test !said(r, "Install applesauce") && !said(r, "Install Homebrew")
            r = run_case(; need = 1000, free = 5, brew = :install)
            @test said(r, "Only 5 KiB free") && !has(r, "brew") && !has(r, "curl")
            @test !said(r, "Install Homebrew") && !said(r, "Install applesauce")
            # the image file is gone, or the script was copied out of the image
            r = run_case(; present = false)
            @test r.code == 0 && !said(r, "Ejecting") && !has(r, "hdiutil")
            r = run_case(; listed = false)
            @test r.code == 0 && !said(r, "Ejecting") && !has(r, "hdiutil") && !r.gone
        end
        section() do
            # --keep in any position: installs, leaves image and file, passes the rest on
            for a in (
                ["--keep", "x y", "-z"], ["x y", "--keep", "-z"], ["x y", "-z", "--keep"],
            )
                r = run_case(; args = a)
                @test r.code == 0 && occursin("ARGS\nsetup\n--installer\nx y\n-z\n", r.out)
                @test !has(r, "hdiutil") && !r.gone && isdir(r.dest) && !said(r, "Ejecting")
                # --keep is about the image only: what was installed here is still offered
                @test said(r, "Remove applesauce again")
            end
            # without --keep the other arguments reach the wizard unchanged, in order
            r = run_case(; args = ["b", "--a c", ""])
            @test occursin("ARGS\nsetup\n--installer\nb\n--a c\n\n", r.out)
            @test has(r, "hdiutil") && r.gone
            # --help lists the switches and stops before anything is done
            r = run_case(; args = ["--help"])
            @test said(r, "--keep") && said(r, "--no-setup") && r.code == 0
            @test r.log == "" && !isdir(r.dest)

        end
        section() do
            # THE WIZARD AS A CHILD: the image goes only after it exited with 0
            after(r, a, b) = 0 < at_(r, a) < at_(r, b)
            r = run_case()
            @test r.code == 0 && has(r, "child-start\nchild-image-present\nchild-end\n")
            @test after(r, "child-end", "hdiutil detach") && r.gone
            @test occursin("ARGS\nsetup\n--installer\n", r.out)
            @test count("child-start", r.log) == 1
            # every other outcome keeps the image and its file and ends with that status;
            # 130 and 22 are the wizard's ^c and uninstall, 23 a cancelled setup
            for rc in (23, 22, 130, 1, 134)
                r = run_case(; child_rc = rc)
                @test r.code == rc && has(r, "child-end") && !has(r, "hdiutil")
                @test !r.gone && isdir(r.dest) && !said(r, "Ejecting")
                @test said(r, "The setup did not finish (status $rc)")
            end
            # a wizard killed by a signal (status 137): the same
            r = run_case(; child_signal = true)
            @test r.code == 137 && has(r, "child-start") && !has(r, "child-end")
            @test !has(r, "hdiutil") && !r.gone
            # --keep: the wizard runs, nothing is deleted, whatever it answers
            r = run_case(; args = ["--keep"])
            @test r.code == 0 && has(r, "child-end") && !has(r, "hdiutil") && !r.gone
            # --no-setup, in any position: no wizard, the image goes at once
            for a in (["--no-setup"], ["x y", "--no-setup"], ["--no-setup", "x y"])
                r = run_case(; args = a)
                @test r.code == 0 && !has(r, "child") && !said(r, "ARGS")
                @test has(r, "hdiutil detach") && r.gone && isdir(r.dest)
            end
            r = run_case(; args = ["--no-setup", "--keep"])
            @test !has(r, "child") && !has(r, "hdiutil") && !r.gone
            # a failed copy starts no wizard and keeps everything
            r = run_case(; ditto_fail = true)
            @test r.code == 1 && !has(r, "child") && !has(r, "hdiutil") && !r.gone
            # an existing folder: no wizard either
            r = run_case(; dest_exists = true)
            @test r.code == 1 && !has(r, "child") && !r.gone

        end
        section() do
            # applesauce is there but not on the PATH: Homebrew lists it, so it counts
            r = run_case(; formulae = "applesauce")
            @test !said(r, "Install applesauce") && !said(r, "Install Homebrew")
            @test !said(r, "Remove") && !has(r, "brew")
            @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)")
        end
        section() do
            # iTerm2 through Homebrew (the cases above have it installed already: skipped
            # silently). Enter installs, with the exact wizard command; never removed.
            r = run_case(; iterm_app = false, sauce = true)
            @test has(r, cask) && r.code == 0 && said(r, "Install iTerm2 (shows BAYSOL")
            @test !has(r, "uninstall") && !said(r, "iTerm2 was not installed")
            @test has(r, "hdiutil detach") && occursin("ARGS\nsetup\n--installer\n", r.out)
            r = run_case(; iterm_app = false, sauce = true, answers = "n\n")
            @test !has(r, "iTerm2\n") && !has(r, "--cask") && r.code == 0
            r = run_case(; sauce = true)               # installed already: no question
            @test !said(r, "iTerm2") && !has(r, "--cask")
            # --keep does not affect it
            r = run_case(; iterm_app = false, sauce = true, args = ["--keep"])
            @test has(r, cask) && !has(r, "hdiutil")
            # a failing cask install: a note, the install still succeeds and hands over
            r = run_case(; iterm_app = false, sauce = true, cask_fail = true)
            @test r.code == 0 && said(r, "iTerm2 was not installed")
            @test has(r, "hdiutil detach") && isdir(r.dest)
            @test occursin("ARGS\nsetup\n--installer\n", r.out)
            # no room: no Homebrew work at all, one line about the wizard
            r = run_case(; iterm_app = false, free = 5)
            @test !has(r, "--cask") && said(r, "setup wizard offers it")
        end
        section() do
            # MacPorts and BAYSOL_PACKAGE_MANAGER: iTerm2 comes through the preferred
            # installed manager (a sudo command is shown first), the other one is the
            # fallback; applesauce is always Homebrew's
            both = (; iterm_app = false, sauce = true, port = true)
            pref(m) = ["BAYSOL_PACKAGE_MANAGER" => m]
            port_cmd = "port -N install iTerm2"
            r = run_case(; both...)                       # brew first, as the table says
            @test r.code == 0 && has(r, cask) && !has(r, "port") && !has(r, "sudo")
            @test said(r, "iTerm2 is installed with: ") && !said(r, "sudo asks")
            r = run_case(; both..., env = pref("port"))   # preferred: port, sudo shown
            @test r.code == 0 && !has(r, "--cask") && has(r, "\nport -N install iTerm2\n")
            @test 0 < at_(r, "sudo ") < at_(r, "\nport -N install iTerm2\n")
            @test said(r, "iTerm2 is installed with: sudo ") && said(r, port_cmd)
            @test said(r, "(sudo asks for your password.)") && has(r, "hdiutil detach")
            @test occursin("ARGS\nsetup\n--installer\n", r.out)
            r = run_case(; both..., env = pref("port"), answers = "n\n")  # the sudo no
            @test r.code == 0 && !has(r, "port") && !has(r, "sudo") && !has(r, "--cask")
            # brew fails, port is the fallback: its sudo command is shown and asked again
            r = run_case(; both..., cask_fail = true)
            @test has(r, cask) && said(r, "note: iTerm2 was not installed with brew.")
            @test 0 < at_(r, cask) < at_(r, "sudo ") < at_(r, "\nport -N install iTerm2\n")
            @test said(r, "iTerm2 with port instead: sudo ") && !said(r, "offers it later")
            r = run_case(; both..., cask_fail = true, answers = "y\nn\n")
            @test has(r, cask) && !has(r, "port") && said(r, "wizard offers it later")
            r = run_case(; both..., cask_fail = true, port_fail = true)
            @test said(r, "not installed with brew") && said(r, "not installed with port")
            @test said(r, "wizard offers it later") && r.code == 0 && isdir(r.dest)
            # a value that is no manager, or a manager that is not installed: ignored
            r = run_case(; both..., env = pref("apt"))
            @test said(r, "BAYSOL_PACKAGE_MANAGER=apt is not one of: brew port; ignored")
            @test has(r, cask) && !has(r, "sudo")
            r = run_case(; both..., port = false, env = pref("port"))
            @test said(r, "the package manager port is not installed; ignored")
            @test has(r, cask) && !said(r, "is not one of")
            r = run_case(; both..., env = pref(""))
            @test !said(r, "ignored") && has(r, cask)
            if no_home
                # port only: Homebrew is offered for applesauce; declined, ditto compresses
                # and iTerm2 comes through port
                r = run_case(; iterm_app = false, brew = :fail, port = true,
                    answers = "n\n")
                @test said(r, "Install Homebrew (to get applesauce)?") && !has(r, "curl")
                @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)")
                @test has(r, "\nport -N install iTerm2\n") && !has(r, "--cask")
                @test !said(r, "Remove") && r.code == 0
                # accepted: applesauce through Homebrew; then brew is first for iTerm2,
                # port when preferred
                r = run_case(; iterm_app = false, brew = :install, port = true,
                    answers = "y\ny\nn\ny\n")
                @test has(r, "brew install Dr-Emann/homebrew-tap/applesauce")
                @test has(r, cask) && !has(r, "port") && !has(r, "homebrew-uninstall")
                r = run_case(; iterm_app = false, brew = :install, port = true,
                    answers = "y\ny\nn\ny\n", env = pref("port"))
                @test has(r, "brew install Dr-Emann/homebrew-tap/applesauce")
                @test has(r, "\nport -N install iTerm2\n") && !has(r, "--cask")
                @test said(r, "Homebrew stays (applesauce is installed in it)")
                # port only, brew preferred: a note
                r = run_case(; iterm_app = false, brew = :fail, port = true,
                    answers = "n\n", env = pref("brew"))
                @test said(r, "the package manager brew is not installed; ignored")
                @test has(r, "\nport -N install iTerm2\n")
                # no manager at all: Homebrew is offered, declined, ditto, the note
                r = run_case(; iterm_app = false, brew = :fail, answers = "n\n")
                @test said(r, "Install Homebrew (to get applesauce)?") && !has(r, "curl")
                @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)")
                @test !has(r, "port") && !has(r, "--cask")
                @test !said(r, "iTerm2 is installed")
                @test said(r, "setup wizard offers it") && r.code == 0 && r.gone
            end
        end
        section() do
            # an exported applesauce_here / brew_here / had_* changes nothing
            fake_env = [
                "applesauce_here" => "1", "brew_here" => "1",
                "had_brew" => "0", "had_applesauce" => "0",
            ]
            r = run_case(; sauce = true, env = fake_env, answers = "y\ny\ny\n")
            @test !said(r, "Remove") && !has(r, "uninstall") && !has(r, "curl")
            r = run_case(; env = fake_env, answers = "y\ny\ny\n")  # Homebrew there
            @test said(r, "Remove applesauce again") && !said(r, "Remove Homebrew")
            @test has(r, "brew uninstall applesauce") && count("uninstall", r.log) == 1
        end
        if no_home
            section() do
                # Homebrew declined: no download, the ditto route, nothing to remove
                r = run_case(; brew = :install, answers = "n\n")
                @test !has(r, "curl") && !has(r, "brew") && !said(r, "Remove")
                @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)")
                # installed here (the installer's own prompts, no NONINTERACTIVE), the
                # applesauce removed on Enter, Homebrew kept on Enter
                r = run_case(; brew = :install)
                @test 0 < at_(r, "homebrew-install NI=\n") <
                      at_(r, "brew install Dr-Emann/homebrew-tap/applesauce") <
                      at_(r, "ditto $(r.src) $(r.dest)") <
                      at_(r, "applesauce compress -c zlib -l 9 $(r.dest)") <
                      at_(r, "brew uninstall applesauce") < at_(r, "hdiutil detach")
                @test said(r, "may download the Command Line Tools")
                @test said(r, "Remove Homebrew again (this installer installed it)? [y/N]")
                @test said(r, "Homebrew stays. Remove it later") && !has(r, "uninstall.sh")
                @test !has(r, "homebrew-uninstall")
                @test occursin("ARGS\nsetup\n--installer\n", r.out)
                # yes to both, applesauce first and Homebrew after it
                r = run_case(; brew = :install, answers = "y\ny\ny\ny\n")
                @test 0 < at_(r, "brew uninstall applesauce") <
                      at_(r, "homebrew-uninstall") <
                      at_(r, "hdiutil detach")
                @test said(r, "Removing Homebrew from /opt/fakebrew")
                # applesauce kept: Homebrew stays too (it holds the applesauce)
                r = run_case(; brew = :install, answers = "y\ny\nn\ny\n")
                @test !has(r, "brew uninstall") && !has(r, "homebrew-uninstall")
                @test said(r, "Homebrew stays (applesauce is installed in it)")
            end
            section() do
                # something else lives in Homebrew now: an explicit yes removes nothing
                for (fm, cs, dp, gone) in (
                    ("git\nwget", "", "", false),         # other formulae
                    ("", "firefox", "", false),           # a cask
                    ("zstd\ngit", "", "zstd", false),     # a dependency and another one
                    ("zstd", "", "zstd", true),           # applesauce's own dependency
                )
                    r = run_case(;
                        brew = :install, formulae = fm, casks = cs, deps = dp,
                        answers = "y\ny\ny\ny\n",
                    )
                    @test has(r, "homebrew-uninstall") == gone
                    @test said(r, "something else") == !gone
                    @test has(r, "brew uninstall applesauce")
                end
            end
            section() do
                # Homebrew declined: iTerm2 is skipped with the note about the wizard
                r = run_case(; brew = :install, iterm_app = false, answers = "n\n")
                @test !has(r, "--cask") && said(r, "setup wizard offers it")
                # iTerm2 installed in this run through the Homebrew of this run: that
                # Homebrew is not offered for removal
                r = run_case(;
                    brew = :install, iterm_app = false, answers = "y
    y
    y
    y
    y
    ",
                )
                @test has(r, cask) && !said(r, "Remove Homebrew again")
                @test said(r, "Homebrew stays (iTerm2 was installed through it)")
                @test !has(r, "homebrew-uninstall") && !has(r, "uninstall --cask")
                # iTerm2 declined: the Homebrew prompt is back (Enter keeps it)
                r = run_case(; brew = :install, iterm_app = false, answers = "y\ny\ny\nn\n")
                @test !has(r, "--cask") && said(r, "Remove Homebrew again")
                @test !has(r, "homebrew-uninstall")
                # the cask install fails: Homebrew is offered as without iTerm2
                r = run_case(; brew = :install, iterm_app = false, cask_fail = true)
                @test said(r, "Remove Homebrew again") && r.code == 0
                # the Homebrew installer fails: ditto route, nothing removed, no prompt
                r = run_case(; brew = :fail)
                @test has(r, "ditto --hfsCompression $(r.src) $(r.dest)") && r.code == 0
                @test !has(r, "uninstall") && !said(r, "Remove") && isdir(r.dest)
            end
        end
        foreach(wait, jobs)
        foreach(wait, values(matrix))
        # THE RULE: a tool is offered for removal only when this run installed it, each
        # alone. applesauce: Enter removes; Homebrew: Enter keeps, only yes removes.
        # Matrix: Homebrew (there / absent and installed by the fake official script /
        # absent and its install fails) x applesauce (there or not) x answers (Enter,
        # all yes, all no) x `brew install` ok or failing (the redundant ones left out)
        for (brew, sauce, mode, sfail) in combos
            let r = fetch(matrix[(brew, sauce, mode, sfail)])
                install_yes = mode !== :no
                asks_hb = !sauce && brew !== :present
                hb_ok = asks_hb && install_yes && brew === :install
                asks_ap = !sauce && (brew === :present || hb_ok)
                ap_ok = asks_ap && install_yes && !sfail
                @testset "brew=$brew sauce=$sauce mode=$mode sfail=$sfail" begin
                    @test r.code == 0
                    @test said(r, "Install Homebrew") == asks_hb
                    @test has(r, "homebrew-install") == (asks_hb && install_yes)
                    @test said(r, "Install applesauce") == asks_ap
                    @test has(r, "brew install Dr-Emann") == (asks_ap && install_yes)
                    # each removal prompt exists only for a tool installed here
                    @test said(r, "Remove applesauce again") == ap_ok
                    @test said(r, "Remove Homebrew again") == hb_ok
                    # applesauce goes on Enter; Homebrew only on an explicit yes
                    @test has(r, "brew uninstall applesauce") == ap_ok
                    @test has(r, "homebrew-uninstall") == (hb_ok && mode === :yes)
                    @test count("brew uninstall", r.log) == (ap_ok ? 1 : 0)
                    # nothing at all for a tool that was already there
                    sauce && @test !has(r, "brew uninstall") && !said(r, "Remove app")
                    brew === :present && @test !said(r, "Remove Homebrew") &&
                          !has(r, "homebrew-uninstall")
                    mode === :enter && @test !has(r, "homebrew-uninstall")
                    @test has(r, "hdiutil detach") && r.gone
                end
            end
        end
    end
end

@testset "the Windows installer: makensis, the script and the commands" begin
    withenv("BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE" => "1") do
        mktempdir() do d
            none = Dict{String,String}()
            nowhere(_) = nothing
            @test P.find_makensis(; env = none, which = nowhere, program_dirs = [d]) ===
                  nothing
            # in a Program Files folder
            nsis = joinpath(mkpath(joinpath(d, "NSIS")), "makensis.exe")
            write(nsis, "x")
            @test P.find_makensis(;
                env = none, which = nowhere, program_dirs = [dirname(nsis)],
            ) == nsis
            # on the PATH wins over the folders
            @test P.find_makensis(;
                env = none, which = n -> n == "makensis" ? "/p/makensis" : nothing,
                program_dirs = [dirname(nsis)],
            ) == "/p/makensis"
            # the environment variable wins; a name that is no file is ignored
            mine = joinpath(d, "mine.exe")
            write(mine, "x")
            @test P.find_makensis(;
                env = Dict("BAYSOL_MAKENSIS" => mine), which = n -> "/p/makensis",
                program_dirs = [],
            ) == mine
            @test P.find_makensis(;
                env = Dict("BAYSOL_MAKENSIS" => joinpath(d, "nope")), which = nowhere,
                program_dirs = [],
            ) === nothing
        end
        verbatim(c) = c.flags & Base.UV_PROCESS_WINDOWS_VERBATIM_ARGUMENTS != 0
        @test P.windows_installer_tools() == ["makensis"]
        # the script: filled in, the settings and the rules of the installer
        s = P.nsis_script("C:\\w\\bundle\\baysol\\", "C:\\o\\baysol-1.2.3-windows-x64.exe";
            version = "1.2.3")
        # the installed files are compressed in place (compact.exe, LZX) after the copy
        @test occursin("compact.exe", s) && occursin("/EXE:LZX", s)
        for part in ("SetCompressor /SOLID lzma", "SetCompressorDictSize 64",
            "RequestExecutionLevel user", "InstallDir \"\$LOCALAPPDATA\\Programs\"",
            "Page directory",
            "OutFile \"C:\\o\\baysol-1.2.3-windows-x64.exe\"",
            "File /r \"C:\\w\\bundle\\baysol\\*.*\"", "Name \"BAYSOL 1.2.3\"",
            "\"--keep\"", "\"/KEEP\"", "SetErrorLevel 2", "SetErrorLevel 3", "Abort",
            "GetCommandLineW", "Function .onVerifyInstDir", "kernel32::GetVolumePathNameW",
            "kernel32::GetVolumeInformationW", "BAYSOL needs an NTFS drive.",
            "ExecShell \"\" \"\$SYSDIR\\cmd.exe\" \$0 SW_HIDE", "del /F /Q \"\$EXEPATH\"",
            "Function .onInstSuccess")
            @test occursin(part, s)
        end
        @test !occursin(r"@(SOURCE|OUT|VERSION|BS)@", s)
        # no uninstaller, registry, shortcuts or prompt of its own on the success path
        for bad in ("WriteUninstaller", "WriteReg", "CreateShortCut", "MessageBox MB_YESNO")
            @test !occursin(bad, s)
        end
        # the delete is only in .onInstSuccess, behind the keep switch
        ok_part = split(s, "Function .onInstSuccess")[2]
        @test occursin("\$Keep = 0", ok_part) && occursin("del /F", ok_part)
        @test !occursin("del /F", split(s, "Function .onInstSuccess")[1])
        c = string(P.nsis_create_command("makensis", "/w/installer.nsi"))
        @test occursin("makensis -V2 /w/installer.nsi", c)
        # the silent run: verbatim, /D= last and unquoted, another working directory
        cmd = P.nsis_run_command("C:\\a b\\i.exe", "C:\\c d\\x"; keep = true, cwd = "/tmp")
        @test cmd.exec == ["C:\\a b\\i.exe", "/S", "--keep", "/NOSETUP", "/D=C:\\c d\\x"]
        @test verbatim(cmd) && cmd.dir == "/tmp"
        @test P.nsis_run_command("i", "d"; keep = false).exec ==
              ["i", "/S", "/NOSETUP", "/D=d"]
        @test P.nsis_run_command("i", "d"; keep = false, nosetup = false).exec ==
              ["i", "/S", "/D=d"]
        # the autolaunch: the wizard runs after the files, as a
        # waited console child, unless /S or /NOSETUP; the delete
        # is scheduled only when it exited with 0, never with /KEEP
        for part in ("\"/NOSETUP\"", "Var NoSetup", "Var Delete")
            @test occursin(part, s)
        end
        files_at = first(findfirst("File /r", s))
        child = "ExecWait '\"\$INSTDIR\\baysol\\bin\\baysol.exe\" setup --installer' \$5"
        wait_at = first(findfirst(child, s))
        fail_at = first(findfirst("StrCpy \$Delete 0", s))
        done_at = first(findfirst("SectionEnd", s))
        success_at = first(findfirst("Function .onInstSuccess", s))
        sched_at = first(findfirst("ExecShell", s))
        @test files_at < wait_at < fail_at < done_at < success_at < sched_at
        section = s[files_at:done_at]
        @test occursin("\${IfNot} \${Silent}\n  \${AndIf} \$NoSetup = 0", section)
        # "error" (no start) is not 0 either
        @test occursin("\${If} \$5 != \"0\"", section)
        @test occursin("\${If} \$Keep = 0\n  \${AndIf} \$Delete = 1", ok_part)
        # no fixed delay in front of the delete
        @test !occursin(r"ping -n [3-9]|Sleep", s)
        @test !occursin("MessageBox", split(s, "Function .onInstSuccess")[2])
        # no checkbox
        @test !occursin(r"Page (custom|finish)|CheckBox|MUI_FINISHPAGE_RUN", s)
        @test all(length(l) <= 92 for l in split(s, '\n'))
        # NTFS: the directory page refuses another volume; a silent install into one stops
        # in .onInit with status 3 before the section, which is where the folder is made
        oninit = split(split(s, "Function .onInit")[2], "FunctionEnd")[1]
        @test occursin("Call VolumeFs", oninit) && occursin("SetErrorLevel 3", oninit)
        @test occursin("\${If} \${Silent}", oninit)
        @test occursin("Call VolumeFs", split(s, "Function .onVerifyInstDir")[2])
        @test findfirst("Call VolumeFs", s)[1] < findfirst("\nSection\n", s)[1]
        # a folder that holds baysol: a silent install stops in .onInit with status 4
        # before the section; the directory page does not accept it (its Next explains why)
        @test occursin("SetErrorLevel 4", oninit)
        @test occursin("\${FileExists} \"\$INSTDIR\\baysol\"", oninit)
        @test findfirst("SetErrorLevel 4", s)[1] < findfirst("\nSection\n", s)[1]
        verify = split(split(s, "Function .onVerifyInstDir")[2], "FunctionEnd")[1]
        @test occursin("\${FileExists} \"\$INSTDIR\\baysol\"", verify)
        @test occursin("already installed in \$INSTDIR", verify) &&
              occursin("Abort", verify)
        # the folder this run makes is recorded before it is made
        @test findfirst("StrCpy \$Made 1", s)[1] < findfirst("CreateDirectory", s)[1]
        # the hidden delete helper, run for real on Windows against
        # a locked file: it retries until the file is really gone,
        # which happens when the program that holds it has ended
        helper = match(r"StrCpy \$0 '(for /L .*?)'\n    StrCpy \$1 '(.*?)'\n"s, s)
        @test helper !== nothing
        Platform.iswindows() ||
            skipped("the hidden delete helper of the Windows installer",
                "runs cmd.exe against a locked executable: Windows only")
        if helper !== nothing && Platform.iswindows()
            mktempdir() do d
                locked = joinpath(d, "locked copy.exe")
                ping =
                    joinpath(get(ENV, "SystemRoot", "C:\\Windows"), "System32", "ping.exe")
                cp(ping, locked)
                line = replace(helper[1] * helper[2], "\$EXEPATH" => locked)
                holder =
                    run(pipeline(`$locked -n 4 127.0.0.1`; stdout = devnull); wait = false)
                sleep(0.5)
                @test process_running(holder) && isfile(locked)   # a running file cannot go
                t0 = time()
                hidden = run(
                    Cmd(Cmd(["cmd.exe", "/S", "/C", "\"" * line * "\""]);
                        windows_verbatim = true); wait = false)
                sleep(1.5)
                @test isfile(locked) && process_running(holder)   # still held: still there
                wait(holder)
                wait(hidden)
                @test !isfile(locked)                                # gone once released
                @test success(hidden) && time() - t0 < 30            # bounded
                # a file that is already gone: nothing to do, the helper ends at once
                line2 =
                    replace(helper[1] * helper[2], "\$EXEPATH" => joinpath(d, "none.exe"))
                t1 = time()
                @test success(
                    Cmd(Cmd(["cmd.exe", "/S", "/C", "\"" * line2 * "\""]);
                        windows_verbatim = true),
                )
                @test time() - t1 < 10
            end
        end
        # the sizes of a tree
        mktempdir() do d
            mkpath(joinpath(d, "a", "b"))
            write(joinpath(d, "a", "b", "f"), "123")
            write(joinpath(d, "g"), "12")
            @test P.tree_sizes(d) == Dict("a/b/f" => 3, "g" => 2)
            @test isempty(P.tree_sizes(joinpath(d, "nope")))
        end
        # the smoke test of the finished installer: a canned runner that behaves, or not
        mktempdir() do d
            bundle = mkpath(joinpath(d, "baysol"))
            write(joinpath(bundle, "baysol.exe"), "exe")
            write(joinpath(mkpath(joinpath(bundle, "lib")), "x.dll"), "dll")
            exe = joinpath(d, "a.exe")
            write(exe, "x")
            function runner(; unpack = true, delete = true, ok = true, small = false,
                keeps = true)
                return function (cmd; timeout = 0)
                    args = cmd.exec
                    dest = args[end][4:end]
                    @test args[2] == "/S" && startswith(args[end], "/D=") && verbatim(cmd)
                    @test occursin(' ', args[1]) && occursin(' ', dest)
                    @test cmd.dir != d && isdir(cmd.dir)
                    if unpack
                        mkpath(dest)
                        cp(bundle, joinpath(dest, "baysol"))
                        small && write(joinpath(dest, "baysol", "lib", "x.dll"), "d")
                    end
                    keep = "--keep" in args
                    (delete && !keep || !keeps && keep) && rm(args[1])
                    return (ok, "out", ok ? 0 : 2)
                end
            end
            smoke(; kw...) = P.nsis_smoke(exe, bundle; wait_gone = 1, kw...)
            @test smoke(run = runner())[1]
            @test !smoke(run = runner(delete = false))[1]            # stayed
            @test !smoke(run = runner(keeps = false))[1]             # --keep deleted it
            @test !smoke(run = runner(unpack = false))[1]            # nothing written
            @test !smoke(run = runner(small = true))[1]              # a size differs
            @test !smoke(run = runner(ok = false))[1]                # status 2
            @test isfile(exe)   # only the copies are ever run or deleted
        end
        # the gates: the preflight rows and make_archive reach the installer on Windows only
        @test [r[2] for r in P.installer_checks(:windows; find = () -> "/n/makensis")] ==
              ["program makensis"]
        @test P.installer_checks(:windows; find = () -> "/n/makensis")[1][1]
        @test !P.installer_checks(:windows; find = () -> nothing)[1][1]
        for os in (:linux, :macos)
            @test isempty(P.installer_checks(os; find = () -> error("never reached")))
        end
        # make_archive per system, with canned runners
        mktempdir() do d
            asked = String[]
            archive = joinpath(d, "a.run")
            mkpath(joinpath(d, "bundle", "baysol"))
            # the stand-in tools write their outputs:
            # the image (the 4th word) and the archive
            ok(cmd) = (push!(asked, string(cmd)); write(cmd.exec[3], "x"); true)
            fuse = joinpath(d, "squashfuse")
            write(fuse, "#!/bin/sh\n")
            tools = (; mksquashfs = "/x/mksquashfs", squashfuse = fuse)
            never(_...) = error("the Windows installer is never reached on Linux")
            P.make_archive(d, archive; os = :linux, run = ok, makensis = never,
                smoke = never,
                squash_tools = () -> tools)
            @test length(asked) == 2 && startswith(asked[1], "`mksquashfs ") &&
                  startswith(asked[2], "`tar ") && !occursin("xz", asked[2])
            @test startswith(read(archive, String), P.linux_run_header()) &&
                  endswith(read(archive, String), "x") && !isfile(archive * ".payload")
            rm(archive)
            @test_throws Dev.Common.ToolError P.make_archive(
                d, archive; os = :linux, run = _ -> true, makensis = never, smoke = never,
                squash_tools = () -> tools,
            )
            @test_throws Dev.Common.ToolError P.make_archive(
                d, archive; os = :linux, run = _ -> false, makensis = never, smoke = never,
                squash_tools = () -> tools,
            )
            # Windows: compile, then test the installer;
            # no makensis is an error, nothing is run
            exe_path = joinpath(d, "baysol-1.2.3-windows-x64.exe")
            folder = mkpath(joinpath(d, "bundle", "baysol"))
            write(joinpath(folder, "baysol.exe"), "x")
            asked = String[]
            okw(cmd) = (push!(asked, string(cmd)); write(exe_path, "x"); true)
            smoked = []
            smoke_ok(f, b) = (push!(smoked, (f, b)); (true, ""))
            P.make_archive(
                d, exe_path; os = :windows, run = okw, makensis = () -> "/n/makensis",
                smoke = smoke_ok,
            )
            @test length(asked) == 1 && occursin("/n/makensis -V2", asked[1]) &&
                  occursin("installer.nsi", asked[1])
            @test smoked == [(exe_path, folder)]
            script = read(joinpath(d, "installer.nsi"), String)
            @test occursin("Name \"BAYSOL 1.2.3\"", script) &&
                  occursin(abspath(folder), script) && occursin(abspath(exe_path), script)
            asked = String[]
            @test_throws Dev.Common.ToolError P.make_archive(
                d, exe_path; os = :windows, run = okw, makensis = () -> nothing,
                smoke = smoke_ok,
            )
            @test isempty(asked)
            # makensis fails, or writes no file: an error
            @test_throws Dev.Common.ToolError P.make_archive(
                d, exe_path; os = :windows, run = _ -> false, makensis = () -> "/n/m",
                smoke = smoke_ok,
            )
            @test_throws Dev.Common.ToolError P.make_archive(
                d, exe_path; os = :windows, run = _ -> true, makensis = () -> "/n/m",
                smoke = smoke_ok,
            )
            # the smoke test of the installer fails: an error
            @test_throws Dev.Common.ToolError P.make_archive(
                d, exe_path; os = :windows, run = okw, makensis = () -> "/n/m",
                smoke = (_, _) -> (false, "it stayed"),
            )
        end
        # live, with a real makensis when there is one (a tiny bundle):
        # the installer unpacks the same files, deletes itself, and
        # keeps itself with --keep (the smoke test does it)
        real = P.Platform.iswindows() ? P.find_makensis() : nothing
        P.Platform.iswindows() && real === nothing &&
            error("install makensis: run `bysl deps`")
        P.Platform.iswindows() ||
            skipped("the real NSIS installer", "makensis builds it on Windows")
        if real !== nothing
            mktempdir() do d
                work = joinpath(d, "work dir")
                mkpath(joinpath(work, "bundle", "baysol", "sub"))
                mkpath(joinpath(work, "bundle", "baysol", "bin"))
                write(joinpath(work, "bundle", "baysol", "bin", "baysol.exe"), "x")
                write(joinpath(work, "bundle", "baysol", "sub", "a.txt"), "y")
                exe = joinpath(work, "baysol-0.0.1-windows-x64.exe")
                P.make_archive(work, exe; os = :windows)   # includes the smoke test
                @test isfile(exe) && filesize(exe) > 10_000
                # a /D= folder NSIS cannot use is refused:
                # status 2, the file stays, no folder
                blocker = joinpath(d, "blocker")
                write(blocker, "x")
                inst = joinpath(d, "bad copy.exe")
                cp(exe, inst)
                ok, _, code = P.smoke_run(
                    P.nsis_run_command(inst, joinpath(blocker, "sub"); keep = false);
                    timeout = 120,
                )
                sleep(1)
                @test !ok && code == 2 && isfile(inst) && !ispath(joinpath(blocker, "sub"))
                # an install into a folder that holds baysol: the first one
                # installs (exit 0), the second is refused with status 4
                # and writes or deletes nothing (sizes and times of every
                # entry are compared before and after), the file stays
                listing(root) = begin
                    out = Tuple{String,Int,Float64}[]
                    for (dir, subs, files) in walkdir(root)
                        for f in vcat(subs, files)
                            p = joinpath(dir, f)
                            size = isdir(p) ? -1 : filesize(p)
                            push!(out, (relpath(p, root), size, mtime(p)))
                        end
                    end
                    sort!(out)
                end
                twice = joinpath(d, "twice folder")
                inst2 = joinpath(d, "twice copy.exe")
                cp(exe, inst2)
                ok1, _, code1 = P.smoke_run(
                    P.nsis_run_command(inst2, twice; keep = true);
                    timeout = 120,
                )
                exe_there = joinpath(twice, "baysol", "bin", "baysol.exe")
                @test ok1 && code1 == 0 && isfile(exe_there)
                before = listing(twice)
                ok2, _, code2 = P.smoke_run(
                    P.nsis_run_command(inst2, twice; keep = true);
                    timeout = 120,
                )
                @test !ok2 && code2 == 4 && isfile(inst2)
                @test listing(twice) == before && length(before) > 3
            end
        end
        # unpack_shipped per system: the command it runs
        mktempdir() do d
            work = mkpath(joinpath(d, "work"))
            src = joinpath(d, "a.run")
            write(src, "x")
            sh_word = "`env BAYSOL_IN_TERMINAL=1 sh "
            # Linux: the canned `.run` twice (the copy, then --keep), then the FUSE mount
            for (os, word, n) in ((:linux, sh_word, 3), (:windows, " /S --keep ", 1))
                log = String[]
                run_(cmd) = begin
                    push!(log, string(cmd))
                    if os === :linux && !startswith(string(cmd), sh_word)
                        # the mount: the program of the image appears at the mount point
                        program = Platform.program(cmd.exec[end], :linux)
                        mkpath(dirname(program))
                        write(program, "b")
                        return true
                    end
                    # a canned `.run`: removes its copy unless --keep
                    if os === :linux && !("--keep" in cmd.exec)
                        rm(cmd.exec[4])
                    end
                    out = mkpath(joinpath(work, "shipped", "baysol"))
                    write(
                        joinpath(mkpath(dirname(Platform.program(out, os))),
                            basename(Platform.program(out, os))),
                        "b",
                    )    # a Windows one is in bin
                    true
                end
                P.unpack_shipped(src, work; os, run = run_)
                @test length(log) == n && occursin(word, log[1])
                @test_throws Dev.Common.ToolError P.unpack_shipped(
                    src, work; os, run = _ -> false,
                )
            end
            # Linux: a copy that is still there after the run is an error
            @test_throws Dev.Common.ToolError P.unpack_shipped(
                src, work; os = :linux, run = _ -> true,
            )
        end

    end
end

# The live Windows installer: its program is a second NSIS build that exits with the
# status in BAYSOL_TEST_EXIT. Silent (`/S`) runs skip the wizard, so only the delete and
# `--keep` are checked here; the wizard's statuses need the GUI path (done by hand).
const FAKE_EXIT_NSI = raw"""
Unicode true
RequestExecutionLevel user
SilentInstall silent
OutFile "@OUT@"
Section
SectionEnd
Function .onInit
  ReadEnvStr $0 BAYSOL_TEST_EXIT
  SetErrorLevel $0
  Quit
FunctionEnd
"""

@testset "the Windows installer deletes itself: a live silent run" begin
    if !Platform.iswindows()
        skipped("the live Windows installer run", "NSIS and a Windows program")
    else
        nsis = P.find_makensis()
        nsis === nothing && error("install makensis: run `bysl deps`")
        mktempdir() do d
            bundle = mkpath(joinpath(d, "bundle", "baysol"))
            exe = joinpath(mkpath(joinpath(bundle, "bin")), "baysol.exe")
            fake = joinpath(d, "fake.nsi")
            write(fake, replace(FAKE_EXIT_NSI, "@OUT@" => exe))
            run(P.nsis_create_command(nsis, fake))
            cp(exe, joinpath(bundle, "baysol-tui.exe"))
            write(joinpath(mkpath(joinpath(bundle, "lib")), "x.dll"), "dll")
            installer = joinpath(d, "baysol-test-windows-x64.exe")
            script = joinpath(d, "installer.nsi")
            write(script, P.nsis_script(bundle, installer; version = "0.0.1"))
            run(P.nsis_create_command(nsis, script))
            @test isfile(installer)
            # one run of a copy of the installer, then a bounded wait for its file
            function live(; keep::Bool = false, nosetup::Bool = false)
                copy = joinpath(mkpath(joinpath(d, "run-$(rand(UInt32))")), "inst.exe")
                cp(installer, copy)
                dest = joinpath(d, "dest $(rand(UInt32))")    # a folder with a space
                cmd = P.nsis_run_command(copy, dest; keep, nosetup, cwd = d)
                ok = success(cmd)
                t0 = time()
                while isfile(copy) && time() - t0 < 60
                    sleep(0.5)
                end
                return (ok, copy, dest)
            end
            ok, copy, dest = live()
            @test ok && !isfile(copy)                  # /S: installed and deleted
            @test isfile(joinpath(dest, "baysol", "bin", "baysol.exe"))
            ok, copy, _ = live(nosetup = true)
            @test ok && !isfile(copy)                  # /NOSETUP: deleted at once
            ok, copy, _ = live(keep = true)
            @test ok && isfile(copy)                   # --keep: never deleted
        end
    end
end

# the payload of a `.run`: a plain tar archive of the folder `baysol` in `dir`
function tar_payload(payload, dir)
    force = Platform.iswindows() ? ["--force-local"] : String[]    # GNU tar of Windows
    return P.rc(`tar $force -czf $payload -C $dir baysol`)
end

@testset "the shipped archive is unpacked like a user does it" begin
    withenv("BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE" => "1") do
        if !Platform.islinux()
            skipped("the shipped .run is unpacked and its image mounted",
                "Linux only: the SquashFS image is mounted through FUSE")
            return
        end
        foreach(need_tool, ("sh", "tar", "tail", "mksquashfs", "squashfuse"))
        old_path = tools_on_path!()
        mktempdir() do d
            work = mkpath(joinpath(d, "work"))
            # a real .run made like make_archive makes it
            begin
                bundle = mkpath(joinpath(d, "bundle"))
                mkpath(joinpath(bundle, "baysol"))
                write(Platform.program(joinpath(bundle, "baysol"), :linux), "x")
                archive = joinpath(d, "a.run")
                P.make_archive(d, archive; os = :linux)
                @test isfile(archive)
                out = P.unpack_shipped(archive, work; os = :linux)
                @test out == joinpath(work, "shipped", "baysol") &&
                      isfile(Platform.program(out, :linux))
                # no program at all
                empty = mkpath(joinpath(d, "bundle2", "baysol"))
                write(joinpath(empty, "README"), "x")
                archive2 = joinpath(d, "empty.run")
                payload2 = joinpath(d, "empty.payload")
                @test tar_payload(payload2, joinpath(d, "bundle2"))
                P.write_run(archive2, payload2)
                @test_throws Dev.Common.ToolError P.unpack_shipped(
                    archive2, work; os = :linux,
                )
            end
        end
        restore_path!(old_path)

    end
end

@testset "the Linux .run file: header, build and a real run" begin
    # the header's skip is its own length (a fixed point), written without zero padding
    header = P.linux_run_header()
    @test !occursin("@SKIP@", header) && startswith(header, "#!/bin/sh\n")
    skip = parse(Int, match(r"^skip=(\d+)$"m, header)[1])
    @test skip == ncodeunits(header) && isascii(header) && endswith(header, "exit \$rc\n")
    @test !occursin(r"^skip=0\d"m, header)
    @test P.linux_run_header("a @SKIP@ b") == "a 5 b"
    @test_throws Dev.Common.ToolError P.linux_run_header("no placeholder")
    @test count(==('\n'), header) < 260  # the install hints of every manager are in it
    old_in_terminal = get(ENV, "BAYSOL_IN_TERMINAL", nothing)
    # the real runs below never relaunch (WSLg sets DISPLAY)
    ENV["BAYSOL_IN_TERMINAL"] = "1"
    # a tiny .run from a tiny payload: header, then the payload bytes, mode 755
    mktempdir() do d
        payload = joinpath(d, "p.tar")
        bytes = UInt8[0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00, 0x00, 0xff, 0x0a]
        write(payload, bytes)
        run_file = joinpath(d, "a.run")
        P.write_run(run_file, payload)
        blob = read(run_file)
        @test blob[1:skip] == Vector{UInt8}(codeunits(header)) &&
              blob[(skip+1):end] == bytes
        if Platform.iswindows()
            skipped("the mode 755 of the .run file", "Windows files carry no Unix mode")
        else
            @test filemode(run_file) & 0o777 == 0o755
        end
    end
    sh = need_tool("sh")
    foreach(need_tool, ("tar", "tail"))
    sp = Platform.posix_path
    shcmd(f, args...) = Cmd([sh, sp(f), String[sp(a) for a in args]...])
    old_path = tools_on_path!()
    # a file stands for /dev/fuse and a stand-in fusermount3 is on the PATH: the header
    # checks both, and the machine that runs the tests may have neither
    fuse_root = mktempdir()
    devfile = joinpath(fuse_root, "fuse-device")
    write(devfile, "")
    fshims = Shims(joinpath(fuse_root, "shims"); log = joinpath(fuse_root, "shim.log"))
    fake!(fshims, joinpath(fuse_root, "fbin"), "fusermount3", [rule(["log"])])
    # the libraries the header looks for (`ldconfig -p`)
    fake!(fshims, joinpath(fuse_root, "fbin"), "ldconfig",
        [rule([
            "print",
            "libfuse3.so.4 (libc6,x86-64) => /usr/lib64/libfuse3.so.4
libatomic.so.1 (libc6,x86-64) => /usr/lib64/libatomic.so.1
",
        ])])
    ENV["PATH"] = tools_path(joinpath(fuse_root, "fbin"))
    write_fuse_run(f, p) = P.write_run(f, p; device = devfile)
    skip_dev = ncodeunits(P.linux_run_header(; device = devfile))
    begin
        mktempdir() do d
            bundle = mkpath(joinpath(d, "bundle", "baysol"))
            write(joinpath(bundle, "baysol"), "program")
            payload = joinpath(d, "p.tar")
            @test tar_payload(payload, joinpath(d, "bundle"))
            good = joinpath(d, "good.run")
            write_fuse_run(good, payload)
            fresh(name) = (f = joinpath(d, name); cp(good, f); f)
            read_ok(cmd) = success(pipeline(cmd; stdout = devnull, stderr = devnull))
            # unpack into DIR, then the file is gone
            f = fresh("one.run")
            dest = joinpath(d, "dest one")      # a folder name with a space
            @test read_ok(shcmd(f, "--no-setup", dest))
            @test read(joinpath(dest, "baysol", "baysol"), String) == "program"
            @test !ispath(f)
            # --keep: the file stays
            f = fresh("two.run")
            dest = joinpath(d, "dest-two")
            @test read_ok(shcmd(f, "--keep", "--no-setup", dest))
            @test isfile(joinpath(dest, "baysol", "baysol")) && isfile(f)
            # --keep after DIR is a switch, not the DIR
            f = fresh("two-b.run")
            dest = joinpath(d, "dest-two-b")
            @test read_ok(shcmd(f, dest, "--no-setup", "--keep"))
            @test isfile(joinpath(dest, "baysol", "baysol")) && isfile(f)
            @test !ispath(joinpath(d, "--keep"))
            # DIR defaults to the current folder (the file is run by its relative name)
            f = fresh("three.run")
            here = mkpath(joinpath(d, "here"))
            @test read_ok(Cmd(shcmd("../three.run", "--no-setup"); dir = here))
            @test isfile(joinpath(here, "baysol", "baysol")) && !ispath(f)
            # --help prints the usage and touches nothing
            f = fresh("four.run")
            out = read(shcmd(f, "--help"), String)
            @test occursin("usage:", out) && occursin("tar -x", out) && isfile(f)
            # a corrupt payload: exit 1, the file stays
            f = joinpath(d, "bad.run")
            write_fuse_run(f, payload)
            data = read(f)
            data[end-7] ⊻= 0xff  # a byte of the gzip CRC32: the check fails
            write(f, data)
            err = joinpath(d, "err.txt")
            bad = run(
                pipeline(ignorestatus(shcmd(f, joinpath(d, "dest-bad")));
                    stdout = devnull, stderr = err),
            )
            @test bad.exitcode == 1
            @test isfile(f) && occursin("kept", read(err, String))

            # --- the wizard as a child: the file goes only after it exited with 0
            # the fake `baysol` is a Julia shim behind an sh launcher: it logs, checks that
            # the .run file is still there, and ends as the rules of each run say
            fake_root = mkpath(joinpath(d, "fake-bundle"))
            wiz = Shims(joinpath(d, "wizard-shim"))
            fake!(wiz, joinpath(fake_root, "baysol"), "baysol")
            fake_payload = joinpath(d, "fake.tar")
            @test tar_payload(fake_payload, fake_root)
            fake_good = joinpath(d, "fake-good.run")
            write_fuse_run(fake_good, fake_payload)
            fake_n = Ref(0)
            function with_child(args...; rc = 0, signal = "", good = fake_good)
                fake_n[] += 1
                f = joinpath(d, "fake-$(fake_n[]).run")
                cp(good, f)
                dest = joinpath(d, "fake-dest-$(fake_n[])")
                wiz.log = joinpath(d, "fake-$(fake_n[]).log")
                rules!(
                    wiz,
                    "baysol",
                    [
                        rule(["log", "child-start {args}"],
                            ["log_exists", f, "child-run-present", "child-run-gone"],
                            (
                                isempty(signal) ? Any[] : Any[["kill", parse(Int, signal)]]
                            )...,
                            ["sleep", 0.3], ["log", "child-end"]; rc),
                    ],
                )
                p = run(
                    pipeline(ignorestatus(shcmd(f, args..., dest));
                        stdout = devnull, stderr = devnull),
                )
                return (; code = p.exitcode, kept = isfile(f), dest,
                    log = shim_log(wiz))
            end
            started = "child-start setup --installer"
            r = with_child()
            @test r.code == 0 && !r.kept && isdir(joinpath(r.dest, "baysol"))
            # the file was there while the wizard ran, and is gone after it ended
            @test r.log == [started, "child-run-present", "child-end"]
            for rc in (23, 22, 130, 1)
                r = with_child(; rc)
                @test r.code == rc && r.kept && last(r.log) == "child-end"
            end
            for sig in ("9", "6")   # killed, aborted: the file stays
                r = with_child(; signal = sig)
                @test r.code != 0 && r.kept && r.log == [started, "child-run-present"]
            end
            r = with_child("--keep")
            @test r.code == 0 && r.kept && last(r.log) == "child-end"
            r = with_child("--keep"; rc = 23)
            @test r.code == 23 && r.kept
            r = with_child("--no-setup")
            @test r.code == 0 && !r.kept && isempty(r.log)
            @test isdir(joinpath(r.dest, "baysol"))
            r = with_child("--no-setup", "--keep")
            @test r.code == 0 && r.kept && isempty(r.log)
            # a failed unpack starts no wizard and keeps the file
            fake_bad = joinpath(d, "fake-bad.run")
            write_fuse_run(fake_bad, fake_payload)
            data = read(fake_bad)
            data[end-7] ⊻= 0xff  # a byte of the gzip CRC32: the check fails
            write(fake_bad, data)
            r = with_child(; good = fake_bad)
            @test r.code == 1 && r.kept && isempty(r.log)
            # a wizard that cannot start (no execute bit) keeps the file
            fake_dead = joinpath(d, "dead-bundle")
            dead_exe = joinpath(mkpath(joinpath(fake_dead, "baysol")), "baysol")
            write(dead_exe, "#!/bin/sh\n")
            chmod(dead_exe, 0o644)
            dead_payload = joinpath(d, "dead.tar")
            @test tar_payload(dead_payload, fake_dead)
            dead_run = joinpath(d, "dead.run")
            write_fuse_run(dead_run, dead_payload)
            if Platform.iswindows()
                skipped("a wizard without the execute bit keeps the file",
                    "Git Bash starts any file that begins with #!; there is no mode bit")
            else
                r = with_child(; good = dead_run)
                @test r.code != 0 && r.kept && isempty(r.log)
            end
            # the usage names the switch; the script arms no timer or scheduler
            @test occursin("--no-setup", read(shcmd(fake_good, "--help"), String))
            @test !occursin(r"\b(sleep|cron|systemd|nohup)\b", header)

            # --- relaunch in a terminal: PATH shims stand in for the mechanisms
            tool_dirs = isolated_tools(joinpath(d, "tools"),
                ("sh", "env", "tail", "tar", "gzip", "mktemp", "sed", "rm", "chmod",
                    "mkdir", "cat"))
            logf = joinpath(d, "launch.log")
            # a launcher that records itself and its arguments, then runs the command
            function shim(dir, name; fail = false, exec = Any[["exec_args", false]])
                s = Shims(joinpath(d, "shims", basename(dir), name); log = logf)
                body = Any[["log", "launcher:$name"], ["log_args", "arg:"]]
                fake!(s, dir, name, [fail ? rule(body...; rc = 1) : rule(body..., exec...)])
            end
            # the stand-in for the -e style launchers: drop the -e, run the rest
            dash_e = Any[["exec_args", true]]
            # gio launch FILE: log the desktop file, then run its Exec line as a desktop
            # does (undo the file-level escapes, then the shell reads the quoted words)
            gio_exec = Any[["gio_exec"]]
            enter = joinpath(d, "enter.txt")
            write(enter, "\n")
            function relaunch(f, args...; shims, term = nothing, display = ":0",
                wayland = nothing, guard = nothing, wait = nothing, home = d,
                setup = false)
                rm(logf; force = true)
                out = joinpath(d, "out.txt")
                extra = setup ? String[] : ["--no-setup"]
                cmd = addenv(shcmd(f, args..., extra...),
                    "PATH" => join(
                        [tool_dirs; shims; [joinpath(fuse_root, "fbin")]],
                        Platform.PATH_SEP,
                    ),
                    "HOME" => home,
                    "TERMINAL" => term, "DISPLAY" => display,
                    "WAYLAND_DISPLAY" => wayland, "BAYSOL_IN_TERMINAL" => guard,
                    "BAYSOL_RUN_WAIT" => wait)
                p = run(
                    pipeline(ignorestatus(cmd); stdin = enter, stdout = out,
                        stderr = out),
                )
                log = isfile(logf) ? readlines(logf) : String[]
                return p.exitcode, read(out, String), log
            end
            all_shims = joinpath(d, "all")
            shim(all_shims, "myterm"; exec = dash_e)
            shim(all_shims, "xdg-terminal-exec")
            shim(all_shims, "x-terminal-emulator"; exec = dash_e)
            shim(all_shims, "gio"; exec = gio_exec)
            weird = joinpath(d, "my dir")
            mkpath(weird)
            # a double quote cannot be in a Windows file name
            q = Platform.iswindows() ? "" : "\"q\" "
            Platform.iswindows() && skipped("a double quote in the .run file name",
                "Windows file names cannot hold it")
            name = joinpath(weird, "we ird $(q)\$x's.run")
            dest = joinpath(d, "de st $(q)\$y")
            fresh_at(path) = (cp(good, path; force = true); path)

            # 1. $TERMINAL first; arguments and the path with spaces arrive unchanged
            f = fresh_at(name)
            code, out, log = relaunch(f, "--keep", dest; shims = [all_shims],
                term = "myterm")
            @test code == 0 && log[1] == "launcher:myterm" &&
                  count(startswith("launcher:"), log) == 1
            @test "arg:env" in log && "arg:sh" in log && "arg:$(slash(f))" in log &&
                  "arg:--keep" in log && "arg:$(slash(dest))" in log
            @test isfile(joinpath(dest, "baysol", "baysol")) && isfile(f)
            @test occursin("Press Enter to close this window.", out) &&
                  occursin("kept $(slash(f))", out)
            # without --keep the relaunched run removes the file and still waits
            f = fresh_at(name)
            code, out, log = relaunch(f, dest; shims = [all_shims], term = "myterm")
            @test code == 0 && !ispath(f) && occursin("Press Enter", out) &&
                  occursin("removed $(slash(f))", out)
            # $TERMINAL set but not found: the next mechanism (xdg-terminal-exec)
            f = fresh_at(name)
            code, out, log = relaunch(f, "--keep", dest; shims = [all_shims],
                term = "no-such-terminal")
            @test log[1] == "launcher:xdg-terminal-exec" && code == 0
            # a launcher that fails: the next one is tried
            only_x = joinpath(d, "failing")
            shim(only_x, "xdg-terminal-exec"; fail = true)
            shim(only_x, "x-terminal-emulator"; exec = dash_e)
            code, out, log = relaunch(f, "--keep", dest; shims = [only_x])
            @test "launcher:xdg-terminal-exec" in log &&
                  "launcher:x-terminal-emulator" in log
            # 3. x-terminal-emulator alone (and WAYLAND_DISPLAY instead of DISPLAY)
            only_xte = joinpath(d, "xte")
            shim(only_xte, "x-terminal-emulator"; exec = dash_e)
            code, out, log = relaunch(f, "--keep", dest; shims = [only_xte],
                display = nothing, wayland = "wayland-0")
            @test log[1] == "launcher:x-terminal-emulator" && "arg:-e" in log && code == 0
            # 4. gio launch of a temporary .desktop file, quoted for any path
            only_gio = joinpath(d, "giodir")
            shim(only_gio, "gio"; exec = gio_exec)
            f = fresh_at(name)
            code, out, log = relaunch(f, dest; shims = [only_gio])
            @test log[1] == "launcher:gio" && "arg:launch" in log
            @test "Terminal=true" in log && "Type=Application" in log &&
                  any(startswith("Exec=env BAYSOL_IN_TERMINAL=1"), log)
            desktop = only(filter(startswith("desktop:"), log))[9:end]
            @test !ispath(desktop) && !ispath(dirname(desktop))
            @test code == 0 && !ispath(f) && isfile(joinpath(dest, "baysol", "baysol"))
            @test occursin("Press Enter", out)
            # the loop guard: a set BAYSOL_IN_TERMINAL never relaunches (no waiting either)
            f = fresh_at(name)
            code, out, log = relaunch(f, "--keep", dest; shims = [all_shims],
                term = "myterm", guard = "1")
            @test code == 0 && isempty(log) && !occursin("Press Enter", out) && isfile(f)
            # no graphical session: no relaunch
            code, out, log = relaunch(f, "--keep", dest; shims = [all_shims],
                term = "myterm", display = nothing)
            @test code == 0 && isempty(log) && !occursin("Press Enter", out)
            # nothing available: exit 1, the file stays, one line in the log
            f = fresh_at(name)
            home = mkpath(joinpath(d, "home"))
            code, out, log = relaunch(f, dest; shims = String[], home)
            @test code == 1 && isfile(f) && isempty(log)
            lines = readlines(joinpath(home, "baysol-install.log"))
            @test length(lines) == 1 && occursin("no terminal could be opened", lines[1])
            @test occursin("no terminal could be opened", out)
            # the relaunched run waits also after a failure, and keeps the file
            code, out, log = relaunch(joinpath(d, "bad.run"), joinpath(d, "dest-bad2");
                shims = String[], guard = "1", wait = "1")
            @test occursin("kept", out) && occursin("Press Enter", out) &&
                  isfile(joinpath(d, "bad.run"))
        end
    end
    restore_path!(old_path)
    rm(fuse_root; recursive = true, force = true)
    old_in_terminal === nothing ? delete!(ENV, "BAYSOL_IN_TERMINAL") :
    (ENV["BAYSOL_IN_TERMINAL"] = old_in_terminal)
end

@testset "the smoke fits build their buffers from the recipes and custom rows" begin
    recipes = JSON3.read(
        read(joinpath(Dev.Common.root(), "test", "fixtures", "buffer",
            "recipes.json"), String),
    )
    kinds(f) = [r["kind"] for r in JSON3.read(read(f, String))["solutes"]]
    mktempdir() do d
        write(joinpath(d, "buffer.json"),
            JSON3.write(Dict("solutes" => [], "pH" => 7.0, "sigmaPh" => 0.1)))
        P.smoke_buffer(d, ("custom",), recipes)
        @test kinds(joinpath(d, "buffer.json")) ==
              ["custom-nonbio", "custom-nonbio", "custom-polymer", "custom-polymer"]
        P.smoke_buffer(d, ("recipe", "SEC buffer"), recipes)
        @test kinds(joinpath(d, "buffer.json")) == ["nonbiological", "polymer", "polymer"]
        @test JSON3.read(read(joinpath(d, "buffer.json"), String))["pH"] == 7.0
        @test_throws Dev.Common.ToolError P.smoke_buffer(d, ("recipe", "nope"), recipes)
    end
    @test all(c -> c.id in P.WORKLOAD, P.SMOKE_CASES)
    @test allunique(c.name for c in P.SMOKE_CASES)
    @test occursin(P.SMOKE_CRASH, "MethodError: no method") &&
          !occursin(P.SMOKE_CRASH, "R-hat 1.02 above the gate")
end

@testset "the macOS launcher finds its window by a unique title" begin
    text = P.MACOS_LAUNCHER
    @test startswith(text, "#!/bin/zsh")
    @test occursin("name of w contains", text) && !occursin("tty of tab", text)
    @test occursin("baysol-launch-", text)
    # the window is closed by its id, only when it has one tab and the program ended well
    @test occursin("close w saving no", text) && occursin("(count of tabs of w) is 1", text)
    Platform.ismacos() ? @test(P.launcher()[2] == text) :
    skipped("the launcher of this system is the macOS one", "macOS only")
    # The window closes for the statuses that need nothing read: 0 (clean end), 130 (^c)
    # and 22 (uninstalled). 23 (a cancelled `setup --installer`) keeps it open: the
    # installer prints there that the image and its file stay. 1 and the rest stay too.
    cond = match(r"if \[\[ \$window == <-> && \( (.*?) \) \]\]; then", text)
    @test cond !== nothing
    codes = [parse(Int, m[1]) for m in eachmatch(r"\$code == (\d+)", cond[1])]
    @test Set(codes) == Set([0, 130, 22])
    @test !(23 in codes) && !(1 in codes)
end

@testset "bundle icons: its own system's icon only, at the bundle root" begin
    function bundle(; ico = nothing, icns = nothing, sizes = String[], icons = false,
        deep = true)
        d = mktempdir()
        ico === nothing || write(joinpath(d, "baysol.ico"), ico)
        icns === nothing || write(joinpath(d, "baysol.icns"), icns)
        icons && mkpath(joinpath(d, "icons"))
        for sz in sizes
            mkpath(joinpath(d, "icons", "hicolor", sz))
            write(joinpath(d, "icons", "hicolor", sz, "baysol.png"), "png")
        end
        if deep   # third-party files inside the runtime folders are never looked at
            for rel in ("julia/share/julia/icon.png", "julia/share/julia/favicon.ico",
                "lib/pytools/site-packages/x/app.icns", "lib/pytools/icons/hicolor/a.png")
                mkpath(joinpath(d, dirname(rel)))
                write(joinpath(d, rel), "x")
            end
        end
        return d
    end
    probs = P.bundle_icon_problems
    @test P.icon_file(:windows) == "baysol.ico" && P.icon_file(:macos) == "baysol.icns"
    @test P.icon_file(:linux) == "icons" && P.icon_file() == P.icon_file(Platform.os())
    # ok cases (the third-party icon files deep inside are ignored)
    @test isempty(probs(bundle(; ico = "i"), :windows))
    @test isempty(probs(bundle(; icns = "i"), :macos))
    @test isempty(probs(bundle(; sizes = ["16x16", "512x512@2"]), :linux))
    @test P.check_bundle_icons(bundle(; ico = "i"), :windows)
    # its own icon missing or empty
    for (b, os) in ((bundle(), :windows), (bundle(), :macos), (bundle(), :linux),
        (bundle(; icons = true), :linux))
        p = probs(b, os)
        @test length(p) == 1 && occursin("has no icon", p[1])
    end
    @test occursin("is empty", only(probs(bundle(; ico = ""), :windows)))
    @test occursin("is empty", only(probs(bundle(; icns = ""), :macos)))
    b = bundle(; sizes = ["16x16", "32x32"])
    write(joinpath(b, "icons", "hicolor", "32x32", "baysol.png"), "")
    p = probs(b, :linux)
    @test length(p) == 1 && occursin("is empty", p[1]) && occursin("32x32", p[1])
    # a foreign icon entry at the root is an error, each one
    @test occursin("baysol.icns", only(probs(bundle(; ico = "i", icns = "x"), :windows)))
    p = probs(bundle(; ico = "i", icons = true), :windows)
    @test length(p) == 1 && occursin("icons", p[1])
    @test occursin("baysol.ico", only(probs(bundle(; icns = "i", ico = "x"), :macos)))
    @test occursin("icons", only(probs(bundle(; icns = "i", icons = true), :macos)))
    @test occursin("baysol.ico",
        only(probs(bundle(; sizes = ["16x16"], ico = "x"), :linux)))
    @test occursin("baysol.icns",
        only(probs(bundle(; sizes = ["16x16"], icns = "x"), :linux)))
    @test length(probs(bundle(; ico = "i", icns = "x", icons = true), :windows)) == 2
    @test_throws Dev.Common.ToolError P.check_bundle_icons(bundle(; icns = "x"), :windows)
    err = try
        P.check_bundle_icons(bundle(; ico = "i", icns = "x"), :windows)
    catch e
        sprint(showerror, e)
    end
    @test occursin("baysol.icns", err) && occursin("windows", err)
    @test probs(bundle(), :other) == ["no icon rule for the system other"]
    # the build of this system packs a bundle that passes
    mktempdir() do dir
        P.pack_icon(joinpath(dir, P.icon_file()), joinpath(Dev.Common.root(), "icons"))
        @test isempty(probs(dir, Platform.os() === :other ? :linux : Platform.os()))
    end
end

@testset "the archive name of each system, one archive each" begin
    @test P.archive_name("0.5.2", "linux", "x64") == "baysol-0.5.2-linux-x64.run"
    @test P.archive_name("0.5.2", "linux", "arm64") == "baysol-0.5.2-linux-arm64.run"
    @test P.archive_name("0.5.2", "windows", "x64") == "baysol-0.5.2-windows-x64.exe"
    @test P.archive_name("0.5.2", "macos", "arm64") == "baysol-0.5.2-macos-arm64.dmg"
    @test startswith(P.this_archive(), "baysol-$(P.semver())-$(P.archive_os())-")

    # the header: a plain tar archive (the image is compressed already), a fixed point of
    # @SKIP@
    h = P.linux_run_header()
    @test occursin("tar -xzf - -C", h) && occursin("sh, tail, tar, gzip and FUSE", h)
    @test !occursin("xz-utils", h) && !occursin(r" xz", h)
    m = match(r"skip=(\d+)", h)
    @test m !== nothing && parse(Int, m[1]) == ncodeunits(h)
    @test !occursin("@", replace(h, r"\$@|\"\$@\"|\$\{@" => ""))

    # the header checks the FUSE device, then tar, tail and fuse3, before it unpacks
    # anything
    @test P.RUN_TOOLS == ["tar", "tail", "gzip", "fuse3", "libatomic"]
    @test occursin("fusermount3", h) && occursin("Install them now with that", h)
    @test occursin("[ ! -e '/dev/fuse' ]", h)
    @test findfirst("'/dev/fuse'", h)[1] < findfirst("have_tool() {", h)[1]
    sh = need_tool("sh")
    mktempdir() do d
        # a file stands for the FUSE device (the test machine may have none)
        dev = joinpath(d, "fuse-device")
        write(dev, "")
        run_file = joinpath(d, "x.run")
        write(run_file, P.linux_run_header(; device = dev))
        @test success(`$sh -n $(Platform.posix_path(run_file))`)
        out = joinpath(d, "out")
        # runs the script `f` with the arguments and the PATH `path`: (status, out, err)
        function run_sh(f, args, path)
            so, se = joinpath(d, "stdout.txt"), joinpath(d, "stderr.txt")
            cmd = addenv(`$sh $(Platform.posix_path(f)) $args`, "PATH" => path,
                "BAYSOL_IN_TERMINAL" => "1")
            code = run(pipeline(ignorestatus(cmd); stdin = devnull, stdout = so,
                stderr = se)).exitcode
            return code, read(so, String), read(se, String)
        end
        # nothing on the PATH: the header names tar, tail and fuse3 with the reason, and
        # stops (stdin is not a terminal: it asks nothing and unpacks nothing)
        empty = mkpath(joinpath(d, "empty"))
        code, so, se = run_sh(run_file, [Platform.posix_path(out)], empty)
        @test code == 1 && occursin("missing: tar tail gzip fuse3 libatomic", se) &&
              occursin("FUSE (fusermount3, libfuse3)", se) && occursin("still missing:", se)
        @test !occursin("Install them now", se) && !occursin("unpacked", so)
        @test !isdir(out) && isfile(run_file)
        # no FUSE device: stops first, with the reason, though every tool is there
        bin = joinpath(d, "fakebin")
        shims = Shims(joinpath(d, "shims"); log = joinpath(d, "shim.log"))
        for name in ("tar", "tail", "gzip", "fusermount3")
            fake!(shims, bin, name, [rule(["log"])])
        end
        fake!(
            shims,
            bin,
            "ldconfig",
            [rule([
                "print",
                "libfuse3.so.4 (libc6,x86-64) => /usr/lib64/libfuse3.so.4
libatomic.so.1 (libc6,x86-64) => /usr/lib64/libatomic.so.1
",
            ])],
        )
        nodev_file = joinpath(d, "nodev.run")
        write(nodev_file, P.linux_run_header(; device = joinpath(d, "no-such-fuse")))
        code, so, se = run_sh(nodev_file, [Platform.posix_path(out)], tools_path(bin))
        @test code == 1 && occursin("cannot be written", se) && !occursin("missing:", se)
        @test !isdir(out) && isempty(shim_log(shims))
        # all present: it unpacks (the fakes stand for tar and tail) and keeps the file
        code, so, se = run_sh(run_file, ["--keep", "--no-setup",
            Platform.posix_path(out)], tools_path(bin))
        @test code == 0 && occursin("unpacked into", so) && occursin("kept", so)
        @test isdir(out) && isfile(run_file)
        logged = shim_log(shims)
        @test any(startswith("tail "), logged) && any(startswith("tar "), logged)
        # the install hint per distribution: the generated text, run without a terminal
        osr = joinpath(d, "os-release")
        for (id, head) in (("ubuntu", "apt-get install -y"), ("fedora", "dnf install -y"),
            ("arch", "pacman -S --needed --noconfirm"),
            ("opensuse-tumbleweed", "zypper --non-interactive install"),
            ("alpine", "apk add"))
            write(osr, "ID=$id\n")
            text = Platform.sh_missing_tools(P.RUN_TOOLS;
                osrelease = Platform.posix_path(osr), offer = true)
            script = joinpath(d, "hint-$id")
            write(script, "#!/bin/sh\n" * text)
            @test success(`$sh -n $(Platform.posix_path(script))`)
            code, so, se = run_sh(script, String[], empty)
            @test code == 1 && occursin("$head tar coreutils gzip fuse3", se)
            @test !occursin("Install them now", se)
        end
    end

    # the Windows installer always compresses the installed files (compact.exe), after the
    # files are installed and before the setup
    comp = P.nsis_script("C:/b/baysol", "C:/o/x.exe"; version = "0.5.2")
    @test occursin("compact.exe", comp) && occursin("/EXE:LZX", comp)
    @test !occursin("@COMPRESS@", comp)
    @test findfirst("File /r", comp)[1] < findfirst("/EXE:LZX", comp)[1] <
          findfirst("setup --installer", comp)[1]
    @test !occursin("@BS@", comp)
    # a compact.exe that cannot run or fails: the folder this run made is removed, status 3,
    # and nothing goes on to the wizard
    tail = comp[findfirst("/EXE:LZX", comp)[1]:end]
    @test occursin("\$R0 != \"0\"", tail) && occursin("\$Made = 1", tail)
    @test occursin("RMDir /r \"\$INSTDIR\\baysol\"", tail)
    @test occursin("SetErrorLevel 3", tail)
    @test findfirst("SetErrorLevel 3", tail)[1] < findfirst("setup --installer", tail)[1]

    # the squashfs payload: the launcher, the image, squashfuse (the tools are stand-ins)
    mktempdir() do d
        bundle = mkpath(joinpath(d, "bundle"))
        mkpath(joinpath(bundle, "baysol"))
        write(joinpath(bundle, "baysol", "baysol"), "x")
        fuse = joinpath(d, "squashfuse")
        write(fuse, "#!/bin/sh\n")
        chmod(fuse, 0o755)
        seen = String[]
        run(cmd) = (push!(seen, string(cmd)); write(cmd.exec[3], "img"); true)
        tools = (; mksquashfs = "/x/mksquashfs", squashfuse = fuse)
        stage = P.stage_squash_payload(
            bundle, joinpath(d, "stage"); run, tools, needed = _ -> String[],
        )
        @test isfile(joinpath(stage, "baysol", "baysol.sqsh"))
        @test isfile(joinpath(stage, "baysol", "squashfuse"))
        @test read(joinpath(stage, "baysol", "baysol"), String) == P.LINUX_SQUASH_LAUNCHER
        if Platform.iswindows()
            skipped("the launcher of the squashfs payload is executable",
                "Windows files have no execute mode bit")
        else
            @test (filemode(joinpath(stage, "baysol", "baysol")) & 0o111) != 0
        end
        @test occursin("-comp zstd", seen[1]) && occursin("-all-root", seen[1])
        @test_throws Dev.Common.ToolError P.stage_squash_payload(
            bundle, joinpath(d, "s2"); run,
            tools = (; mksquashfs = nothing, squashfuse = fuse),
        )
        @test_throws Dev.Common.ToolError P.stage_squash_payload(
            bundle, joinpath(d, "s3"); run,
            tools = (; mksquashfs = "/x", squashfuse = nothing),
        )
        # a squashfuse that needs a library outside the allowed set is refused, with the
        # libraries named and the hint; the developer's variable lets it through
        dyn = (; mksquashfs = "/x/mksquashfs", squashfuse = fuse)
        lib = _ -> ["liblzo2.so.2"]
        err = try
            P.stage_squash_payload(bundle, joinpath(d, "dyn"); run, tools = dyn,
                needed = lib, env = Dict{String,String}())
            nothing
        catch e
            e
        end
        @test err isa Dev.Common.ToolError
        @test occursin("liblzo2.so.2", err.message)
        @test occursin("BAYSOL_SQUASHFUSE", err.message)
        ok = P.stage_squash_payload(bundle, joinpath(d, "dyn-ok"); run, tools = dyn,
            needed = lib, env = Dict("BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE" => "1"))
        @test isfile(joinpath(ok, "baysol", "squashfuse"))
        # a second squashfuse (libfuse3.so.4) is shipped beside the first, checked the same
        fuse4 = joinpath(d, "squashfuse4")
        write(fuse4, "#!/bin/sh\n")
        two = (; mksquashfs = "/x/mksquashfs", squashfuse = fuse, squashfuse4 = fuse4)
        s2 = P.stage_squash_payload(bundle, joinpath(d, "two"); run, tools = two,
            needed = _ -> String[], env = Dict{String,String}())
        @test isfile(joinpath(s2, "baysol", "squashfuse-fuse4"))
        @test isfile(joinpath(s2, "baysol", "squashfuse"))
        # none given: none shipped
        @test !isfile(joinpath(ok, "baysol", "squashfuse-fuse4"))
        err4 = try
            P.stage_squash_payload(bundle, joinpath(d, "two-bad"); run, tools = two,
                needed = p -> p == fuse4 ? ["liblzo2.so.2"] : String[],
                env = Dict{String,String}())
            nothing
        catch e
            e
        end
        @test err4 isa Dev.Common.ToolError && occursin("liblzo2.so.2", err4.message)
        # the payload holds the notices and the sources
        for name in ("squashfuse.txt", "zstd.txt", "NOTICE.txt", "SOURCES.txt")
            @test isfile(joinpath(ok, "baysol", "licenses", name))
        end
        sources = read(joinpath(ok, "baysol", "licenses", "SOURCES.txt"), String)
        @test occursin("9ec44b8ee6309e09bdcdeba422edc745e876db1", sources)
        @test occursin("libfuse3.so.3", sources) && occursin("configure", sources)
    end
    @test P.find_squash_tools(;
        which = _ -> nothing,
        env = Dict("BAYSOL_SQUASHFUSE" => ""),
    ) ==
          (; mksquashfs = nothing, squashfuse = nothing, squashfuse4 = nothing)
    mktempdir() do d
        f4 = joinpath(d, "fuse4")
        write(f4, "x")
        @test P.find_squash_tools(; which = _ -> nothing,
            env = Dict("BAYSOL_SQUASHFUSE_FUSE4" => f4)).squashfuse4 == f4
        @test P.find_squash_tools(; which = _ -> nothing,
            env = Dict("BAYSOL_SQUASHFUSE_FUSE4" => joinpath(d, "none"))).squashfuse4 ===
              nothing
    end
    none = () -> (; mksquashfs = "/m", squashfuse = nothing)
    @test [r[1] for r in P.squash_checks(:linux; find = none, x64 = true)] ==
          [true, false, false]
    # the libfuse3.so.4 build is needed on x86-64 only
    @test [r[1] for r in P.squash_checks(:linux; find = none, x64 = false)] ==
          [true, false, true]
    both = () -> (; mksquashfs = "/m", squashfuse = "/s", squashfuse4 = "/s4")
    @test all(r[1] for r in P.squash_checks(:linux; find = both, x64 = true))
    rows = P.squash_checks(:linux; find = none, x64 = true)
    @test [r[1] for r in rows] == [true, false, false]
    @test isempty(P.squash_checks(:macos)) && isempty(P.squash_checks(:windows))
end

@testset "the dynamic libraries of a squashfuse (readelf output, fake runner)" begin
    fake(dyn, ver) = cmd -> occursin("--version-info", string(cmd)) ? ver : dyn
    static = fake("There is no dynamic section in this file.\n", "")
    @test P.dynamic_libraries_problems("x"; run = static) == String[]
    needed = """
    Dynamic section at offset 0x2d00 contains 3 entries:
     0x0000000000000001 (NEEDED)             Shared library: [libfuse3.so.3]
     0x0000000000000001 (NEEDED)             Shared library: [libpthread.so.0]
     0x0000000000000001 (NEEDED)             Shared library: [libc.so.6]
    """
    ver =
        "  0x0010:   Name: GLIBC_2.14  Flags: none  Version: 3\n" *
        "  0x0020:   Name: GLIBC_2.2.5  Flags: none  Version: 2\n"
    @test P.dynamic_libraries_problems("x"; run = fake(needed, ver)) == String[]
    bad =
        needed * "     0x0000000000000001 (NEEDED)   Shared library: [liblzo2.so.2]\n" *
        "     0x0000000000000001 (NEEDED)   Shared library: [libzstd.so.1]\n"
    lzo = P.dynamic_libraries_problems("x"; run = fake(bad, ver))
    @test lzo == ["liblzo2.so.2", "libzstd.so.1"]
    high = ver * "  0x0030:   Name: GLIBC_2.38  Flags: none  Version: 4\n"
    probs = P.dynamic_libraries_problems("x"; run = fake(needed, high))
    @test length(probs) == 1 && occursin("GLIBC_2.38", probs[1])
    @test P.dynamic_libraries_problems("x"; run = fake("", "")) ==
          ["not an ELF file that readelf can read"]
    @test P.squash_library_allowed("libfuse3.so.3") && P.squash_library_allowed("libm.so.6")
    @test P.squash_library_allowed("ld-linux-x86-64.so.2")
    @test !P.squash_library_allowed("liblzo2.so.2")
    @test !P.squash_library_allowed("libz.so.1")
end

@testset "the .run header stops on musl before anything is unpacked" begin
    header = P.linux_run_header()
    @test occursin("musl", header) && !occursin("@LIBC_CHECK@", header)
    mktempdir() do d
        file = joinpath(d, "header.sh")
        write(file, header)
        @test success(`$(need_tool("sh")) -n $file`)
    end
end

@testset "the squashfs launcher mounts for the run and unmounts at exit" begin
    Sys.iswindows() && return
    for tool in ("sh", "id", "kill", "ls", "mkdir", "rmdir", "cp", "rm")
        Sys.which(tool) === nothing && return
    end
    mktempdir() do d
        home = mkpath(joinpath(d, "install", "baysol"))
        runtime = mkpath(joinpath(d, "runtime"))
        # the image stand-in is a folder of the program; squashfuse copies it into the mount
        # point, fusermount empties it again; both log what they were asked
        prog = mkpath(joinpath(d, "prog"))
        write(joinpath(prog, "baysol"),
            "#!/bin/sh\necho \"ran \$* in \$BAYSOL_LAUNCHER_DIR\"\n" *
            "exit \${BAYSOL_TEST_EXIT:-0}\n",
        )
        chmod(joinpath(prog, "baysol"), 0o755)
        write(joinpath(home, "baysol.sqsh"), "image")
        write(joinpath(home, "squashfuse"),
            "#!/bin/sh\necho \"mount \$*\" >> \"$(joinpath(d, "log.txt"))\"\n" *
            "[ \"\$BAYSOL_TEST_NOMOUNT\" = 1 ] && exit 1\n" *
            "cp -R \"$prog\"/. \"\$4\"\n")
        chmod(joinpath(home, "squashfuse"), 0o755)
        fakebin = mkpath(joinpath(d, "bin"))
        write(joinpath(fakebin, "fusermount3"),
            "#!/bin/sh\necho \"umount \$*\" >> \"$(joinpath(d, "log.txt"))\"\n" *
            "for last; do :; done\nrm -rf \"\$last\"/*\nexit 0\n")
        chmod(joinpath(fakebin, "fusermount3"), 0o755)
        write(joinpath(home, "baysol"), P.LINUX_SQUASH_LAUNCHER)
        chmod(joinpath(home, "baysol"), 0o755)
        uid = strip(read(`id -u`, String))
        root = joinpath(runtime, "baysol-$uid")
        env(extra...) = addenv(
            `sh $(joinpath(home, "baysol")) hello world`,
            "XDG_RUNTIME_DIR" => runtime,
            "PATH" => fakebin * ":" * ENV["PATH"], extra...,
        )
        # a stale mount folder of a process that is gone, before the run
        mkpath(joinpath(root, "m.99999999"))
        out = read(env(), String)
        rhome = realpath(home)     # the launcher resolves links (/var is /private/var)
        @test strip(out) == "ran hello world in $rhome"
        @test !isdir(joinpath(root, "m.99999999"))                  # the stale one is gone
        @test isempty(filter(startswith("m."), readdir(root)))       # and this run's too
        log = read(joinpath(d, "log.txt"), String)
        @test occursin("mount -o ro $(joinpath(rhome, "baysol.sqsh")) $root/m.", log)
        @test count("umount", log) >= 2        # the stale mount and this run's own
        # the exit status of the program is the launcher's
        p = run(ignorestatus(addenv(env(), "BAYSOL_TEST_EXIT" => "7")); wait = true)
        @test p.exitcode == 7
        @test isempty(filter(startswith("m."), readdir(root)))
        # no FUSE: a clear message, status 1, nothing left behind
        err = IOBuffer()
        p = run(
            pipeline(ignorestatus(addenv(env(), "BAYSOL_TEST_NOMOUNT" => "1"));
                stderr = err, stdout = devnull),
        )
        @test p.exitcode == 1 && occursin("FUSE is needed", String(take!(err)))
        @test isempty(filter(startswith("m."), readdir(root)))
    end
end

@testset "the squashfs launcher uses the squashfuse whose libfuse3 loads" begin
    Sys.iswindows() && return
    for tool in ("sh", "id", "kill", "ls", "mkdir", "rmdir", "cp", "rm")
        Sys.which(tool) === nothing && return
    end
    mktempdir() do d
        home = mkpath(joinpath(d, "install", "baysol"))
        runtime = mkpath(joinpath(d, "runtime"))
        log = joinpath(d, "log.txt")
        prog = mkpath(joinpath(d, "prog"))
        write(joinpath(prog, "baysol"), "#!/bin/sh\necho ran\n")
        chmod(joinpath(prog, "baysol"), 0o755)
        write(joinpath(home, "baysol.sqsh"), "image")
        write(joinpath(home, "baysol"), P.LINUX_SQUASH_LAUNCHER)
        chmod(joinpath(home, "baysol"), 0o755)
        # a mounter: `-h` answers `help_rc` (127: its libfuse3 is not there), else it mounts
        mounter(name, help_rc) = begin
            f = joinpath(home, name)
            write(
                f,
                "#!/bin/sh\n[ \"\$1\" = -h ] && exit $help_rc\n" *
                "echo \"$name \$*\" >> \"$log\"\ncp -R \"$prog\"/. \"\$4\"\n",
            )
            chmod(f, 0o755)
        end
        fakebin = mkpath(joinpath(d, "bin"))
        write(joinpath(fakebin, "fusermount3"),
            "#!/bin/sh\nfor last; do :; done\nrm -rf \"\$last\"/*\nexit 0\n")
        chmod(joinpath(fakebin, "fusermount3"), 0o755)
        launch() = begin
            err = IOBuffer()
            out = IOBuffer()
            p = run(
                pipeline(
                    ignorestatus(
                        addenv(`sh $(joinpath(home, "baysol"))`,
                            "XDG_RUNTIME_DIR" => runtime,
                            "PATH" => fakebin * ":" * ENV["PATH"]),
                    ); stdout = out, stderr = err),
            )
            return p.exitcode, String(take!(out)), String(take!(err))
        end
        mounted() = isfile(log) ? read(log, String) : ""
        # libfuse3.so.3 is there: the first one mounts, the second is not asked
        # (the real one prints its usage and ends with 254 for `-h`)
        mounter("squashfuse", 254)
        mounter("squashfuse-fuse4", 254)
        code, out, _ = launch()
        @test code == 0 && strip(out) == "ran"
        @test occursin("squashfuse -o ro", mounted()) && !occursin("fuse4", mounted())
        # its library is missing (127): the one for libfuse3.so.4 mounts
        rm(log; force = true)
        mounter("squashfuse", 127)
        code, out, _ = launch()
        @test code == 0 && strip(out) == "ran" &&
              occursin("squashfuse-fuse4 -o ro", mounted())
        # neither loads: the message names FUSE and nothing is mounted
        rm(log; force = true)
        mounter("squashfuse-fuse4", 126)
        code, _, err = launch()
        @test code == 1 && occursin("FUSE is needed", err) && mounted() == ""
        # only the first build is there (another processor): it is used, no fuse4 needed
        rm(joinpath(home, "squashfuse-fuse4"))
        mounter("squashfuse", 254)
        code, out, _ = launch()
        @test code == 0 && strip(out) == "ran"
    end
end

@testset "pkg: the clean-room rows of each host (injected probes)" begin
    rows(os, arch; kw...) = P.cleanroom_checks(os, arch; kw...)
    ok_all = (sandbox = true, exe = "/mnt/c/Windows/System32/wsl.exe", cache_ok = true)
    # a Windows x64 host: the Sandbox, wsl.exe, the cache and the processor, all passing
    win = rows(:windows, :x86_64; ok_all...)
    @test all(first, win) && length(win) == 4
    @test win[1][2] == "Windows Sandbox"
    # the Sandbox off: the row fails with the exact enabling command and the reboot
    off = rows(:windows, :x86_64; merge(ok_all, (sandbox = false,))...)
    @test !first(off[1])
    @test occursin(P.cleanroom_module().SANDBOX_ENABLE, off[1][3])
    @test occursin("then reboot", off[1][3]) || occursin("reboot", off[1][3])
    # no wsl.exe, a cache that cannot be written: each row fails with its own name
    bad = rows(:windows, :x86_64; sandbox = true, exe = nothing, cache_ok = false)
    @test [first(r) for r in bad] == [true, false, false, true]
    @test occursin("interop", bad[2][3])
    # a Windows arm64 host: the processor row fails
    arm = rows(:windows, :aarch64; ok_all...)
    @test !first(arm[end]) && occursin("needs an x86-64 host", arm[end][3])
    # a WSL host: wsl.exe, the cache, the processor; no Sandbox row
    wsl = rows(:linux, :x86_64; wsl = true, ok_all...)
    @test length(wsl) == 3 && all(first, wsl)
    @test !any(r -> r[2] == "Windows Sandbox", wsl)
    @test !first(rows(:linux, :x86_64; wsl = true, exe = nothing, cache_ok = true)[1])
    # a Linux host that is not WSL, and macOS: no runner, the row says why
    lin = rows(:linux, :x86_64; ok_all...)
    @test length(lin) == 1 && !first(lin[1])
    @test occursin("build on a Windows host or write the Linux runner", lin[1][3])
    mac = rows(:macos, :arm64; ok_all...)
    @test length(mac) == 1 && !first(mac[1])
    @test occursin("needs a Tart or UTM machine", mac[1][3])
end

@testset "pkg: the failed clean-room step names the fix, the archive is kept" begin
    msg = P.cleanroom_message("/out/baysol-0.5.2-linux-x64.run", 1)
    @test occursin("baysol-0.5.2-linux-x64.run", msg)
    @test occursin("status 1", msg)
    @test occursin("rerun `bysl pkg --resume`", msg)
    @test occursin("the archive stays on disk", msg)
    # a resumed build writes the archive again: the row says so, and is only ok then
    cs = P.preflight(joinpath(mktempdir(), "x.run"); cleanroom = false)
    @test first(cs[1]) == true      # the archive is new
    here = joinpath(mktempdir(), "x.run")
    write(here, "old")
    @test !first(P.preflight(here; cleanroom = false)[1])
    @test first(P.preflight(here; resume = true, cleanroom = false)[1])
    # the rows of --stage (no clean-room step) and of a full build
    @test !any(r -> occursin("clean-room", r[2]), P.preflight(here; cleanroom = false))
    @test any(r -> occursin("clean-room", r[2]), P.preflight(here; cleanroom = true))
end
