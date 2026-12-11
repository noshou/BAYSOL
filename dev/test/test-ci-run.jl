# SPDX-License-Identifier: LGPL-3.0-or-later

# `bysl ci-run`: the step list is a pure function of the system, the dry run prints every
# step and runs none, --skip-build drops the build and the report, and the installer
# report finds only the installers of the system. No step runs here.

using Test

module TCiRun
using Test
using Dev: Platform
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

@testset "the --clean steps: dev packages, audit not done, cleanroom, marker" begin
    steps = CiRun.clean_steps(; installer = "in/baysol-1-windows-x64.exe")
    @test [s.name for s in steps] == ["packages", "audit", "cleanroom", "marker"]
    @test steps[1].commands == [CiRun.instantiate_command("julia", "dev")]
    @test steps[1].commands[1][3] == "--project=" * in_root("dev")
    @test steps[2].kind === :notdone
    @test steps[3].commands == [["bysl", "cleanroom", "--installer",
        "in/baysol-1-windows-x64.exe"]]
    @test steps[4].kind === :marker && steps[4].file == "in/baysol-1-windows-x64.exe"
    threaded = CiRun.clean_steps(; installer = "x.exe", threads = "4")
    @test threaded[3].commands == [["bysl", "cleanroom", "--installer", "x.exe",
        "--threads", "4"]]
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
    # a step that is not done does not fail the run and is named in the table
    audit = CiRun.Step("audit", Vector{String}[], nothing, :notdone, "")
    text = capture_stdout(() -> CiRun.execute([audit], dir, :linux))
    @test occursin("not done", text) && occursin("bysl audit reads a bundle folder", text)
end

@testset "--clean: dry run, exclusive options, one installer" begin
    dir = scratch_dir()
    status, out = run_tool("ci-run", "--clean", dir, "--dry-run")
    @test status == 0
    @test says(out, "=== packages", "=== audit", "=== cleanroom", "=== marker",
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
    @test pick(["build"], false) == ["deps", "packages", "build"]
    @test pick(nothing, true) == ["deps", "packages", "fits"]
    @test pick(["unit-tests"], true) == ["deps", "packages", "unit-tests", "fits"]
    @test pick(["report"], false) == ["deps", "packages", "report"]
    @test pick(["build", "unit-tests"], false) ==
          ["deps", "packages", "unit-tests", "build"]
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
    @test says(out, "=== deps", "=== packages", "=== build", "\$ bysl pkg --out")
    @test !occursin("=== unit-tests", out) && !occursin("=== report", out)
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
    # the workflow passes --only and --fit to the clean mode too: checked, not used
    dir = scratch_dir()
    status, out = run_tool("ci-run", "--clean", dir, "--only", "build", "--dry-run")
    @test status == 0 && says(out, "=== cleanroom")
    status, out = run_tool("ci-run", "--clean", dir, "--fit", "A1", "--dry-run")
    @test status == 0
    # the defer flag is no conflict: the workflow passes it with --fit on Windows
    status, out = run_tool("ci-run", "--dry-run", "--fit", "A1", "--defer-cleanroom")
    @test status == 0 && says(out, "=== fits")
end

end # module TCiRun
