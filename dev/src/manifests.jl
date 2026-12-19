# SPDX-License-Identifier: GPL-3.0-or-later

# The precommit step `manifests`. A tracked `Manifest.toml` that lists a package of this
# repository (an entry with a `path`) must say the same as the `Project.toml` of that
# package: its version and its dependencies. When a package gets a new dependency and
# nobody resolves the manifests that name it, Julia on a clean machine cannot precompile
# the package, and the error shows only after hours of a CI build. The check reads TOML
# files only: it runs no Julia package manager and writes nothing.
module Manifests

using ..Common
using TOML

"""
    problems(manifest) -> Vector{String}

The disagreements between the manifest file `manifest` and the `Project.toml` files of
the packages it names with a `path`, one text for each. Empty: the manifest is current.
"""
function problems(manifest::AbstractString)::Vector{String}
    found = String[]
    dir = dirname(abspath(manifest))
    where_ = relpath(manifest, in_root())
    entries = get(TOML.parsefile(manifest), "deps", Dict{String,Any}())
    for (name, list) in entries, entry in list
        path = get(entry, "path", nothing)
        path === nothing && continue
        file = joinpath(normpath(joinpath(dir, path)), "Project.toml")
        if !isfile(file)
            push!(found, "$where_: $name: no Project.toml at $path")
            continue
        end
        project = TOML.parsefile(file)
        want = sort!(collect(String, keys(get(project, "deps", Dict{String,Any}()))))
        have = sort!(String.(get(entry, "deps", String[])))
        if want != have
            push!(found,
                "$where_: $name lists the dependencies [$(join(have, ", "))], its " *
                "Project.toml has [$(join(want, ", "))]")
        end
        wanted_version = get(project, "version", "")
        if get(entry, "version", "") != wanted_version
            push!(found,
                "$where_: $name has the version $(get(entry, "version", "none")), its " *
                "Project.toml has $(isempty(wanted_version) ? "none" : wanted_version)")
        end
    end
    return found
end

"The tracked `Manifest.toml` files of the repository (paths from the root)."
tracked() = [f for f in split_lines(git("ls-files", "--", "*Manifest.toml")) if !isempty(f)]

"""
    check(files = tracked()) -> Bool

Prints each disagreement of the manifests `files` (paths from the root) and the command that
fixes it. True when every manifest is current.
"""
function check(files = tracked())::Bool
    found = String[]
    for f in files
        append!(found, problems(in_root(f)))
    end
    foreach(println, found)
    isempty(found) || println(
        "fix: run `julia --project=<folder> -e 'using Pkg; Pkg.resolve()'` in the folder " *
        "of each manifest above, then commit the changed Manifest.toml and Project.toml",
    )
    return isempty(found)
end

end
