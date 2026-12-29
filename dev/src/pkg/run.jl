# SPDX-License-Identifier: GPL-3.0-or-later

# The entry point `run`: the argument parsing and the stage sequence of a build.

next_stage_seq() = (STAGE_SEQ[] += 1)

"The report line of a build that defers its clean room (`--defer-cleanroom`)."
const CLEANROOM_DEFERRED =
    "clean room: deferred " *
    "(run bysl cleanroom --installer FILE on a fresh system)"

"The tool's main program for the argument list `argv`; returns the exit status."
function run(argv::Vector{String}; cleanroom = default_cleanroom)::Int
    if any(a -> a in ("--help", "-h"), argv)
        usage(USAGE)
        return 0
    end
    isempty(argv) || argv[1] != "log" || return log_command(argv[2:end])
    isempty(argv) || argv[1] != "size" || return size_command(argv[2:end])
    isempty(argv) || argv[1] != "memcheck" || return memcheck_command(argv[2:end])
    a = split_args(WHO, ["--out", "--work", "--workload", "--stage"],
        ["--dry-run", "--keep-work", "--resume", "--defer-cleanroom"], argv)
    isempty(a.specs) || fail(WHO, "unexpected argument $(first(a.specs))")
    opts = Dict(a.opts)
    outdir = abspath(get(opts, "--out", pwd()))
    archive = joinpath(outdir, this_archive())
    work = abspath(
        get(opts, "--work", joinpath(Platform.cache_dir(), "baysol-pkg-work")),
    )
    only = get(opts, "--stage", nothing)
    only === nothing || only in STAGES || fail(WHO, "unknown stage $only")
    SIZE_REPORT[] = nothing    # never the sizes of an earlier build in this process
    resume = "--resume" in a.flags || only !== nothing
    juliac = only === nothing ? !(resume && done(work, "julia")) : only == "julia"
    defer = "--defer-cleanroom" in a.flags
    cs = preflight(archive; resume, cleanroom = only === nothing && !defer, juliac)
    for (ok, what, detail) in cs
        println(ok ? "ok  " : "FAIL", " ", rpad(what, 48), detail)
    end
    println("stages: ", join(STAGES, " > "), "   archive: ", archive, "   work: ", work)
    "--dry-run" in a.flags && return all(first, cs) ? 0 : 1
    all(first, cs) || return 1
    # the report and the archive go there; `--out` may not exist yet
    mkpath(dirname(archive))
    if !resume && ispath(work)
        looks_like_work(work) ||
            fail(WHO, "$work exists and is not this tool's folder (remove it yourself)")
        rm_tree(work)  # cold: nothing of an earlier build
    end
    mkpath(work)
    resume || remove_built(download_store(work))  # cold: nothing compiled is reused
    workload = get(opts, "--workload", nothing)
    REAL_OUT[] = stdout
    empty!(REPORT)
    empty!(STEP_LOGS)
    reset_machine_state()   # pkg/machine/ (the state of this process)
    HANDED_OVER[] = ""
    rm(joinpath(dirname(archive), HANDOVER_FILE); force = true)
    # pkg/machine/monitor.jl: opened once; the build goes on when it answers
    open_build_monitor()
    LOG_DIR[] = mkpath(joinpath(work, "logs"))
    HISTORY[] = joinpath(work, "history.tsv")
    load_history()   # nothing on a cold build (the folder was emptied above)
    report = joinpath(dirname(archive), "baysol-pkg-report.txt")
    t_all = time()
    failed = false
    clean = Ref(0)   # the status of the clean-room step (0 when it passed or did not run)
    cold = cold_env(work)
    for (k, v) in cold
        k == "JULIAUP_DEPOT_PATH" || mkpath(v)
    end
    # the depot's downloads go to the store, its compiled caches do not
    link_downloads(work)
    # every child program (and this process's own `withenv` users) sees the cold caches
    withenv(cold...) do
        try
            # the Python tools need no Julia package
            only == "pytools" || ensure_depot(work, find_julia())
        catch e
            e isa ToolError || rethrow()
            note("depot: $(e.message)"; terminal = true)
            failed = true
        end
        # the squashfuse programs: built beside the build by the job of `pytools`
        # (`bysl ci-run --tools`), else here before the first stage after `tui`
        squash() =
            archive_os() != "linux" ||
            step("squashfuse", () -> ensure_squashfuse(work); top = true)
        failed || only != "pytools" || squash() || (failed = true)
        for s in STAGES
            failed && break
            only !== nothing && s != only && continue
            if done(work, s) && only === nothing && resume
                note(rpad(s, 10) * " skipped (done before)"; terminal = true)
                continue
            end
            # pkg/handover.jl: a CI job near its time limit stops here
            time_for(s) || break
            ok = step("stage $s",
                () -> if s == "pytools"
                    stage_pytools(work)
                elseif s == "tui"
                    stage_tui(work)
                elseif s == "trace"
                    # the time of each unit goes to the job
                    # log (the units are balanced by it)
                    STEP_TERMINAL[] = true
                    try
                        stage_trace(work)
                    finally
                        STEP_TERMINAL[] = false
                    end
                elseif s == "julia"
                    stage_julia(work, workload_folder(work, workload))
                else
                    stage_bundle(work)
                    true    # a `false` would count as a failed stage
                end; top = true)
            write_report(report, archive)
            ok || (failed = true; break)
            isempty(HANDED_OVER[]) || break
        end
        # a full run needs the squashfuse programs for the archive (at once when they exist)
        failed || only !== nothing || !isempty(HANDED_OVER[]) || squash() ||
            (failed = true)
    end
    if !failed && !isempty(HANDED_OVER[])
        note("handover: stopped before $(HANDED_OVER[]); a second job continues";
            terminal = true)
        close_build_monitor()
        write_report(report, archive)
        write(joinpath(dirname(archive), HANDOVER_FILE), HANDED_OVER[] * "\n")
        return 0
    end
    if !failed && (only === nothing || only == "bundle")
        # the size of the bundle (for the build log)
        failed || size_steps(work) || (failed = true)
        failed || archive_os() != "linux" ||
            step("glibc floor",
                () -> glibc_floor_step(joinpath(work, "bundle", "baysol")); top = true) ||
            (failed = true)
        # build paths (home folder, work folder, repository) left in the bundle
        failed ||
            step("build paths",
                () -> path_scan_step(joinpath(work, "bundle", "baysol"); work); top = true,
            ) ||
            (failed = true)
    end
    # a full run always ends with the archive, also when `--resume` found every stage done;
    # it is unpacked into new files like a user does it (on macOS the disk image is mounted
    # and the folder copied out; on Linux the SquashFS image is mounted) and the program,
    # the interface, the frozen tools and real fits run from that copy (a stripped image
    # must still run every path)
    if !failed && only === nothing
        failed ||
            step("archive", () -> begin
                rm(archive; force = true)   # a resumed build writes it again
                make_archive(work, archive)
            end; top = true) ||
            (failed = true)
        shipped = Ref("")
        failed ||
            step("unpack (shipped archive)",
                () -> (shipped[] = unpack_shipped(archive, work); true); top = true) ||
            (failed = true)
        try
            failed ||
                step("smoke (baysol version)",
                    () -> begin
                        (archive_os() == "linux" || check_bundle_icons(shipped[])) &&
                            smoke_test(shipped[]) && smoke_tui(shipped[])
                    end; top = true) ||
                (failed = true)
            failed ||
                step("smoke fits", () -> smoke_fits(shipped[], work); top = true) ||
                (failed = true)
            failed ||
                step("smoke (frozen tools)", () -> smoke_pytools(shipped[]); top = true) ||
                (failed = true)
        finally
            release_shipped(shipped[])
        end
        failed || archive_os() != "linux" ||
            step("smoke (launcher)",
                () -> smoke_launcher(joinpath(work, "shipped"), work); top = true) ||
            (failed = true)
        # the last step: the shipped archive installed on a cold system (`bysl cleanroom`);
        # a skipped run fails it, and so does a run that throws (status 1). With
        # --defer-cleanroom the step is only named in the report (it does not fail)
        if defer && !failed
            note(CLEANROOM_DEFERRED; terminal = true)
        end
        failed || defer ||
            step("cleanroom",
                () -> begin
                    clean[] = 1
                    clean[] =
                        cleanroom === default_cleanroom ?
                        default_cleanroom(
                            archive;
                            workload = workload_folder(
                                work,
                                get(opts, "--workload", nothing),
                            ),
                        ) : Int(cleanroom(archive))
                    clean[] == 0
                end; top = true, pattern = r"FAIL|skipped") ||
            (failed = true)
    end
    close_build_monitor()
    note("total      $(round((time() - t_all) / 60; digits = 1)) min"; terminal = true)
    write_report(report, archive)
    println("report: ", report)
    clean[] == 0 || fail(WHO, cleanroom_message(archive, clean[]))
    failed && return 1
    if only === nothing
        # the one record kept of a build (the step logs go with the scratch folder below)
        build_log = joinpath(
            Common.root(),
            BUILD_LOG_DIR...,
            build_log_folder(),
            replace(basename(archive), r"\.(run|exe|dmg)$" => ".LOG"),
        )
        try
            write_build_log(build_log, archive)
            println("build log: ", build_log)
        catch e
            println("build log not written: ", sprint(showerror, e))
        end
        # the archive is written: a folder that cannot be removed must not fail the build
        try
            remove_caches(work)  # always: the depot and the other caches are never kept
            "--keep-work" in a.flags || remove_work(work)
        catch e
            println("cleanup incomplete (remove $work yourself): ", sprint(showerror, e))
        end
        println("archive: ", archive)
    end
    return 0
end
