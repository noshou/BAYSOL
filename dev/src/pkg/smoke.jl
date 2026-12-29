# SPDX-License-Identifier: GPL-3.0-or-later

# The archive and the smoke runs: the bundle, the shipped archive and the smoke fits.

"""
    make_archive(work, archive; os = this_os(), run = rc,
        makensis = ensure_makensis, smoke = nsis_smoke, squash_tools = find_squash_tools)

Packs `<work>/bundle/baysol` into `archive`, the folder `baysol` at its top. Linux: a
self-extracting `.run` (an `sh` header, [`LINUX_RUN_HEADER`](@ref), then a tar archive of
a SquashFS image, `squashfuse` and the launcher, see [`stage_squash_payload`](@ref) and
[`LINUX_SQUASH_LAUNCHER`](@ref)). Windows: an NSIS installer `.exe`
([`nsis_script`](@ref); the installer compresses the installed files with `compact.exe`)
compiled by the `makensis` that `makensis(os)` finds or downloads, see
[`ensure_makensis`](@ref)): it
deletes itself after a successful install, `--keep` leaves it; `smoke(archive, folder)`
runs copies of it, see [`nsis_smoke`](@ref). macOS: an LZMA-compressed disk image
written by `hdiutil` ([`dmg_create_command`](@ref)); the image shrinks the download
only, the user copies the folder out and it is an ordinary folder.

# Returns
`nothing`.

# Exceptions
`ToolError` when a tool is missing (no `makensis` on Windows), fails, fails its smoke
test or writes no file.
"""
function make_archive(
    work,
    archive;
    os::Symbol = this_os(),
    run = rc,
    makensis = ensure_makensis,
    smoke = nsis_smoke,
    squash_tools = find_squash_tools,
)
    bundle = joinpath(work, "bundle")
    need(isdir(bundle), "no folder $bundle (run the stage bundle first)")
    if os === :macos
        ARCHIVER[] = "hdiutil (ULMO)"
        installer = joinpath(bundle, MACOS_INSTALLER_NAME)
        write(installer, MACOS_INSTALLER)
        chmod(installer, 0o755)
        made = run(dmg_create_command(archive, bundle))
        free = made ? nothing : free_disk_mib(work)
        need(
            made,
            "hdiutil did not write the image (free disk now: " *
            (free === nothing ? "unknown" : "$free MiB") * ")",
        )
    elseif os === :windows
        compiler = makensis(os)
        need(
            compiler !== nothing,
            "no makensis (winget install NSIS.NSIS, or set BAYSOL_MAKENSIS to the " *
            "makensis.exe of a portable NSIS)",
        )
        ARCHIVER[] = "NSIS (solid LZMA) $compiler"
        folder = joinpath(bundle, "baysol")
        version = something(match(r"^baysol-(.+)-windows-", basename(archive)), [""])[1]
        script = joinpath(work, "installer.nsi")
        rm(archive; force = true)
        write(script, nsis_script(abspath(folder), abspath(archive); version))
        need(
            run(nsis_create_command(compiler, script)),
            "makensis did not write the installer",
        )
        need(isfile(archive), "the installer was not written")
        ok, why = smoke(archive, folder)
        need(ok, "the installer fails its test: $why")
    else
        ARCHIVER[] = "SquashFS (zstd) and squashfuse in a self-extracting .run"
        payload = archive * ".payload"
        stage = joinpath(work, "squash-payload")
        rm(stage; recursive = true, force = true)
        try
            stage_squash_payload(bundle, stage; run, tools = squash_tools())
            need(
                run(`tar -cf $payload --use-compress-program="gzip -1" -C $stage baysol`),
                "tar did not write the archive",
            )
            need(isfile(payload), "tar wrote no archive")
            write_run(archive, payload)
        finally
            rm(payload; force = true)
            rm(stage; recursive = true, force = true)
        end
    end
    need(isfile(archive), "the archive was not written")
    return
end

"""
    smoke_run(cmd; timeout = 60) -> (ok, output, code)

Runs `cmd` and waits at most `timeout` seconds; it is killed after that.

# Returns
`ok` is true when it exited with status 0 in time; `output` is its stdout and stderr (a
timeout adds a line saying so); `code` is the exit status, `128 + signal` for a process a
signal ended (a trap is 133), and `-1` for one that did not start or timed out.

# Exceptions
None: a program that cannot start is `ok = false` with the error as `output`.
"""
function smoke_run(cmd::Cmd; timeout::Real = 60)
    file = tempname()
    try
        proc = try
            spawn_active(ignorestatus(cmd); io = file)
        catch e
            return (false, "cannot start: " * sprint(showerror, e), -1)
        end
        t0 = time()
        while process_running(proc) && time() - t0 < timeout
            sleep(0.05)
        end
        timed_out = process_running(proc)
        timed_out && kill(proc)
        wait(proc)
        text = read(file, String)
        timed_out && return (false, text * "\nno answer within $timeout s", -1)
        code = proc.termsignal != 0 ? 128 + proc.termsignal : proc.exitcode
        return (success(proc), text, code)
    finally
        rm(file; force = true)
    end
end

"""
    fresh_user(cmd, home) -> Cmd

`cmd` as a user who never built BAYSOL runs it: no `JULIA_DEPOT_PATH` and `home` (an empty
folder) as the home folder, so Julia finds no depot with artifacts. A bundle that needs
a depot of the build machine (an artifact folder it asks for at startup) fails here, not
only on the machine of a user.
"""
fresh_user(cmd::Cmd, home::AbstractString) =
    addenv(cmd, "JULIA_DEPOT_PATH" => nothing, "HOME" => home, "USERPROFILE" => home)

"""
    smoke_test(bundle; timeout = 60) -> Bool

Starts the built `baysol` of the bundle folder with `version` (the lightest entry that
proves the executable, its runtime libraries and its launcher code load) and checks that
it answers a `v<version>` line. Then `show l` must print the license files of the package
(its `NOTICE.txt` first).

# Returns
True when it did.

# Exceptions
A `ToolError` naming the program and what it printed when it cannot start, fails or does
not answer in time.
"""
function smoke_test(bundle::AbstractString; timeout::Real = 60)::Bool
    program = Platform.program(bundle)
    need(isfile(program), "the built program is missing: $program")
    ok, text = mktempdir() do home
        smoke_run(fresh_user(`$program version`, home); timeout)
    end
    need(
        ok && occursin(r"v\d", text),
        "the built baysol does not start (`$program version`): $(strip(text))",
    )
    println(text)
    shown, licenses = mktempdir() do home
        smoke_run(fresh_user(`$program show l`, home); timeout)
    end
    need(
        shown && occursin("======== NOTICE.txt ========", licenses),
        "the built baysol shows no licenses (`$program show l`): " *
        first(strip(licenses), 300),
    )
    return true
end

"""
    tui_help_ok(text) -> Bool

Whether `text` is what `baysol-tui --help` prints: the `BAYSOL v<version>` title line and
the `Usage:` heading (`tui/src/core/cli-help.ts`), then the line `fuzzy matcher: ready` of
`tui/src/main.tsx`: the packed program loaded the WebAssembly of the fuzzy matcher.
"""
tui_help_ok(text::AbstractString)::Bool =
    occursin(r"BAYSOL v\d", text) && occursin("Usage:", text) &&
    occursin("fuzzy matcher: ready", text)

"""
    smoke_tui(bundle; timeout = 60, run = smoke_run) -> Bool

Starts the built `baysol-tui` of the bundle folder with `--help`, which prints without a
terminal: it proves the Node single executable (its injected blob, a stripped file) starts,
which `baysol version` does not.

# Returns
True when it printed the help text.

# Exceptions
A `ToolError` naming the program and what it printed when it is missing, cannot start,
fails or prints something else.
"""
function smoke_tui(bundle::AbstractString; timeout::Real = 60, run = smoke_run)::Bool
    program = joinpath(bundle, exe("baysol-tui"))
    need(isfile(program), "the built interface is missing: $program")
    ok, text = run(`$program --help`; timeout)
    need(
        ok && tui_help_ok(text),
        "the built baysol-tui does not start (`$program --help`): $(strip(text))",
    )
    return true
end

# --- the shipped archive: unpacked and started like a user does it

"""
    unpack_shipped(archive, work; os = this_os(), run = rc) -> String

Unpacks the finished `archive` into a fresh `<work>/shipped` and returns the folder `baysol`
in it: on Linux the `.run` file is copied into `<work>/shipped-run` and started with `sh`
(it must exit 0, remove its copy and write `baysol`; a second copy with `--keep` must stay),
7-Zip on Windows (it opens the self-extracting `.exe` without
running it). On macOS the disk image is mounted read-only at `<work>/shipped-mount`, the
folder `baysol` is copied out with `ditto` (what a user does by dragging it) and the image
is unmounted again (forced when it must be), also after a failure. The files of the result
are new files, as the user's are; a check of the bundle folder in place is not the same (on
Windows the system refused to start files that Julia had just written into the bundle, with
"Access is denied", while the same bytes in an unpacked copy ran).

# Returns
The path of the unpacked `baysol` folder.

# Exceptions
`ToolError` when the unpacking fails or the archive holds no program.
"""
function unpack_shipped(
    archive::AbstractString,
    work::AbstractString;
    os::Symbol = this_os(),
    run = rc,
)::String
    dir = joinpath(work, "shipped")
    rm(dir; recursive = true, force = true)
    mkpath(dir)
    out = joinpath(dir, "baysol")
    if os === :macos
        mount = joinpath(work, "shipped-mount")
        rm(mount; recursive = true, force = true)
        mkpath(mount)
        need(run(dmg_attach_command(archive, mount)), "mounting the disk image failed")
        try
            need(
                run(`ditto $(joinpath(mount, "baysol")) $out`),
                "copying the folder out of the disk image failed",
            )
        finally
            run(dmg_detach_command(mount)) || run(dmg_detach_command(mount; force = true))
            rm(mount; recursive = true, force = true)
        end
    elseif os === :windows
        # the installer itself, silently, keeping the shipped file
        need(
            run(nsis_run_command(archive, dir; keep = true)),
            "the installer failed",
        )
    else
        scratch = joinpath(work, "shipped-run")
        rm(scratch; recursive = true, force = true)
        mkpath(scratch)
        copy = joinpath(scratch, basename(archive))
        cp(archive, copy)
        # the guard variable: the build must never open a terminal window
        # (`env`, not addenv: `rc` runs only the words of the command)
        need(
            run(`env BAYSOL_IN_TERMINAL=1 sh $copy --no-setup $dir`),
            "unpacking the .run file failed",
        )
        need(!ispath(copy), "the .run file did not remove itself after unpacking")
        kept = joinpath(scratch, "keep-" * basename(archive))
        cp(archive, kept)
        keep_dest = joinpath(scratch, "keep-dest")
        need(
            run(`env BAYSOL_IN_TERMINAL=1 sh $kept --keep --no-setup $keep_dest`),
            "unpacking the .run file with --keep failed",
        )
        need(isfile(kept), "the .run file did not stay with --keep")
        rm(scratch; recursive = true, force = true)
        # the program is the mounted image (read-only, as for a user: it must run
        # without writing into its own folder); the launcher is smoked on its own
        mount = joinpath(work, "shipped-mount")
        # a build that was killed leaves its image mounted here: it cannot be removed
        ispath(mount) && ismount(mount) && release_shipped(mount; os, run)
        rm(mount; recursive = true, force = true)
        fuse, image = squash_mounter(out), joinpath(out, "baysol.sqsh")
        need(isfile(fuse) && isfile(image), "the archive has no baysol program")
        mkpath(mount)
        # the FUSE daemon must outlive this step: `rc` starts it in the cgroup of the
        # step, which is stopped when the step ends, and the mount was gone for the
        # smoke steps (`release_shipped` unmounts it at the end)
        mounter = run === rc ? unaccounted : run
        need(
            mounter(`$fuse -o ro $image $mount`),
            "mounting the SquashFS image failed (FUSE is needed)",
        )
        out = mount
    end
    # no program: nothing is returned for the caller to release, so unmount here
    isfile(Platform.program(out, os)) || release_shipped(out; os, run)
    need(isfile(Platform.program(out, os)), "the archive has no baysol program")
    return out
end

"""
    release_shipped(shipped; os = this_os(), run = rc)

Unmounts the SquashFS image `unpack_shipped` mounted on Linux and removes the mount folder
(nothing on macOS and Windows, where `shipped` is an ordinary folder).
"""
function release_shipped(shipped::AbstractString; os::Symbol = this_os(), run = rc)
    os === :linux || return nothing
    for tool in ("fusermount3", "fusermount"), flags in (["-u"], ["-u", "-z"])
        Platform.which(tool) === nothing && continue
        run(`$tool $flags -- $shipped`) && break
    end
    rm(shipped; recursive = true, force = true)
    return nothing
end

"""
    smoke_launcher(dir, work; run = smoke_run) -> Bool

Tests the launcher of the `squashfs` `.run` as a user runs it: `dir/baysol/baysol version`
prints the version and leaves no mount behind, a stale mount folder of a process that is
gone is removed on the next start, and the folder of the program holds no new file after a
run. `dir` is the folder the `.run` unpacked into (`<work>/shipped`).
"""
function smoke_launcher(dir::AbstractString, work::AbstractString; run = smoke_run)::Bool
    launcher = joinpath(dir, "baysol", "baysol")
    runtime = mkpath(joinpath(work, "launcher-runtime"))
    root =
        joinpath(runtime, "baysol-$(Sys.isunix() ? read(`id -u`, String) |> strip : "0")")
    stale = joinpath(root, "m.99999999")
    mkpath(stale)
    before = sort(readdir(joinpath(dir, "baysol")))
    cmd = addenv(`$launcher version`, "XDG_RUNTIME_DIR" => runtime)
    ok, out, code = run(cmd; timeout = 120)
    ok || (
        note("  launcher: baysol version failed ($code): $out"; terminal = true);
        return false
    )
    left = filter(startswith("m."), readdir(root))
    isempty(left) || (
        note("  launcher: mounts left behind: $(join(left, ", "))"; terminal = true);
        return false
    )
    sort(readdir(joinpath(dir, "baysol"))) == before ||
        (
            note("  launcher: the program folder changed during the run"; terminal = true);
            return false
        )
    note("  launcher: ok ($(strip(out)))")
    rm(runtime; recursive = true, force = true)
    return true
end

# --- smoke fits: real runs of the finished bundle

"The settings every fast smoke case starts from: 100 warm-up draws, 300 in all, no retries."
const SMOKE_FAST = ["--n-adapt", "100", "--n-samples", "300", "--ladder", "off"]

"""
The fits the smoke test runs from the finished bundle (`smoke_fits`): `(name, id, buffer,
flags)`. `id` is the `WORKLOAD` project the case starts from, `buffer` is `nothing` (its
own buffer), `("recipe", NAME)` (a recipe of `test/fixtures/buffer/recipes.json`, the
templates of the interface's buffer screen) or `("custom",)` (the custom solutes of
[`smoke_custom_rows`](@ref)); `flags` go to `baysol run`. They are small (few draws) and
aim at code the traced fits may not reach, since the IR of the compiled code is stripped
and a specialization that is missing from the image can then fail instead of compiling.
"""
const SMOKE_CASES = [
    (name = "protein", id = "SASDMJ9", buffer = nothing,
        flags = SMOKE_FAST),
    (name = "dna", id = "SASDAN8", buffer = nothing,
        flags = SMOKE_FAST),
    (name = "protein-dna", id = "SASDAH5", buffer = nothing,
        flags = SMOKE_FAST),
    (name = "recipe-sec", id = "SASDMJ9", buffer = ("recipe", "SEC buffer"),
        flags = SMOKE_FAST),
    (name = "recipe-everything", id = "SASDMJ9", buffer = ("recipe", "Everything"),
        flags = SMOKE_FAST),
    (name = "recipe-customs", id = "SASDAN8", buffer = ("recipe", "Customs"),
        flags = SMOKE_FAST),
    (name = "custom-solutes", id = "SASDAH5", buffer = ("custom",),
        flags = SMOKE_FAST),
    (name = "sigma-1", id = "SASDMJ9", buffer = nothing,
        flags = vcat(SMOKE_FAST, ["--sigma", "1"])),
    (name = "sigma-3-seed-fresh", id = "SASDMJ9", buffer = nothing,
        flags = vcat(SMOKE_FAST, ["--sigma", "3", "--rngSeed", "null"])),
    (name = "chains-thickness", id = "SASDAN8", buffer = nothing,
        flags = vcat(SMOKE_FAST, ["--nChains", "2", "--thickness", "3.2"])),
    (name = "retry-ladder", id = "SASDMJ9", buffer = nothing,
        flags = ["--n-adapt", "30", "--n-samples", "60"]),
    (name = "plots-tex-sizes", id = "SASDMJ9", buffer = nothing,
        flags = vcat(SMOKE_FAST, ["--tex", "true"])),
]

"What in the output of a run means the code failed (not a fit that missed its gates)."
const SMOKE_CRASH = Regex(
    "MethodError|UndefVarError|LoadError|BoundsError|StackOverflow|world age|" *
    "no method matching|could not compile|Internal error|unsupported dynamic|TypeError|" *
    "MissingCodeError|fatal: error thrown|no exception handler",
)

"""
    smoke_custom_rows() -> Vector{Dict{String,Any}}

The solute rows of the `custom` smoke case: a custom non-biological solute with and
without a volume uncertainty and a custom polymer of one and of two units, as the buffer
file of a project holds them (`kind` `custom-nonbio` and `custom-polymer`).

# Returns
The rows, ready to be the `solutes` of a `buffer.json`.

# Exceptions
None.
"""
function smoke_custom_rows()::Vector{Dict{String,Any}}
    unit(label, formula, z, slope) = Dict{String,Any}(
        "label" => label, "formula" => formula, "z" => z, "slope" => slope,
        "sigma" => nothing)
    return [
        Dict{String,Any}("kind" => "custom-nonbio", "name" => "NACET",
            "custom" => "N-acetylcysteine ethyl ester", "z" => 102, "pmv" => 118.4,
            "sigmaPmv" => 4, "mM" => 5, "sigmaMm" => 0.1),
        Dict{String,Any}("kind" => "custom-nonbio", "name" => "ammonium nitrate",
            "custom" => "ammonium nitrate", "z" => 32, "pmv" => 46.7,
            "sigmaPmv" => nothing, "mM" => 10, "sigmaMm" => 0.2),
        Dict{String,Any}("kind" => "custom-polymer", "name" => "one-unit chain",
            "custom" => "chain-1", "units" => [unit("A", "C2H4O", 24, 36.73)],
            "zEnds" => 10, "pmvEnds" => 19.24, "sigmaEnds" => nothing,
            "counts" => [22], "mM" => 0.01, "sigmaMm" => 0.0001),
        Dict{String,Any}("kind" => "custom-polymer", "name" => "two-unit chain",
            "custom" => "chain-2",
            "units" => [unit("A", "C2H4O", 10, 1.0), unit("B", "C3H6O", 18, 2.0)],
            "zEnds" => 10, "pmvEnds" => 19.24, "sigmaEnds" => nothing,
            "counts" => [10, 5], "mM" => 0.01, "sigmaMm" => 0.0001),
    ]
end

"""
    smoke_buffer(project, kind, recipes) -> Nothing

Rewrites `<project>/buffer.json` for a smoke case: `kind` is `("recipe", NAME)` (the
solutes of that recipe in `recipes`, the parsed `recipes.json`) or `("custom",)`
(`smoke_custom_rows`). The pH and its uncertainty of the file stay.

# Returns
`nothing`.

# Exceptions
A `ToolError` when the recipe is not in `recipes` or the project has no buffer file.
"""
function smoke_buffer(project, kind, recipes)
    file = joinpath(project, "buffer.json")
    need(isfile(file), "smoke: $project has no buffer.json")
    buffer = Dict{String,Any}(
        string(k) => v for (k, v) in JSON3.read(read(file, String))
    )
    if kind[1] == "recipe"
        hit = filter(r -> r.name == kind[2], collect(recipes.recipes))
        need(length(hit) == 1, "smoke: no recipe named $(kind[2])")
        buffer["solutes"] = JSON3.read(JSON3.write(only(hit).solutes), Vector{Any})
    else
        buffer["solutes"] = smoke_custom_rows()
    end
    write(file, JSON3.write(buffer))
    return nothing
end

"""
    smoke_fits(bundle, work; timeout = 3600) -> Bool

Runs every case of [`SMOKE_CASES`](@ref) with the built `baysol` of `bundle` (`baysol run
PROJECT --temperature 20 --run-dir ...` on a copy of the project, under `<work>/smoke`)
and checks that none of them shows a crash signature ([`SMOKE_CRASH`](@ref)) and that each
wrote a workbook. A fit that misses its gates is not a failure here; the code failing is.
The stripped image has no IR to compile from, so this is the check that it still works.

# Returns
True when all cases passed.

# Exceptions
A `ToolError` listing the failed cases (after all of them ran) with the end of their output.
"""
function smoke_fits(bundle::AbstractString, work::AbstractString; timeout::Real = 3600)
    program = Platform.program(bundle)
    need(isfile(program), "the built program is missing: $program")
    projects = workload_folder(work, nothing)
    recipes = JSON3.read(
        read(joinpath(Common.root(), "test", "fixtures", "buffer", "recipes.json"), String),
    )
    dir = mkpath(joinpath(work, "smoke"))
    failed = String[]
    for c in SMOKE_CASES
        project = joinpath(dir, c.name)
        rm(project; recursive = true, force = true)
        cp(joinpath(projects, c.id), project)
        unpack_references(project)
        c.buffer === nothing || smoke_buffer(project, c.buffer, recipes)
        runs = mkpath(joinpath(project, "smoke-run"))    # the run folder must exist
        t0 = time()
        _, text, code = smoke_run(
            `$program run $project --temperature 20 --run-dir $runs $(c.flags)`; timeout,
        )
        wrote =
            isdir(runs) && any(
                endswith(".xlsx"), (f for (_, _, fs) in walkdir(runs) for f in fs))
        crash = match(SMOKE_CRASH, text)
        # a fit that misses its gates exits with 1 or 2; a signal or a timeout is a crash
        died = code < 0 || code >= 128
        good = wrote && crash === nothing && !died
        secs = round(time() - t0; digits = 1)
        note("  smoke $(c.name): $(good ? "ok" : "FAILED") ($secs s)")
        good || push!(failed,
            "$(c.name): $(crash === nothing ? "no workbook written" : crash.match) " *
            "(exit $code)\n" *
            join(last(split(text, '\n'), 12), '\n'))
    end
    need(isempty(failed), "smoke fits failed:\n" * join(failed, "\n---\n"))
    return true
end
