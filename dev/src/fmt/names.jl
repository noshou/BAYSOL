# SPDX-License-Identifier: GPL-3.0-or-later

# The release name, the setting names, the kebab-case names of files and folders.

# --- the release name and the setting names

# A hard cap on the release name `v<version>-<release_name>`: a longer one is hard to read
# where it is shown.
const MAX_VERSION_NAME_LENGTH = 35

# The columns of the main menu that the line under the logo cannot use: the margin of the
# screen and the space on each side of the line.
const CAPTION_MARGIN = 4

# The source file that sets the smallest width of the terminal interface.
const MIN_COLUMNS_FILE = "tui/src/ui/interaction.tsx"

"""
The smallest width of the terminal interface in the text `text` of its source file (`export
const minColumns = 80`), or `nothing` if the text does not set it.
"""
function min_columns(text::AbstractString)
    found = match(r"(?m)^export const minColumns = (\d+)", text)
    return found === nothing ? nothing : parse(Int, found[1])
end

"""
What is wrong with the line `v<version> <release_name> · © <year> <holder> · <license>` of
the Project.toml text `toml`, or `nothing` if it fits in a terminal interface that is
`columns` wide at least.
"""
function caption_problem(toml::AbstractString, columns::Integer)
    field(key) = match(Regex("^$key\\s*=\\s*\"([^\"]*)\"", "m"), toml)
    keys = ("release_year", "copyright", "license", "version", "release_name")
    found = map(field, keys)
    any(isnothing, found) && return "a key of $(join(keys, ", ")) is missing"
    year, holder, license, version, release = map(m -> m[1], found)
    n = char_count("v$version $release · © $year $holder · $(license_label(license))")
    limit = columns - CAPTION_MARGIN
    n > limit || return nothing
    return "the main menu line has $n characters, the limit is $limit " *
           "(the smallest width is $columns)"
end

"""
The release name `v<version>-<release_name>` of the Project.toml text `toml`, or `nothing`
if it lacks either key.
"""
function version_name(toml::AbstractString)
    version = match(r"(?m)^version\s*=\s*\"([^\"]*)\"", toml)
    release = match(r"(?m)^release_name\s*=\s*\"([^\"]*)\"", toml)
    (version === nothing || release === nothing) && return nothing
    return "v" * version[1] * "-" * release[1]
end

"""
What is wrong with the release name in the Project.toml text `toml`, or `nothing` if it is
fine: a missing key, or more than `MAX_VERSION_NAME_LENGTH` characters.
"""
function version_problem(toml::AbstractString)
    release = version_name(toml)
    release === nothing && return "there is no `version` or no `release_name`"
    n = char_count(release)
    n > MAX_VERSION_NAME_LENGTH || return nothing
    return "the release name $release has $n characters, the limit is " *
           "$MAX_VERSION_NAME_LENGTH (a longer name is hard to read)"
end

"""
The most characters the name of a setting may have, a hard cap: a longer name is hard to
read.
"""
const MAX_PARAMETER_NAME_LENGTH = 23

"""
The names of the constants declared in the text `text` of a Julia `params.jl` file (`const
NAME = ...`, with or without a type annotation `const NAME::T = ...`).
"""
parameter_names(text::AbstractString) =
    String[m[1] for m in eachmatch(r"(?m)^const\s+([^\s:=]+)", text)]

"""
What is wrong with the names in the `params.jl` text `text`: one sentence for each name of
more than `MAX_PARAMETER_NAME_LENGTH` characters; empty if all fit.
"""
function parameter_problems(text::AbstractString)
    return String[
        "$n has $(char_count(n)) characters, the limit is " *
        "$MAX_PARAMETER_NAME_LENGTH (a longer name is hard to read)"
        for n in parameter_names(text) if char_count(n) > MAX_PARAMETER_NAME_LENGTH
    ]
end

# Checks the names of the settings in every `src/<Module>/Params.jl`; prints each problem
# and returns false, or returns true.
function check_parameter_names()
    src = in_root("src")
    files = sort([
        joinpath(src, d, "params.jl") for d in readdir(src)
        if isfile(joinpath(src, d, "params.jl"))
    ])
    problems = String[]
    for f in files, p in parameter_problems(slurp8(f))
        push!(problems, "$f: $p")
    end
    foreach(p -> println(WHO, ": ", p), problems)
    return isempty(problems)
end

# --- file and folder names (kebab-case)

# Trees whose entries are named by an identifier (fitting-test and synthetic entry IDs,
# deposited-data folders), by an outside convention, or not source. They are skipped.
const NAME_SKIP_DIRS = (
    "test/fitting_tests", "test/synthetic_tests", "test/fixtures", "test/baselines",
    "test/.CondaPkg", "docs/build",
)
const NAME_ROOTS = ("src", "dev", "docs", "test", "tui", "setup-wizard")
# Names the toolchain fixes: Julia wants src/<Package>.jl, these are conventional.
const NAME_EXCEPTIONS = (
    "BAYSOL.jl", "Dev.jl", "README.md", "LICENSE", "Project.toml", "Manifest.toml",
    "CHANGELOG.md",
    "JuliaManifest.toml", "CondaPkg.toml", "SPEC.md", "AGENTS.md",
)
const NAME_CHECKED_EXTENSIONS =
    (".jl", ".ts", ".tsx", ".mts", ".cts", ".scss", ".yml")
const KEBAB_NAME = r"^_?[a-z0-9]+(-[a-z0-9]+)*$"   # a leading `_` is a Sass partial

# True if the file or folder name `n` (a path component) is kebab-case: the stem of a file
# (up to its first dot) and every folder name are lower case words joined by `-`; a name
# starting with `.`, a `.sqlite3` file and the names of `NAME_EXCEPTIONS` are allowed.
function kebab_name(n::AbstractString)
    (startswith(n, ".") || n in NAME_EXCEPTIONS || endswith(n, ".sqlite3")) && return true
    stem = first(split(n, '.'; limit = 2))
    return occursin(KEBAB_NAME, stem)
end

# Checks the names of the files and folders under `NAME_ROOTS` (`src`, `dev`, `docs`,
# `test`, `tui` and `setup-wizard`)
# (not `node_modules`, `NAME_SKIP_DIRS`, and the data files, whose names follow their
# source: `.txt`, `.tsv`, `.json`, `.dat`, `.pdb`, `.fit`); prints each offender and
# returns false, or returns true.
function check_path_names()
    listed = Common.git_files()
    bad = listed === nothing ? walked_name_problems() : listed_name_problems(listed)
    sort!(bad)
    foreach(b -> println(WHO, ": not kebab-case: ", b), bad)
    return isempty(bad)
end

# The offending names among the files git lists (ignored files are not in the list).
function listed_name_problems(listed)::Vector{String}
    bad = Set{String}()
    skipped(p) =
        any(s -> p == s || startswith(p, s * "/"), NAME_SKIP_DIRS) ||
        occursin("/node_modules/", "/" * p)
    for p in listed
        parts = split(p, '/')
        (first(parts) in NAME_ROOTS && !skipped(p)) || continue
        for i in 2:(length(parts)-1)
            kebab_name(parts[i]) || push!(bad, join(parts[1:i], "/") * "/")
        end
        f = last(parts)
        any(e -> endswith(f, e), NAME_CHECKED_EXTENSIONS) || continue
        kebab_name(f) || push!(bad, p)
    end
    return collect(bad)
end

# The same check by walking the folders, for a root that is not a git checkout.
function walked_name_problems()::Vector{String}
    bad = String[]
    for top in NAME_ROOTS
        base = in_root(top)
        isdir(base) || continue
        for (dir, dirs, files) in walkdir(base)
            rel = replace(relpath(dir, root()), '\\' => '/')
            filter!(
                d ->
                    d != "node_modules" &&
                    !("$rel/$d" in NAME_SKIP_DIRS), dirs)
            for d in dirs
                kebab_name(d) || push!(bad, "$rel/$d" * "/")
            end
            for f in files
                any(e -> endswith(f, e), NAME_CHECKED_EXTENSIONS) || continue
                kebab_name(f) || push!(bad, "$rel/$f")
            end
        end
    end
    return bad
end

# Checks the release name in the Project.toml at the root of the repository: prints the
# problem and returns false, or returns true.
function check_version_name()
    path = in_root("Project.toml")
    isfile(path) || return true
    toml = slurp8(path)
    problems = String[p for p in (version_problem(toml),) if p !== nothing]
    source = in_root(MIN_COLUMNS_FILE)
    if isfile(source)
        columns = min_columns(slurp8(source))
        found =
            columns === nothing ? "$MIN_COLUMNS_FILE does not set `minColumns`" :
            caption_problem(toml, columns)
        found === nothing || push!(problems, found)
    end
    foreach(p -> println(WHO, ": Project.toml: ", p), problems)
    return isempty(problems)
end
