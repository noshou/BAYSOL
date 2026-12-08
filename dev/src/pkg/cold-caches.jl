# SPDX-License-Identifier: LGPL-3.0-or-later

# The caches a build always clears (cold), the download links and removing the work.

# --- cold caches

"""
The caches inside the scratch folder (names of folders there) that are always deleted: what
a build derives (the Julia depot's compiled caches, Nuitka's objects, the fit structures).
What it only downloads lives in the download store ([`download_store`](@ref)) and stays.
"""
const COLD_CACHES = ["depot", "nuitka-cache", "fit-cache"]

"The folder next to the scratch folder that keeps the downloads between builds."
const DOWNLOAD_STORE = "baysol-pkg-downloads"

"The folders of a Julia depot that hold downloads (sources, artifacts, registries)."
const DEPOT_DOWNLOAD_DIRS = ("packages", "artifacts", "registries", "clones")

"""
    download_store(work) -> String

The folder that keeps what a build downloads (the `uv` cache and the package sources,
artifacts and registries of the build's depot), so a second build, or a retry after a
failed stage, needs no network for them. It sits next to `work` and is never removed by
the tool. Everything a build derives from the downloads (compiled caches, Nuitka objects)
is still made cold.
"""
download_store(work::AbstractString)::String =
    joinpath(dirname(abspath(rstrip(work, Platform.DIR_SEPARATORS))), DOWNLOAD_STORE)

"""
    link_downloads(work) -> Bool

Makes the build's depot (`<work>/depot`) hold links to the download store's package,
artifact, registry and clone folders, so `Pkg` downloads into the store while the compiled
caches stay in the depot of this build. A folder of the depot that already exists is left
alone. False (with the reason noted) when links cannot be made, as on a Windows account
that may not make them: the build then downloads into its own depot, as it used to.
"""
function link_downloads(work::AbstractString)::Bool
    depot = mkpath(joinpath(work, "depot"))
    store = joinpath(download_store(work), "depot")
    try
        for d in DEPOT_DOWNLOAD_DIRS
            link = joinpath(depot, d)
            (ispath(link) || islink(link)) && continue
            symlink(mkpath(joinpath(store, d)), link)
        end
        return true
    catch e
        note(
            "downloads: cannot link the depot to $store ($(sprint(showerror, e))); " *
            "this build downloads into its own depot"; terminal = true)
        return false
    end
end

"""
    cold_env(work) -> Dict{String,String}

The environment of every program of a build: a Julia depot of its own (`JULIA_DEPOT_PATH`:
compiled caches, artifacts and scratch spaces; `JULIAUP_DEPOT_PATH` keeps the `julia`
launcher finding the user's installation), Nuitka and the fit structures cache
(`BAYSOL_CACHE`) inside `work`, so nothing derived is taken from a warm cache of the user;
the `uv` cache and the depot's downloaded sources and artifacts are in the download store
([`download_store`](@ref)), which keeps what is only downloaded.

# Returns
The variables, `name => value`.

# Exceptions
None.
"""
function cold_env(work::AbstractString)::Dict{String,String}
    juliaup = get(ENV, "JULIAUP_DEPOT_PATH") do
        first(Base.DEPOT_PATH)
    end
    env = Dict(
        "JULIA_DEPOT_PATH" => joinpath(work, "depot"),
        "JULIAUP_DEPOT_PATH" => juliaup,
        "UV_CACHE_DIR" => joinpath(download_store(work), "uv-cache"),
        "NUITKA_CACHE_DIR" => joinpath(work, "nuitka-cache"),
        "BAYSOL_CACHE" => joinpath(work, "fit-cache"),
    )
    # the compilers and linkers (juliac, Nuitka) target this macOS version at the least
    target = macos_deployment_target()
    target === nothing || (env["MACOSX_DEPLOYMENT_TARGET"] = target)
    return env
end

"The default `MACOSX_DEPLOYMENT_TARGET` of the macOS build."
const DEFAULT_MACOS_DEPLOYMENT_TARGET = "14.0"

"""
    macos_deployment_target(os = Platform.os()) -> Union{String,Nothing}

The `MACOSX_DEPLOYMENT_TARGET` of the build steps that compile or link: the variable of
that name if it is set (so it can be overridden), else
[`DEFAULT_MACOS_DEPLOYMENT_TARGET`](@ref); `nothing` off macOS.
"""
function macos_deployment_target(os::Symbol = Platform.os())::Union{String,Nothing}
    os === :macos || return nothing
    v = strip(get(ENV, "MACOSX_DEPLOYMENT_TARGET", ""))
    return isempty(v) ? DEFAULT_MACOS_DEPLOYMENT_TARGET : String(v)
end

"""
    looks_like_work(work) -> Bool

Whether `work` is a scratch folder of this tool: named `baysol-pkg-work*` and holding a
stage marker or the `logs` folder, so a folder of anything else is never removed.
"""
function looks_like_work(work::AbstractString)::Bool
    startswith(basename(rstrip(work, Platform.DIR_SEPARATORS)), "baysol-pkg-work") ||
        return false
    isdir(work) || return false
    return isdir(joinpath(work, "logs")) || any(s -> done(work, s), STAGES)
end

"""
The extended-length prefix of Windows (backslash, backslash, question
mark, backslash): it lifts the 260 character limit of a path.
"""
const LONG_PATH_PREFIX = "\\\\?\\"

"""
    rm_tree(path)

Removes the folder `path` with everything in it. On Windows a path of more than 260
characters cannot be removed by its plain name (`rm` then stops with "directory not
empty": the file inside is out of reach), and the MinGW-w64 artifact of the build's depot
has such paths (270 characters, measured); the extended-length prefix (`LONG_PATH_PREFIX`)
lifts the limit, so the folder is removed by its prefixed full name there.
"""
function rm_tree(path::AbstractString)
    p = String(path)
    if Platform.iswindows() && !startswith(p, LONG_PATH_PREFIX)
        p = LONG_PATH_PREFIX * abspath(p)
    end
    rm(p; recursive = true, force = true)
end

"""
    remove_built(store) -> Int

Removes from the download store what was compiled from a download, so a cold build
compiles it again: `uv`'s wheels built from source (`uv-cache/sdists-*`, which also holds
the source archives; they are downloaded again) and the squashfuse programs. A numpy that
one system compiled and a later build in the older system took from this cache needed the
newer glibc.

# Returns
The number of folders removed.

# Exceptions
`IOError` when a folder cannot be removed.
"""
function remove_built(store::AbstractString)::Int
    listed(dir, prefix) =
        isdir(dir) ? filter(startswith(prefix), readdir(dir)) .|> n -> joinpath(dir, n) :
        String[]
    built = vcat(listed(joinpath(store, "uv-cache"), "sdists-"),
        listed(store, "squashfuse-"))
    foreach(rm_tree, built)
    return length(built)
end

"""
    remove_caches(work) -> Int

Deletes the cold caches of `COLD_CACHES` below `work` (never anything else there).

# Returns
How many folders were removed.

# Exceptions
A `ToolError` when `work` is not a scratch folder of this tool.
"""
function remove_caches(work::AbstractString)::Int
    looks_like_work(work) || throw(ToolError("$WHO: refusing to clean $work", 1))
    n = 0
    for c in COLD_CACHES
        p = joinpath(work, c)
        isdir(p) || continue
        rm_tree(p)
        n += 1
    end
    return n
end

"""
    ensure_depot(work, julia)

Installs the packages of the projects the build's Julia programs use (the app, the unit
suite and the fitting tests) into the build's own depot, once (`depot.done`), so the
first program does not fail on an empty depot. Needs the network.

# Exceptions
A `ToolError` when an install fails.
"""
function ensure_depot(work::AbstractString, julia::AbstractString)
    done(work, "depot") && return nothing
    jobs = pkg_jobs()
    if jobs > 1
        projects = [
            rel => joinpath(Common.root(), split(rel, '/')...) for rel in
            ("tui/julia", "test", "test/fitting_tests")
        ]
        parallel_depot(julia, projects, jobs;
            peaks = earlier_peaks(joinpath(Common.root(), BUILD_LOG_DIR...))) ||
            throw(ToolError("$WHO: packages could not be installed", 1))
        finish(work, "depot")
        return nothing
    end
    for rel in ("tui/julia", "test", "test/fitting_tests")
        project = joinpath(Common.root(), split(rel, '/')...)
        step("julia packages $rel (cold depot)",
            () -> run_env(
                `$julia --startup-file=no --project=$project
                -e "using Pkg; Pkg.instantiate()"`,
                Dict{String,String}()); top = true) ||
            throw(ToolError("$WHO: packages of $rel could not be installed", 1))
    end
    finish(work, "depot")
    return nothing
end

"""
    remove_work(work)

Removes the scratch folder of a finished build. Only a folder that is named
`baysol-pkg-work*` and holds the tool's `pytools.done` or `bundle.done` marker is removed.
"""
function remove_work(work)
    startswith(basename(rstrip(work, Platform.DIR_SEPARATORS)), "baysol-pkg-work") ||
        throw(ToolError("$WHO: refusing to remove $work", 1))
    (done(work, "bundle") || done(work, "pytools")) ||
        throw(ToolError("$WHO: $work does not look like this tool's folder", 1))
    rm_tree(work)
end
