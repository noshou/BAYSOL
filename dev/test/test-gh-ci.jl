# SPDX-License-Identifier: LGPL-3.0-or-later

# `bysl gh-ci`: the step list is a pure function of the system, the dry run prints every
# step and runs none, --skip-build drops the build and the report, and the installer
# report finds only the installers of the system. No step runs here.

using Test

module TGhCi
using Test
using Dev: Platform
using Dev.GhCi
using Dev.Common: in_root
using .Main.Helpers

const NAMES = ["deps", "packages", "tool-tests", "unit-tests", "tui-tests",
    "wizard-tests", "build", "report"]

@testset "the step list and its order, on every system" begin
    for system in (:windows, :linux, :macos, :other)
        names = [s.name for s in GhCi.steps(system; out = "out")]
        @test names == NAMES
    end
    @test [s.name for s in GhCi.steps(:linux; out = "out", threads = "4")] == NAMES
end

@testset "the npm program is per system" begin
    tui(system) = only(filter(s -> s.name == "tui-tests", GhCi.steps(system; out = "o")))
    @test tui(:windows).commands == [["npm.cmd", "test"]]
    @test tui(:linux).commands == [["npm", "test"]]
    @test tui(:macos).dir == in_root("tui")
end

@testset "the threads reach the bysl steps only" begin
    steps = GhCi.steps(:linux; out = "o", threads = "4")
    @test ["bysl", "unit", "--threads", "4"] in
          [c for s in steps for c in s.commands]
    @test ["bysl", "unit"] in [c for s in GhCi.steps(:linux; out = "o") for c in s.commands]
end

@testset "the installer extension per system" begin
    @test GhCi.installer_extension(:windows) == ".exe"
    @test GhCi.installer_extension(:linux) == ".run"
    @test GhCi.installer_extension(:macos) == ".dmg"
    @test GhCi.installer_extension(:other) === nothing
end

@testset "the report lists the installers of the system only" begin
    out = scratch_dir()
    write_file(joinpath(out, "baysol-1.0.0-windows-x64.exe"), "abc")
    write_file(joinpath(out, "baysol-1.0.0-windows-x64.LOG"), "log")
    files = GhCi.installers(out, :windows)
    @test [basename(f) for f in files] == ["baysol-1.0.0-windows-x64.exe"]
    text = capture_stdout(() -> GhCi.report(out, :windows))
    @test occursin("baysol-1.0.0-windows-x64.exe  3 bytes", text)
    empty = scratch_dir()
    @test !GhCi.report(empty, :windows; io = devnull)
    @test !GhCi.report(out, :other; io = devnull)
end

@testset "dry run prints every step and runs nothing" begin
    status, out = run_tool("gh-ci", "--dry-run")
    @test status == 0
    npm = Platform.iswindows() ? "npm.cmd" : "npm"
    @test says(out, "=== deps", "\$ bysl deps --yes", "\$ bysl test", "\$ bysl unit",
        "=== tui-tests", "\$ $npm test", "=== wizard-tests", "\$ JULIA --startup-file=no",
        "=== build", "\$ bysl pkg --out", "=== report")
    @test !occursin("=== summary", out)
end

@testset "dry run with --skip-build drops the build and the report" begin
    status, out = run_tool("gh-ci", "--dry-run", "--skip-build")
    @test status == 0
    @test says(out, "=== wizard-tests")
    @test !occursin("=== build", out) && !occursin("=== report", out)
end

@testset "the threads are passed on" begin
    status, out = run_tool("gh-ci", "--dry-run", "--threads", "4")
    @test status == 0 && says(out, "\$ bysl deps --yes --threads 4")
end

@testset "a wrong command line fails with a message" begin
    status, out = run_tool("gh-ci", "--bogus")
    @test status == 2 && says(out, "unknown option --bogus")
    status, out = run_tool("gh-ci", "extra")
    @test status == 2 && says(out, "unexpected argument extra")
end

end # module TGhCi
