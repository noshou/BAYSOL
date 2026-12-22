# SPDX-License-Identifier: GPL-3.0-or-later

# `bysl pkg size`: where the bytes of a bundle are, and the size rows of the build log.
# Included into `PkgTool`.

using SHA: sha256

"Files smaller than this are not reported as duplicates."
const DUPLICATE_MIN_BYTES = 4096

"The size of a file or of a group in the report: `group`, `name` and `bytes`."
struct SizeRow
    group::String
    name::String
    bytes::Int
end

"""
The measured size of a bundle folder.

- `total`, `files`: bytes and number of files (links count as nothing).
- `components`, `kinds`, `largest`: by top-level component, by file kind, the largest
  files (name => bytes, biggest first).
- `artifacts`, `packages`: Julia artifact folders and depot package folders inside the
  bundle, by name.
- `unreferenced`, `judged`: artifact folders no `Artifacts.toml` of the bundle names
  (candidates only), and whether any `Artifacts.toml` was there to judge by.
- `python`: top-level Python packages of the frozen tools.
- `extras`: test, docs, examples, markdown, `.git` and licence files.
- `identical`, `differing`: duplicates (same name and content, wasted bytes) and files
  of one name with different content (report only).
- `archive`: the size of the compressed archive, `nothing` without one.
"""
struct SizeReport
    total::Int
    files::Int
    components::Vector{Pair{String,Int}}
    kinds::Vector{Pair{String,Int}}
    largest::Vector{Pair{String,Int}}
    artifacts::Vector{Pair{String,Int}}
    packages::Vector{Pair{String,Int}}
    unreferenced::Vector{Pair{String,Int}}
    judged::Bool
    python::Vector{Pair{String,Int}}
    extras::Vector{Pair{String,Int}}
    identical::Vector{NamedTuple}
    differing::Vector{NamedTuple}
    archive::Union{Int,Nothing}
end

"""
    bundle_files(dir) -> Vector{Pair{String,Int}}

The regular files below `dir` (links not followed, not counted) as `relative path => bytes`,
the path with `/` on every system.

# Returns
The pairs.

# Exceptions
`SystemError` when a folder cannot be read.
"""
function bundle_files(dir::AbstractString)::Vector{Pair{String,Int}}
    found = Pair{String,Int}[]
    for (d, _, names) in walkdir(dir), n in names
        p = joinpath(d, n)
        (islink(p) || !isfile(p)) && continue
        push!(found, replace(relpath(p, dir), '\\' => '/') => filesize(p))
    end
    return sort!(found; by = first)
end

"The top-level component of the bundle a file belongs to (by its path relative to it)."
function size_component(rel::AbstractString)::String
    base = basename(rel)
    startswith(base, "libLLVM") && return "libLLVM"
    startswith(rel, "lib/pytools/") && return "Python tools (lib/pytools)"
    base == exe("baysol") && return "baysol (Julia code, compiled in)"
    base == exe("baysol-tui") && return "Node and TUI (baysol-tui)"
    top = first(split(rel, '/'))
    top == "julia" && return "Julia runtime and JLL libraries (julia/)"
    top == "share" && return "artifact markers (share/)"
    occursin(r"\.dll$"i, base) && (!occursin('/', rel) || top == "bin") &&
        return "Julia runtime and JLL libraries (julia/)"
    return "other (launcher, icon, licence)"
end

"The kind of a file for the report: shared library, python, julia source, data, other."
function size_kind(rel::AbstractString)::String
    b = lowercase(basename(rel))
    occursin(r"\.(so(\.\d+)*|dylib|dll|pyd)$", b) && return "shared library"
    occursin(r"\.(py|pyc|pyi)$", b) && return "python (.py/.pyc/.pyi)"
    endswith(b, ".jl") && return "julia source (.jl)"
    occursin(r"\.(json|tsv|csv|7z|toml)$", b) && return "data (.json/.tsv/.7z/...)"
    b in lowercase.(exe.(["baysol", "baysol-tui", "baysol-pytools"])) && return "executable"
    return "other"
end

"The group of a file in the test, docs, examples, markdown, `.git` and licence list."
function size_extra(rel::AbstractString)::Union{String,Nothing}
    parts = split(rel, '/')
    dirs = parts[1:(end-1)]
    ".git" in dirs && return ".git"
    any(in(("test", "tests")), dirs) && return "test and tests folders"
    any(in(("docs", "doc")), dirs) && return "docs folders"
    any(in(("examples", "example")), dirs) && return "examples folders"
    endswith(lowercase(parts[end]), ".md") && return "*.md files"
    occursin(r"^(licen[cs]e|copying|notice|authors)"i, parts[end]) && return "licence files"
    return nothing
end

# bytes by key, biggest first (ties by name)
function _grouped(files, key)::Vector{Pair{String,Int}}
    sums = Dict{String,Int}()
    for (rel, n) in files
        k = key(rel)
        k === nothing || (sums[k] = get(sums, k, 0) + n)
    end
    return sort!(collect(sums); by = p -> (-last(p), first(p)))
end

# the hex SHA-256 of a file, streamed
file_sha(path::AbstractString)::String = open(io -> bytes2hex(sha256(io)), path)

# the tables of the hashes of the Artifacts.toml files below `dir` => "package: name"
function artifact_references(dir::AbstractString)::Dict{String,String}
    refs = Dict{String,String}()
    for (d, _, names) in walkdir(dir), n in names
        n in ("Artifacts.toml", "JuliaArtifacts.toml") || continue
        at = replace(relpath(d, dir) * "/", '\\' => '/')
        pkg = match(r"packages/([^/]+)/", at)
        owner = pkg === nothing ? basename(abspath(d)) : String(pkg[1])
        name = ""
        for line in eachline(joinpath(d, n))
            if (m = match(r"^\s*\[\[?\s*\"?([^\]\"]+)\"?\s*\]\]?\s*$", line)) !== nothing
                name = m[1]
            elseif (m = match(r"git-tree-sha1\s*=\s*\"([0-9a-fA-F]{40})\"", line)) !==
                   nothing
                refs[lowercase(m[1])] = "$owner: $name"
            end
        end
    end
    return refs
end

"""
    artifact_candidates(dir, files = bundle_files(dir)) -> NamedTuple

The folders `artifacts/<hash>` below `dir` that no `Artifacts.toml` below `dir` names.
They are only candidates: nothing is removed, and the packaged `baysol` opens its
libraries by name (the folders hold a marker), so the bundle usually has no
`Artifacts.toml` to judge by.

# Returns
`(candidates, judged)`: `candidates` as `hash => bytes`, `judged` false when no
`Artifacts.toml` was found (then `candidates` is empty).

# Exceptions
None.
"""
function artifact_candidates(dir::AbstractString, files = bundle_files(dir))
    refs = artifact_references(dir)
    isempty(refs) && return (; candidates = Pair{String,Int}[], judged = false)
    sums = _grouped(
        files,
        rel -> begin
            m = match(r"(?:^|/)artifacts/([^/]+)/", rel)
            m === nothing || lowercase(m[1]) in keys(refs) ? nothing : String(m[1])
        end,
    )
    return (; candidates = sums, judged = true)
end

"""
    size_duplicates(dir, files; min_bytes = DUPLICATE_MIN_BYTES) -> NamedTuple

The files of `files` (from `bundle_files`) of one base name, at least `min_bytes` big,
grouped by SHA-256 (hashed only when another file of the name has the same size).

# Returns
`(identical, differing)`: `identical` has one entry per set of byte-identical copies
(`name`, `bytes`, `copies`, `wasted`, `paths`), biggest waste first; `differing` has one
entry per name with more than one content (`name`, `copies`, `variants`, `bytes`,
`paths`), report only.

# Exceptions
`SystemError` when a file cannot be read.
"""
function size_duplicates(dir, files; min_bytes = DUPLICATE_MIN_BYTES)
    byname = Dict{String,Vector{Pair{String,Int}}}()
    for f in files
        last(f) >= min_bytes && push!(get!(byname, basename(first(f)), []), f)
    end
    identical = NamedTuple[]
    differing = NamedTuple[]
    for (name, fs) in byname
        length(fs) > 1 || continue
        sizes = last.(fs)
        groups = Dict{Tuple{Int,String},Vector{String}}()
        for (rel, n) in fs
            sha = count(==(n), sizes) > 1 ? file_sha(joinpath(dir, rel)) : ""
            push!(get!(groups, (n, sha), String[]), rel)
        end
        length(groups) > 1 && push!(differing,
            (; name, copies = length(fs), variants = length(groups),
                bytes = sum(sizes), paths = sort!(first.(fs))))
        for ((n, _), paths) in groups
            length(paths) > 1 || continue
            push!(identical,
                (; name, bytes = n, copies = length(paths),
                    wasted = n * (length(paths) - 1), paths = sort(paths)))
        end
    end
    sort!(identical; by = d -> (-d.wasted, d.name, d.paths[1]))
    sort!(differing; by = d -> (-d.bytes, d.name))
    return (; identical, differing)
end

"""
    size_report(dir; archive = nothing, limit = 30) -> SizeReport

Walks the bundle folder `dir` and measures it: per component, per file kind, the `limit`
largest files, the Julia artifacts and depot packages in it, the Python packages of the
frozen tools, the test/docs/example/licence folders, and the duplicates. `archive` is the
compressed archive, measured when the file exists.

# Returns
The [`SizeReport`](@ref).

# Exceptions
A `ToolError` when `dir` is not a folder; `SystemError` when something cannot be read.
"""
function size_report(dir::AbstractString; archive = nothing, limit::Int = 30)::SizeReport
    isdir(dir) || fail(WHO, "$dir is not a folder")
    files = bundle_files(dir)
    inpy(rel) = begin
        m = match(r"(?:^|/)site-packages/([^/]+)", rel)
        m !== nothing && return String(m[1])
        startswith(rel, "lib/pytools/") || return nothing
        parts = split(rel, '/')
        return length(parts) > 3 ? String(parts[3]) : "(files in lib/pytools)"
    end
    cand = artifact_candidates(dir, files)
    dups = size_duplicates(dir, files)
    refs = artifact_references(dir)
    artifact(rel) = begin
        m = match(r"(?:^|/)artifacts/([^/]+)/", rel)
        m === nothing ? nothing :
        "artifacts/" * m[1] *
        (haskey(refs, lowercase(m[1])) ? " (" * refs[lowercase(m[1])] * ")" : "")
    end
    package(rel) = begin
        m = match(r"(?:^|/)packages/([^/]+)/[^/]+/", rel)
        m === nothing ? nothing : String(m[1])
    end
    largest = sort(files; by = f -> (-last(f), first(f)))[1:min(limit, length(files))]
    return SizeReport(
        sum(last.(files); init = 0), length(files),
        _grouped(files, size_component), _grouped(files, size_kind), largest,
        _grouped(files, artifact), _grouped(files, package), cand.candidates, cand.judged,
        _grouped(files, rel -> inpy(rel)), _grouped(files, size_extra),
        dups.identical, dups.differing,
        archive !== nothing && isfile(archive) ? filesize(archive) : nothing,
    )
end

_mib(b) = round(b / 2^20; digits = 1)

"""
    size_log_rows(r; archive = r.archive) -> Vector{SizeRow}

The report as the rows of the `--- size ---` block of the build log
(`group<TAB>name<TAB>bytes`): `total`, `archive`, `component`, `kind`,
`largest`, `artifact`, `package`, `unreferencedArtifact`, `pyPackage`,
`extra`, `duplicateIdentical` (bytes wasted) and `duplicateSameName`.

# Returns
The rows.

# Exceptions
None.
"""
function size_log_rows(r::SizeReport; archive = r.archive)::Vector{SizeRow}
    rows = SizeRow[SizeRow("total", "bundle", r.total)]
    archive === nothing || push!(rows, SizeRow("archive", "compressed", archive))
    add(group, pairs) =
        for (n, b) in pairs
            push!(rows, SizeRow(group, n, b))
        end
    add("component", r.components)
    add("kind", r.kinds)
    add("largest", r.largest)
    add("artifact", r.artifacts)
    add("package", r.packages)
    add("unreferencedArtifact", r.unreferenced)
    add("pyPackage", r.python)
    add("extra", r.extras)
    paths(d) = d.name * " x" * string(d.copies) * ": " * join(first(d.paths, 3), " ; ")
    add("duplicateIdentical", [paths(d) => d.wasted for d in first(r.identical, 40)])
    add("duplicateSameName", [paths(d) => d.bytes for d in first(r.differing, 40)])
    return rows
end

"""
    parse_size_row(line) -> Union{SizeRow,Nothing}

Reads one `group<TAB>name<TAB>bytes` line of a `--- size ---` block; `nothing` for any
other line.

# Returns
The row or `nothing`.

# Exceptions
None.
"""
function parse_size_row(line::AbstractString)::Union{SizeRow,Nothing}
    parts = split(line, '\t')
    length(parts) == 3 || return nothing
    n = tryparse(Int, parts[3])
    return n === nothing ? nothing : SizeRow(parts[1], parts[2], n)
end

"""
    format_size_report(r; limit = 15) -> Vector{String}

The human table of a report: every group with its sizes in MiB (at most `limit` lines
each, except the components and kinds).

# Returns
The lines.

# Exceptions
None.
"""
function format_size_report(r::SizeReport; limit::Int = 15)::Vector{String}
    out = String["bundle: $(_mib(r.total)) MiB in $(r.files) files"]
    share =
        r.archive === nothing ? 0.0 : round(100 * r.archive / max(r.total, 1); digits = 1)
    r.archive === nothing ||
        push!(out, "archive: $(_mib(r.archive)) MiB compressed ($share % of the bundle)")
    function table(title, pairs; all = false, none = "none")
        push!(out, "", title)
        isempty(pairs) && return push!(out, "  ($none)")
        for (n, b) in (all ? pairs : first(pairs, limit))
            push!(out, "  " * lpad(string(_mib(b)), 10) * " MiB  " * n)
        end
        all || length(pairs) <= limit || push!(out, "  ... $(length(pairs) - limit) more")
    end
    table("by component", r.components; all = true)
    table("by file kind", r.kinds; all = true)
    table("largest files", r.largest; all = true)
    table("Julia artifacts (folders artifacts/<hash>)", r.artifacts)
    table("Julia depot packages (packages/<Name>)", r.packages)
    table(
        "artifact folders no Artifacts.toml names" *
        (
            r.judged ? " (candidates only)" :
            " (no Artifacts.toml in the bundle: not judged)"
        ),
        r.unreferenced,
    )
    table("Python packages of the frozen tools", r.python)
    table("tests, docs, examples, markdown, .git, licences", r.extras; all = true)
    table("identical duplicates (wasted bytes = size x (copies - 1))",
        [d.name * " x" * string(d.copies) => d.wasted for d in r.identical])
    table("same name, different content (report only)",
        [
            d.name * " x" * string(d.copies) * ", " * string(d.variants) * " variants" =>
                d.bytes for d in r.differing
        ])
    return out
end

"""
    size_command(argv) -> Int

`bysl pkg size DIR [--archive FILE]`: prints the size report of the bundle
folder `DIR`; with `--archive` also the compressed size.

# Returns
The exit status.

# Exceptions
`ToolError` (through `fail`) for a missing folder or argument.
"""
function size_command(argv::Vector{String})::Int
    a = split_args(WHO, ["--archive"], String[], argv)
    length(a.specs) == 1 || fail(WHO, "size needs one bundle folder")
    dir = abspath(a.specs[1])
    opts = Dict(a.opts)
    r = size_report(dir; archive = get(opts, "--archive", nothing))
    foreach(println, format_size_report(r))
    return 0
end

# --- the build

"The size report of the bundle of this build, `nothing` before the size step."
const SIZE_REPORT = Ref{Union{Nothing,SizeReport}}(nothing)

"""
    smoke_pytools(bundle; timeout = 60) -> Bool

Starts the frozen tools of the bundle ([`start_pytools`](@ref)): the check that what the
build left out of them, and what the strip took from them, was not needed.

# Returns
True when every step answered.

# Exceptions
A `ToolError` naming the step and what it printed when one does not.
"""
smoke_pytools(bundle::AbstractString; timeout::Real = 60)::Bool = start_pytools(
    joinpath(bundle, "lib", "pytools", exe("baysol-pytools")); timeout)

"""
The text of the oxDNA input file of the smoke test: a short
minimization of the sample (`test/fixtures/scaffold/ring`, a
circular DNA strand) with the settings of the scaffold chain.
"""
smoke_oxdna_input(top, conf, last) =
    join(
        [
            "backend = CPU", "sim_type = min", "interaction_type = DNA2",
            "salt_concentration = 0.5", "T = 27.0C", "steps = 200", "dt = 0.005",
            "verlet_skin = 0.15", "max_backbone_force = 5.0", "topology = $top",
            "conf_file = $conf", "lastconf_file = $last",
            "trajectory_file = trajectory.dat",
            "energy_file = energy.dat", "print_conf_interval = 200",
            "print_energy_every = 100",
            "time_scale = linear", "restart_step_counter = 1", "refresh_vel = 1",
        ],
        "\n",
    ) * "\n"

"""
    start_pytools(program; timeout = 60) -> Bool

Runs the frozen tools program at `program`: `propka3 --help` and `pdb2pqr --help` (each
tool's package is imported only when asked for), `check` (every part loads), then the
scaffold chain on the ring sample with one CPU thread: oxDNA minimization through oxpy,
then OAT and OpenMM to a `.cif`. The chain is the check that a strip or a prune did not
break a compiled part (numpy, OpenMM and its plugins, oxpy): such a break shows only
when the part runs.

# Returns
True when every step answered.

# Exceptions
A `ToolError` naming the step and what it printed when one does not.
"""
function start_pytools(program::AbstractString; timeout::Real = 60)::Bool
    need(isfile(program), "the frozen tools are missing: $program")
    for tool in ("propka3", "pdb2pqr")
        ok, text = smoke_run(`$program $tool --help`; timeout)
        need(ok && !isempty(strip(text)),
            "the frozen tool $tool does not start (`$tool --help`): $(strip(text))",
        )
    end
    ok, text = smoke_run(`$program check`; timeout = 4timeout)
    need(ok, "the frozen tools fail `check`: $(strip(text))")
    sample = joinpath(Common.root(), "test", "fixtures", "scaffold")
    dir = mktempdir()
    try
        top, conf = joinpath(dir, "ring.top"), joinpath(dir, "ring.dat")
        cp(joinpath(sample, "ring.top"), top)
        cp(joinpath(sample, "ring.dat"), conf)
        input, last = joinpath(dir, "input_min"), joinpath(dir, "relaxed.dat")
        write(input, smoke_oxdna_input("ring.top", "ring.dat", "relaxed.dat"))
        ok, text = smoke_run(Cmd(`$program oxdna input_min`; dir); timeout = 4timeout)
        need(ok && isfile(last), "the frozen oxDNA step fails: $(strip(text))")
        cif = joinpath(dir, "ring.cif")
        cmd = addenv(
            `$program ox2cif $top $last $cif 10 100 CPU`, "OPENMM_CPU_THREADS" => "1",
        )
        ok, text = smoke_run(cmd; timeout = 20timeout)
        need(ok && isfile(cif) && occursin("_atom_site", read(cif, String)),
            "the frozen ox2cif step fails: $(strip(text))")
    finally
        rm(dir; recursive = true, force = true)
    end
    return true
end

"""
    size_steps(work) -> Bool

The step after the bundle: measures the bundle folder (stored for the build log; a failure
to measure is reported, never fails the build). The frozen Python tools are started later,
from the unpacked archive ([`smoke_pytools`](@ref)).

# Returns
True.

# Exceptions
None.
"""
function size_steps(work::AbstractString)::Bool
    bundle = joinpath(work, "bundle", "baysol")
    step("size (bundle)",
        () -> begin
            try
                r = size_report(bundle)
                SIZE_REPORT[] = r
                println("bundle $(_mib(r.total)) MiB in $(r.files) files")
            catch e
                println("size report failed: ", sprint(showerror, e))
            end
            true
        end; top = true)
    return true
end

"""
    size_header_rows(archive) -> Vector{Pair{String,String}}

The rows next to `juliacStrip` in the build log: `bundleBytes` (`unknown` when the bundle
was not measured in this invocation) and `archiveBytes` (when the archive exists).

# Returns
The rows.

# Exceptions
None.
"""
function size_header_rows(archive::AbstractString)::Vector{Pair{String,String}}
    r = SIZE_REPORT[]
    rows = Pair{String,String}["bundleBytes"=>r===nothing ? "unknown" : string(r.total)]
    isfile(archive) && push!(rows, "archiveBytes" => string(filesize(archive)))
    return rows
end

"""
    size_block_lines(archive) -> Vector{String}

The `--- size ---` block of the build log (empty without a report): one
`group<TAB>name<TAB>bytes` line per [`SizeRow`](@ref), the compressed archive among them.

# Returns
The lines.

# Exceptions
None.
"""
function size_block_lines(archive::AbstractString)::Vector{String}
    r = SIZE_REPORT[]
    r === nothing && return String[]
    rows = size_log_rows(r; archive = isfile(archive) ? filesize(archive) : nothing)
    return vcat(["", "--- size ---"], ["$(x.group)\t$(x.name)\t$(x.bytes)" for x in rows])
end
