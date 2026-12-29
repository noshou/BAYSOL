# SPDX-License-Identifier: GPL-3.0-or-later

# The handover between two CI jobs (part of `CiRun`; the build side is pkg/handover.jl).
# A build that stops near the time limit of its job leaves `HANDOVER_FILE` in `--out`.
# The report step then packs the work folder and the download store into `PACKED_FILE`.
# A second job on a new runner of the same system runs `bysl ci-run --continue FILE`: it
# checks the commit, unpacks and runs the build with `bysl pkg --resume`.

"The packed folders of a build that stopped, in the `--out` folder."
const PACKED_FILE = "handover.tar.zst"

"The folders that go to the second job, both in the cache home of the system."
const PACKED_FOLDERS = ("baysol-pkg-work", PkgTool.DOWNLOAD_STORE)

"The marker of a build that stopped, in the folder `out`."
handover_marker(out::AbstractString) = joinpath(out, PkgTool.HANDOVER_FILE)

"""
    pack_handover(out, env; base, runner) -> Bool

Packs `PACKED_FOLDERS` of the folder `base` into `out/PACKED_FILE` with `tar` and `zstd`,
and adds the commit of the run (`GITHUB_SHA`) to the marker. False when it fails.
"""
function pack_handover(out::AbstractString, env::AbstractDict;
    base::AbstractString = Platform.cache_dir(), runner = run_command)::Bool
    file = joinpath(out, PACKED_FILE)
    folders = [f for f in PACKED_FOLDERS if isdir(joinpath(base, f))]
    t0 = time()
    runner(["tar", "--use-compress-program", "zstd -3 -T0", "-cf",
        Platform.posix_path(file), "-C", Platform.posix_path(base), folders...]) ||
        return false
    open(handover_marker(out), "a") do io
        println(io, "commit=", get(env, "GITHUB_SHA", "none"))
    end
    println("handover: packed ", round(filesize(file) / 2^30; digits = 2), " GiB in ",
        round(Int, time() - t0), " s: ", file)
    return true
end

"""
    stale_reason(marker_text, env, tip) -> Union{Nothing,String}

Why a second job must not continue the packed build, else nothing. `marker_text` is the text
of the marker; `tip` is the commit that the branch of the run has now (empty: unknown).
"""
function stale_reason(marker_text::AbstractString, env::AbstractDict, tip::AbstractString)
    m = match(r"^commit=(\S+)$"m, marker_text)
    m === nothing && return "the handover names no commit"
    sha = get(env, "GITHUB_SHA", "none")
    m[1] == sha || return "the handover is of commit $(m[1]), this job is of $sha"
    (isempty(tip) || tip == sha) && return nothing
    return "the branch moved to $tip while the build ran; a commit during a build is " *
           "not allowed"
end

"The commit that the branch of the run has now, or an empty text."
function branch_tip(env::AbstractDict)::String
    ref = get(env, "GITHUB_REF", "")
    isempty(ref) && return ""
    out = readchomp(
        ignorestatus(
            Cmd(Cmd(["git", "ls-remote", "origin", ref]); dir = Common.root())),
    )
    return isempty(out) ? "" : String(first(split(out)))
end

"""
    unpack_handover(dir, env; base, tip, runner) -> Bool

Checks the marker in `dir` (see `stale_reason`), then unpacks `dir/PACKED_FILE` into `base`.
"""
function unpack_handover(dir::AbstractString, env::AbstractDict;
    base::AbstractString = Platform.cache_dir(), tip::AbstractString = branch_tip(env),
    runner = run_command)::Bool
    marker = handover_marker(dir)
    file = joinpath(dir, PACKED_FILE)
    reason =
        isfile(marker) && isfile(file) ?
        stale_reason(read(marker, String), env, tip) : "no packed build in $dir"
    if reason !== nothing
        println("FAILED: handover: ", reason)
        return false
    end
    mkpath(base)
    runner(["tar", "--use-compress-program", "zstd -d", "-xf",
        Platform.posix_path(file), "-C", Platform.posix_path(base)]) || return false
    rm(file)    # the disk of a runner is small
    return true
end

"The steps of the second job: the resumed build and the report (no project to install)."
function continue_steps(all_steps::Vector{Step})::Vector{Step}
    kept = filter(s -> s.name in BUILD_STEPS, all_steps)
    return map(kept) do s
        s.name == "packages" && return without_commands(s)
        s.name == "build" || return s
        return Step(s.name, [vcat(c, "--resume") for c in s.commands], s.dir, s.kind)
    end
end

"The traces and markers of one part of the trace units, in the `--out` folder."
const PART_FILE = "trace-part.tar.zst"

"The scratch folder of the build in the cache home of the system."
part_work(base::AbstractString = Platform.cache_dir()) =
    joinpath(base, "baysol-pkg-work")

"""
    part_files(work) -> Vector{String}

The files of a trace part that the job after it needs, relative to `work`: the trace files
(`.jl`) and the markers (`.done`, `.part`) in the folders `fits`, `tests`, `runs` and
`outputs` of `work/trace`, and with `workload` the exported projects (`work/workload`).
Nothing else goes: not the fit results, not the project copies.
"""
function part_files(work::AbstractString; workload::Bool = false)::Vector{String}
    found = String[]
    for part in ("fits", "tests", "runs", "outputs")
        dir = joinpath(work, "trace", part)
        isdir(dir) || continue
        for f in sort(readdir(dir))
            any(endswith(f, e) for e in (".jl", ".done", ".part")) || continue
            push!(found, "trace/$part/$f")
        end
    end
    if workload
        top = joinpath(work, "workload")
        for (d, _, fs) in walkdir(top), f in fs
            push!(found, replace(relpath(joinpath(d, f), work), '\\' => '/'))
        end
    end
    return found
end

"""
    pack_part(out; base, runner, workload) -> Bool

Packs the files of [`part_files`](@ref) (with `workload`: the part 1) of the
build in `base` into `out/PART_FILE`. False when there is none or `tar` fails.
"""
function pack_part(out::AbstractString; base::AbstractString = Platform.cache_dir(),
    runner = run_command, workload::Bool = false)::Bool
    work = part_work(base)
    files = part_files(work; workload)
    if isempty(files)
        println("FAILED: trace part: no trace file in ", work)
        return false
    end
    list = joinpath(out, "trace-part.txt")
    write(list, join(files, "\n") * "\n")
    file = joinpath(out, PART_FILE)
    ok = runner(["tar", "--use-compress-program", "zstd -3 -T0", "-cf",
        Platform.posix_path(file), "-C", Platform.posix_path(work), "-T",
        Platform.posix_path(list)])
    rm(list; force = true)
    ok && println("trace part: packed ", length(files), " files, ",
        round(filesize(file) / 2^20; digits = 1), " MiB: ", file)
    return ok
end

"""
    overlay_parts(dir; base, runner, parts) -> Bool

Unpacks every `PART_FILE` below `dir` into the scratch folder of the build in `base`. False
when the number of files is not `parts` (the build then lacks a part) or `tar` fails.
"""
function overlay_parts(dir::AbstractString; base::AbstractString = Platform.cache_dir(),
    runner = run_command, parts::Integer = PkgTool.TRACE_PARTS)::Bool
    found = String[]
    for (d, _, fs) in walkdir(dir), f in fs
        f == PART_FILE && push!(found, joinpath(d, f))
    end
    if length(found) != parts
        println("FAILED: trace parts: found ", length(found), " in ", dir, ", need ",
            parts)
        return false
    end
    work = mkpath(part_work(base))
    for file in sort(found)
        runner(["tar", "--use-compress-program", "zstd -d", "-xf",
            Platform.posix_path(file), "-C", Platform.posix_path(work)]) || return false
    end
    return true
end

"The packed tools of the job that builds them beside the build, in the `--out` folder."
const TOOLS_FILE = "tools-pack.tar.zst"

"The marker of that file: the commit of the run."
const TOOLS_MARKER = "tools-pack.txt"

"""
    tools_files(base) -> Vector{String}

The files of the tools that the job `--tools` made, relative to the cache home `base`: the
frozen Python tools of the work folder (`pytools`, `pyvenv`, the marker `pytools.done`) and
the squashfuse programs of the download store (Linux). Only what exists goes.
"""
function tools_files(base::AbstractString = Platform.cache_dir())::Vector{String}
    work = "baysol-pkg-work"
    store = PkgTool.DOWNLOAD_STORE
    found = String[]
    for rel in ("$work/pytools", "$work/pyvenv", "$work/pytools.done")
        ispath(joinpath(base, rel)) && push!(found, rel)
    end
    dir = joinpath(base, store)
    if isdir(dir)
        for n in sort(readdir(dir))
            startswith(n, "squashfuse-") && push!(found, "$store/$n")
        end
    end
    return found
end

"""
    pack_tools(out, env; base, runner) -> Bool

Packs [`tools_files`](@ref) of the folder `base` into `out/TOOLS_FILE` with `tar` and `zstd`
and writes the commit of the run (`GITHUB_SHA`) into `out/TOOLS_MARKER`. False when the
tools are not complete (no `pytools.done`) or `tar` fails.
"""
function pack_tools(out::AbstractString, env::AbstractDict;
    base::AbstractString = Platform.cache_dir(), runner = run_command)::Bool
    files = tools_files(base)
    if !("baysol-pkg-work/pytools.done" in files)
        println("FAILED: tools: the stage pytools did not finish in ", base)
        return false
    end
    list = joinpath(out, "tools-pack-list.txt")
    write(list, join(files, "\n") * "\n")
    file = joinpath(out, TOOLS_FILE)
    ok = runner(["tar", "--use-compress-program", "zstd -3 -T0", "-cf",
        Platform.posix_path(file), "-C", Platform.posix_path(base), "-T",
        Platform.posix_path(list)])
    rm(list; force = true)
    ok || return false
    write(joinpath(out, TOOLS_MARKER), "commit=" * get(env, "GITHUB_SHA", "none") * "\n")
    println("tools: packed ", length(files), " folders, ",
        round(filesize(file) / 2^20; digits = 1), " MiB: ", file)
    return true
end

"""
    unpack_tools(dir, env; base, tip, runner) -> Bool

Checks the marker in `dir` (the commit, see [`stale_reason`](@ref)), then unpacks
`dir/TOOLS_FILE` into the cache home `base`, over the unpacked build. False on a stale or
missing pack, or when `tar` fails.
"""
function unpack_tools(dir::AbstractString, env::AbstractDict;
    base::AbstractString = Platform.cache_dir(), tip::AbstractString = branch_tip(env),
    runner = run_command)::Bool
    marker = joinpath(dir, TOOLS_MARKER)
    file = joinpath(dir, TOOLS_FILE)
    reason =
        isfile(marker) && isfile(file) ?
        stale_reason(read(marker, String), env, tip) : "no packed tools in $dir"
    if reason !== nothing
        println("FAILED: tools: ", reason)
        return false
    end
    mkpath(base)
    runner(["tar", "--use-compress-program", "zstd -d", "-xf",
        Platform.posix_path(file), "-C", Platform.posix_path(base)]) || return false
    rm(file)    # the disk of a runner is small
    return true
end
