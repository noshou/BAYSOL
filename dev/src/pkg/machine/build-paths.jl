# SPDX-License-Identifier: GPL-3.0-or-later

# The scan of the bundle for build paths: warn or scrub, with the hit contexts.

# --- build paths in the bundle

"""
What a build does when the bundle still holds build paths: `warn` (a line
in the report and the `buildPathStrings` row of the LOG). Fixed: the
paths are overwritten before the scan ([`path_scrub_step`](@ref)), so a
path that is left is news, but not a reason to lose a build of hours.
"""
const PATH_SCAN_MODE = "warn"

"""
    path_needles(paths; wide = false) -> Vector{Pair{String,Vector{UInt8}}}

The byte strings to look for, for each folder of `paths` (the home folder, the work
folder, the repository): the path as written and with its other separator style (`/`,
`\\`), as `label => bytes`; with `wide` also as UTF-16LE (how a Windows executable may hold
a string), labelled `<path> (utf-16)`. A path that is empty, or shorter than 5 characters,
is left out, and so is every path that starts with another one of the list (the repository
below the home folder is already counted by the home folder, so a hit is counted once).
"""
function path_needles(paths; wide::Bool = false)
    given =
        unique(filter(p -> length(p) >= 5, [rstrip(String(p), ['/', '\\']) for p in paths]))
    keep = filter(p -> !any(q -> q != p && startswith(p, q), given), given)
    out = Pair{String,Vector{UInt8}}[]
    for p in keep
        for v in unique([p, replace(p, '\\' => '/'), replace(p, '/' => '\\')])
            push!(out, v => Vector{UInt8}(codeunits(v)))
            wide && push!(
                out,
                "$v (utf-16)" =>
                    reinterpret(UInt8, transcode(UInt16, String(v))) |> collect,
            )
        end
    end
    return out
end

"""
    find_bytes(needle, buf, from) -> Union{UnitRange{Int},Nothing}

The first place at or after `from` where the bytes `needle` occur in `buf`. It finds the
first byte with `findnext` (a `memchr` for bytes) and compares the rest there, which is
much faster on a binary than the generic search for a vector.
"""
function find_bytes(
    needle::AbstractVector{UInt8},
    buf::AbstractVector{UInt8},
    from::Integer,
)
    n = length(needle)
    n == 0 && return nothing
    b0 = needle[1]
    i = Int(from)
    last_start = length(buf) - n + 1
    while (i = something(findnext(==(b0), buf, i), 0)) != 0 && i <= last_start
        all(k -> @inbounds(buf[i+k-1] == needle[k]), 2:n) && return i:(i+n-1)
        i += 1
    end
    return nothing
end

"""
    foreach_hit(f, path, needles; chunk = 16 * 2^20)

Calls `f(i, buf, r, offset)` for every occurrence of `needles[i]` in the file `path`: `r` is
its range in the chunk `buf` and `offset` the file position (0-based) of `buf[1]`. The
file is read in chunks with an overlap, so a match across two chunks is reported once.
Read only.
"""
function foreach_hit(f, path::AbstractString, needles; chunk::Integer = 16 * 2^20)
    isempty(needles) && return nothing
    keep = maximum(length, needles) - 1
    carry = UInt8[]
    consumed = 0
    open(path, "r") do io
        while !eof(io)
            fresh = read(io, chunk)
            buf = isempty(carry) ? fresh : vcat(carry, fresh)
            offset = consumed - length(carry)
            for (i, n) in enumerate(needles)
                from = 1
                while (r = find_bytes(n, buf, from)) !== nothing
                    # a match that ends inside the carry was reported with the last chunk
                    last(r) > length(carry) && f(i, buf, r, offset)
                    from = last(r) + 1
                end
            end
            consumed += length(fresh)
            carry = buf[max(1, end-keep+1):end]
        end
    end
    return nothing
end

"""
    scan_file(path, needles; chunk = 16 * 2^20) -> Vector{Int}

How many times each of `needles` (byte vectors) occurs in the file `path`, read in chunks
(a sysimage is hundreds of MiB) with an overlap so a match across two chunks counts once.
Read only.
"""
function scan_file(path::AbstractString, needles; chunk::Integer = 16 * 2^20)::Vector{Int}
    counts = zeros(Int, length(needles))
    foreach_hit((i, _, _, _) -> counts[i] += 1, path, needles; chunk)
    return counts
end

"The characters of a path a neutral replacement keeps, so it still looks like a path."
const PATH_KEEP = UInt8['/', '\\', ':']

"""
    neutral_bytes(needle; wide = false) -> Vector{UInt8}

A replacement of the same length as `needle` (a path as bytes, UTF-8 or, with `wide`,
UTF-16LE): every byte (UTF-16 code unit) that is not `/`, `\\` or `:` becomes `x`, so
`/home/ann` is `/xxxx/xxx`. The same length, so no offset of the file moves.
"""
function neutral_bytes(needle::AbstractVector{UInt8}; wide::Bool = false)::Vector{UInt8}
    out = collect(needle)
    if wide
        for k in 1:2:(length(out)-1)
            keep = out[k+1] == 0 && out[k] in PATH_KEEP
            keep || (out[k] = UInt8('x'); out[k+1] = 0)
        end
    else
        for k in eachindex(out)
            out[k] in PATH_KEEP || (out[k] = UInt8('x'))
        end
    end
    return out
end

"""
    scrub_file(path, needles; chunk = 16 * 2^20) -> Int

Overwrites every occurrence of the `label => bytes` `needles` ([`path_needles`](@ref)) in
the file `path` by its neutral replacement ([`neutral_bytes`](@ref); a label ending in
`(utf-16)` is a wide needle) and returns how many it replaced. The file is made writable
first (the read-only DLLs of a JLL artifact), and a file without a hit is not opened for
writing. The length of the file never changes. A macOS binary has to be signed again
afterwards.
"""
function scrub_file(path::AbstractString, needles; chunk::Integer = 16 * 2^20)::Int
    bytes = [last(n) for n in needles]
    repl = [neutral_bytes(last(n); wide = endswith(first(n), "(utf-16)")) for n in needles]
    hits = Tuple{Int,Int}[]    # (file position, needle)
    foreach_hit((i, _, r, off) -> push!(hits, (off + first(r) - 1, i)), path, bytes; chunk)
    isempty(hits) && return 0
    # chmod on Windows replaces the ACL with entries that lack the execute right, and a
    # library or program with such an ACL does not load: only a read-only file is changed
    mode = filemode(path)
    mode & 0o200 == 0 && chmod(path, mode | 0o200)
    open(path, "r+") do io
        for (pos, i) in hits
            seek(io, pos)
            write(io, repl[i])
        end
    end
    return length(hits)
end

"""
    scrub_paths(files, needles) -> Int

[`scrub_file`](@ref) of each of `files` that exists; the total number replaced.
"""
scrub_paths(files, needles)::Int =
    sum((scrub_file(f, needles) for f in files if isfile(f)); init = 0)

"""
    hit_contexts(path, needles; limit = 5, width = 100) -> Vector{String}

The printable text around the first `limit` distinct hits of `needles` in `path` (up to
`width` bytes each side, cut at the first non-printable byte): what a build path is part
of (a depot package file name, an artifact folder, the work folder), so the report tells
where the strings come from. Read only.
"""
function hit_contexts(
    path::AbstractString,
    needles;
    limit::Integer = 5,
    width::Integer = 100,
)
    seen = String[]
    printable(b) = 0x20 <= b < 0x7f
    try
        foreach_hit(path, [last(n) for n in needles]) do _, buf, r, _
            length(seen) >= limit && return
            a = first(r)
            while a > max(1, first(r) - width) && printable(buf[a-1])
                a -= 1
            end
            z = last(r)
            while z < min(length(buf), last(r) + width) && printable(buf[z+1])
                z += 1
            end
            c = String(buf[a:z])
            c in seen || push!(seen, c)
        end
    catch
    end
    return seen
end

"""
Environment variables that name the person or the machine; the build process of the image
runs without them (`scrub_env_edits`). Not the home folder (`HOME`, `USERPROFILE`): Julia
and the depot need it.
"""
const IDENTITY_VARS = Regex(
    "^(USER|USERNAME|LOGNAME|HOSTNAME|COMPUTERNAME|USERDOMAIN.*|LOGONSERVER|SESSIONNAME|" *
    "ONEDRIVE.*|MAIL|SUDO_USER|SSH_.*)\$",
    "i",
)

"""
    scrub_env_edits(env = ENV) -> Vector{Pair{String,Nothing}}

`name => nothing` (what `addenv` takes to remove a variable) for each variable of `env`
whose name is in [`IDENTITY_VARS`](@ref), to merge into the environment of the juliac
process so that nothing of the person or the machine is there for the image to keep.
"""
scrub_env_edits(env = ENV) =
    [String(k) => nothing for k in sort!(collect(keys(env))) if occursin(IDENTITY_VARS, k)]

"""
    scan_paths(dir, needles; chunk = 16 * 2^20, top = 10) -> NamedTuple

Counts the occurrences of the `label => bytes` `needles` ([`path_needles`](@ref)) in every
file below `dir` (binary and text, symbolic links not followed). Read only; the bundle is
never changed.

# Returns
`(total, counts, files, scanned)`: the sum, `label => count` for the needles that occur,
the `top` files with most hits as `relative path => hits`, and the number of files read.
"""
function scan_paths(
    dir::AbstractString,
    needles;
    chunk::Integer = 16 * 2^20,
    top::Integer = 10,
)
    bytes = [last(n) for n in needles]
    labels = [first(n) for n in needles]
    counts = zeros(Int, length(needles))
    hits = Pair{String,Int}[]
    scanned = 0
    for (d, _, fs) in walkdir(dir), f in fs
        p = joinpath(d, f)
        (islink(p) || !isfile(p)) && continue
        c = try
            scan_file(p, bytes; chunk)
        catch
            continue
        end
        scanned += 1
        counts .+= c
        sum(c) > 0 && push!(hits, relpath(p, dir) => sum(c))
    end
    sort!(hits; by = last, rev = true)
    return (
        total = sum(counts),
        counts = Dict(labels[i] => counts[i] for i in eachindex(labels) if counts[i] > 0),
        files = first(hits, top),
        scanned,
    )
end

"""
    path_scan_decision(total, mode) -> Tuple{Symbol,String}

`(:ok | :warn | :fail, text)` for `total` build-path strings found under `mode`
([`PATH_SCAN_MODE`](@ref)): none is ok, some are a warning except under `fail`, `off`
is always ok.
"""
function path_scan_decision(total::Integer, mode::AbstractString)
    mode == "off" && return (:ok, "not scanned")
    total == 0 && return (:ok, "no build path in the bundle")
    text =
        "$total strings with a build path (home, work folder or repository) " *
        "in the bundle"
    return (mode == "fail" ? :fail : :warn, text)
end

"The number of build-path strings the last scan found (`nothing`: not scanned)."
const PATH_SCAN_TOTAL = Ref{Union{Int,Nothing}}(nothing)

"""
    path_scan_step(bundle; home = homedir(), work, root = Common.root()) -> Bool

The build step after the bundle is made: scans the folder `bundle` for the home folder,
the work folder and the repository path ([`scan_paths`](@ref)), notes the result in the
report (the three files with most hits too) and in [`PATH_SCAN_TOTAL`](@ref) for the
`buildPathStrings` LOG row.

# Returns
True (the mode is `warn`).
"""
function path_scan_step(
    bundle::AbstractString;
    home::AbstractString = homedir(),
    work::AbstractString,
    root::AbstractString = Common.root(),
)::Bool
    mode = PATH_SCAN_MODE
    PATH_SCAN_TOTAL[] = nothing
    needles = path_needles([home, work, root]; wide = Platform.iswindows())
    r = scan_paths(bundle, needles)
    PATH_SCAN_TOTAL[] = r.total
    status, text = path_scan_decision(r.total, mode)
    note("  build paths: $text ($(r.scanned) files read)"; terminal = status !== :ok)
    for (f, n) in first(r.files, 3)
        note("      $n x $f")
        # what the strings are part of, to find their source (a few per file)
        for c in hit_contexts(joinpath(bundle, f), needles; limit = 4)
            note("          " * c)
        end
    end
    return status !== :fail
end

"""
    juliac_debug_args() -> Vector{String}

`--debug-info=0` for the Julia that runs `juliac.jl` (fixed; `1` is the stock level
and keeps the line tables). `juliac.jl` starts the compile process with
`Base.julia_cmd()`, which repeats the debug level of the Julia that runs it (checked:
a Julia started with `-g0` gives `-g0` there, one without gives `-g1`), so the level
reaches the compile with no change of `juliac.jl`. `0` leaves out the debug-info line
tables of the LLVM code (source file names of every method that is compiled in); see
the README of `dev/` ("Build paths in the binary") for what it does not remove.

# Exceptions
None.
"""
juliac_debug_args()::Vector{String} = ["--debug-info=0"]
