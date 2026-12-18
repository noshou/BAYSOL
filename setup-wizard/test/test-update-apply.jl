# SPDX-License-Identifier: GPL-3.0-or-later

# Included by runtests.jl inside its test set: the apply step of the update. No process is
# started, and no installed folder is changed except the test folders. The finisher
# commands are checked as data. Needs `UPDATE_HASH_ABC` and `updateGet` of test-update.jl.

@testset "update apply: the finisher commands are plain data" begin
    S = SetupWizard
    plan = (; version = "v0.7.0", installer = "/t/x/baysol-0.7.0-linux-x64.run",
        folder = "/h/app/baysol", old = "/h/app/baysol.old", parent = "/h/app",
        pid = 4242, system = "linux", staged = 1.0, dir = "/t/x",
        log = "/t/x/update.log", script = "/t/x/update-finish.sh")
    cmd = S._finishCommand(:linux, plan)
    @test cmd.exec[1] == "sh"
    @test cmd.exec[2] == plan.script
    @test cmd.exec[3:end] == ["4242", plan.folder, plan.old, plan.parent, plan.installer,
        plan.log, "linux", plan.dir]
    @test !("-c" in cmd.exec)  # no shell string
    @test cmd.dir == plan.parent  # never inside the install folder
    @test "BAYSOL_IN_TERMINAL=1" in cmd.env  # the installer opens no window
    mac = S._finishCommand(:macos, plan)
    @test "macos" in mac.exec && mac.exec[2] == plan.script
    win = S._finishCommand(:windows, plan)
    @test win.exec[1] == "powershell"
    @test !any(e -> occursin(plan.folder, e), win.exec)  # paths travel in the environment
    @test "BAYSOL_FOLDER=$(plan.folder)" in win.env
    @test "BAYSOL_OLD=$(plan.old)" in win.env
    @test "BAYSOL_INSTALLER=$(plan.installer)" in win.env
    @test occursin("Move-Item", win.exec[end])
    @test_throws ArgumentError S._finishCommand(:bsd, plan)
end

@testset "update apply: the shell finisher holds no path" begin
    S = SetupWizard
    text = S._finishScript()
    @test !occursin("/h/app", text)
    @test occursin("--no-setup", text) && occursin("hdiutil attach", text)
    @test occursin("kill -0", text) && occursin("mv -- ", text)
    @test occursin("BAYSOL_IN_TERMINAL", text)
    @test occursin("-lt $(S.FINISH_TRIES)", text)
    @test !occursin("sh -c", text)
end

@testset "update apply: checks that run in time, or not at all" begin
    S = SetupWizard
    rel = S.Release("v0.7.0", (0, 7, 0), S.Asset[])
    @test S.checkForUpdate("0.6.1"; check = c -> rel) === rel
    @test S.checkForUpdate("0.6.1"; check = c -> nothing) === nothing
    @test S.checkForUpdate("0.6.1"; check = c -> error("offline")) === nothing
    # a check that is still running after the wait gives nothing
    @test S.checkForUpdate("0.6.1"; check = c -> (sleep(2); rel), wait = 0.1) === nothing
    @test S.UPDATING == 24
end

# a release with the installer of `os` (name `file`) and a checksum file for `hash`
function applyRelease(file::AbstractString, hash::AbstractString)
    base = "https://example.invalid/"
    assets = [SetupWizard.Asset(file, base * file, 3),
        SetupWizard.Asset("SHA256SUMS", base * "SHA256SUMS", 100)]
    files = Dict(base * file => codeunits("abc"),
        base * "SHA256SUMS" => codeunits("$hash  $file\n"))
    return (SetupWizard.Release("v0.7.0", (0, 7, 0), assets), files)
end

# a folder that holds a program, as a bundle does: `baysol` inside `path`
function applyBundle(path::AbstractString)::String
    mkpath(path)
    write(joinpath(path, "baysol"), "program")
    return path
end

@testset "update apply: staging keeps the install and writes the plan" begin
    S = SetupWizard
    d = mktempdir()
    folder = applyBundle(joinpath(d, "app", "baysol"))
    tmp = mkpath(joinpath(d, "tmp"))
    rel, files = applyRelease("baysol-0.7.0-linux-x64.run", UPDATE_HASH_ABC)
    seen = Cmd[]
    dir = S.stageUpdate(rel, folder; download = updateGet(files),
        spawn = c -> push!(seen, c), tmp, os = :linux, arch = :x86_64,
        clock = () -> 1234.5)
    @test isfile(joinpath(folder, "baysol"))  # the install is not touched yet
    @test dirname(dir) == tmp
    @test isfile(joinpath(dir, "baysol-0.7.0-linux-x64.run"))
    text = read(joinpath(dir, "update-plan.txt"), String)
    @test occursin("folder\t$folder\n", text) && occursin("staged\t1234.5\n", text)
    @test occursin("old\t$folder.old\n", text) && occursin("system\tlinux\n", text)
    @test isfile(joinpath(dir, "update-finish.sh"))
    @test length(seen) == 1 && seen[1].exec[1] == "sh"
end

@testset "update apply: Windows and macOS staging, one command each" begin
    S = SetupWizard
    d = mktempdir()
    folder = applyBundle(joinpath(d, "app", "baysol"))
    rel, files = applyRelease("baysol-0.7.0-windows-x64.exe", UPDATE_HASH_ABC)
    seen = Cmd[]
    dir = S.stageUpdate(rel, folder; download = updateGet(files),
        spawn = c -> push!(seen, c), tmp = d, os = :windows, arch = :x86_64)
    @test !isfile(joinpath(dir, "update-finish.sh"))  # PowerShell needs no script file
    @test seen[1].exec[1] == "powershell"
    rel2, files2 = applyRelease("baysol-0.7.0-macos-arm64.dmg", UPDATE_HASH_ABC)
    seen2 = Cmd[]
    dir2 = S.stageUpdate(rel2, folder; download = updateGet(files2),
        spawn = c -> push!(seen2, c), tmp = d, os = :macos, arch = :aarch64)
    @test isfile(joinpath(dir2, "update-finish.sh"))
    @test "macos" in seen2[1].exec
end

@testset "update apply: a refused or failed staging leaves the install" begin
    S = SetupWizard
    d = mktempdir()
    folder = applyBundle(joinpath(d, "app", "baysol"))
    rel, files = applyRelease("baysol-0.7.0-linux-x64.run", UPDATE_HASH_ABC)
    never = c -> error("no start expected")
    # no program in the folder: refused before anything is written
    other = mkpath(joinpath(d, "other"))
    @test_throws S.UpdateError S.stageUpdate(rel, other; download = updateGet(files),
        spawn = never, tmp = d, os = :linux, arch = :x86_64)
    # an old folder that is in the way
    mkpath(folder * ".old")
    @test_throws S.UpdateError S.stageUpdate(rel, folder; download = updateGet(files),
        spawn = never, tmp = d, os = :linux, arch = :x86_64)
    rm(folder * ".old"; recursive = true)
    # a checksum that does not match: the temp folder is removed again
    tmp = mkpath(joinpath(d, "tmp"))
    bad, badFiles = applyRelease("baysol-0.7.0-linux-x64.run", repeat("0", 64))
    @test_throws S.UpdateError S.stageUpdate(bad, folder; download = updateGet(badFiles),
        spawn = never, tmp, os = :linux, arch = :x86_64)
    @test isempty(readdir(tmp))
    @test isfile(joinpath(folder, "baysol"))
    # the finisher cannot start: the temp folder is removed, the error says why
    err = try
        S.stageUpdate(rel, folder; download = updateGet(files),
            spawn = c -> error("no shell"), tmp, os = :linux, arch = :x86_64)
        nothing
    catch e
        e
    end
    @test err isa S.UpdateError && occursin("could not start", err.message)
    @test isempty(readdir(tmp))
    @test isfile(joinpath(folder, "baysol"))
end

@testset "update apply: the offer is one Yes/No question, default No" begin
    S = SetupWizard
    rel = S.Release("v0.7.0", (0, 7, 0), S.Asset[])
    defaults = Bool[]
    io = IOBuffer()
    no = (io, q, d) -> (push!(defaults, d); false)
    never = (r, f; protect) -> error("not asked")
    @test !S.offerUpdate(io, rel, "/x/baysol"; ask = no, stage = never)
    @test defaults == [false]
    @test occursin("Nothing changed.", String(take!(io)))
    staged = Ref(false)
    yes = (io, q, d) -> true
    stage = (r, f; protect) -> (staged[] = true; "dir")
    @test S.offerUpdate(io, rel, "/x/baysol"; ask = yes, stage)
    @test staged[]
    @test occursin("runs after this window closes", String(take!(io)))
    broken = (r, f; protect) -> throw(S.UpdateError("checksum does not match.\nmore"))
    @test !S.offerUpdate(io, rel, "/x/baysol"; ask = yes, stage = broken)
    text = String(take!(io))
    @test occursin("Update failed: update: checksum does not match.", text)
    @test count('\n', text) == 1  # one line for the error
end
