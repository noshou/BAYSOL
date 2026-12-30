# SPDX-License-Identifier: GPL-3.0-or-later

# The julia stage: juliac, its patched text, the runtime copy, relinking and pruning.

"""
    link_wrapper(work) -> String

The compiler `juliac.jl` links with on Linux (`JULIA_CC`): `gcc` with `-lm` after the other
arguments. The link command of `juliac.jl` names `-ljulia -ljulia-internal` and no `-lm`,
and the linker of Ubuntu 24.04 (binutils 2.42) no longer takes `libm` from the libraries
that need it: the link failed with "undefined reference to symbol 'floorf@@GLIBC_2.2.5'
... DSO missing from command line" after a 4 hour run (the objects are in `<work>/tmp`,
so a link can be redone by hand with the failed command and `-lm`).

# Returns
The path of the script, in `work`.
"""
function link_wrapper(work::AbstractString)::String
    path = joinpath(work, "link-gcc.sh")
    write(path, "#!/bin/sh\nexec gcc \"\$@\" -lm\n")
    chmod(path, 0o755)
    return path
end

"""
The text of `juliac.jl` that fixes the threads of the process that builds the
image (and runs the workload fits of the build):
`addenv(cmd, "OPENBLAS_NUM_THREADS" => 1, "JULIA_NUM_THREADS" => 1)`. Neither the
environment nor `--threads` of `juliac.jl` changes it (measured: the build process
has 1 thread either way), so [`patched_juliac`](@ref) rewrites it in a copy.
"""
const JULIAC_THREADS_TEXT = "\"JULIA_NUM_THREADS\" => 1)"

"""
    juliac_threads() -> Int

The Julia threads of the process that builds the image: `BAYSOL_JULIAC_THREADS` if it is
a positive integer, else [`auto_juliac_threads`](@ref) of this machine. The workload
fits of the julia stage are the longest part of a build, and one thread makes them slow.
"""
function juliac_threads()::Int
    n = tryparse(Int, get(ENV, "BAYSOL_JULIAC_THREADS", ""))
    n !== nothing && n >= 1 && return n
    return auto_juliac_threads(
        Sys.CPU_THREADS,
        Platform.free_memory();
        rosetta = Platform.isrosetta(),
    )
end

"""
    build_cores(cores = Sys.CPU_THREADS) -> Int

The cores a build may use: all but one (the driver, the system and the user keep a core),
never below 1. It bounds the Julia threads of the build (within RAM,
[`auto_juliac_threads`](@ref)).
"""
build_cores(cores::Integer = Sys.CPU_THREADS)::Int = max(1, cores - 1)

"""
The memory one Julia thread of the build may need (a fit keeps its own chains): the free RAM
at the start of the build is divided by it to cap the threads. A rough, documented figure
from the peak RAM of the workload fits in the build LOGs, not a limit of the machine.
"""
const BUILD_THREAD_MEMORY_BYTES = 2 * 1024^3

"""
    auto_juliac_threads(cores, free_bytes; rosetta = false) -> Int

The dynamic default of the Julia threads of the build process: 1 under Rosetta 2 (more
threads risk its garbage-collector hang, see the README); else [`build_cores`](@ref), at
most one thread per [`BUILD_THREAD_MEMORY_BYTES`](@ref) of the RAM free at the start, never
below 1. A pure function, so the tests cover any machine.
"""
function auto_juliac_threads(
    cores::Integer,
    free_bytes::Integer;
    rosetta::Bool = false,
)::Int
    rosetta && return 1
    return max(1, min(build_cores(cores), fld(free_bytes, BUILD_THREAD_MEMORY_BYTES)))
end

"""
The text of `juliac.jl` where the strip flags of the compile command are collected
(`strip_args = String[]`, filled only under `--trim`). See [`patch_juliac_text`](@ref).
"""
const JULIAC_STRIP_TEXT = "strip_args = String[]"

"""
The strip modes `patch_juliac_text` knows; a build uses `metadata` ([`juliac_strip`](@ref)).
"""
const JULIAC_STRIP_MODES = ("none", "metadata", "ir")

"""
    juliac_strip() -> String

The strip mode of the juliac compile command: `metadata` (`--strip-metadata`: the
docstrings and source metadata of methods, nothing a run needs). Fixed: `none` (stock
behaviour) and `ir` (`--strip-metadata --strip-ir`, also the inference IR; code that must be
inferred at run time cannot be compiled without it) stay as arguments of
[`patch_juliac_text`](@ref) for its tests, but no build uses them.

# Returns
`"metadata"`.

# Exceptions
None.
"""
juliac_strip()::String = "metadata"

"""
    patch_juliac_text(text, strip = "none") -> String

The text of `juliac.jl` with the thread count of the build process read
from `BAYSOL_JULIAC_THREADS` (default: `auto_juliac_threads`, the cores
minus 1 within the free RAM, 1 under Rosetta) and, for `strip` `metadata`
or `ir`, the strip flags in `strip_args` (see [`juliac_strip`](@ref)).

# Returns
The patched text.

# Exceptions
A `ToolError` for an unknown `strip`, or when [`JULIAC_THREADS_TEXT`](@ref) or (for a
strip mode other than `none`) [`JULIAC_STRIP_TEXT`](@ref) is not in `text` exactly once.
"""
function patch_juliac_text(text::AbstractString, strip::AbstractString = "none")::String
    strip in JULIAC_STRIP_MODES ||
        throw(ToolError("$WHO: unknown juliac strip mode `$strip`", 1))
    count(JULIAC_THREADS_TEXT, text) == 1 || throw(
        ToolError(
            "$WHO: juliac.jl does not have exactly one `$JULIAC_THREADS_TEXT` " *
            "(a Julia other than 1.12 ?): the threads of the build cannot be set",
            1,
        ),
    )
    out = replace(
        text,
        JULIAC_THREADS_TEXT =>
            "\"JULIA_NUM_THREADS\" => " * "get(ENV, \"BAYSOL_JULIAC_THREADS\", \"1\"))",
    )
    strip == "none" && return out
    count(JULIAC_STRIP_TEXT, out) == 1 || throw(
        ToolError(
            "$WHO: juliac.jl does not have exactly one `$JULIAC_STRIP_TEXT` " *
            "(a Julia other than 1.12 ?): the strip flags cannot be set",
            1,
        ),
    )
    flags = strip == "ir" ? "\"--strip-metadata\", \"--strip-ir\"" : "\"--strip-metadata\""
    return replace(out, JULIAC_STRIP_TEXT => "strip_args = String[$flags]")
end

"""
    patched_juliac(work; bindir = Sys.BINDIR, strip = "none") -> String

A copy of the `juliac` folder of the Julia installation (with the `julia-config.jl` it
includes) under `<work>/juliac-threads`, patched by [`patch_juliac_text`](@ref): the thread
count of the build process is read from `BAYSOL_JULIAC_THREADS`
(default: `auto_juliac_threads`)
instead of being fixed at 1, and `strip` (`none`, `metadata`, `ir`) adds strip flags to the
compile command even without `--trim`. Everything else of `juliac.jl` is unchanged;
`OPENBLAS_NUM_THREADS` stays 1.

# Returns
The path of the patched `juliac.jl`.

# Exceptions
A `ToolError` when `juliac.jl` lacks the expected text exactly once (another Julia than the
one this was written for): the stage must not run unpatched unseen.
"""
function patched_juliac(
    work::AbstractString;
    bindir = Sys.BINDIR,
    strip::AbstractString = "none",
)::String
    share = normpath(joinpath(bindir, "..", "share", "julia"))
    src = joinpath(share, "juliac", "juliac.jl")
    patched_text = patch_juliac_text(read(src, String), strip)
    root = joinpath(work, "juliac-threads")
    ispath(root) && rm_tree(root)
    dest = mkpath(joinpath(root, "share", "julia"))
    cp(joinpath(share, "juliac"), joinpath(dest, "juliac"))
    cp(joinpath(share, "julia-config.jl"), joinpath(dest, "julia-config.jl"))
    patched = joinpath(dest, "juliac", "juliac.jl")
    write(patched, patched_text)
    return patched
end

"""
The CPU target of the compiled app. `generic` runs on every CPU of the architecture
(owner, 2026-11-23): juliac's default is `native`, which lets LLVM use the build machine's
own instructions (an Apple M2's, say) and crash with SIGILL elsewhere, and per-CPU variants
only add code for no measured gain on float64 NUTS loops.
"""
const CPU_TARGET = "generic"

"Stage `julia`: juliac builds `baysol` with the workload run at build time."
function stage_julia(work, workload)
    dir = mkpath(joinpath(work, "julia"))
    juliac = joinpath(Sys.BINDIR, "..", "share", "julia", "juliac", "juliac.jl")
    need(isfile(juliac), "juliac.jl not found: $juliac")
    # More than one thread only where it is safe (`juliac_threads`). Under Rosetta 2 the
    # stock `juliac.jl` runs, as before.
    threads = juliac_threads()
    strip = juliac_strip()
    (threads > 1 || strip != "none") && (juliac = patched_juliac(work; strip))
    entry = joinpath(Common.root(), "tui", "julia", "app", "baysol.jl")
    project = joinpath(Common.root(), "tui", "julia")
    # juliac and gcc write about 6 GB to the temp folder. A tmpfs /tmp is too small.
    pytools = joinpath(work, "pytools", "baysol-pytools.dist", exe("baysol-pytools"))
    need(isfile(pytools), "the workload fits need the pytools stage first")
    # the workload fits read their reference fits as a user's run does (`reference-fit/`)
    for p in readdir(workload; join = true)
        isdir(p) && unpack_references(p)
    end
    statements = joinpath(work, "statements.jl")
    # the JLL libraries of depot artifacts are opened by bare name (see `jll_libraries`)
    libs = jll_libraries(project)
    write(joinpath(dir, "jll-libraries.tsv"), join([join(l, '\t') for l in libs], '\n'))
    # The thread count of the build process. `juliac.jl` fixes it at 1 and overrides this
    # environment, so `patched_juliac` reads `BAYSOL_JULIAC_THREADS` instead (see
    # `juliac_threads`).
    env = Dict{String,Union{String,Nothing}}(
        "JULIA_CPU_TARGET" => CPU_TARGET, "BAYSOL_WORKLOAD" => workload,
        # none of them in a folder of the caller: every project runs both ways
        "BAYSOL_WORKLOAD_CLI" => join(intersect(WORKLOAD_CLI, readdir(workload)), ','),
        "BAYSOL_WORKLOAD_SHORT" =>
            join(intersect(WORKLOAD_SHORT, readdir(workload)), ','),
        "BAYSOL_BUILD_STARTED" => string(time()),
        "BAYSOL_PYTOOLS" => pytools,
        "JULIA_LOAD_PATH" =>
            write_jll_preferences(joinpath(work, "jll-preferences"), libs),
        jll_search_env(joinpath(work, "jll-lib"), libs),
        "BAYSOL_STATEMENTS" => statements,
        "BAYSOL_BUILD_REVISION" => build_revision(),
        "TMPDIR" => mkpath(joinpath(work, "tmp")),
        # Windows takes its temp folder from TMP / TEMP, not TMPDIR
        "TMP" => joinpath(work, "tmp"), "TEMP" => joinpath(work, "tmp"))
    # nothing of the person or the machine (user, computer name, OneDrive) in the process
    for (k, v) in scrub_env_edits()
        env[k] = v
    end
    # `juliac.jl` splits `JULIA_CC` like a shell would: quote the path
    Platform.islinux() && (env["JULIA_CC"] = "\"" * link_wrapper(work) * "\"")
    threads > 1 && (env["BAYSOL_JULIAC_THREADS"] = string(threads))
    note("  juliac: $threads thread(s) in the build process")
    log = joinpath(work, "julia.log")
    ok = step("juliac (precompile, workload fits, compile, link)",
        () -> guarded(
            `$(find_julia()) --startup-file=no $(juliac_debug_args())
            --project=$project $juliac --output-exe $(exe("baysol"))
            $(juliac_flags()) $entry`;
            env, dir, log,
        ); pattern = r"^ERROR|Failed to|Exception")
    # what the build-time workload and the compiler said, with the times of its parts, from
    # the juliac log
    failures = String[]
    if isfile(log)
        for l in eachline(log)
            occursin(r"^(statements|timing):", l) && note("  juliac: $l")
        end
        failures = workload_failures(eachline(log))
        foreach(l -> note("  workload: $l"), failures)
    end
    need(ok, "juliac failed (see $log)")
    # a failed fit left its code out of the image; the stage is not finished, so a
    # `--resume` runs juliac again
    need(isempty(failures), "$(length(failures)) workload fit(s) failed (see $log)")
    # The image comes before the strip and the signing, so the signature stays valid.
    path_scrub_step([joinpath(dir, exe("baysol"))]; work)
    isfile(log) && occursin("reference fit was skipped", read(log, String)) &&
        throw(ToolError("$WHO: a workload fit skipped its reference fit (see $log)", 1))
    finish(work, "julia")
end

"""
    workload_failures(lines) -> Vector{String}

The distinct lines of a juliac log that say a build-time workload fit failed or could not
start. Any one of them fails the `julia` stage: a `WORKLOAD` fit may never fail.
"""
workload_failures(lines)::Vector{String} =
    unique(String[l for l in lines if occursin(r"model .* failed:|run cannot start", l)])

"""
    juliac_flags(os = Platform.os()) -> Vector{String}

The flags after the output name in the command of `juliac.jl`: `--relative-rpath` (the exe
looks for its libraries in an adjacent `julia/` folder) everywhere but on Windows, where
`juliac.jl` stops with "unimplemented" on it; a Windows exe finds its DLLs in its own
folder, so [`runtime_layout`](@ref) puts them there.
"""
juliac_flags(os::Symbol = Platform.os()) =
    os === :windows ? String[] : ["--relative-rpath"]

"""
    runtime_layout(out, os = Platform.os()) -> NamedTuple

Where the runtime libraries go in the bundle `out`: `libjulia` (the libraries beside
libjulia in Julia's `lib`) and `private` (those of `lib/julia`, and the JLL libraries). On
Linux and macOS they are `out/julia` and `out/julia/julia`, named by the RUNPATH of the
exe. Windows has no RUNPATH: the loader looks in the folder of the exe first (and Julia
opens the libraries it names without a path the same way), and Julia's own `bin` holds
every DLL, so both are `out/bin`, where the program is too ([`Platform.program`](@ref)).
"""
function runtime_layout(out::AbstractString, os::Symbol = Platform.os())
    if os === :windows
        bin = joinpath(out, "bin")
        return (; libjulia = bin, private = bin)
    end
    return (; libjulia = joinpath(out, "julia"), private = joinpath(out, "julia", "julia"))
end

"""
    copy_runtime(dest)

Copies the runtime libraries of the running Julia to `dest` (`runtime_layout(out).libjulia`,
`julia/` beside the exe on Linux and macOS, the folder of the exe on Windows),
laid out as Julia's own installation is: `lib/*` (libjulia) in `dest` and `lib/julia/*`
(libjulia-internal, LLVM, OpenBLAS, the JLLs) in `dest/julia`, because libjulia asks for
`julia/libopenlibm.so`, `julia/libstdc++.so.6` ... relative to itself. The exe's RUNPATH
must name both folders (`runtime_rpath`). The bare names `libopenlibm.so` and
`libopenblas64_.so` are dlopen'd by Julia and are shipped as real files under those names.
On Windows Julia's `bin` holds all the DLLs and has no `julia/` folder, so they all land
in `dest`.
"""
function copy_runtime(dest)
    lib = normpath(joinpath(Sys.BINDIR, "..", Platform.iswindows() ? "bin" : "lib"))
    for (d, to) in ((lib, dest), (joinpath(lib, "julia"), joinpath(dest, "julia")))
        isdir(d) || continue
        mkpath(to)
        for (name, from) in runtime_files(d)
            # a library Julia opens by its bare name is shipped under that name
            bare = bare_name(d, from)
            names = Platform.ismacos() ? macos_names(from, bare) : [something(bare, name)]
            for n in names
                # forced: macOS names two real files of OpenBLAS alike
                cp(from, joinpath(to, n); follow_symlinks = true, force = true)
            end
        end
    end
end

"""
    link_copies!(dir) -> Int

Replaces every byte-identical copy of a file in the folder `dir` (not below it) by a
relative link to the first of them by name. macOS ships a library under its install name
and its bare name ([`macos_names`](@ref)); as a link it is stored once and loaded once.
Run before the strip and the signing, which skip links.

# Returns
The bytes freed.

# Exceptions
`SystemError`/`IOError` when a file cannot be replaced.
"""
function link_copies!(dir::AbstractString)::Int
    isdir(dir) || return 0
    first_with = Dict{String,String}()
    freed = 0
    for name in sort(readdir(dir))
        path = joinpath(dir, name)
        (isfile(path) && !islink(path)) || continue
        target = get!(first_with, file_sha(path), name)
        target == name && continue
        freed += filesize(path)
        rm(path)
        symlink(target, path)
    end
    return freed
end

"""
    macos_names(file, bare; id = install_name(file)) -> Vector{String}

The names the library `file` is shipped under on macOS: its install name, which is what the
programs that link it ask for (`libz.1.dylib`, where the file is `libz.1.3.1.dylib`), and
the `bare` name Julia opens it by, if it has one. `libjulia-internal` and
`libjulia-codegen` have only the name libjulia opens ([`versioned_julia`](@ref)): a second
copy would be a second Julia runtime in the process.
"""
function macos_names(file, bare; id = install_name(file))::Vector{String}
    base = basename(something(id, file))
    return unique([versioned_julia(base); something(bare, String[])])
end

"The install name of the Mach-O library `file` (`otool -D`), `nothing` if it has none."
function install_name(file)::Union{String,Nothing}
    lines = split(readchomp(`otool -D $file`), '\n')
    return length(lines) > 1 ? String(lines[end]) : nothing
end

"""
`libjulia-internal.dylib` (the install name) as `libjulia-internal.1.12.dylib` (the name
libjulia opens), `libjulia-codegen` likewise; any other `name` as it is.
"""
function versioned_julia(name::AbstractString)::String
    m = match(r"^(libjulia-(?:internal|codegen))\.dylib$", name)
    return m === nothing ? String(name) :
           "$(m[1]).$(VERSION.major).$(VERSION.minor).dylib"
end

"""
    relink_macos(files; runner = rc)

Points the links of `files` to the install names that [`versioned_julia`](@ref) renames at
the new names. Invalidates the signatures: before [`sign_macos`](@ref).
"""
function relink_macos(files; runner = rc)
    edits = String[]
    for lib in ("libjulia-internal.dylib", "libjulia-codegen.dylib")
        append!(edits, ["-change", "@rpath/$lib", "@rpath/$(versioned_julia(lib))"])
    end
    for f in files
        base = basename(f)
        # artifact libraries are read-only; chmod of a writable file would drop its ACL
        isfile(f) && filemode(f) & 0o200 == 0 && chmod(f, filemode(f) | 0o200)
        id =
            startswith(base, r"libjulia-(internal|codegen)") ? ["-id", "@rpath/$base"] :
            String[]
        need(runner(`install_name_tool $edits $id $f`),
            "install_name_tool failed: $base")
    end
    return nothing
end

"""
The bare name (`libopenblas64_.so`) of a file of `dir` when it is one of
`BARE_RUNTIME_NAMES` (libraries that Julia opens without a version), else `nothing`.
"""
function bare_name(dir, file)
    for b in BARE_RUNTIME_NAMES
        link = joinpath(dir, b)
        ispath(link) && realpath(link) == realpath(file) && return b
    end
    return nothing
end

"""
Libraries that Julia dlopens by a name without a version, so the bundle needs that name
(with the extension of this system: `.so`, `.dylib`, `.dll`).
"""
const BARE_RUNTIME_NAMES =
    ["libopenlibm", "libopenblas64_", "libpcre2-8"] .*
    ("." * Base.BinaryPlatforms.platform_dlext())

"""
    baked_artifacts(file) -> Vector{String}

The artifact hashes whose `.../artifacts/<40 hex digits>` paths are baked into the
executable `file` (every JLL asks for its artifact by that hash at startup), sorted.
The file is read in chunks, a chunk overlapping the last by the length of one match.

# Returns
The distinct hashes.

# Exceptions
`SystemError` when the file cannot be read.
"""
function baked_artifacts(file::AbstractString)::Vector{String}
    # a Windows executable bakes `...\artifacts\<hash>` with backslashes
    needles = [Vector{UInt8}("/artifacts/"), Vector{UInt8}("\\artifacts\\")]
    tail = maximum(length, needles) + 40
    hashes = Set{String}()
    carry = UInt8[]
    open(file) do io
        while !eof(io)
            chunk = vcat(carry, read(io, 1 << 26))
            for needle in needles
                i = 1
                while (r = findnext(needle, chunk, i)) !== nothing
                    last(r) + 40 <= length(chunk) || break
                    h = String(chunk[(last(r)+1):(last(r)+40)])
                    occursin(r"^[0-9a-f]{40}$", h) && push!(hashes, h)
                    i = last(r) + 1
                end
            end
            carry = chunk[max(1, length(chunk)-tail+1):end]
        end
    end
    return sort!(collect(hashes))
end

"The script of `jll_libraries`: one tab-separated line per library of a non-stdlib JLL."
const JLL_LIBRARIES_SCRIPT = raw"""
using TOML
root = dirname(Sys.BINDIR)
manifest = joinpath(dirname(Base.active_project()), "Manifest.toml")
for (name, entries) in TOML.parsefile(manifest)["deps"]
    endswith(name, "_jll") || continue
    for e in entries
        M = Base.require(Base.PkgId(Base.UUID(e["uuid"]), name))
        for n in names(M; all = true)
            s = String(n)
            endswith(s, "_path") || continue
            isdefined(M, Symbol(s[1:(end - 5)] * "_handle")) || continue
            path = getfield(M, n)
            path isa String && occursin("artifacts", path) && !startswith(path, root) &&
                println(join((name, e["uuid"], s, path), "\t"))
        end
    end
end
"""

"""
    jll_libraries(project) -> Vector{NTuple{4,String}}

The libraries of the JLL packages of `project` that live in a depot artifact (not in
the Julia installation, not a system library): `(jll, uuid, preference, path)`. A
JLL bakes the absolute path of its library into a compiled executable, so the build
points each one at its bare file name with a preference (`write_jll_preferences`)
and the bundle ships the file beside the other runtime libraries.

# Returns
The tuples, sorted.

# Exceptions
`ErrorException` when the Julia subprocess fails.
"""
function jll_libraries(project::AbstractString)::Vector{NTuple{4,String}}
    out = read(
        `$(find_julia()) --startup-file=no --project=$project -e $JLL_LIBRARIES_SCRIPT`,
        String,
    )
    rows = [Tuple(split(l, '\t')) for l in split(out, '\n'; keepempty = false)]
    return sort!([NTuple{4,String}(r) for r in rows if length(r) == 4])
end

"""
    jll_search_env(dir, libs) -> Pair{String,String}

Copies the JLL libraries of `libs` into `dir` under their bare names and returns the
environment variable (`LD_LIBRARY_PATH`, `DYLD_FALLBACK_LIBRARY_PATH` or `PATH`) that
lets the loader find them there. The preferences of `write_jll_preferences` make every
JLL open its library by bare name, also while the packages precompile and while the
workload runs inside the build, so the build process needs those names to resolve (the
finished executable finds them beside itself).
"""
function jll_search_env(dir, libs)
    mkpath(dir)
    for (_, _, _, path) in libs
        cp(path, joinpath(dir, basename(path)); force = true, follow_symlinks = true)
    end
    var = Platform.library_path_variable()
    old = get(ENV, var, "")
    return var => isempty(old) ? dir : dir * Platform.PATH_SEP * old
end

"""
    write_jll_preferences(dir, libs) -> String

Writes an environment `dir` that sets the preference `<product>_path` of each JLL of
`libs` to the file name of its library. It is stacked on the load path of the build
(`JULIA_LOAD_PATH`, the returned value), so the checkout is not touched. A preference
counts only for packages the environment lists, hence the `[extras]`.
"""
function write_jll_preferences(dir, libs)
    mkpath(dir)
    extras = join(
        ["$j = \"$u\"" for (j, u) in unique(l -> l[1], libs) .|> l -> (l[1], l[2])],
        "\n",
    )
    write(joinpath(dir, "Project.toml"), "[extras]\n$extras\n")
    prefs = String[]
    for j in unique(first.(libs))
        push!(prefs, "[$j]")
        for (jj, _, key, path) in libs
            jj == j && push!(prefs, "$key = \"$(basename(path))\"")
        end
    end
    write(joinpath(dir, "LocalPreferences.toml"), join(prefs, "\n") * "\n")
    return "@" * Platform.PATH_SEP * dir * Platform.PATH_SEP *
           "@stdlib"
end

"""
    install_jll_libraries(exe_path, libs, dest)

Puts the libraries of `libs` into `dest/julia/julia` (where libjulia-internal looks for
what Julia opens by name; `dest` itself on Windows, see [`runtime_layout`](@ref)) and, for
every artifact hash baked into the executable, a folder
`dest/share/julia/artifacts/<hash>` with a marker file: every JLL still asks for its
artifact folder at startup (a juliac executable searches `<its folder>/share/julia` as a
depot), and only that the folder exists matters, because the libraries are opened by name.

# Returns
The hashes.

# Exceptions
`SystemError` when a file cannot be copied.
"""
function install_jll_libraries(exe_path, libs, dest)
    nested = mkpath(runtime_layout(dest).private)
    for (_, _, _, path) in libs
        cp(path, joinpath(nested, basename(path)); follow_symlinks = true, force = true)
    end
    hashes = baked_artifacts(exe_path)
    for h in hashes
        dir = mkpath(joinpath(dest, "share", "julia", "artifacts", h))
        write(joinpath(dir, "README"), "the library of this artifact is in julia/julia\n")
    end
    return hashes
end

"""
The RUNPATH of the exe on Linux: the folder of libjulia and its nested `julia/` folder
(`libjulia-internal` is needed by the exe itself, and sits in the nested one).
"""
const RUNTIME_RPATH = "\$ORIGIN/julia/julia:\$ORIGIN/julia"

"""
Points the exe's RUNPATH at the runtime folders: on Linux with `patchelf` of the build's
venv; on macOS the exe made by `juliac --relative-rpath` names `@loader_path/julia` and
`@loader_path` only, and `libjulia-internal` sits one folder deeper (`julia/julia`), so
that one is added with `install_name_tool` (untested; the signature it invalidates is the
reason for the ad-hoc `codesign` the first macOS build may need, see `dev/README.md`).
Windows has no RUNPATH ([`runtime_layout`](@ref)).
"""
function set_runtime_rpath(work, exe_path)
    if Platform.ismacos()
        rpath = "@loader_path/julia/julia"
        # juliac's rpath to the exe's own folder holds no library of the bundle. The header
        # has no room for it and the longer names of `relink_macos` both.
        need(
            rc(
                `install_name_tool -delete_rpath @loader_path/ -add_rpath $rpath
                $exe_path`,
            ),
            "install_name_tool failed",
        )
        return
    end
    Platform.islinux() || return
    patchelf = joinpath(work, "pyvenv", "bin", "patchelf")
    need(isfile(patchelf), "patchelf not found: $patchelf (stage pytools installs it)")
    need(rc(`$patchelf --set-rpath $RUNTIME_RPATH $exe_path`), "patchelf failed")
end

"""
Libraries of the Julia installation that the app never loads: its own test libraries
(`libccalltest`, `libccalllazy*`, `libllvmcalltest`), debug files and the linker script
`libgcc_s.so` (a text file for linking; the loader asks for `libgcc_s.so.1`), and the
default system image `sys.so` (traced with `LD_DEBUG=files`: a juliac executable never
loads it, it carries its own compiled code).
"""
const RUNTIME_SKIP = Regex(
    "^(libccalltest|libccalllazy|libllvmcalltest)|\\.debug\$|^libgcc_s\\.so\$|" *
    "^sys\\.(so|dylib|dll)\$|" *
    "^(libgit2|libuv|libdSFMT|libgmpxx)\\.(so|dylib|dll)",
)

"""
Files of the frozen Python tools that propka and pdb2pqr never load, as paths relative
to `lib/pytools`: `numpy/random` is imported lazily and neither tool imports it
(checked on 1CRN with the propka titration, the result is byte-identical without it).
Neither imports `numpy/fft` (propka, and pdb2pqr with `--with-ph`, CHARMM/PARSE/AMBER
ran without it). The numpy BLAS (`libscipy_openblas64_*`) is NOT here:
`numpy/_core/_multiarray_umath.so` needs it, and pdb2pqr fails to import numpy without
it (checked). `numpy/_core/_*_tests` are numpy's own test modules (0.3 MiB, only
`numpy.testing` imports them; both tools ran without). OpenMM's data folder holds
force fields and lipid templates that BAYSOL never loads (`ox2cif` asks for
`amber14/DNA.OL15.xml`, `amber14/RNA.OL3.xml` and `implicit/obc2.xml` only): the
CHARMM and AMOEBA files and the seven lipid `.pdb` templates of `Modeller.addMembrane`
(about 50 MiB before compression). The older protein force fields (`amber03`, `amber10`,
`amber96`, `amber99*`, `amberfb15`, `amber19*`, `amber14-all`) and the GLYCAM, lipid and
protein files of `amber14` and `amber19` go too: `ForceField` reads a file only by name.
The Windows import libraries (`OpenMM.libs/lib/*.lib`) are for linking, not for running.
The hydrogen, residue, water and implicit-solvent files and the C++ headers stay.
"""
const PYTOOLS_SKIP = Regex(
    "^(numpy/((random|fft)/[^/]+|_core/_[a-z]+_tests)\\.(so|dylib|pyd)" *
    "|openmm/app/data/(charmm36(_2024)?|charmm_polar_\\d+|i?amoeba\\d*(_gk)?)\\.xml" *
    "|openmm/app/data/(DLPC|DLPE|DMPC|DOPC|DPPC|POPC|POPE)\\.pdb" *
    "|openmm/app/data/(amber(03|10|96|99|fb15|19)[A-Za-z0-9_-]*|amber14-all)\\.xml" *
    "|openmm/app/data/amber(14|19)/(GLYCAM_06j-1|lipid\\d+|protein\\.[A-Za-z0-9]+)\\.xml" *
    "|OpenMM\\.libs/lib/[^/]+\\.lib)\$",
)

"""
    prune_pytools(dir) -> Int

Removes the files of `dir` (the copy of the frozen tools in the bundle) that match
`PYTOOLS_SKIP`.

# Returns
The bytes freed.

# Exceptions
None.
"""
function prune_pytools(dir::AbstractString)::Int
    freed = 0
    for (d, _, files) in walkdir(dir), f in files
        path = joinpath(d, f)
        occursin(PYTOOLS_SKIP, replace(relpath(path, dir), '\\' => '/')) || continue
        freed += filesize(path)
        rm(path)
    end
    return freed
end

"""
    runtime_files(dir) -> Vector{Pair{String,String}}

The libraries of `dir` to ship, as `name => path`: ONE real file per library, no symlinks
(a zip does not carry them reliably: some extractors write the link's target as the text
of a file, and Windows has none). The libraries are chains of names (`libjulia.so`,
`libjulia.so.1.12`, `libjulia.so.1.12.7`); the shipped name is the shortest versioned one,
which is the SONAME the loader asks for (`libjulia.so.1.12`). The bare `libX.so` links are
for linking only and are left out, and so are the files of `RUNTIME_SKIP`.

# Returns
The pairs, sorted by name.

# Exceptions
None.
"""
function runtime_files(dir::AbstractString)::Vector{Pair{String,String}}
    groups = Dict{String,Vector{String}}()      # real file => the names that lead to it
    for n in sort(readdir(dir))
        path = joinpath(dir, n)
        occursin(r"\.(so|dylib|dll)", n) && isfile(path) || continue
        occursin(RUNTIME_SKIP, n) && continue
        bare = islink(path) && occursin(r"\.(so|dylib|dll)$", n)
        bare || push!(get!(groups, realpath(path), String[]), n)
    end
    out = Pair{String,String}[]
    for names in values(groups)
        keep = sort(names; by = n -> (length(n), n))[1]
        push!(out, keep => joinpath(dir, keep))
    end
    return sort!(out; by = first)
end

"""
The short git revision of the repository, with `-dirty` when tracked files have
uncommitted changes (what `_logRevision` of the package reports for a checkout).
"""
function build_revision()
    rev = strip(git_output("rev-parse", "--short", "HEAD"))
    dirty = !isempty(strip(git_output("status", "--porcelain", "--untracked-files=no")))
    return dirty ? rev * "-dirty" : rev
end

"""
    build_log_folder() -> String

The folder of `dev/build-logs/` that holds the logs of this release: `v<version>-<release
name>` of the root `Project.toml` (`v0.6.1-manegre`), one per release, whatever the system
and architecture of the build.
"""
function build_log_folder()
    toml = read(joinpath(Common.root(), "Project.toml"), String)
    field(k) = match(Regex("^$k\\s*=\\s*\"([^\"]*)\"", "m"), toml)[1]
    return "v" * field("version") * "-" * field("release_name")
end

"""
The copyright and license line of the root `Project.toml`:
`© <release_year> <copyright> · <license>`.
"""
function notice_line()::String
    toml = read(joinpath(Common.root(), "Project.toml"), String)
    field(key) = match(Regex("^$key\\s*=\\s*\"([^\"]*)\"", "m"), toml)[1]
    license = license_label(project_license())
    return "© $(field("release_year")) $(field("copyright")) · $license"
end

"The version line of the root `Project.toml`: `v<version> <release_name>`."
function version_line()
    toml = read(joinpath(Common.root(), "Project.toml"), String)
    field(k) = match(Regex("^$k\\s*=\\s*\"([^\"]*)\"", "m"), toml)[1]
    return "v" * field("version") * " " * field("release_name")
end
