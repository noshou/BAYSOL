# SPDX-License-Identifier: GPL-3.0-or-later

# `bysl gh-ci`: the controller. A fake runner answers every git and gh call, so no program
# runs and no branch is pushed. Covers the names, the branch, the matrices, the snapshot
# commands, the summary, the dry run, --no-wait, the end of a failed run and the state file.

using Test
using Dates
using JSON3

module TGhCi
using Test
using Dev: Platform
using Dev.GhCi
using Dev.Common
using .Main.Helpers
using Dates
using JSON3

const COMMIT = "c0mm1t"

const RUNS = """[{"databaseId":7,"headSha":"c0mm1t","status":"in_progress",
    "conclusion":null,"number":42,"url":"https://example.invalid/runs/7"}]"""

function job(name, status, conclusion; steps = [], id = nothing)
    j = Dict("name" => name, "status" => status, "conclusion" => conclusion,
        "steps" => steps)
    id === nothing || (j["databaseId"] = id)
    return j
end

step(name, status, conclusion = nothing) =
    Dict("name" => name, "status" => status, "conclusion" => conclusion)

view_json(status, conclusion, jobs) = JSON3.write(
    Dict("status" => status,
        "conclusion" => conclusion, "number" => 42, "url" => "u", "jobs" => jobs),
)

# Does the command `c` begin with the words `p`?
starts(c, p) = length(c) >= length(p) && c[1:length(p)] == p

# A runner that answers git and gh. `views` are the answers of `gh run view` in turn;
# `nothing` gives a failed call. Returns the runner and the list of the calls it got.
function fake_runner(views; runs = RUNS, auth = 0, notes = "")
    calls = Vector{String}[]
    n = Ref(0)
    function runner(cmd::Vector{String}; dir = "", env = Dict{String,String}())
        push!(calls, copy(cmd))
        starts(cmd, ["gh", "auth"]) && return (auth, "", "not logged in")
        cmd == ["git", "rev-parse", "HEAD"] && return (0, "HEADSHA\n", "")
        cmd == ["git", "rev-parse", "--short", "HEAD"] && return (0, "HEADSH\n", "")
        starts(cmd, ["git", "config"]) && return (1, "", "")
        starts(cmd, ["git", "commit-tree"]) && return (0, COMMIT * "\n", "")
        starts(cmd, ["git", "write-tree"]) && return (0, "TREE\n", "")
        starts(cmd, ["gh", "run", "list"]) && return (0, runs, "")
        starts(cmd, ["gh", "api"]) && return (0, notes, "")
        if starts(cmd, ["gh", "run", "view"])
            n[] += 1
            v = views[min(n[], length(views))]
            v === nothing && return (1, "", "view failed")
            return (0, v, "")
        end
        return (0, "", "")
    end
    return runner, calls
end

noop(_) = nothing

cancelled(calls) = any(c -> starts(c, ["gh", "run", "cancel"]), calls)
deleted(calls) = any(c -> starts(c, ["git", "push", "origin", "--delete"]), calls)

@testset "all 31 subsets parse to the ordered list" begin
    subsets = Vector{String}[]
    for mask in 1:31
        push!(subsets, [GhCi.SYSTEMS[i] for i in 1:5 if (mask >> (i - 1)) & 1 == 1])
    end
    @test length(subsets) == 31
    for chosen in subsets
        @test GhCi.parse_systems(reverse(chosen)) == chosen
        @test GhCi.parse_systems(vcat(chosen, chosen)) == chosen
    end
    @test GhCi.parse_systems(String[]) == collect(GhCi.SYSTEMS)
    @test GhCi.parse_systems(["all"]) == collect(GhCi.SYSTEMS)
    @test GhCi.SYSTEMS == ("linux-x64", "linux-arm64", "windows-x64", "macos-arm64",
        "macos-x64")
end

@testset "an unknown name fails with status 2 and lists the names" begin
    err = try
        GhCi.parse_systems(["windows-x64", "solaris"])
        nothing
    catch e
        e
    end
    @test err isa Common.ToolError && err.status == 2
    @test occursin("unknown system solaris", err.message)
    @test occursin("linux-arm64", err.message)
    status, out = run_tool("gh-ci", "solaris", "--dry-run")
    @test status == 2 && says(out, "unknown system solaris")
end

@testset "the systems that a call locks in the daemon" begin
    @test GhCi.lock_systems(["windows-x64", "--no-wait"]) == ["windows-x64"]
    @test GhCi.lock_systems(String[]) == collect(GhCi.SYSTEMS)
    @test GhCi.lock_systems(["windows-x64", "--dry-run"]) == String[]
    @test GhCi.lock_systems(["--help"]) == String[]
    @test GhCi.lock_systems(["--finish", "state.json"]) == String[]
    @test GhCi.lock_systems(["solaris"]) == String[]
end

@testset "the branch name" begin
    t = DateTime(2026, 12, 11, 4, 15, 0)
    @test GhCi.branch_name(["windows-x64", "macos-arm64"], t) ==
          "gh-ci/20261211041500-windows-x64+macos-arm64"
    @test GhCi.branch_name(collect(GhCi.SYSTEMS), t) == "gh-ci/20261211041500-all"
    @test GhCi.branch_name(["linux-x64"], t) == "gh-ci/20261211041500-linux-x64"
end

@testset "the matrix JSON for a few subsets" begin
    build, clean = GhCi.matrix_text(["windows-x64"])
    @test build == """[{"name":"windows-x64","os":"windows-2025","defer":true}]"""
    @test clean == """[{"name":"windows-x64","os":"windows-2025","ext":"exe"}]"""
    build, clean = GhCi.matrix_text(["linux-x64", "macos-x64"])
    @test build ==
          """[{"name":"linux-x64","os":"ubuntu-24.04","defer":false},""" *
          """{"name":"macos-x64","os":"macos-15-intel","defer":true}]"""
    @test clean == """[{"name":"macos-x64","os":"macos-15-intel","ext":"dmg"}]"""
    build, clean = GhCi.matrix_text(["linux-arm64"])
    @test clean == "[]"
    @test occursin("ubuntu-24.04-arm", build)
    build, clean = GhCi.matrix_text(collect(GhCi.SYSTEMS))
    @test count(==('{'), build) == 5 && count(==('{'), clean) == 3
end

@testset "the snapshot command lines" begin
    cmds = GhCi.snapshot_commands("HEADSHA", "HEADSH")
    @test cmds == [
        ["git", "read-tree", "HEADSHA"],
        ["git", "add", "-A"],
        ["git", "write-tree"],
        ["git", "commit-tree", "<tree>", "-p", "HEADSHA", "-m", "gh-ci snapshot of HEADSH"],
    ]
    @test GhCi.push_command("abc", "gh-ci/x-all") ==
          ["git", "push", "origin", "abc:refs/heads/gh-ci/x-all"]
    @test GhCi.delete_command("gh-ci/x-all") ==
          ["git", "push", "origin", "--delete", "gh-ci/x-all"]
end

@testset "the summary: ok, failed step, failed clean job, job not run" begin
    ok = JSON3.read(
        view_json(
            "completed",
            "success",
            [
                job("windows-x64", "completed", "success"),
                job("continue windows-x64", "completed", "success"),
                job("finish windows-x64", "completed", "success"),
                job("clean windows-x64", "completed", "success"),
            ],
        ),
    )
    rows = GhCi.summary_rows(["windows-x64"], ok[:jobs])
    @test GhCi.all_passed(rows)
    text = GhCi.summary_text(rows, 42)
    @test occursin("windows-x64", text) && occursin("ok", text)
    @test occursin("draft release tag: build-42", text)
    failed = JSON3.read(
        view_json(
            "completed",
            "failure",
            [
                job(
                    "windows-x64",
                    "completed",
                    "failure",
                    steps = [
                        step("Unit tests", "completed", "success"),
                        step("Build", "completed", "failure"),
                    ],
                ),
            ],
        ),
    )
    rows = GhCi.summary_rows(["windows-x64"], failed[:jobs])
    @test rows[1].result == "FAILED (Build)" && !GhCi.all_passed(rows)
    @test occursin("FAILED (Build)", GhCi.summary_text(rows, 42))
    @test !occursin("draft release tag", GhCi.summary_text(rows, 42))
    clean_failed = JSON3.read(
        view_json(
            "completed",
            "failure",
            [
                job("macos-arm64", "completed", "success"),
                job("continue macos-arm64", "completed", "success"),
                job("finish macos-arm64", "completed", "success"),
                job(
                    "clean macos-arm64",
                    "completed",
                    "failure",
                    steps = [
                        step("Clean room", "completed", "failure"),
                    ],
                ),
            ],
        ),
    )
    rows = GhCi.summary_rows(["macos-arm64"], clean_failed[:jobs])
    @test rows[1].result == "ok" && rows[1].clean == "FAILED (Clean room)"
    @test !GhCi.all_passed(rows)
    # a clean job the run did not make is a failure; Linux has no clean job
    rows = GhCi.summary_rows(["macos-x64", "linux-x64"], ok[:jobs])
    @test rows[1].clean == "FAILED (not run)" && rows[2].clean == "-"
end

@testset "a system is done when its build and clean jobs ended" begin
    # the jobs go through JSON, as `gh run view` gives them
    as_jobs(js) = JSON3.read(JSON3.write(js))
    done = GhCi.system_done
    @test !done("windows-x64", as_jobs([]))
    @test !done("linux-x64", as_jobs([job("linux-x64", "in_progress", nothing)]))
    # Linux has no clean job: its build job alone ends the system
    @test done(
        "linux-x64",
        as_jobs([
            job("linux-x64", "completed", "success"),
            job("continue linux-x64", "completed", "success"),
            job("finish linux-x64", "completed", "success"),
        ]),
    )
    win = [job("windows-x64", "completed", "success"),
        job("continue windows-x64", "completed", "success"),
        job("finish windows-x64", "completed", "success"),
        job("clean windows-x64", "in_progress", nothing)]
    @test !done("windows-x64", as_jobs(win))
    win[4] = job("clean windows-x64", "completed", "success")
    @test done("windows-x64", as_jobs(win))
    # a failed build: no clean job runs, so the system is done at once
    @test done("macos-arm64", as_jobs([job("macos-arm64", "completed", "failure")]))
end

@testset "the job `continue` is the second half of a build" begin
    as_jobs(js) = JSON3.read(JSON3.write(js))
    first_half = job("linux-x64", "completed", "success")
    @test !GhCi.system_done("linux-x64", as_jobs([first_half]))
    running = job("continue linux-x64", "in_progress", nothing)
    @test !GhCi.system_done("linux-x64", as_jobs([first_half, running]))
    failed = job("continue linux-x64", "completed", "failure";
        steps = [step("Continue the build", "completed", "failure")])
    jobs = as_jobs([first_half, failed])
    @test GhCi.system_done("linux-x64", jobs)
    @test GhCi.summary_rows(["linux-x64"], jobs)[1].result ==
          "FAILED (Continue the build)"
    # the third job: the system waits for it, and its failure is the result
    second = job("continue linux-x64", "completed", "success")
    @test !GhCi.system_done("linux-x64", as_jobs([first_half, second]))
    third = job("finish linux-x64", "completed", "failure";
        steps = [step("Continue the build", "completed", "failure")])
    jobs = as_jobs([first_half, second, third])
    @test GhCi.system_done("linux-x64", jobs)
    @test GhCi.summary_rows(["linux-x64"], jobs)[1].result ==
          "FAILED (Continue the build)"
end

@testset "the released line: the system name, else nothing" begin
    @test GhCi.released_system(
        "released: windows-x64 (its jobs ended; the lock is free)",
    ) ==
          "windows-x64"
    @test GhCi.released_system("released: macos-arm64") == "macos-arm64"
    @test GhCi.released_system("released: ") === nothing
    @test GhCi.released_system("run: released: linux-x64") === nothing
    @test GhCi.released_system("  30 s  linux-x64 completed") === nothing
end

@testset "watch announces each finished system exactly once" begin
    names = ["windows-x64", "macos-arm64", "linux-x64"]
    v1 = view_json(
        "in_progress",
        nothing,
        [
            job("windows-x64", "completed", "success"),
            job("continue windows-x64", "completed", "success"),
            job("finish windows-x64", "completed", "success"),
            job("clean windows-x64", "in_progress", nothing),
            job("macos-arm64", "in_progress", nothing),
            job("linux-x64", "in_progress", nothing),
        ],
    )
    v2 = view_json(
        "in_progress",
        nothing,
        [
            job("windows-x64", "completed", "success"),
            job("continue windows-x64", "completed", "success"),
            job("finish windows-x64", "completed", "success"),
            job("clean windows-x64", "completed", "success"),
            job("macos-arm64", "completed", "failure"),
            job("linux-x64", "in_progress", nothing),
        ],
    )
    v3 = view_json(
        "completed",
        "failure",
        [
            job("windows-x64", "completed", "success"),
            job("continue windows-x64", "completed", "success"),
            job("finish windows-x64", "completed", "success"),
            job("clean windows-x64", "completed", "success"),
            job("macos-arm64", "completed", "failure"),
            job("linux-x64", "completed", "success"),
            job("continue linux-x64", "completed", "success"),
            job("finish linux-x64", "completed", "success"),
        ],
    )
    views = [v1, v2, v2, v3]   # v2 twice: the announcement must not repeat
    i = Ref(0)
    view = () -> begin
        i[] += 1
        JSON3.read(views[min(i[], length(views))])
    end
    io = IOBuffer()
    final = GhCi.watch(view, names; sleeper = noop, clock = () -> 0.0, out = io)
    text = String(take!(io))
    @test final.status == "completed"
    @test count("released: windows-x64", text) == 1
    @test count("released: macos-arm64", text) == 1
    @test count("released: linux-x64", text) == 1
    # windows-x64 is released after its clean job ended (in the view v2), not before
    @test findfirst("released: windows-x64", text)[1] >
          findlast("clean windows-x64", text)[1]
    @test occursin("released: windows-x64 (its jobs ended; the lock is free)", text)
end

@testset "the dry run prints the plan and runs nothing" begin
    runner, calls = fake_runner([nothing])
    io = IOBuffer()
    status = GhCi.control(["windows-x64", "macos-arm64", "--dry-run"]; runner, out = io)
    text = String(take!(io))
    @test status == 0 && isempty(calls)
    @test says(text, "systems: windows-x64, macos-arm64", "branch:  gh-ci/",
        "windows-x64+macos-arm64", "\$ git push origin <snapshot>:refs/heads/gh-ci/",
        "\$ gh run list --branch", "\$ gh run cancel <run>",
        "\$ git push origin --delete")
    status, out = run_tool("gh-ci", "windows-x64", "--dry-run", "--no-wait")
    @test status == 0 && says(out, "branch:  gh-ci/", "The run and the branch are kept")
    @test !occursin("\$ git push origin --delete", out)
end

@testset "the usage text names the options and the exit statuses" begin
    status, out = run_tool("gh-ci", "--help")
    @test status == 0 && says(out, "--no-wait", "--dry-run", "gh auth login")
end

@testset "a run that passes: the summary and the exit status 0" begin
    done = view_json(
        "completed",
        "success",
        [
            job("linux-x64", "completed", "success"),
            job("continue linux-x64", "completed", "success"),
            job("finish linux-x64", "completed", "success"),
        ],
    )
    runner, calls = fake_runner([done])
    io = IOBuffer()
    status = GhCi.control(["linux-x64"]; runner, sleeper = noop, out = io, interval = 0)
    text = String(take!(io))
    @test status == 0
    @test says(text, "run: https://example.invalid/runs/7", "=== summary (run 42)",
        "draft release tag: build-42")
    @test deleted(calls) && !cancelled(calls)
end

@testset "a system that gets no runner runs again; that is no failure" begin
    lost = view_json(
        "completed",
        "cancelled",
        [
            job("macos-arm64", "completed", "cancelled"; id = 5),
            job("continue macos-arm64", "completed", "success"),
            job("finish macos-arm64", "completed", "skipped"),
            job("clean macos-arm64", "completed", "skipped"),
        ],
    )
    passed = view_json(
        "completed",
        "success",
        [
            job("macos-arm64", "completed", "success"),
            job("continue macos-arm64", "completed", "success"),
            job("finish macos-arm64", "completed", "success"),
            job("clean macos-arm64", "completed", "success"),
        ],
    )
    note = "The job was not acquired by Runner of type hosted even after multiple attempts"
    runner, calls = fake_runner([lost, passed]; notes = note)
    io = IOBuffer()
    status = GhCi.control(["macos-arm64"]; runner, sleeper = noop, out = io, interval = 0)
    text = String(take!(io))
    @test status == 0
    @test says(text, "capacity: no runner for macos-arm64", "released: macos-arm64",
        "last try in run 42")
    @test count(c -> starts(c, ["git", "push", "origin", "--delete"]), calls) == 2
    @test count(c -> starts(c, ["gh", "api"]), calls) == 1
    @test count(c -> startswith(get(c, 4, ""), "$COMMIT:refs/heads/gh-ci/"), calls) == 2
    # a job cancelled with no note of a missing runner is a real cancellation
    runner2, calls2 = fake_runner([lost]; notes = "")
    status2 = GhCi.control(["macos-arm64"]; runner = runner2, sleeper = noop,
        out = devnull, interval = 0)
    @test status2 == 1
    @test count(c -> starts(c, ["git", "push", "origin", "--delete"]), calls2) == 1
end

@testset "a later job with no runner runs again alone; the build is not run again" begin
    chain(cont, id) = [
        job("macos-arm64", "completed", "success"; id = 5),
        job("continue macos-arm64", "completed", cont; id = id),
        job("finish macos-arm64", "completed", cont == "success" ? "success" : "skipped"),
        job("clean macos-arm64", "completed", cont == "success" ? "success" : "skipped"),
    ]
    lost = view_json("completed", "failure", chain("cancelled", 6))
    again = view_json(
        "in_progress",
        nothing,
        [
            job("macos-arm64", "completed", "success"; id = 5),
            job("continue macos-arm64", "in_progress", nothing; id = 8),
        ],
    )
    passed = view_json("completed", "success", chain("success", 8))
    note = "The job was not acquired by Runner of type hosted even after multiple attempts"
    runner, calls = fake_runner([lost, again, passed]; notes = note)
    io = IOBuffer()
    status = GhCi.control(["macos-arm64"]; runner, sleeper = noop, out = io, interval = 0)
    text = String(take!(io))
    @test status == 0
    @test says(text, "no runner for a job of macos-arm64; only that job runs again",
        "released: macos-arm64")
    @test ["gh", "run", "rerun", "7", "--job", "6"] in calls
    # no second branch: the build stays
    @test count(c -> startswith(get(c, 4, ""), "$COMMIT:refs/heads/gh-ci/"), calls) == 1
    # a job that loses its machine on every try ends after MAX_TRIES
    runner2, calls2 = fake_runner([lost]; notes = note)
    status2 = GhCi.control(["macos-arm64"]; runner = runner2, sleeper = noop,
        out = devnull, interval = 0)
    @test status2 == 1
    @test count(c -> starts(c, ["gh", "run", "rerun"]), calls2) == GhCi.MAX_TRIES - 1
end

@testset "one failed look at the run (a GitHub server error) is made again" begin
    ok = view_json("completed", "success", [job("linux-x64", "completed", "success")])
    seen = Float64[]
    runner, calls = fake_runner([nothing, nothing, ok])
    look = GhCi.run_viewer(runner, "root", 7; sleeper = p -> push!(seen, p), pause = 3)
    @test look().status == "completed"
    @test seen == [3.0, 3.0]
    runner, _ = fake_runner([nothing])
    look = GhCi.run_viewer(runner, "root", 7; sleeper = noop, tries = 4)
    @test_throws Common.ToolError look()
end

@testset "a failed job that pushes the build log fails the run" begin
    chain(logs) = [
        job("linux-x64", "completed", "success"),
        job("continue linux-x64", "completed", "success"),
        job("finish linux-x64", "completed", "success"),
        job("logs linux-x64", "completed", logs),
    ]
    for (logs, code) in (("success", 0), ("skipped", 0), ("failure", 1))
        runner, _ = fake_runner([view_json("completed", "success", chain(logs))])
        io = IOBuffer()
        status = GhCi.control(["linux-x64"]; runner, sleeper = noop, out = io, interval = 0)
        @test status == code
        @test occursin("build log not pushed: linux-x64", String(take!(io))) == (code == 1)
    end
end

@testset "a job that ran steps and was cancelled is no lost runner" begin
    j = job("macos-arm64", "completed", "cancelled"; id = 9,
        steps = [step("Run", "completed", "cancelled")])
    @test !GhCi.no_steps_cancelled(JSON3.read(JSON3.write(j)))
    @test GhCi.no_steps_cancelled(
        JSON3.read(JSON3.write(job("macos-arm64", "completed", "cancelled"; id = 9))))
    @test !GhCi.system_done("macos-arm64",
        [JSON3.read(JSON3.write(job("macos-arm64", "completed", "cancelled"; id = 9)))])
end

@testset "the jobs of a called workflow have plain names" begin
    raw = [Dict(:name => "linux-x64 / linux-x64", :status => "completed"),
        Dict(:name => "linux-x64 / continue linux-x64", :status => "queued"),
        Dict(:name => "plan", :status => "completed")]
    plain = GhCi.plain_jobs(raw)
    @test [j[:name] for j in plain[1:2]] == ["linux-x64", "continue linux-x64"]
    @test plain[3][:name] == "plan" && plain[2][:status] == "queued"
    @test GhCi.named_job(plain, "continue linux-x64") !== nothing
    # a skipped job keeps the template of its name: the system is the caller's name
    skipped = GhCi.plain_jobs([
        Dict(:name => "linux-x64 / continue \${{ inputs.name }}", :status => "completed"),
        Dict(:name => "macos-x64 / logs \${{ inputs.name }}", :status => "completed"),
    ])
    @test [j[:name] for j in skipped] == ["continue linux-x64", "logs macos-x64"]
end

@testset "a build that did not stop: its later jobs are skipped and the run passes" begin
    # the job names are those of run 122 on GitHub: a skipped job keeps its template
    tpl = "\${{ inputs.name }}"
    chain(system, clean) = [
        job("$system / $system", "completed", "success"),
        job("$system / continue $tpl", "completed", "skipped"),
        job("$system / finish $tpl", "completed", "skipped"),
        job("$system / clean " * (clean ? system : tpl), "completed",
            clean ? "success" : "skipped"),
        job("$system / logs $system", "completed", "success"),
    ]
    for (system, clean) in (("linux-x64", false), ("windows-x64", true))
        runner, _ = fake_runner([view_json("completed", "success", chain(system, clean))])
        io = IOBuffer()
        status = GhCi.control([system]; runner, sleeper = noop, out = io, interval = 0)
        out = String(take!(io))
        @test status == 0
        @test says(out, "released: $system")
        @test !occursin("FAILED", out)
    end
    # a skipped later job after a failed build is no pass
    bad = [job("linux-x64 / linux-x64", "completed", "failure"),
        job("linux-x64 / continue $tpl", "completed", "skipped")]
    runner, _ = fake_runner([view_json("completed", "failure", bad)])
    @test GhCi.control(["linux-x64"]; runner, sleeper = noop, out = devnull,
        interval = 0) == 1
end

@testset "ci.yml calls system.yml once for each system, with the table of the runners" begin
    ci = read(joinpath(repo_dir, ".github", "workflows", "ci.yml"), String)
    sys = read(joinpath(repo_dir, ".github", "workflows", "system.yml"), String)
    for r in GhCi.RUNNERS
        i = findfirst("\n  $(r.name):\n", ci)
        @test i !== nothing
        i === nothing && continue
        block = first(split(ci[first(i):end], "\n\n"; limit = 2))
        @test occursin("      os: $(r.os)\n", block)
        @test occursin("      defer: $(r.defer)\n", block)
        @test occursin("      ext: $(r.ext)\n", block)
        @test occursin("uses: ./.github/workflows/system.yml", block)
    end
    # a system goes on at once: its jobs depend on its own jobs only, not on a matrix
    # (the one matrix is the four trace parts of a system, not the systems)
    @test count("matrix:", sys) == 1 && occursin("matrix:\n        part:", sys)
    @test !occursin("needs.plan", sys)
    @test occursin("    needs: [build, tools]\n", sys) &&
          occursin("    needs: [build, tools, trace]\n", sys) &&
          occursin("    needs: [build, continue]\n", sys) &&
          occursin("    needs: [build, trace, continue, finish]\n", sys)
    @test !occursin(r"\n    needs: plan\n(?s:.*)\n  build:", ci)
end

@testset "--no-wait keeps the run and the branch" begin
    runner, calls = fake_runner([nothing])
    io = IOBuffer()
    status = GhCi.control(["windows-x64", "--no-wait"]; runner, sleeper = noop, out = io)
    text = String(take!(io))
    @test status == 0
    @test occursin("run: https://example.invalid/runs/7", text)
    @test !cancelled(calls) && !deleted(calls)
end

@testset "a failed run: the branch is deleted and the run is not cancelled" begin
    failed = view_json(
        "completed",
        "failure",
        [
            job(
                "windows-x64",
                "completed",
                "failure",
                steps = [
                    step("Build", "completed", "failure"),
                ],
            ),
        ],
    )
    runner, calls = fake_runner([failed])
    io = IOBuffer()
    status = GhCi.control(["windows-x64"]; runner, sleeper = noop, out = io)
    @test status == 1
    @test !cancelled(calls) && deleted(calls)
    @test occursin("FAILED (Build)", String(take!(io)))
end

@testset "an error while the run goes: the run is cancelled and the branch deleted" begin
    running = view_json(
        "in_progress",
        nothing,
        [
            job(
                "linux-x64",
                "in_progress",
                nothing,
                steps = [
                    step("Tests", "in_progress"),
                ],
            ),
        ],
    )
    runner, calls = fake_runner([running, nothing])
    @test_throws Common.ToolError GhCi.control(["linux-x64"]; runner, sleeper = noop,
        out = devnull, interval = 0)
    @test any(c -> c == ["gh", "run", "cancel", "7"], calls)
    @test deleted(calls)
end

@testset "gh missing or not logged in: status 1 before anything is pushed" begin
    runner, calls = fake_runner([nothing]; auth = 1)
    err = try
        GhCi.control(["linux-x64"]; runner, sleeper = noop, out = devnull)
        nothing
    catch e
        e
    end
    @test err isa Common.ToolError && err.status == 1
    @test occursin("gh auth login", err.message)
    @test !any(c -> starts(c, ["git", "push"]), calls)
end

@testset "the state file: written for the daemon, and a left run is finished" begin
    dir = scratch_dir()
    state = joinpath(dir, "state.json")
    running = view_json("in_progress", nothing, [
        job("linux-x64", "in_progress", nothing),
    ])
    runner, _ = fake_runner([running, nothing])
    withenv("BYSL_GHCI_STATE" => state) do
        @test_throws Common.ToolError GhCi.control(["linux-x64"]; runner,
            sleeper = noop, out = devnull, interval = 0)
    end
    # the controller removed its state file when it ended in its own way
    @test !isfile(state)
    # a state file left by a killed controller: the daemon runs `--finish`
    left = joinpath(dir, "left.json")
    write(left, """{"branch":"gh-ci/x-all","root":"/r","run":7}""")
    runner2, calls2 = fake_runner([nothing])
    io = IOBuffer()
    @test GhCi.finish_file(left; runner = runner2, out = io) == 0
    @test cancelled(calls2) && deleted(calls2)
    @test any(c -> c == ["git", "push", "origin", "--delete", "gh-ci/x-all"], calls2)
    @test !isfile(left)
end

@testset "the snapshot reads and stages through a temporary index" begin
    runner, calls = fake_runner([nothing])
    GhCi.control(["linux-x64", "--no-wait"]; runner, sleeper = noop, out = devnull)
    @test any(c -> c == ["git", "read-tree", "HEADSHA"], calls)
    @test any(c -> c == ["git", "add", "-A"], calls)
    @test any(c -> c == ["git", "write-tree"], calls)
    # the snapshot commit goes to the new branch, and nothing else is pushed
    pushes = [c for c in calls if starts(c, ["git", "push", "origin"])]
    @test length(pushes) == 1
    @test startswith(pushes[1][4], "$COMMIT:refs/heads/gh-ci/") &&
          endswith(pushes[1][4], "-linux-x64")
end

@testset "the branch name carries --only and --fit (after __)" begin
    t = DateTime(2026, 12, 11, 8, 0, 0)
    @test GhCi.branch_name(["linux-arm64"], t; fit = ["SASDJ66", "SASDX52"]) ==
          "gh-ci/20261211080000-linux-arm64__fit=SASDJ66,SASDX52"
    @test GhCi.branch_name(collect(GhCi.SYSTEMS), t; only = ["build", "unit-tests"]) ==
          "gh-ci/20261211080000-all__only=build,unit-tests"
    @test GhCi.branch_name(["linux-x64"], t; only = ["build"], fit = ["A-1"]) ==
          "gh-ci/20261211080000-linux-x64__only=build__fit=A-1"
    @test GhCi.branch_name(["linux-x64"], t) == "gh-ci/20261211080000-linux-x64"
end

@testset "the option values are not system names (the daemon locks)" begin
    @test GhCi.lock_systems(["linux-x64", "--fit", "SASDJ66"]) == ["linux-x64"]
    @test GhCi.lock_systems(["--only", "build", "windows-x64"]) == ["windows-x64"]
    @test GhCi.lock_systems(["--only", "build"]) == collect(GhCi.SYSTEMS)
    @test GhCi.lock_systems(["--fit", "A1", "--no-wait"]) == collect(GhCi.SYSTEMS)
end

@testset "--only and --fit: parsed in gh-ci, bad values fail with status 2" begin
    status, out = run_tool("gh-ci", "linux-x64", "--fit", "A__B", "--dry-run")
    @test status == 2 && says(out, "bad fit ID")
    status, out = run_tool("gh-ci", "linux-x64", "--only", "nope", "--dry-run")
    @test status == 2 && says(out, "bysl gh-ci: unknown step 'nope'")
end

@testset "the dry run shows the branch and the options" begin
    status, out = run_tool("gh-ci", "linux-arm64", "--fit", "SASDJ66,SASDX52", "--dry-run")
    @test status == 0
    @test says(out, "branch:  gh-ci/", "linux-arm64__fit=SASDJ66,SASDX52",
        "ci-run:  --fit SASDJ66,SASDX52", "(no build: the clean jobs do not run)")
    io = IOBuffer()
    @test GhCi.control(["windows-x64", "--only", "build", "--dry-run"]; out = io) == 0
    @test says(String(take!(io)), "ci-run:  --only build", "matrix clean: [{")
end

@testset "a run with --fit and no build: no clean job, no tag, exit 0" begin
    done = view_json(
        "completed",
        "success",
        [
            job("windows-x64", "completed", "success"),
            job("continue windows-x64", "completed", "success"),
            job("finish windows-x64", "completed", "success"),
        ],
    )
    runner, calls = fake_runner([done])
    io = IOBuffer()
    status = GhCi.control(["windows-x64", "--fit", "SASDJ66"]; runner, sleeper = noop,
        out = io, interval = 0)
    text = String(take!(io))
    @test status == 0
    @test says(text, "=== summary (run 42)", "windows-x64")
    @test !occursin("draft release tag", text) && !occursin("not run", text)
    @test occursin("released: windows-x64", text) && deleted(calls)
end

@testset "a run with no build: system_done, summary and jobs without clean" begin
    as_jobs(js) = JSON3.read(JSON3.write(js))
    build_only = as_jobs([
        job("windows-x64", "completed", "success"),
        job("continue windows-x64", "completed", "success"),
        job("finish windows-x64", "completed", "success"),
    ])
    @test !GhCi.system_done("windows-x64", build_only)
    @test GhCi.system_done("windows-x64", build_only; builds = false)
    @test GhCi.wanted_jobs(["windows-x64"]) ==
          ["windows-x64", "continue windows-x64", "finish windows-x64",
        "tests windows-x64", "tools windows-x64", ["trace windows-x64 $k" for k in 1:4]...,
        "clean windows-x64"]
    @test GhCi.wanted_jobs(["windows-x64"]; builds = false) == ["windows-x64"]
    rows = GhCi.summary_rows(["windows-x64"], build_only; builds = false)
    @test rows[1].clean == "-" && GhCi.all_passed(rows)
    text = GhCi.summary_text(rows, 42; builds = false)
    @test !occursin("draft release tag", text)
end

# The plan job of ci.yml: its `run:` script, as the workflow file has it.
function plan_script()::String
    lines = readlines(joinpath(repo_dir, ".github", "workflows", "ci.yml"))
    i = findfirst(l -> strip(l) == "id: plan", lines)
    i === nothing && error("no step with id: plan in ci.yml")
    j = findfirst(==("        run: |"), lines[i:end]) + i - 1
    body = String[]
    for l in lines[(j+1):end]
        isempty(strip(l)) && (push!(body, ""); continue)
        startswith(l, " "^10) || break
        push!(body, l[11:end])
    end
    return join(body, "\n") * "\n"
end

# Runs the plan script with bash, the branch `ref` as REF. Returns the exit status, the
# text of the script and the GITHUB_OUTPUT file.
function run_plan(ref::AbstractString)
    bash = need_tool("bash")
    dir = scratch_dir()
    script = joinpath(dir, "plan.sh")
    write(script, plan_script())
    output = joinpath(dir, "github-output.txt")
    env = Dict{String,String}(ENV)
    env["REF"] = String(ref)
    env["GITHUB_OUTPUT"] = Platform.posix_path(output)
    buf = IOBuffer()
    cmd = setenv(ignorestatus(Cmd([bash, Platform.posix_path(script)])), env)
    p = run(pipeline(cmd; stdout = buf, stderr = buf))
    return (p.exitcode, String(take!(buf)), isfile(output) ? read(output, String) : "")
end

@testset "ci.yml: the handover part of the branch name" begin
    status, text, out = run_plan("gh-ci/20261213000000-linux-x64__handover=fit.SASDAH5")
    @test status == 0 && occursin("handover_at=fit SASDAH5\n", out)
    status, text, out = run_plan("gh-ci/20261213000000-linux-x64__handover=julia")
    @test status == 0 && occursin("handover_at=julia\n", out)
    status, text, out = run_plan("gh-ci/20261213000000-linux-x64__handover=nope")
    @test status != 0 && occursin("bad part", text)
end

@testset "the plan job of ci.yml reads the options (bash, six refs)" begin
    s = "gh-ci/20261211080000-"
    status, text, out = run_plan("ci")
    @test status == 0 && says(out, "builds=true\n", "ci_args=\n")
    status, text, out = run_plan(s * "linux-arm64__fit=SASDJ66,SASDX52")
    @test status == 0 && says(out, "builds=false\n", "ci_args=--fit SASDJ66,SASDX52\n")
    status, text, out = run_plan(s * "all__only=build,unit-tests__fit=SASDJ66")
    @test status == 0 && says(out, "builds=true\n",
        "ci_args=--only build,unit-tests --fit SASDJ66\n")
    status, text, out = run_plan(s * "windows-x64+macos-arm64__only=unit-tests")
    @test status == 0 && says(out, "builds=false\n", "ci_args=--only unit-tests\n")
    status, text, out = run_plan(s * "linux-x64__fit=A\$(id)")
    @test status == 1 && says(text, "::error::bad fit IDs")
    @test !says(out, "ci_args=")
    status, text, out = run_plan(s * "linux-x64__only=fits")
    @test status == 1 && says(text, "::error::unknown step fits")
end

@testset "the plan job reads __clean: only the clean rooms of a draft release" begin
    s = "gh-ci/20261211080000-"
    status, text, out = run_plan(s * "windows-x64+macos-arm64__clean=build-21")
    @test status == 0 && says(out, "builds=false\n", "clean_tag=build-21\n", "build=[]\n")
    @test says(out, "has_clean=true\n", "has_build=false\n")
    status, text, out = run_plan(s * "windows-x64__clean=build-21__only=build")
    @test status == 1 && says(text, "::error::clean excludes other options")
    for bad in ("v0.6.0", "build-", "build-1x", "x;y")
        status, text, out = run_plan(s * "windows-x64__clean=" * bad)
        @test status == 1 && says(text, "::error::bad release tag")
    end
end

@testset "the plan job reads the seeds: numbers, at most 40, and only with fit" begin
    s = "gh-ci/20261211080000-"
    status, text, out = run_plan(s * "linux-x64__fit=SASDJ66__seeds=0,1,0")
    @test status == 0 && says(out, "builds=false\n",
        "ci_args=--fit SASDJ66 --seeds 0,1,0\n")
    status, text, out = run_plan(s * "all__only=build__fit=SASDJ66__seeds=7")
    @test status == 0 && says(out, "builds=true\n",
        "ci_args=--only build --fit SASDJ66 --seeds 7\n")
    status, text, out = run_plan(s * "linux-x64__seeds=1")
    @test status == 1 && says(text, "::error::seeds need fit")
    @test !says(out, "ci_args=")
    for bad in ("1,x", "1,,2", "1,2,", "-1")
        status, text, out = run_plan(s * "linux-x64__fit=A1__seeds=" * bad)
        @test status == 1 && says(text, "::error::bad seeds")
    end
    forty = join(0:39, ",")
    status, text, out = run_plan(s * "linux-x64__fit=A1__seeds=" * forty)
    @test status == 0 && says(out, "ci_args=--fit A1 --seeds " * forty * "\n")
    status, text, out = run_plan(s * "linux-x64__fit=A1__seeds=" * join(0:40, ","))
    @test status == 1 && says(text, "::error::more than 40 seeds")
    status, text, out = run_plan(s * "linux-x64__fit=A1__seeds=1__seeds=2")
    @test status == 1 && says(text, "::error::repeated option seeds")
end

@testset "the real runner: directory, variables, status, and a missing program" begin
    dir = scratch_dir()
    exec = collect(String, Base.julia_cmd().exec)
    code = "print(get(ENV, \"BYSL_TEST_VAR\", \"none\"), \"|\", basename(pwd()))"
    status, out, _ = GhCi.real_runner(vcat(exec, ["--startup-file=no", "-e", code]);
        dir, env = Dict("BYSL_TEST_VAR" => "bar"))
    @test status == 0
    @test out == "bar|" * basename(dir)
    status, out, err = GhCi.real_runner(["bysl-no-such-program-xyz"];
        dir, env = Dict{String,String}())
    @test status == 127 && out == "" && !isempty(err)
end

@testset "--seeds: the branch segment, and the plan of the seeds" begin
    t = DateTime(2026, 12, 11, 4, 15, 0)
    @test GhCi.branch_name(["linux-x64"], t; fit = ["SASDJ66"], seeds = [0, 1, 2]) ==
          "gh-ci/20261211041500-linux-x64__fit=SASDJ66__seeds=0,1,2"
    @test GhCi.branch_name(["linux-x64"], t; only = ["build"], fit = ["A1"], seeds = [4]) ==
          "gh-ci/20261211041500-linux-x64__only=build__fit=A1__seeds=4"
    runner, calls = fake_runner([nothing])
    io = IOBuffer()
    status =
        GhCi.control(["linux-x64", "--fit", "SASDJ66", "--seeds", "0,7,0", "--dry-run"];
            runner, out = io)
    text = String(take!(io))
    @test status == 0 && isempty(calls)
    @test says(text, "__fit=SASDJ66__seeds=0,7,0", "ci-run:  --fit SASDJ66 --seeds 0,7,0")
end

@testset "--seeds: a seed without --fit, or a bad list, fails with status 2" begin
    status, out = run_tool("gh-ci", "linux-x64", "--seeds", "1", "--dry-run")
    @test status == 2 && says(out, "--seeds needs --fit")
    for bad in ("1,x", "1,,2", "-1", join(0:40, ","))
        status, out = run_tool("gh-ci", "linux-x64", "--fit", "A1", "--seeds", bad,
            "--dry-run")
        @test status == 2 && says(out, "bad --seeds")
    end
    status, out = run_tool("gh-ci", "linux-x64", "--fit", "A1", "--seeds", join(0:39, ","),
        "--dry-run")
    @test status == 0
end

@testset "the tests job runs beside the build and counts for the system" begin
    # the jobs go through JSON, as `gh run view` gives them
    as_jobs(js) = JSON3.read(JSON3.write(js))
    build = job("linux-x64", "completed", "success")
    later = [job("continue linux-x64", "completed", "skipped"),
        job("finish linux-x64", "completed", "skipped")]
    result(tests) = GhCi.build_result(as_jobs(vcat([build], later, tests)), "linux-x64")
    done(tests) = GhCi.system_done("linux-x64", as_jobs(vcat([build], later, tests)))
    ok = job("tests linux-x64", "completed", "success")
    bad = job("tests linux-x64", "completed", "failure";
        steps = [step("CI run (tools and tests)", "completed", "failure")])
    # no tests job (a run with its own options), or a skipped one: only the build counts
    @test result([]) == "ok" && done([])
    @test result([job("tests linux-x64", "completed", "skipped")]) == "ok"
    @test result([ok]) == "ok" && done([ok])
    # a failed test fails the system, whatever the build did
    @test result([bad]) == "FAILED (CI run (tools and tests))"
    @test done([bad])
    # the work is not over while the tests run
    running = job("tests linux-x64", "in_progress", nothing)
    @test !done([running])
    @test GhCi.system_job_names("linux-x64") ==
          ["linux-x64", ["trace linux-x64 $k" for k in 1:4]..., "continue linux-x64",
        "finish linux-x64", "tests linux-x64", "tools linux-x64", "clean linux-x64"]
    # the name of a skipped job keeps the template: it maps to the system
    skipped = job("linux-x64 / tests \${{ inputs.name }}", "completed", "skipped")
    @test GhCi.text(GhCi.plain_jobs(as_jobs([skipped]))[1][:name]) == "tests linux-x64"
end

@testset "the trace jobs follow the build and end the work when one fails" begin
    as_jobs(js) = JSON3.read(JSON3.write(js))
    build = job("linux-x64", "completed", "success")
    later = [job("continue linux-x64", "completed", "success"),
        job("finish linux-x64", "completed", "skipped")]
    part(k, status, conclusion) = job("trace linux-x64 $k", status, conclusion)
    parts(c...) = [part(k, "completed", x) for (k, x) in enumerate(c)]
    result(js) = GhCi.build_result(as_jobs(vcat([build], js, later)), "linux-x64")
    done(js) = GhCi.system_done("linux-x64", as_jobs(vcat([build], js, later)))
    good = parts("success", "success", "success", "success")
    @test result(good) == "ok" && done(good)
    @test GhCi.TRACE_JOBS == 4
    # a failed trace job fails the system, and the work on it is over
    one_bad = parts("success", "failure", "success", "success")
    @test startswith(result(one_bad), "FAILED")
    @test done([one_bad[1], one_bad[2]])
    # the work is not over while a trace job runs
    @test !done([good[1], part(2, "in_progress", nothing)])
    # a skipped matrix (a run with its own options) has one template name and no failure
    template = job("linux-x64 / trace \${{ inputs.name }} \${{ matrix.part }}",
        "completed", "skipped")
    plain = GhCi.plain_jobs(as_jobs([template]))
    @test GhCi.text(plain[1][:name]) == "trace linux-x64 \${{ matrix.part }}"
    @test result(plain) == "ok" && done(plain)
    # the controller follows the four trace jobs of each system
    wanted = GhCi.wanted_jobs(["linux-x64"])
    @test all(("trace linux-x64 $k" in wanted) for k in 1:4)
    @test isempty(GhCi.trace_jobs([], "linux-x64"))
    # the workflow runs the same number of parts as the build tool splits the units
    root = dirname(dirname(dirname(@__FILE__)))
    yml = read(joinpath(root, ".github", "workflows", "system.yml"), String)
    matrix = match(r"matrix:\s*\n\s*part: \[([0-9, ]+)\]", yml)
    @test matrix !== nothing
    @test parse.(Int, split(matrix[1], ", ")) == collect(1:GhCi.TRACE_JOBS)
    @test occursin("BAYSOL_TRACE_PART: \${{ matrix.part }}/$(GhCi.TRACE_JOBS)", yml)
    @test occursin("handover_at || 'pytools'", yml)
end

@testset "the tools job runs beside the build; its failure fails the system" begin
    as_jobs(js) = JSON3.read(JSON3.write(js))
    build = job("linux-x64", "completed", "success")
    good = [job("trace linux-x64 $k", "completed", "success") for k in 1:4]
    later = [job("continue linux-x64", "completed", "success"),
        job("finish linux-x64", "completed", "skipped")]
    jobs(tools) = as_jobs(vcat([build, tools], good, later))
    ok = job("tools linux-x64", "completed", "success")
    @test GhCi.build_result(jobs(ok), "linux-x64") == "ok"
    bad = job("tools linux-x64", "completed", "failure")
    @test startswith(GhCi.build_result(jobs(bad), "linux-x64"), "FAILED")
    # the work is not over while the tools job runs
    @test !GhCi.system_done(
        "linux-x64",
        jobs(job("tools linux-x64", "in_progress", nothing)),
    )
    @test "tools linux-x64" in GhCi.system_job_names("linux-x64")
    @test "tools linux-x64" in GhCi.wanted_jobs(["linux-x64"])
end

end # module TGhCi
