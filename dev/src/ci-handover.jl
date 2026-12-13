# SPDX-License-Identifier: LGPL-3.0-or-later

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

"The steps of the second job: the packages, the resumed build and the report."
function continue_steps(all_steps::Vector{Step})::Vector{Step}
    kept = filter(s -> s.name in ("deps", "packages", "build", "report"), all_steps)
    return map(kept) do s
        s.name == "build" || return s
        return Step(s.name, [vcat(c, "--resume") for c in s.commands], s.dir, s.kind)
    end
end
