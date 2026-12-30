# SPDX-License-Identifier: GPL-3.0-or-later

# `bysl ci-run`: the step list is a pure function of the system, the dry run prints every
# step and runs none, --skip-build drops the build and the report, and the installer
# report finds only the installers of the system. No step runs here.

using Test

module TCiRun
using Test
using Dev
using Dev: Platform, Common
using Dev.CiRun
using Dev.Common: in_root, ToolError
using .Main.Helpers

const NAMES = ["deps", "packages", "tool-tests", "unit-tests", "tui-tests",
    "wizard-tests", "build", "report"]

@testset "the step list and its order, on every system" begin
    for system in (:windows, :linux, :macos, :other)
        names = [s.name for s in CiRun.steps(system; out = "out")]
        @test names == NAMES
    end
    @test [s.name for s in CiRun.steps(:linux; out = "out", threads = "4")] == NAMES
end

@testset "the npm program is per system" begin
    tui(system) = only(filter(s -> s.name == "tui-tests", CiRun.steps(system; out = "o")))
    @test tui(:windows).commands == [["npm.cmd", "test"]]
    @test tui(:linux).commands == [["npm", "test"]]
    @test tui(:macos).dir == in_root("tui")
end

@testset "the threads reach the bysl steps only" begin
    steps = CiRun.steps(:linux; out = "o", threads = "4")
    @test ["bysl", "unit", "--threads", "4"] in
          [c for s in steps for c in s.commands]
    plain = [c for s in CiRun.steps(:linux; out = "o") for c in s.commands]
    @test ["bysl", "unit"] in plain
end

@testset "the installer extension per system" begin
    @test CiRun.installer_extension(:windows) == ".exe"
    @test CiRun.installer_extension(:linux) == ".run"
    @test CiRun.installer_extension(:macos) == ".dmg"
    @test CiRun.installer_extension(:other) === nothing
end

@testset "the report lists the installers of the system only" begin
    out = scratch_dir()
    write_file(joinpath(out, "baysol-1.0.0-windows-x64.exe"), "abc")
    write_file(joinpath(out, "baysol-1.0.0-windows-x64.LOG"), "log")
    files = CiRun.installers(out, :windows)
    @test [basename(f) for f in files] == ["baysol-1.0.0-windows-x64.exe"]
    text = capture_stdout(() -> CiRun.report(out, :windows))
    @test occursin("baysol-1.0.0-windows-x64.exe  3 bytes", text)
    empty = scratch_dir()
    @test !CiRun.report(empty, :windows; io = devnull)
    @test !CiRun.report(out, :other; io = devnull)
end

@testset "dry run prints every step and runs nothing" begin
    status, out = run_tool("ci-run", "--dry-run")
    @test status == 0
    npm = Platform.iswindows() ? "npm.cmd" : "npm"
    @test says(out, "=== deps", "\$ bysl deps --yes", "\$ bysl test", "\$ bysl unit",
        "=== tui-tests", "\$ $npm test", "=== wizard-tests", "\$ JULIA --startup-file=no",
        "=== build", "\$ bysl pkg --out", "=== report")
    @test !occursin("=== summary", out)
end

@testset "dry run with --skip-build drops the build and the report" begin
    status, out = run_tool("ci-run", "--dry-run", "--skip-build")
    @test status == 0
    @test says(out, "=== wizard-tests")
    @test !occursin("=== build", out) && !occursin("=== report", out)
end

@testset "the threads are passed on" begin
    status, out = run_tool("ci-run", "--dry-run", "--threads", "4")
    @test status == 0 && says(out, "\$ bysl deps --yes --threads 4")
end

@testset "a wrong command line fails with a message" begin
    status, out = run_tool("ci-run", "--bogus")
    @test status == 2 && says(out, "unknown option --bogus")
    status, out = run_tool("ci-run", "extra")
    @test status == 2 && says(out, "unexpected argument extra")
end

@testset "--defer-cleanroom reaches the build step only" begin
    build(; defer) = only(filter(s -> s.name == "build",
        CiRun.steps(:windows; out = "o", defer)))
    @test build(defer = true).commands == [["bysl", "pkg", "--out", "o",
        "--defer-cleanroom"]]
    @test build(defer = false).commands == [["bysl", "pkg", "--out", "o"]]
    status, out = run_tool("ci-run", "--dry-run", "--defer-cleanroom")
    @test status == 0 && says(out, "\$ bysl pkg --out", "--defer-cleanroom")
end

@testset "the --clean steps: packages, workload, cleanroom, marker" begin
    steps = CiRun.clean_steps(; installer = "in/baysol-1-windows-x64.exe")
    @test [s.name for s in steps] == ["packages", "workload", "cleanroom", "marker"]
    @test steps[1].commands == [CiRun.instantiate_command("julia", "dev"),
        CiRun.instantiate_command("julia", "test", "fitting_tests")]
    @test steps[1].commands[1][3] == "--project=" * in_root("dev")
    workload = joinpath("in", "workload")
    @test steps[2].commands == [["bysl", "fits", "run", "SASDMJ9"],
        ["bysl", "fits", "export", "SASDMJ9", "--out", workload]]
    @test steps[3].commands == [["bysl", "cleanroom", "--installer",
        "in/baysol-1-windows-x64.exe", "--workload", workload]]
    @test steps[4].kind === :marker && steps[4].file == "in/baysol-1-windows-x64.exe"
    threaded = CiRun.clean_steps(; installer = "x.exe", threads = "4")
    @test threaded[2].commands[1] == ["bysl", "fits", "run", "SASDMJ9", "--threads", "4"]
    @test threaded[3].commands == [["bysl", "cleanroom", "--installer", "x.exe",
        "--workload", joinpath("", "workload"), "--threads", "4"]]
    # the workload of the build: no project to install and no fit
    given = CiRun.clean_steps(; installer = "x.exe", workload = "w")
    @test [s.name for s in given] == ["cleanroom", "marker"]
    @test given[1].commands == [["bysl", "cleanroom", "--installer", "x.exe",
        "--workload", "w"]]
end

@testset "the machine line names the CPU model and its threads" begin
    cpu = (model = " Fake CPU 9000 ",)
    line = CiRun.machine_line([cpu, cpu])
    @test startswith(line, "machine: Fake CPU 9000 (")
    @test endswith(line, ", 2 CPU threads)")
    @test startswith(CiRun.machine_line(), "machine: ")
end

@testset "the marker text and the system label" begin
    text = CiRun.marker_text(; system = "windows-x64", sha256 = "ab", utc = "t",
        run = "none")
    @test text == "system=windows-x64\nsha256=ab\nutc=t\nrun=none\n"
    @test CiRun.system_label(:windows, :x86_64) == "windows-x64"
    @test CiRun.system_label(:macos, :aarch64) == "macos-arm64"
    @test CiRun.system_label(:macos, :x86_64) == "macos-x64"
    @test CiRun.marker_path("a/b.exe") == "a/b.exe.clean-ok"
end

@testset "the SHA-256 of a fake installer and its marker" begin
    dir = scratch_dir()
    file = write_file(joinpath(dir, "baysol-1-windows-x64.exe"), "abc")
    @test CiRun.file_sha256(file) ==
          "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    path = CiRun.write_marker(file, Dict("GITHUB_RUN_ID" => "42");
        system = "windows-x64", utc = "2026-01-02T03:04:05Z")
    @test path == file * ".clean-ok"
    @test read(path, String) ==
          "system=windows-x64\nsha256=" *
          "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\n" *
          "utc=2026-01-02T03:04:05Z\nrun=42\n"
    other = write_file(joinpath(dir, "b.dmg"), "abc")
    CiRun.write_marker(other, Dict{String,String}(); system = "macos-x64",
        utc = "t")
    @test endswith(read(other * ".clean-ok", String), "run=none\n")
end

@testset "the marker is written only when every step before it passed" begin
    dir = scratch_dir()
    file = write_file(joinpath(dir, "x-1.run"), "abc")
    marker = CiRun.Step("marker", Vector{String}[], nothing, :marker, file)
    empty = scratch_dir()
    # the report step finds no installer in `empty`: it fails, the marker is skipped
    failing = [CiRun.Step("report", Vector{String}[], nothing, :report), marker]
    status = Ref(-1)
    capture_stdout(
        () -> (status[] = CiRun.execute(failing, empty, :linux;
            env = Dict{String,String}())),
    )
    @test status[] == 1 && !isfile(file * ".clean-ok")
    # every step passes: the marker is written next to the installer
    passing = [CiRun.Step("report", Vector{String}[], nothing, :report), marker]
    status = Ref(-1)
    capture_stdout(
        () -> (
            status[] = CiRun.execute(passing, dir, :linux;
                env = Dict("GITHUB_RUN_ID" => "9"))
        ),
    )
    @test status[] == 0 && isfile(file * ".clean-ok")
    @test occursin("run=9", read(file * ".clean-ok", String))
end

@testset "--clean: dry run, exclusive options, one installer" begin
    dir = scratch_dir()
    status, out = run_tool("ci-run", "--clean", dir, "--dry-run")
    @test status == 0
    @test says(out, "=== packages", "=== cleanroom", "=== marker",
        "\$ bysl cleanroom --installer", "<installer>.clean-ok")
    @test !occursin("=== summary", out)
    for flag in (["--skip-build"], ["--defer-cleanroom"], ["--out", "o"])
        status, out = run_tool("ci-run", "--clean", dir, flag...)
        @test status == 2 && says(out, "--clean is exclusive with")
    end
    # no installer, and two installers, are refused before any step runs
    status, out = run_tool("ci-run", "--clean", dir)
    @test status == 1 && says(out, "need one installer of this system")
    ext = CiRun.installer_extension()
    write_file(joinpath(dir, "a-1" * ext), "x")
    write_file(joinpath(dir, "b-1" * ext), "x")
    status, out = run_tool("ci-run", "--clean", dir)
    @test status == 1 && says(out, "found 2")
end

# The names of the steps of a selection, in order.
names_of(steps) = [s.name for s in steps]

@testset "--only: the step names, in the order of the run, each once" begin
    @test CiRun.parse_only("build,unit-tests,build") == ["unit-tests", "build"]
    @test CiRun.parse_only("report") == ["report"]
    @test CiRun.parse_only("wizard-tests,deps") == ["deps", "wizard-tests"]
    for bad in ("", "build,", "a,,b", "unit-test", "fits")
        err = try
            CiRun.parse_only(bad)
            nothing
        catch e
            e
        end
        @test err isa ToolError && err.status == 2
        @test occursin("unknown step", err.message) && occursin("tool-tests", err.message)
    end
    err = try
        CiRun.parse_only("fits")
    catch e
        e
    end
    @test occursin("use --fit for the fits", err.message)
end

@testset "--fit: the fit IDs, checked; a bad ID fails with status 2" begin
    @test CiRun.parse_fit("SASDX52,SASDJ66,SASDX52") == ["SASDX52", "SASDJ66"]
    @test CiRun.parse_fit("a_b-1") == ["a_b-1"]
    for bad in ("", "A,", "-x", "_x", "A__B", "A B", "A\$(id)", "A/B")
        err = try
            CiRun.parse_fit(bad)
            nothing
        catch e
            e
        end
        @test err isa ToolError && err.status == 2
        @test occursin("bad fit ID", err.message)
    end
end

@testset "the fits step runs one bysl fits run, before the build" begin
    steps = CiRun.steps(:linux; out = "o", threads = "4", fits = ["SASDJ66", "SASDX52"])
    @test names_of(steps) == [
        "deps", "packages", "tool-tests", "unit-tests", "tui-tests", "wizard-tests",
        "fits", "build", "report",
    ]
    fit = only(filter(s -> s.name == "fits", steps))
    # the fitting-test project is instantiated first (the packages step has not done it)
    @test length(fit.commands) == 2
    @test any(a -> occursin("fitting_tests", a), fit.commands[1])
    @test fit.commands[2] == ["bysl", "fits", "run", "SASDJ66", "SASDX52", "--threads", "4"]
    @test names_of(CiRun.steps(:linux; out = "o")) == NAMES
end

@testset "the selected steps of --only and --fit" begin
    all = CiRun.steps(:linux; out = "o", fits = ["A1"])
    pick(only, fit) = names_of(CiRun.selected(all; only, fit))
    @test pick(nothing, false) == names_of(all)
    @test pick(["build"], false) == ["deps", "packages", "build", "report"]
    # a job that only builds installs no project: the build has its own cold depot
    packages(only) = filter(s -> s.name == "packages", CiRun.selected(all; only))[1]
    @test isempty(packages(["build"]).commands)
    @test !isempty(packages(["build", "unit-tests"]).commands)
    @test !isempty(packages(["unit-tests"]).commands)
    fitting = CiRun.selected(all; fit = true)
    @test !isempty(filter(s -> s.name == "packages", fitting)[1].commands)
    @test pick(nothing, true) == ["deps", "packages", "fits"]
    @test pick(["unit-tests"], true) == ["deps", "packages", "unit-tests", "fits"]
    @test pick(["report"], false) == ["deps", "packages", "report"]
    @test pick(["build", "unit-tests"], false) ==
          ["deps", "packages", "unit-tests", "build", "report"]
end

@testset "a run makes installers unless it has --fit and no build" begin
    @test CiRun.runs_build(nothing, false)
    @test !CiRun.runs_build(nothing, true)
    @test CiRun.runs_build(["build"], true)
    @test CiRun.runs_build(["build", "unit-tests"], false)
    @test !CiRun.runs_build(["unit-tests"], false)
end

@testset "--only and --fit in the dry run; their exclusive options" begin
    status, out = run_tool("ci-run", "--dry-run", "--only", "build")
    @test status == 0
    @test says(out, "=== deps", "=== packages", "=== build", "\$ bysl pkg --out",
        "=== report")
    @test !occursin("=== unit-tests", out)
    status, out = run_tool("ci-run", "--dry-run", "--fit", "SASDJ66,SASDX52",
        "--threads", "4")
    @test status == 0
    @test says(out, "=== fits", "\$ bysl fits run SASDJ66 SASDX52 --threads 4")
    @test !occursin("=== build", out) && !occursin("=== unit-tests", out)
    status, out = run_tool("ci-run", "--dry-run", "--only", "fits")
    @test status == 2 && says(out, "unknown step 'fits'")
    status, out = run_tool("ci-run", "--dry-run", "--fit", "A__B")
    @test status == 2 && says(out, "bad fit ID")
    status, out = run_tool("ci-run", "--dry-run", "--skip-build", "--fit", "A1")
    @test status == 2 && says(out, "--skip-build is exclusive with --only and --fit")
    status, out = run_tool("ci-run", "--dry-run", "--fit", "A1", "--seeds", "0")
    @test status == 0 && says(out, "=== fits")
    # the workflow passes --only and --fit to the clean mode too: checked, not used
    dir = scratch_dir()
    status, out = run_tool("ci-run", "--clean", dir, "--only", "build", "--dry-run")
    @test status == 0 && says(out, "=== cleanroom")
    status, out = run_tool("ci-run", "--clean", dir, "--fit", "A1", "--dry-run")
    @test status == 0
    # with one installer present the clean mode picks it, also with --only (the workflow
    # passes --only build,report; the variable `only` must not hide the function)
    one = scratch_dir()
    write_file(joinpath(one, "a-1" * CiRun.installer_extension()), "x")
    status, out = run_tool("ci-run", "--clean", one, "--only", "build,report", "--dry-run")
    @test status == 0 && says(out, "=== cleanroom")
    # the defer flag is no conflict: the workflow passes it with --fit on Windows
    status, out = run_tool("ci-run", "--dry-run", "--fit", "A1", "--defer-cleanroom")
    @test status == 0 && says(out, "=== fits")
end

# --- seed runs (--seeds)

# A fake runner for a seed run: it records each command with the variables of its scope,
# answers true for the setup commands and the next answer of `passes` for each seed run.
function seed_probe(passes::Vector{Bool})
    seen = Tuple{Vector{String},Dict{String,String}}[]
    left = copy(passes)
    runner(cmd) = begin
        push!(seen, (cmd, copy(Common.EXTRA_ENV[])))
        cmd[1] == "bysl" ? popfirst!(left) : true
    end
    return runner, seen
end

# The fits step of a run with the seeds `seeds`.
seed_step(seeds) = only(
    filter(s -> s.name == "fits",
        CiRun.steps(:linux; out = "o", fits = ["A1"], seeds)),
)

@testset "--seeds: the seeds, checked; a bad list fails with status 2" begin
    @test CiRun.parse_seeds("0,1,0") == [0, 1, 0]
    @test CiRun.parse_seeds("12") == [12]
    @test length(CiRun.parse_seeds(join(0:39, ","))) == 40
    @test CiRun.parse_seeds("999999999999999999") == [999999999999999999]
    for bad in ("", "1,", ",1", "1,,2", "-1", "1.5", "a", "1 2", "1,\$(id)",
        "9999999999999999999", join(0:40, ","))
        err = try
            CiRun.parse_seeds(bad)
            nothing
        catch e
            e
        end
        @test err isa ToolError && err.status == 2
        @test occursin("bad --seeds", err.message)
    end
end

@testset "the fits step with seeds is a seeds step; without seeds it is not" begin
    seeded = seed_step([0, 7, 0])
    @test seeded.kind === :seeds && seeded.seeds == [0, 7, 0]
    @test seeded.commands[end] == ["bysl", "fits", "run", "A1"]
    plain = seed_step(Int[])
    @test plain.kind === :commands && isempty(plain.seeds)
    @test length(plain.commands) == 2
end

@testset "--seeds in the dry run: one line per seed, with its variable" begin
    status, out = run_tool("ci-run", "--dry-run", "--fit", "SASDJ66", "--seeds", "0,7",
        "--threads", "4")
    @test status == 0
    @test says(out, "=== fits", "\$ BAYSOL_FIT_SEED=0 bysl fits run SASDJ66 --threads 4",
        "\$ BAYSOL_FIT_SEED=7 bysl fits run SASDJ66 --threads 4")
    @test !occursin("\$ bysl fits run", out)
    status, out = run_tool("ci-run", "--dry-run", "--seeds", "0")
    @test status == 2 && says(out, "--seeds needs --fit")
    status, out = run_tool("ci-run", "--dry-run", "--fit", "A1", "--seeds", "1,-2")
    @test status == 2 && says(out, "bad --seeds")
    dir = scratch_dir()
    status, out = run_tool("ci-run", "--clean", dir, "--fit", "A1", "--seeds", "1",
        "--dry-run")
    @test status == 0 && says(out, "=== cleanroom")
end

@testset "a seed run: each seed once, in order, with its own variable" begin
    step = seed_step([5, 6, 5])
    runner, seen = seed_probe([false, true, false])
    passed = CiRun.run_seeds(step, runner; io = IOBuffer())
    @test passed
    @test length(seen) == 4
    @test seen[1][1][1] == "julia" && !haskey(seen[1][2], CiRun.SEED_ENV)
    @test seen[2][1] == ["bysl", "fits", "run", "A1"]
    @test [s[2][CiRun.SEED_ENV] for s in seen[2:end]] == ["5", "6", "5"]
    @test all(s -> s[1] == ["bysl", "fits", "run", "A1"], seen[2:end])
    # the variable is set for that command only
    @test !haskey(Common.EXTRA_ENV[], CiRun.SEED_ENV)
end

@testset "a seed run keeps the variables of its scope (the threads)" begin
    runner, seen = seed_probe([true])
    Common.with(Common.EXTRA_ENV => Dict("JULIA_NUM_THREADS" => "4")) do
        CiRun.run_seeds(seed_step([9]), runner; io = IOBuffer())
    end
    @test seen[end][2][CiRun.SEED_ENV] == "9"
    @test seen[end][2]["JULIA_NUM_THREADS"] == "4"
end

@testset "a seed run: the table; a failed setup runs no seed" begin
    runner, _ = seed_probe([false, true, false])
    io = IOBuffer()
    CiRun.run_seeds(seed_step([5, 6, 5]), runner; io)
    text = String(take!(io))
    @test count(r"(?m)^  5 +FAILED +\d+\.\d s$", text) == 2
    @test count(r"(?m)^  6 +ok +\d+\.\d s$", text) == 1
    @test occursin("=== seed table", text)
    calls = Vector{String}[]
    failing(cmd) = (push!(calls, cmd); false)
    @test !CiRun.run_seeds(seed_step([1, 2]), failing; io = IOBuffer())
    @test length(calls) == 1
    @test calls[1][1] == "julia"
end

@testset "the fits step ends with status 0 when one seed passed, else 1" begin
    for (passes, want) in (([false, true], 0), ([false, false], 1))
        runner, _ = seed_probe(passes)
        status = Ref(-1)
        text = capture_stdout(
            () -> (status[] = CiRun.execute([seed_step([1, 2])], "o", :linux; runner)),
        )
        @test status[] == want
        @test occursin("=== summary", text)
        @test occursin("NOT passed", text) == (want == 1)
    end
end

@testset "the seed table text" begin
    text = CiRun.seed_table([(3, true, 2.0), (4, false, 10.0)])
    @test occursin(r"(?m)^  3 +ok +2\.0 s$", text)
    @test occursin(r"(?m)^  4 +FAILED +10\.0 s$", text)
    @test occursin("seed", text) && occursin("result", text)
end

@testset "BAYSOL_FIT_SEED: fitSeed gives the variable, else the default" begin
    src = read(joinpath(repo_dir, "test", "fitting_tests", "common.jl"), String)
    # the helper is read from the file and evaluated alone: the file needs BAYSOL
    fn = nothing
    for ex in Meta.parseall(src).args
        e = ex isa Expr && ex.head === :macrocall ? ex.args[end] : ex
        if e isa Expr && e.head === :(=) && occursin("fitSeed", string(e.args[1]))
            fn = e
        end
    end
    @test fn !== nothing
    m = Module(:FitSeedProbe)
    Core.eval(m, fn)
    withenv("BAYSOL_FIT_SEED" => nothing) do
        @test m.fitSeed(3) == 3
    end
    withenv("BAYSOL_FIT_SEED" => "7") do
        @test m.fitSeed(3) == 7
    end
    for name in
        ("MARGINAL_FIT_SEED", "SASDAP8_FIT_SEED", "X64_FIT_SEED", "SASDX52_FIT_SEED")
        @test occursin("const $name = fitSeed(", src)
    end
end

@testset "handover: the second job checks the commit and the branch" begin
    env = Dict("GITHUB_SHA" => "abc")
    @test CiRun.stale_reason("julia\ncommit=abc\n", env, "abc") === nothing
    @test CiRun.stale_reason("julia\ncommit=abc\n", env, "") === nothing
    @test occursin("is of commit old", CiRun.stale_reason("commit=old\n", env, "abc"))
    @test occursin("branch moved", CiRun.stale_reason("commit=abc\n", env, "def"))
    @test occursin("names no commit", CiRun.stale_reason("julia\n", env, "abc"))
end

@testset "handover: pack, check and unpack the folders" begin
    base, out, other = mktempdir(), mktempdir(), mktempdir()
    mkpath(joinpath(base, "baysol-pkg-work"))
    write(joinpath(base, "baysol-pkg-work", "trace.txt"), "kept")
    write(CiRun.handover_marker(out), "julia\n")
    env = Dict("GITHUB_SHA" => "abc")
    ran = Vector{String}[]
    runner = c -> (push!(ran, c); write(joinpath(out, CiRun.PACKED_FILE), "x"); true)
    @test CiRun.pack_handover(out, env; base, runner)
    @test ran[1][1] == "tar" && "baysol-pkg-work" in ran[1]
    @test occursin("commit=abc", read(CiRun.handover_marker(out), String))
    empty!(ran)
    take = c -> (push!(ran, c); true)
    @test !CiRun.unpack_handover(out, env; base = other, tip = "def", runner = take)
    @test isempty(ran) && isfile(joinpath(out, CiRun.PACKED_FILE))
    @test CiRun.unpack_handover(out, env; base = other, tip = "abc", runner = take)
    @test ran[1][1] == "tar" && !isfile(joinpath(out, CiRun.PACKED_FILE))
end

@testset "handover: the traces of a part, packed and added to the second job" begin
    base, out, other = mktempdir(), mktempdir(), mktempdir()
    work = CiRun.part_work(base)
    for (part, file) in (("fits", "A.jl"), ("fits", "A.done"), ("fits", "A.part"),
        ("tests", "tui-x.test.jl"), ("runs", "A-cli.jl"), ("runs", "A-cli.done"),
        ("outputs", "outputs.jl"), ("results", "A.xlsx"), ("projects", "p.jl"))
        write(joinpath(mkpath(joinpath(work, "trace", part)), file), "x")
    end
    write(joinpath(mkpath(joinpath(work, "workload", "A")), "data.dat"), "x")
    files = CiRun.part_files(work)
    @test "trace/fits/A.jl" in files && "trace/fits/A.part" in files
    @test "trace/runs/A-cli.done" in files && "trace/outputs/outputs.jl" in files
    @test !any(contains("results"), files) && !any(contains("projects"), files)
    @test !any(startswith("workload"), files)
    write(joinpath(mkpath(joinpath(work, "workload", "B")), "data.dat"), "x")
    given = CiRun.part_files(work; workload = ["A"])
    @test "workload/A/data.dat" in given && !("workload/B/data.dat" in given)
    ran = Vector{String}[]
    runner = c -> (push!(ran, c); true)
    @test CiRun.pack_part(out; base, runner)
    @test ran[1][1] == "tar" && "-T" in ran[1] && !isfile(joinpath(out, "trace-part.txt"))
    @test !CiRun.pack_part(out; base = mktempdir(), runner)   # nothing to pack
    # the second job: one file for each part, else it stops
    parts = mktempdir()
    for k in 1:3
        write(joinpath(mkpath(joinpath(parts, "trace-x-$k")), CiRun.PART_FILE), "x")
    end
    empty!(ran)
    @test !CiRun.overlay_parts(parts; base = other, runner, parts = 4) && isempty(ran)
    @test CiRun.overlay_parts(parts; base = other, runner, parts = 3)
    @test length(ran) == 3 && all(c -> c[1] == "tar" && "-xf" in c, ran)
    @test CiRun.part_work(other) == joinpath(other, "baysol-pkg-work")
    @test_throws Exception CiRun.run(["--parts", "x"])    # --parts needs --continue
end

@testset "the tools job: the steps, the pack and the unpack" begin
    steps = CiRun.tools_steps(; out = "o")
    @test [s.name for s in steps] == ["deps", "tools", "pack"]
    @test steps[2].commands == [["bysl", "pkg", "--stage", "pytools", "--out", "o"]]
    @test steps[3].kind === :tools
    base, out, other = mktempdir(), mktempdir(), mktempdir()
    ran = Vector{String}[]
    runner = c -> (push!(ran, c); true)
    env = Dict("GITHUB_SHA" => "abc")
    @test isempty(CiRun.tools_files(base))
    @test !CiRun.pack_tools(out, env; base, runner) && isempty(ran)  # pytools not done
    work = joinpath(base, "baysol-pkg-work")
    mkpath(joinpath(work, "pytools"))
    mkpath(joinpath(work, "pyvenv"))
    write(joinpath(work, "pytools.done"), "")
    mkpath(joinpath(base, CiRun.PkgTool.DOWNLOAD_STORE, "squashfuse-x86_64"))
    mkpath(joinpath(base, CiRun.PkgTool.DOWNLOAD_STORE, "uv-cache"))
    files = CiRun.tools_files(base)
    @test files == ["baysol-pkg-work/pytools", "baysol-pkg-work/pyvenv",
        "baysol-pkg-work/pytools.done", "baysol-pkg-downloads/squashfuse-x86_64"]
    @test CiRun.pack_tools(out, env; base, runner)
    @test ran[1][1] == "tar" && "-T" in ran[1] &&
          !isfile(joinpath(out, "tools-pack-list.txt"))
    @test read(joinpath(out, CiRun.TOOLS_MARKER), String) == "commit=abc\n"
    # the second job: the commit must be the same; the file is removed after the unpack
    write(joinpath(out, CiRun.TOOLS_FILE), "x")
    empty!(ran)
    @test !CiRun.unpack_tools(
        out,
        Dict("GITHUB_SHA" => "zzz");
        base = other,
        tip = "",
        runner,
    ) &&
          isempty(ran)
    @test !CiRun.unpack_tools(mktempdir(), env; base = other, tip = "", runner)
    @test CiRun.unpack_tools(out, env; base = other, tip = "abc", runner)
    @test ran[1][1] == "tar" && "-xf" in ran[1] && !isfile(joinpath(out, CiRun.TOOLS_FILE))
    @test_throws Exception CiRun.run(["--tools-from", "x"])    # needs --continue
end

@testset "handover: the second job resumes the build only" begin
    steps = CiRun.continue_steps(CiRun.steps(:linux; defer = true))
    @test [s.name for s in steps] == ["deps", "packages", "build", "report"]
    @test isempty(steps[2].commands)   # the second job installs no project
    build = steps[3].commands[1]
    @test build[1:2] == ["bysl", "pkg"] && build[end] == "--resume"
    @test "--defer-cleanroom" in build
    first_job = CiRun.steps(:linux)
    @test !any(c -> "--resume" in c, [c for s in first_job for c in s.commands])
end

@testset "ci-builds: which branches can make an installer" begin
    b = Dev.CiBuilds.can_build
    @test b("ci") && b("gh-ci/20261213000000-all")
    @test b("gh-ci/1-linux-x64__only=deps,build") && b("gh-ci/1-linux-x64__handover=julia")
    @test !b("gh-ci/1-windows-x64__only=unit-tests,tui-tests")
    @test !b("gh-ci/1-linux-x64__fit=A1__seeds=1,2")
    @test !b("gh-ci/1-macos-x64__clean=build-4")
end

@testset "ci-builds: the check fails while a CI build runs" begin
    B = Dev.CiBuilds
    path = tempname()
    B.register(path, 7, "ci", "me")
    B.register(path, 8, "gh-ci/1-all", "me")
    B.register(path, 7, "ci", "me")
    @test sort(B.registered(path)) == [(7, "ci", "me"), (8, "gh-ci/1-all", "me")]
    io = IOBuffer()
    run_of(
        id,
        status,
        branch = "ci",
    ) = "{\"databaseId\":$id,\"status\":\"$status\",\"headBranch\":\"$branch\"}"
    text = "[" * run_of(7, "in_progress") * "," * run_of(8, "completed") * "]"
    # a running build blocks every session, one that the registry does not know too
    @test !B.check(; list = () -> text, path, who = "other", io)
    @test !B.check(; list = () -> text, path, who = "me", io)
    @test occursin("run 7  ci", String(take!(io)))
    @test B.registered(path) == [(7, "ci", "me")]
    foreign = "[" * run_of(50, "queued", "gh-ci/2-all") * "]"
    @test !B.check(; list = () -> foreign, path = tempname(), who = "me", io)
    # a run that makes no installer does not block
    fit = "[" * run_of(51, "in_progress", "gh-ci/2-linux-x64__fit=A1") * "]"
    @test B.check(; list = () -> fit, path = tempname(), who = "me", io)
    @test B.check(; list = () -> "[]", path = tempname(), who = "me", io)
    # gh cannot answer: a recorded build of the session blocks, another does not
    @test !B.check(; list = () -> nothing, path, who = "me", io)
    @test B.check(; list = () -> nothing, path, who = "other", io)
    done = "[" * run_of(7, "completed") * "]"
    @test B.check(; list = () -> done, path, who = "me", io)
    @test isempty(B.registered(path))
    # plain terminals are one session
    B.register(path, 9, "ci", "")
    @test !B.check(; list = () -> nothing, path, who = "", io)
end

@testset "ci-builds: the session of the caller" begin
    B = Dev.CiBuilds
    @test B.session(Dict("BYSL_SESSION" => "a", "CLAUDE_CODE_SESSION_ID" => "b")) == "a"
    @test B.session(Dict("CLAUDE_CODE_SESSION_ID" => "b")) == "b"
    @test B.session(Dict{String,String}()) == ""
end

@testset "daemon status: the state of each CI runner" begin
    S = Dev.CiStatus
    all5 = collect(Dev.GhCi.SYSTEMS)
    @test S.systems_of("ci") == all5
    @test S.systems_of("gh-ci/20260101000000-all__only=build") == all5
    @test S.systems_of("gh-ci/20260101000000-linux-x64+macos-x64") ==
          ["linux-x64", "macos-x64"]
    @test S.systems_of("gh-ci/20260101000000-all__clean=build-3") ==
          ["windows-x64", "macos-arm64", "macos-x64"]
    job(name, status, conclusion = nothing) = (; name, status, conclusion, steps = [])
    running = (status = "in_progress", conclusion = nothing)
    ended = (status = "completed", conclusion = "failure")
    stopped = (status = "completed", conclusion = "cancelled")
    state(run, jobs) = first(S.state_of("linux-x64", "ci", run, jobs))
    built = job("linux-x64", "completed", "success")
    later = [job("continue linux-x64", "completed", "success"),
        job("finish linux-x64", "completed", "success")]
    @test state(running, []) == "running"
    @test state(running, [job("linux-x64", "in_progress")]) == "running"
    @test state(running, [built]) == "running"          # its later jobs do not exist yet
    @test state(running, vcat(built, later)) == "completed"
    # a build that did not stop skips its later jobs: the system is completed at once
    skipped = [job("continue linux-x64", "completed", "skipped"),
        job("finish linux-x64", "completed", "skipped")]
    @test state(running, vcat(built, skipped)) == "completed"
    @test state(ended, [job("linux-x64", "completed", "failure")]) == "failed"
    timed_out = (; name = "linux-x64", status = "completed", conclusion = "cancelled",
        steps = [(; name = "Run", status = "completed", conclusion = "cancelled")])
    @test state(running, [timed_out]) == "failed"
    # no machine took the job: the system waits for the next one, it did not fail
    @test state(running, [job("linux-x64", "completed", "cancelled")]) == "polling"
    @test state(running, [job("linux-x64", "queued")]) == "polling"
    @test state(running, vcat(built, [job("continue linux-x64", "queued")])) == "polling"
    @test state(stopped, [job("linux-x64", "completed", "cancelled")]) == "idle"
    # the newest run of a system decides; a system with no run is idle
    runs = [
        (databaseId = 2, status = "in_progress", conclusion = nothing,
            headBranch = "gh-ci/20260101000000-linux-x64"),
        (databaseId = 1, status = "completed", conclusion = "failure",
            headBranch = "gh-ci/20260101000000-linux-x64+linux-arm64"),
    ]
    jobs = Dict(
        2 => [job("linux-x64", "in_progress")],
        1 => [job("linux-arm64", "completed", "failure")],
    )
    found = S.states(runs, id -> (; jobs = jobs[id]))
    @test first.([found[s] for s in all5]) == ["running", "failed", "idle", "idle", "idle"]
    @test S.states(runs, _ -> nothing) === nothing
    @test S.lines(; list = () -> nothing) ==
          ["ci runners: unknown (gh cannot list the runs)"]
    @test length(S.lines(; list = () -> "[]")) == 6
end

end # module TCiRun
