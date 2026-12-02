# SPDX-License-Identifier: LGPL-3.0-or-later

# Formats Julia files with JuliaFormatter.jl to the settings of the
# repository's .JuliaFormatter.toml (92 characters per line, the author's
# line breaks kept wherever they fit). Started by `bysl fmt`:
#
#   julia --project=test/format dev/scripts/format.jl (--apply|--check) [--git] PATH ...
#
# With `--git` a folder gives the files that git lists (tracked, or untracked and not
# ignored): a file that `.gitignore` covers is never touched.
#
# `--apply` rewrites the files and lists the ones that changed; `--check` changes nothing
# and lists the files that are not formatted. Exit status 1 if `--check` finds one.

using JuliaFormatter

const SKIP_DIRS = (".git", "build", "_cache", "sources", "manuscript", ".CondaPkg")

# The Julia files under `path` that git does not ignore (tracked, or untracked and not
# ignored); outside a git checkout, a walk that skips the build folders.
function julia_files(path, use_git)
    isfile(path) && return endswith(path, ".jl") ? [path] : String[]
    listed =
        !use_git ? nothing :
        try
            cmd =
                Cmd(`git ls-files -z --cached --others --exclude-standard -- .`; dir = path)
            read(pipeline(cmd; stderr = devnull), String)
        catch
            nothing
        end
    if listed !== nothing
        rels = split(listed, '\0'; keepempty = false)
        keep(p) = endswith(p, ".jl") && !any(c -> c in SKIP_DIRS, split(p, '/')[1:(end-1)])
        return sort!([
            normpath(joinpath(path, p)) for p in rels
            if keep(p) && isfile(joinpath(path, p))
        ])
    end
    out = String[]
    for (root, dirs, files) in walkdir(path)
        filter!(d -> d ∉ SKIP_DIRS, dirs)
        for f in files
            endswith(f, ".jl") && push!(out, joinpath(root, f))
        end
    end
    return sort!(out)
end

function main(args)
    mode = args[1]
    mode in ("--apply", "--check") || error("first argument must be --apply or --check")
    use_git = length(args) > 1 && args[2] == "--git"
    paths = args[(use_git ? 3 : 2):end]
    files = reduce(vcat, [julia_files(p, use_git) for p in paths]; init = String[])
    changed = String[]
    for f in files
        if mode == "--apply"
            format_file(f) || push!(changed, f)
        else
            format_file(f; overwrite = false) || push!(changed, f)
        end
    end
    for f in changed
        println(mode == "--apply" ? "formatted: " : "not formatted: ", f)
    end
    # the total over every language is printed by `bysl fmt`
    isempty(changed) || println(length(changed),
        mode == "--apply" ? " Julia files rewritten" : " Julia files not formatted")
    exit(mode == "--check" && !isempty(changed) ? 1 : 0)
end

main(ARGS)
