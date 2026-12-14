# SPDX-License-Identifier: LGPL-3.0-or-later

# The builds that run on GitHub now. A commit must not happen while one runs: the second job
# of a long build (pkg/handover.jl) checks the commit of its branch and fails when it moved.
# `bysl gh-ci` records each build it starts in a registry file. The precommit step
# `ci-builds` asks GitHub, so it also sees a run that a plain `git push` started, or one
# started on another machine; the registry decides only when GitHub cannot answer.
module CiBuilds

using ..Common
using ..Platform: Platform
using JSON3

"The file with one line `run<TAB>branch` for each build that `bysl gh-ci` started."
registry_path() = get(ENV, "BYSL_CI_REGISTRY") do
    joinpath(Platform.cache_dir(), "bysl-ci-builds.tsv")
end

"The recorded builds of the registry file `path`, as `(run, branch)`."
function registered(path::AbstractString = registry_path())
    rows = Tuple{Int,String}[]
    isfile(path) || return rows
    for line in eachline(path)
        cells = split(line, '\t')
        id = tryparse(Int, first(cells))
        (id === nothing || length(cells) != 2) || push!(rows, (id, String(cells[2])))
    end
    return rows
end

"Writes the registry file `path` with `rows`."
function write_registry(path::AbstractString, rows)
    mkpath(dirname(abspath(path)))
    write(path, join(["$id\t$branch\n" for (id, branch) in rows]))
    return nothing
end

"Records the build of the run `id` on `branch`."
register(path::AbstractString, id::Integer, branch::AbstractString) =
    write_registry(path,
        vcat(filter(r -> r[1] != id, registered(path)), [(Int(id), String(branch))]))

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
    check(; list, path, io) -> Bool

The precommit step `ci-builds`: false while a CI run that makes an installer is not
completed. `list` gives the JSON of `list_command`, or nothing when GitHub cannot answer;
then the recorded builds decide. Completed runs leave the registry.
"""
function check(; list = () -> gh_text(list_command()),
    path::AbstractString = registry_path(),
    io::IO = stdout)::Bool
    text = list()
    if text === nothing
        rows = registered(path)
        if isempty(rows)
            println(io, "skipped: gh cannot list the runs, and no build is recorded")
            return true
        end
        println(io, "gh cannot say whether these recorded builds ended:")
        foreach(r -> println(io, "  run ", r[1], "  ", r[2]), rows)
        return false
    end
    runs = JSON3.read(text)
    active = [
        (Int(r.databaseId), String(r.headBranch)) for r in runs
        if String(r.status) != "completed" && can_build(String(r.headBranch))
    ]
    ended = Set(Int(r.databaseId) for r in runs if String(r.status) == "completed")
    kept = filter(r -> !(r[1] in ended), registered(path))
    kept == registered(path) || write_registry(path, kept)
    isempty(active) && return true
    println(io, "a CI build runs now; do not commit until it ends:")
    foreach(r -> println(io, "  run ", r[1], "  ", r[2]), active)
    return false
end

end
