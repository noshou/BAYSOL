# SPDX-License-Identifier: GPL-3.0-or-later

# The builds of the CI on GitHub. Nobody must commit while a build runs, whatever
# session or machine started it. The precommit step `ci-builds` asks GitHub for the runs
# of the workflow `ci.yml` that make an installer and are not completed. `bysl gh-ci`
# also records each build it starts, with its session, in a registry file. When GitHub
# cannot answer, a recorded build of the caller's session counts as running.
module CiBuilds

using ..Common
using ..Platform: Platform
using JSON3

"The file with one line `run<TAB>branch<TAB>session` for each build of `bysl gh-ci`."
registry_path() = get(ENV, "BYSL_CI_REGISTRY") do
    joinpath(Platform.cache_dir(), "bysl-ci-builds.tsv")
end

"""
    session(env = ENV) -> String

The session of the caller: `BYSL_SESSION`, else the Claude Code session, else empty. All
callers with an empty value (plain terminals) count as one session.
"""
session(env::AbstractDict = ENV)::String =
    get(() -> get(env, "CLAUDE_CODE_SESSION_ID", ""), env, "BYSL_SESSION")

"The recorded builds of the registry file `path`, as `(run, branch, session)`."
function registered(path::AbstractString = registry_path())
    rows = Tuple{Int,String,String}[]
    isfile(path) || return rows
    for line in eachline(path)
        cells = split(line, '\t')
        id = tryparse(Int, first(cells))
        (id === nothing || length(cells) != 3) ||
            push!(rows, (id, String(cells[2]), String(cells[3])))
    end
    return rows
end

"Writes the registry file `path` with `rows`."
function write_registry(path::AbstractString, rows)
    mkpath(dirname(abspath(path)))
    write(path, join(["$id\t$branch\t$who\n" for (id, branch, who) in rows]))
    return nothing
end

"Records the build of the run `id` on `branch`, started by the session `who`."
register(path::AbstractString, id::Integer, branch::AbstractString,
    who::AbstractString = session()) =
    write_registry(path,
        vcat(filter(r -> r[1] != id, registered(path)),
            [(Int(id), String(branch), String(who))]))

"""
    can_build(branch) -> Bool

False when the run of `branch` makes no installer: only the clean rooms (`__clean=`), or
only steps or fits without the step `build`.
"""
function can_build(branch::AbstractString)::Bool
    occursin("__clean=", branch) && return false
    only = match(r"__only=([a-z,-]+)", branch)
    only === nothing || return "build" in split(only[1], ',')
    return !occursin("__fit=", branch)
end

"The gh command that lists the last runs of the CI workflow."
list_command() = ["gh", "run", "list", "--workflow", "ci.yml", "--limit", "50", "--json",
    "databaseId,status,headBranch"]

"The output of the gh command `cmd`, or nothing when gh cannot answer."
function gh_text(cmd::Vector{String})
    out = IOBuffer()
    try
        p = Base.run(
            pipeline(ignorestatus(Cmd(Cmd(cmd); dir = root()));
                stdout = out, stderr = devnull, stdin = devnull),
        )
        p.exitcode == 0 || return nothing
    catch
        return nothing
    end
    return String(take!(out))
end

"""
    check(; list, path, who, io) -> Bool

The precommit step `ci-builds`: false while a CI build is not completed, whoever started
it. `list` gives the JSON of `list_command`, or nothing when GitHub cannot answer; then each
recorded build of the session `who` counts as running. Completed runs leave the registry.
"""
function check(; list = () -> gh_text(list_command()),
    path::AbstractString = registry_path(),
    who::AbstractString = session(),
    io::IO = stdout)::Bool
    rows = registered(path)
    text = list()
    if text === nothing
        any(r -> r[3] == who, rows) || return true
        println(io, "gh cannot say whether these builds of your session ended:")
        foreach(r -> r[3] == who && println(io, "  run ", r[1], "  ", r[2]), rows)
        return false
    end
    runs = JSON3.read(text)
    ended = Set(Int(r.databaseId) for r in runs if String(r.status) == "completed")
    kept = filter(r -> !(r[1] in ended), rows)
    kept == rows || write_registry(path, kept)
    branch(r) = String(get(r, :headBranch, ""))
    running = [
        (Int(r.databaseId), branch(r)) for r in runs
        if String(r.status) != "completed" && can_build(branch(r))
    ]
    isempty(running) && return true
    println(io, "a CI build runs now; do not commit until it ends:")
    foreach(r -> println(io, "  run ", r[1], "  ", r[2]), running)
    return false
end

end
