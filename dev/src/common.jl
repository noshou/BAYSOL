# SPDX-License-Identifier: GPL-3.0-or-later

# Shared helpers of the dev tools: the repository root, the tool error, the code-file walk
# and the character count the line-length rule depends on.
module Common

using Printf: Printf
using ..Platform: Platform
using Base.ScopedValues: ScopedValue, with

export license_label, project_license, rm_tree, split_lines, run_step, fit_flags, fit_env,
    git_output, dispatch, cache_root,
    clear_cache!,
    manifest_entries, track_cache, register_cache,
    ToolError, fail, root, in_root, node_bin,
    char_count, code_files, usage, slurp8,
    spit8,
    split_args, take_threads, sh, run_cmd, find_julia, git, num_str, fmt, FIT_DIR,
    SYNTHETIC_DIR, synthetic_ids,
    check_folders, check_specs, ids, tags_of, script_of, specs_of, single_run,
    list_fits, resolve_rev, latest_release, baseline_for, git_bytes, as_number

"""
An error a tool reports as a plain message with an exit `status` (1 for a failed run, 2
for a wrong command line) instead of a stack trace.
"""
struct ToolError <: Exception
    message::String
    status::Int
end

"""
    fail(who, msg)

Stops the tool with `who: msg` on stderr and exit status 2 (a wrong command line).
"""
fail(who::AbstractString, msg::AbstractString) = throw(ToolError("$who: $msg", 2))

"The longest line the code may have, in characters (`bysl linelen --check`)."
const LINE_LIMIT = 92

"The extensions of the code the layout rules apply to."
const CODE_EXTENSIONS = (".jl", ".ts", ".tsx", ".mts", ".cts", ".scss", ".yml")

# Folders that hold no code of ours: version control, build output, caches, notes.
const SKIP_DIRS = ("build", ".git", "_cache", "sources", "manuscript", ".CondaPkg",
    "node_modules")


"The repository this package lives in (its tools, test/format environment, scripts)."
const REPO = normpath(joinpath(@__DIR__, "..", ".."))

"A scratch tree for tests: the root the helpers use when it is set."
const ROOT_OVERRIDE = Ref{Union{Nothing,String}}(nothing)

"""
    root() -> String

The repository root: the folder above this package (`dev/`), `BAYSOL_ROOT` if that is set,
or what a test put in `ROOT_OVERRIDE`.
"""
function root()::String
    ROOT_OVERRIDE[] !== nothing && return ROOT_OVERRIDE[]
    haskey(ENV, "BAYSOL_ROOT") && return normpath(ENV["BAYSOL_ROOT"])
    return REPO
end

"The path of `parts` under the root."
in_root(parts...) = joinpath(root(), parts...)

# The program `name` in `node_modules/.bin`: `name.cmd` where it exists, else `name`. On
# Windows `.bin/name` is a shell script that cannot be spawned, but `.bin/name.cmd` can.
# The `.cmd` exists only on Windows, so no system check is needed.
function node_bin(name::AbstractString)::String
    for file in (string(name, ".cmd"), name)
        path = in_root("node_modules", ".bin", file)
        isfile(path) && return path
    end
    return in_root("node_modules", ".bin", name)
end

"Characters of `s`, not UTF-8 bytes or UTF-16 units: a code point counts once."
char_count(s::AbstractString) = length(s)

"The text of the file `path`, read as UTF-8."
slurp8(path) = read(string(path), String)

"Writes `text` to the file `path` as UTF-8."
spit8(path, text) = write(string(path), text)

"The text of the `USAGE` string of a tool, printed for `--help`."
usage(text::AbstractString) = print(text, endswith(text, "\n") ? "" : "\n")

"""
    git_files() -> Union{Nothing,Set{String}}

The files git knows under the root, as paths relative to it with `/`: the tracked ones and
the untracked ones that are not ignored. A file that `.gitignore` covers (`.claude/`,
`node_modules`, build folders, agent worktrees) is never in it. `nothing` when the root is
not the top folder of a git checkout (a folder inside another repository does not count) or
git is missing.
"""
function git_files()::Union{Nothing,Set{String}}
    git_in(args...) =
        read(pipeline(Cmd(`git $(collect(args))`; dir = root()); stderr = devnull),
            String)
    out = try
        isempty(strip(git_in("rev-parse", "--show-prefix"))) || return nothing
        git_in("ls-files", "-z", "--cached", "--others", "--exclude-standard")
    catch
        return nothing
    end
    return Set(String.(split(out, '\0'; keepempty = false)))
end

"""
    code_files(path) -> Vector{String}

Every code file under `path` (a file or a directory, relative paths relative to the
working directory) as a path relative to the root, sorted by path. Files that git ignores
are skipped; outside a git checkout the folders of `SKIP_DIRS` are skipped instead.
"""
function code_files(path::AbstractString)::Vector{String}
    top = normpath(abspath(root()))
    rel(p) = replace(relpath(normpath(p), top), '\\' => '/')
    iscode(p) = any(ext -> endswith(p, ext), CODE_EXTENSIONS)
    path = normpath(abspath(path))
    prefix = rel(path)
    listed = startswith(prefix, "..") || isabspath(prefix) ? nothing : git_files()
    listed === nothing && return walk_code_files(path)
    isfile(path) && return iscode(path) && prefix in listed ? [prefix] : String[]
    under(p) = prefix == "." || startswith(p, prefix * "/")
    skipped(p) = any(c -> c in SKIP_DIRS, split(p, '/')[1:(end-1)])
    return sort!([
        p for p in listed
        if iscode(p) && under(p) && !skipped(p) && isfile(joinpath(top, p))
    ])
end

# The directory walk of `code_files`, for a root that is not a git checkout.
function walk_code_files(path::AbstractString)::Vector{String}
    top = normpath(abspath(root()))
    rel(p) = replace(relpath(normpath(p), top), '\\' => '/')
    iscode(p) = any(ext -> endswith(p, ext), CODE_EXTENSIONS)
    isfile(path) && return iscode(path) ? [rel(path)] : String[]
    found = String[]
    for name in sort(readdir(path))
        entry = joinpath(path, name)
        if isdir(entry)
            name in SKIP_DIRS && continue
            append!(found, walk_code_files(entry))
        elseif iscode(entry)
            push!(found, rel(entry))
        end
    end
    return found
end

"""
The lines of `s` the way editors count them: split at `\\n` or `\\r\\n`, the empty lines
at the end dropped.
"""
function split_lines(s::AbstractString)::Vector{String}
    lines = String.(split(s, r"\r?\n"; keepempty = true))
    while !isempty(lines) && isempty(last(lines))
        pop!(lines)
    end
    return lines
end

"""
    project_license() -> String

The SPDX license identifier of the repository: the `license` string of the root
`Project.toml`, the one place where it is set. Fails if there is none.
"""
function project_license()::String
    path = in_root("Project.toml")
    found =
        isfile(path) ?
        match(r"(?m)^license\s*=\s*\"([^\"\s]+)\"", read(path, String)) : nothing
    found === nothing && error("no `license = \"...\"` line in $path")
    return String(found[1])
end

"""
    license_label(id) -> String

The short name of the SPDX license `id` for the main menu of the terminal interface:
`GPLv3+` for `GPL-3.0-or-later`; else `id`.
"""
license_label(id::AbstractString)::String =
    replace(id, r"^GPL-(\d+)\.0-or-later$" => s"GPLv\1+")

# --- the cache
#
# The programs the tools start (the unit suite, the fits, the formatter bridge) keep their
# downloads and derived files in the structure cache. The terminal interface and the
# launcher use it too. It is `BAYSOL_CACHE` when that is an absolute path, else
# `_structures` in the caches folder (`Platform.cache_dir`: `baysol` in the system cache
# home, or the sibling `baysol-cache` of the data folder on Windows). Never a folder of
# the repository.
#
# A manifest records what a program creates there. The daemon clears those files when it
# exits (`clear_cache!`). Downloaded structures (`.pdb`, `.cif`, `.mmcif`, `.ent`) and the
# component files under `components/` are kept, since they are expensive to get again.
# So is anything that was there before a program ran.

"The folder of the operating system in which programs keep their caches."
cache_home()::String = Platform.cache_home()

"The cache folder of the programs the tools start (see above)."
cache_root()::String = Platform.structure_cache()

"""
The file that lists what the tools' programs created in the cache, one relative path a
line.
"""
cache_manifest() = joinpath(dirname(cache_root()), "dev-cache-manifest.txt")

"Whether the cache file `rel` (a path relative to the cache folder) is never cleared."
protected(rel::AbstractString) =
    occursin(r"\.(pdb|cif|mmcif|ent)(\.gz)?$"i, rel) ||
    startswith(replace(rel, '\\' => '/'), "components/")

"The files under the cache folder, as paths relative to it."
function cache_files()::Set{String}
    root = cache_root()
    found = Set{String}()
    isdir(root) || return found
    for (dir, _, files) in walkdir(root), f in files
        push!(found, replace(relpath(joinpath(dir, f), root), '\\' => '/'))
    end
    return found
end

"Adds `paths` (relative to the cache folder) to the manifest, those that are not protected."
function register_cache(paths)
    kept = sort!([p for p in paths if !protected(p)])
    isempty(kept) && return nothing
    mkpath(dirname(cache_manifest()))
    open(cache_manifest(), "a") do io
        foreach(p -> println(io, p), kept)
    end
    return nothing
end

"""
    track_cache(f)

Runs `f()` and records in the manifest the files it created in the cache folder; returns
what `f` returns.
"""
function track_cache(f)
    before = cache_files()
    try
        return f()
    finally
        register_cache(setdiff(cache_files(), before))
    end
end

"The relative paths the manifest lists, in order, without repeats."
function manifest_entries()::Vector{String}
    isfile(cache_manifest()) || return String[]
    return unique(filter(!isempty, strip.(split(read(cache_manifest(), String), '\n'))))
end

"""
    clear_cache!() -> Int

Removes the files the manifest lists that still exist, except the protected ones, then the
folders that were left empty, and empties the manifest.
"""
function clear_cache!()::Int
    root = cache_root()
    removed = 0
    folders = Set{String}()
    for rel in manifest_entries()
        (isabspath(rel) || occursin("..", rel) || protected(rel)) && continue
        path = joinpath(root, rel)
        if isfile(path)
            rm(path)
            removed += 1
            push!(folders, dirname(path))
        end
    end
    # the folders the removed files were in, when nothing else is in them
    for dir in sort!(collect(folders); by = length, rev = true)
        d = dir
        while startswith(d, root) && d != root && isdir(d) && isempty(readdir(d))
            rm(d)
            d = dirname(d)
        end
    end
    rm(cache_manifest(); force = true)
    return removed
end

# --- tools with subcommands

"""
    dispatch(who, summary, subs, argv) -> Int

Runs the subcommand `argv[1]` of a tool: `subs` is a vector of `name => (module, doc)`,
the module having a `run(argv)`.
"""
function dispatch(
    who::AbstractString,
    summary::AbstractString,
    subs,
    argv::Vector{String},
)::Int
    if isempty(argv) || first(argv) in ("--help", "-h")
        println(summary)
        println()
        for (name, (_, doc)) in subs
            println("    ", who, " ", rpad(name, 10), " ", doc)
        end
        println("\n`", who, " <subcommand> --help` describes one.")
        return 0
    end
    i = findfirst(p -> first(p) == first(argv), subs)
    i === nothing && fail(
        who,
        "unknown subcommand $(first(argv)) " *
        "(one of: $(join(first.(subs), ", ")))",
    )
    return last(subs[i])[1].run(argv[2:end])
end

# --- the program

"""
The environment variables added to the programs `sh` and `run_cmd` start (the `--threads`
option), as a `Dict`.
"""
const EXTRA_ENV = ScopedValue(Dict{String,String}())

"""
The working directory of the programs `run_cmd` and `sh` start: `nothing`, the directory
the tool was started in.
"""
const CMD_DIR = ScopedValue{Union{Nothing,String}}(nothing)

"""
    take_threads(argv) -> (rest, env)

Takes `--threads N` (N as `julia -t` takes it: `4`, `auto`, `4,1` for four workers and one
interactive thread) out of an argument list: the rest of the arguments and the
environment, `Dict("JULIA_NUM_THREADS" => N)` or empty.
"""
function take_threads(argv::Vector{String})
    i = findfirst(==("--threads"), argv)
    i === nothing && return argv, Dict{String,String}()
    i < length(argv) ||
        throw(ToolError("--threads needs a value (e.g. 4, auto, 4,1)", 1))
    rest = vcat(argv[1:(i-1)], argv[(i+2):end])
    return rest, Dict("JULIA_NUM_THREADS" => argv[i+1])
end

"""
    split_args(who, allowed, flags, argv; word = "options")

Splits `argv` into the options of `allowed` (each `--key value`, in command-line order, as
`key => value` pairs), the `flags` that were given and the positional specs: a named tuple
`(; opts, flags, specs)`.
"""
function split_args(who, allowed, flags, argv; word = "options")
    opts = Pair{String,String}[]
    given = String[]
    specs = String[]
    i = 1
    while i <= length(argv)
        a = argv[i]
        if a in flags
            push!(given, a)
        elseif startswith(a, "--")
            a in allowed || fail(
                who,
                "unknown option $a ($word: " *
                join(vcat(collect(allowed), collect(flags)), ", ") * ")",
            )
            i == length(argv) && fail(who, "option $a needs a value")
            push!(opts, a => argv[i+1])
            i += 1
        else
            push!(specs, a)
        end
        i += 1
    end
    return (; opts, flags = given, specs)
end

# --- running programs

"The command `cmd` (a nested collection of strings and numbers, flattened) as a `Cmd`."
function to_cmd(cmd)
    flat = String[]
    walk(x) = x isa Union{AbstractVector,Tuple} ? foreach(walk, x) : push!(flat, string(x))
    walk(cmd)
    c = ignorestatus(Cmd(flat))
    CMD_DIR[] === nothing || (c = Cmd(c; dir = CMD_DIR[]))
    env = copy(EXTRA_ENV[])
    haskey(ENV, "BAYSOL_CACHE") || haskey(env, "BAYSOL_CACHE") ||
        (env["BAYSOL_CACHE"] = cache_root())
    return addenv(c, env...)
end

"""
    run_cmd(cmd) -> Bool

Runs a command with our terminal (input, output and error), the variables of `EXTRA_ENV`
added to its environment.
"""
run_cmd(cmd)::Bool = track_cache(() -> success(run(to_cmd(cmd))))

"Prints a command and, unless `dry`, runs it with our terminal. True when it succeeded."
function sh(dry::Bool, cmd...)::Bool
    flat = String[]
    walk(x) = x isa Union{AbstractVector,Tuple} ? foreach(walk, x) : push!(flat, string(x))
    walk(cmd)
    println("\$ ", join(flat, " "))
    return dry || run_cmd(flat)
end

"""
    run_step(dry, cmd) -> Bool

Prints a command and, unless `dry`, runs it: `["bysl", tool, args...]` is another tool of
this package, run in this process, anything else a program run with our terminal.
"""
function run_step(dry::Bool, cmd)::Bool
    first(cmd) == "bysl" || return sh(dry, cmd)
    println("\$ ", join(cmd, " "))
    dry && return true
    main = Base.moduleroot(@__MODULE__).main
    return Base.invokelatest(main, cmd[2], String.(cmd[3:end])) == 0
end

"""
    find_julia() -> String

The Julia executable: `\$JULIA` if set, else `julia` from the PATH, else the Julia that is
running this code. (`Sys.which` cannot see the `julia.exe` that juliaup puts in
`WindowsApps`, an app execution alias, so on Windows the PATH lookup can fail for a Julia
that is installed and running.) An error if none can be found.
"""
function find_julia()::String
    julia = get(ENV, "JULIA", "julia")
    Platform.which(julia) === nothing || return julia
    haskey(ENV, "JULIA") ||
        return joinpath(Sys.BINDIR, Platform.exe("julia"))
    throw(ToolError("julia not found (set JULIA to its path)", 1))
end

# --- the processor of a fit

# A marginal fit follows the processor: one seed converges on one runner of GitHub and not
# on the next. So the tools run every x86-64 fit with one code target and one BLAS kernel.
# All x86-64 runners have them.

"The `julia` flags of a process that fits: one code target on x86-64."
fit_flags(arch::Symbol = Platform.arch()) =
    arch === :x86_64 ? ["-C", "haswell"] : String[]

"""
The environment of a process that fits. On x86-64: one BLAS kernel, and package images
built for the same code target (an image built for another target changes the last digits).
"""
fit_env(arch::Symbol = Platform.arch()) =
    arch === :x86_64 ?
    ["OPENBLAS_CORETYPE" => "Haswell", "JULIA_CPU_TARGET" => "haswell"] :
    Pair{String,String}[]

# --- git

"""
    git(args...) -> String

Output of `git -C <root> args`, decoded as UTF-8 (tag and path names can be non-ASCII).
"""
function git(args...)::String
    cmd = Cmd(`git -C $(root()) $(collect(string.(args)))`)
    try
        return read(pipeline(cmd; stderr = stderr), String)
    catch
        throw(ToolError("git $(join(args, " ")) failed", 1))
    end
end

"""
    git_output(args...) -> String

Output of `git -C <root> args` whatever its exit status (`git diff --check` exits 1 when
it finds something, which is a result here, not an error).
"""
function git_output(args...)::String
    cmd = Cmd(`git -C $(root()) $(collect(string.(args)))`)
    return read(pipeline(ignorestatus(cmd); stderr = stderr), String)
end

"Output of `git -C <root> args` as bytes (a binary file at a revision)."
function git_bytes(args...)::Vector{UInt8}
    cmd = Cmd(`git -C $(root()) $(collect(string.(args)))`)
    try
        return read(pipeline(cmd; stderr = stderr))
    catch
        throw(ToolError("git $(join(args, " ")) failed", 1))
    end
end

"The commit hash of `rev`, or `nothing` if git does not know it."
function resolve_rev(rev)::Union{Nothing,String}
    try
        return strip(git("rev-parse", "--verify", "--quiet", "$(rev)^{commit}"))
    catch err
        err isa ToolError && return nothing
        rethrow()
    end
end

"""
    latest_release() -> Union{Nothing,String}

The newest release tag: the most recently created tag whose name starts with `v` and a
digit (`v0.2.0-soukouratou`, ...), or `nothing`.
"""
function latest_release()
    tags = split(
        git("for-each-ref", "--sort=-creatordate", "--format=%(refname:short)",
            "refs/tags"), '\n'; keepempty = false)
    i = findfirst(t -> occursin(r"^v\d", t), tags)
    return i === nothing ? nothing : String(tags[i])
end

"""
    baseline_for(tag) -> Union{Nothing,String}

The newest benchmark baseline recorded for release `tag`: the last (by name) of
`test/baselines/<tag>*.json`, or `nothing`.
"""
function baseline_for(tag)
    dir = in_root("test", "baselines")
    isdir(dir) || return nothing
    found = sort(filter(f -> startswith(f, tag) && endswith(f, ".json"), readdir(dir)))
    return isempty(found) ? nothing : joinpath(dir, last(found))
end

# --- files

"""
    rm_tree(dir)

Removes the benchmark's throwaway directory `dir` and everything in it, never following a
symbolic link: a link is unlinked and its target left alone (the cold state's depot is
made of links into the real one).
"""
function rm_tree(dir::AbstractString)
    startswith(basename(rstrip(dir, '/')), "baysol-bench-") ||
        throw(ToolError("rm_tree: refusing to delete $dir", 1))
    isdir(dir) && rm(dir; recursive = true, force = true)
    return nothing
end

# --- the fitting tests under test/fitting_tests/

const FIT_DIR = "test/fitting_tests"

# Scripts whose tags are not in a `const RUNS = [...]` table; the Julia side of these is
# the SEED_ENTRY_OVERRIDES table in fit-seed.jl.
const SPECIAL_TAGS = Dict{String,Vector{String}}()

# A folder whose script is held (`<id>.jl.held`, no `.jl`) is not a fitting test: it
# cannot be run, so it is left out of every list.
_has_script(n) =
    startswith(n, "SASD") &&
    any(endswith(".jl"), readdir(in_root(FIT_DIR, n)))

"The ids of all fitting tests (folders with a script), sorted."
ids() = sort(filter(_has_script, readdir(in_root(FIT_DIR))))

# The synthetic entries (an invented buffer around one PDB structure; no curve, fit or
# LOG). They run like a fitting test, but `results`, `report` and the benchmark only know
# the fitting tests.
const SYNTHETIC_DIR = "test/synthetic_tests"

"The ids of all synthetic entries, sorted."
synthetic_ids() =
    sort(filter(n -> startswith(n, "SYN-"), readdir(in_root(SYNTHETIC_DIR))))

"The script of fitting test or synthetic entry `id`: `<id>.jl` or the folder's only `.jl`."
function script_of(id)
    dir = in_root(id in synthetic_ids() ? SYNTHETIC_DIR : FIT_DIR, id)
    scripts = filter(endswith(".jl"), readdir(dir))
    if "$id.jl" in scripts
        return joinpath(dir, "$id.jl")
    elseif length(scripts) == 1
        return joinpath(dir, only(scripts))
    end
    throw(ToolError("$dir: expected $id.jl or a single script, found $scripts", 1))
end

"""
The tags a fitting test accepts: the `tag = "..."` entries of its `RUNS` table, a fixed
list for the special scripts, or `[""]` for a script with a single run.
"""
function tags_of(id)
    haskey(SPECIAL_TAGS, id) && return SPECIAL_TAGS[id]
    m = match(r"const RUNS = \[(.*?)\n\]"s, slurp8(script_of(id)))
    m === nothing && return [""]
    return [String(t[1]) for t in eachmatch(r"tag = \"([^\"]+)\"", m[1])]
end

"True for the tag list of a script with a single run, which is the one empty tag."
single_run(tags) = tags == [""]

"The `ID[:tag]` specs of the fitting tests `selected`: one per tag, or the bare ID."
specs_of(selected) =
    [tag == "" ? id : "$id:$tag" for id in selected for tag in tags_of(id)]

"Checks the ID[:tag] specs: at least one, each a fitting test (with a tag where needed)."
function check_specs(who, specs)
    isempty(specs) && fail(who, "give at least one ID[:tag] (see: --list)")
    known = Set(ids())
    for spec in specs
        parts = split(spec, ':'; limit = 2)
        id, tag = parts[1], length(parts) == 2 ? parts[2] : nothing
        id in known || fail(who, "no fitting test '$id' (see: --list)")
        tags = tags_of(id)
        (something(tag, "") in tags) && continue
        if single_run(tags)
            fail(who, "$id has a single run and takes no tag, got '$tag'")
        else
            fail(
                who,
                "$id needs a tag, one of: $(join(tags, ", ")) (got '" *
                (isempty(something(tag, "")) ? "none" : tag) * "')",
            )
        end
    end
end

"""
Stops unless every one of `specs` names a fitting-test folder; only the ID before a `:`
counts when `tagged` is true (the default), the whole word otherwise.
"""
function check_folders(who, specs, tagged = true)
    known = Set(ids())
    idof(s) = tagged ? first(split(s, ':'; limit = 2)) : s
    bad = [s for s in specs if !(idof(s) in known)]
    isempty(bad) || fail(
        who,
        "no fitting test folder for: $(join(bad, ", ")) " *
        "(available: $(join(ids(), " ")))",
    )
end

"Prints every fitting test with the tags it accepts."
function list_fits()
    for id in ids()
        tags = tags_of(id)
        what = single_run(tags) ? "(single run, no tag)" : join(tags, " ")
        println(rpad(id, 8), " ", what)
    end
    for id in synthetic_ids()
        println(rpad(id, 8), " (synthetic: `fits run` only)")
    end
end

# --- numbers
#
# C-style `printf` conversions of the exact binary value of the double. Julia's `Printf`
# matches C, so `%.1f` of 0.15 is 0.1, as in the C tools these were checked against.

"""
A numeric string as the number it stands for (`"3.20"` is 3.2, `"+7"` is 7), anything else
unchanged.
"""
function as_number(v)
    v isa AbstractString || return v
    occursin(r"^[-+]?\d+$", v) && return parse(Int, v)
    occursin(r"^[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?$", v) &&
        return parse(Float64, v)
    return v
end

"""
    fmt(spec, x) -> String

A number (or numeric string) by the C conversion `spec`: `%d`, `%.<n>f`, `%+.<n>f` or
`%.<n>g`.
"""
function fmt(spec::AbstractString, x)::String
    m = match(r"^%(\+?)(?:\.(\d+))?([dfg])$", spec)
    m === nothing && throw(ToolError("unsupported conversion $spec", 1))
    x = as_number(x)
    x isa Number || throw(ToolError("expected a number, got '$x'", 1))
    conv = m[3]
    s = if conv == "d"
        string(trunc(Int, x))
    else
        n = parse(Int, m[2])
        Printf.format(Printf.Format("%.$(n)$(conv)"), Float64(x))
    end
    # C prints the exponent of %g with at least two digits, as Printf does
    return (m[1] == "+" && !startswith(s, "-")) ? "+" * s : s
end

"""
    num_str(v) -> String

A value as the tools print a number: a double by its shortest digits (a whole one keeps
its `.0`; outside 1e-4 .. 1e16 the exponent form, `6.75e-7`), anything else by `string`.
"""
function num_str(v)::String
    v isa AbstractFloat || return string(v)
    isfinite(v) || return string(v)
    v == 0 && return signbit(v) ? "-0.0" : "0.0"
    digits, e = _digits_exp(abs(Float64(v)))
    sign = v < 0 ? "-" : ""
    if -5 < e < 17
        plain =
            e >= 0 ?
            (
                length(digits) > e + 1 ? digits[1:(e+1)] * "." * digits[(e+2):end] :
                digits * "0"^(e + 1 - length(digits)) * ".0"
            ) :
            "0." * "0"^(-e - 1) * digits
        return sign * plain
    end
    return sign * digits[1] * (length(digits) > 1 ? "." * digits[2:end] : "") * "e" *
           (e < 0 ? "-" : "+") * string(abs(e))
end

# The shortest digits of a positive double and the decimal exponent of the first one.
function _digits_exp(x::Float64)
    s = string(x)  # "12170.0", "6.75346e-7", "1.0e-5", "1.0e16"
    mant, ex = occursin('e', s) ? split(s, 'e') : (s, "0")
    e10 = parse(Int, ex)
    ip, fp = occursin('.', mant) ? split(mant, '.') : (mant, "")
    all_digits = ip * fp
    lead = findfirst(!=('0'), all_digits)
    e = e10 + length(ip) - lead
    digits = rstrip(all_digits[lead:end], '0')
    return isempty(digits) ? "0" : digits, e
end

"A decimal number as a regex fragment, one capture group: sign, fraction and exponent."
const NUM_RE = "([-+]?\\d+\\.?\\d*(?:[eE][-+]?\\d+)?)"

end
