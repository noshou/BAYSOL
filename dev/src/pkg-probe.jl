# SPDX-License-Identifier: LGPL-3.0-or-later

# `bysl pkg probe`: what transparent compression does to an unpacked bundle on macOS.
# It answers the questions of the install-size work with numbers, so one command on a Mac
# decides between the routes: APFS compression applied while the folder is copied
# (`ditto --hfsCompression`, LZFSE/zlib/LZVN, read in place, no second copy), and a
# compressed disk image that stays the install (ULFO = LZFSE, ULMO = LZMA, mounted at
# launch). Nothing here changes a bundle: it copies the folder into a scratch folder and
# measures the copies. The logic takes its runners and clocks as arguments, so the tests
# run it on any system with canned answers; only the real run needs macOS. Included into
# `PkgTool`.

"One measured line of the probe: what, its seconds (or `nothing`), bytes and a note."
struct ProbeRow
    what::String
    seconds::Union{Nothing,Float64}
    bytes::Union{Nothing,Int}
    note::String
end

"The disk image formats the probe builds and their meaning, in the order they run."
const PROBE_IMAGE_FORMATS = ["ULFO" => "LZFSE", "ULMO" => "LZMA"]

"How often the start of the program is timed per variant (the median is reported)."
const PROBE_RUNS = 3

"""
    parse_du(text) -> Int

The bytes `du -sk` reports (allocated blocks, so APFS compression shows in it) for the
first line of `text`.

# Returns
The size in bytes.

# Exceptions
An `ArgumentError` when the text does not start with a number.
"""
function parse_du(text::AbstractString)::Int
    m = match(r"^\s*(\d+)", text)
    m === nothing && throw(ArgumentError("not a du line: $(repr(first(text, 40)))"))
    return parse(Int, m[1]) * 1024
end

"""
    median_seconds(xs) -> Float64

The median of a non-empty vector of seconds.

# Returns
The middle value (the mean of the two middle ones for an even count).

# Exceptions
An `ArgumentError` for an empty vector.
"""
function median_seconds(xs::AbstractVector{<:Real})::Float64
    isempty(xs) && throw(ArgumentError("no timings"))
    s = sort(Float64.(xs))
    n = length(s)
    return isodd(n) ? s[(n+1)÷2] : (s[n÷2] + s[n÷2+1]) / 2
end

"""
    is_compressed_listing(text) -> Bool

Whether an `ls -lO` line carries the `compressed` flag (APFS/HFS+ transparent
compression is stored in the file, not in a name).

# Returns
`true` when the flags column names `compressed`.

# Exceptions
None.
"""
is_compressed_listing(text::AbstractString)::Bool = occursin(r"\bcompressed\b", text)

"""
    probe_start(exe; runs = PROBE_RUNS, run = _run, clock = time_ns)
        -> Union{Nothing,Float64}

The median seconds of `exe version` over `runs` starts, or `nothing` when one start fails.
The first start after a copy is the closest this tool gets to a cold start (it does not
purge the file cache, which needs root; the note of the probe says so).

# Returns
Median wall seconds, or `nothing`.

# Exceptions
None.
"""
function probe_start(
    exe::AbstractString;
    runs::Int = PROBE_RUNS,
    run = _run,
    clock = time_ns,
)
    ts = Float64[]
    for _ in 1:runs
        t0 = clock()
        run(`$exe version`) || return nothing
        push!(ts, (clock() - t0) / 1e9)
    end
    return median_seconds(ts)
end

"""
    compression_probe(dir, work; images = false, runs = PROBE_RUNS, run = _run,
        capture = _capture, clock = time_ns, exe_name = exe("baysol")) -> Vector{ProbeRow}

Copies the unpacked bundle `dir` twice into `work` (plain, and with `ditto
--hfsCompression`), then measures each: logical size, allocated size (`du -sk`), the time
of the copy, the median start of `baysol version`, whether the program carries the
`compressed` flag, and `codesign --verify --strict` of the program. With `images`, builds
a `ULFO` and a `ULMO` image of `dir` and reports their sizes, the attach time and a start
from the mounted image (every read there is decompressed).

# Returns
The rows, in the order the report prints them.

# Exceptions
A `ToolError` when `dir` has no program or a copy fails.
"""
function compression_probe(
    dir::AbstractString,
    work::AbstractString;
    images::Bool = false,
    runs::Int = PROBE_RUNS,
    run = _run,
    capture = _capture,
    clock = time_ns,
    exe_name::AbstractString = exe("baysol"),
)::Vector{ProbeRow}
    isfile(joinpath(dir, exe_name)) || fail(WHO, "$dir has no $exe_name")
    rows = ProbeRow[]
    logical = tree_bytes(dir)
    push!(rows, ProbeRow("bundle (logical)", nothing, logical, "sum of the file sizes"))
    timed(f) = (t0 = clock(); r = f(); (r, (clock() - t0) / 1e9))
    for (name, flag) in ("plain" => nothing, "apfs" => "--hfsCompression")
        out = joinpath(work, name)
        cmd = flag === nothing ? `ditto $dir $out` : `ditto $flag $dir $out`
        ok, secs = timed(() -> run(cmd))
        ok || fail(WHO, "ditto into $out failed")
        disk = parse_du(capture(`du -sk $out`))
        push!(
            rows,
            ProbeRow("$name copy (allocated)", secs, disk,
                "du -sk; $(round(100 * disk / logical; digits = 1)) % of logical"),
        )
        prog = joinpath(out, exe_name)
        push!(
            rows,
            ProbeRow("$name: `baysol version`", probe_start(prog; runs, run, clock),
                nothing, "median of $runs, warm file cache"),
        )
        if flag !== nothing
            flagged = is_compressed_listing(capture(`ls -lO $prog`))
            push!(
                rows,
                ProbeRow("apfs: program flagged compressed", nothing, nothing,
                    flagged ? "yes" : "NO: the program is stored plain"),
            )
        end
        signed = run(`codesign --verify --strict $prog`)
        push!(
            rows,
            ProbeRow("$name: codesign --verify --strict", nothing, nothing,
                signed ? "valid" : "invalid or unsigned"),
        )
    end
    images &&
        append!(rows, _image_rows(dir, work, logical, runs, run, capture, clock, exe_name))
    return rows
end

# The image half of the probe: build, size, attach time, a start from the mount, detach.
function _image_rows(dir, work, logical, runs, run, capture, clock, exe_name)
    rows = ProbeRow[]
    for (fmt, codec) in PROBE_IMAGE_FORMATS
        image = joinpath(work, "probe-$fmt.dmg")
        t0 = clock()
        made = run(`hdiutil create -volname BAYSOL -srcfolder $dir -format $fmt -ov $image`)
        secs = (clock() - t0) / 1e9
        if !made || !isfile(image)
            push!(
                rows,
                ProbeRow("image $fmt ($codec)", secs, nothing, "hdiutil create failed"),
            )
            continue
        end
        bytes = filesize(image)
        push!(
            rows,
            ProbeRow("image $fmt ($codec): create", secs, bytes,
                "$(round(100 * bytes / logical; digits = 1)) % of logical"),
        )
        mnt = joinpath(work, "probe-mount-$fmt")
        mkpath(mnt)
        t0 = clock()
        attached = run(`hdiutil attach -readonly -nobrowse -mountpoint $mnt $image`)
        push!(
            rows,
            ProbeRow("image $fmt: attach", (clock() - t0) / 1e9, nothing,
                attached ? "read-only" : "attach failed"),
        )
        if attached
            try
                push!(
                    rows,
                    ProbeRow("image $fmt: `baysol version` from the mount",
                        probe_start(joinpath(mnt, exe_name); runs, run, clock), nothing,
                        "median of $runs; every read of the image is decompressed"),
                )
            finally
                run(`hdiutil detach $mnt`) || run(`hdiutil detach -force $mnt`)
            end
        end
    end
    return rows
end

# A command's success with its output dropped (the probe prints its own report).
_run(cmd::Cmd) =
    try
        success(pipeline(cmd; stdout = devnull, stderr = devnull))
    catch
        false
    end

# The text a command prints (empty when it fails), for the probe's `du` and `ls`.
_capture(cmd::Cmd) =
    try
        read(cmd, String)
    catch
        ""
    end

"""
    format_probe(rows) -> Vector{String}

The probe's report: one aligned line per row (seconds, MiB, note).

# Returns
The lines.

# Exceptions
None.
"""
function format_probe(rows::AbstractVector{ProbeRow})::Vector{String}
    w = maximum(length(r.what) for r in rows; init = 0)
    return map(rows) do r
        s = r.seconds === nothing ? "" : string(round(r.seconds; digits = 2), " s")
        m = r.bytes === nothing ? "" : string(mib_text(r.bytes), " MiB")
        rstrip(string(rpad(r.what, w), "  ", lpad(s, 9), "  ", lpad(m, 12), "  ", r.note))
    end
end

"""
    probe_command(argv) -> Int

`bysl pkg probe DIR [--images] [--runs N] [--work DIR]`: macOS only. The scratch folder
(by default a new one in the cache folder) is removed at the end.

# Returns
The exit status.

# Exceptions
A `ToolError` outside macOS or without a bundle folder.
"""
function probe_command(argv::Vector{String})::Int
    a = split_args(WHO, ["--runs", "--work"], ["--images"], argv)
    length(a.specs) == 1 || fail(WHO, "probe needs one unpacked bundle folder")
    Platform.ismacos() || fail(WHO, "probe measures macOS compression: run it on a Mac")
    dir = abspath(a.specs[1])
    isdir(dir) || fail(WHO, "$dir is not a folder")
    opts = Dict(a.opts)
    runs = parse(Int, get(opts, "--runs", string(PROBE_RUNS)))
    runs >= 1 || fail(WHO, "--runs must be at least 1")
    work = get(opts, "--work", nothing)
    own = work === nothing
    work = own ? mktempdir(Platform.cache_dir()) : mkpath(abspath(work))
    try
        foreach(
            println,
            format_probe(
                compression_probe(
                    dir, work; images = "--images" in a.flags, runs),
            ),
        )
    finally
        own && rm_tree(work)
    end
    return 0
end
