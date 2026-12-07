# SPDX-License-Identifier: LGPL-3.0-or-later

# The fetched states and the installing: the plans run, --install and --yes.

# --- states

const FETCHED = Dict(
    "gcc" =>
        "fetched by juliac (MinGW-w64 artifact) and Nuitka, nothing to install; needs " *
        "the network")

"""
    state(item, os; probe = item.detect) -> (state, detail)

`:ok`, `:missing` (required and absent), `:optional` (optional and absent), `:na` (the
item is not for `os`) or `:unavailable` (it cannot work on `os`; `detail` is the reason).
`probe` replaces the detector.
"""
function state(item::Item, os::Symbol; probe = item.detect)
    haskey(item.unavailable, os) && return :unavailable, item.unavailable[os]
    isempty(item.oses) || os in item.oses || return :na, ""
    # the build programs are those of the preflight of `bysl pkg`, which knows the system
    item.name in ("uv", "curl", "gcc") &&
        !(item.name in PkgTool.preflight_programs(os)) &&
        return :na, get(FETCHED, item.name, "not needed on this system")
    ok, detail = probe()
    ok && return :ok, detail
    return (item.required ? :missing : :optional), detail
end

"""
The items whose programs the tests run: shells, awk, archivers, 7-Zip and PowerShell.
"""
const TEST_TOOLS = ["bash", "zsh", "sh", "awk", "tar", "xz", "7z", "powershell"]

"""
    missing_test_tools(os = Platform.os(); probes = Dict()) -> Vector{String}

The names of the [`TEST_TOOLS`](@ref) that apply to `os` and are absent.
"""
function missing_test_tools(os::Symbol = Platform.os(); probes = Dict())
    rows = survey(os; items = filter(i -> i.name in TEST_TOOLS, ITEMS), probes)
    # a tool in a known folder off the PATH is found by the tests and the build
    return [
        item.name for (item, st, detail) in rows
        if st == :missing && !startswith(detail, "installed at")
    ]
end

"""
    survey(os; items = ITEMS, probes = Dict()) -> Vector

The `(item, state, detail)` of every item; `probes` maps an item name to a detector that
replaces the real one.
"""
survey(os::Symbol; items = ITEMS, probes = Dict()) =
    [
        (item, state(item, os; probe = get(probes, item.name, item.detect))...) for
        item in items
    ]

const LABELS = Dict(:ok => "ok", :missing => "MISSING", :optional => "missing",
    :na => "n/a", :unavailable => "unavailable")

# The command line as typed.
command_text(cmd) = join([occursin(r"[\s|;]", a) ? "\"$a\"" : a for a in cmd], " ")

"The line for an item no package manager can install: the tool and what it is for."
function no_route_text(item::Item, os::Symbol)
    ms = managers(os)
    return "no package of $(item.name) ($(item.what)) for " *
           (
               isempty(ms) ? "a package manager of this system (none is found)" :
               join(ms, ", ")
           ) * ": install it by hand"
end

"Prints how to get a package manager when `os` has none (the bootstrap of `Platform`)."
function manager_note(io::IO, os::Symbol)
    isempty(available(os)) || return
    b = Platform.bootstrap(os)
    println(io, "\n  no package manager found: ", b.text)
    b.command === nothing && return
    println(io, "    ", command_text(b.command))
    b.admin ? println(io, "    (needs an administrator: run it yourself)") :
    println(io, "    (`bysl deps --install-manager` runs it)")
end

"""
    report(io, os, rows) -> Int

Prints the survey `rows` and, for each missing item, how to install it on `os`: the command
of the first package manager and, after `if that fails:`, those of the next ones; returns 1
if a required item is missing, else 0.
"""
function report(io::IO, os::Symbol, rows)
    println(io, "bysl deps: ", os, " ", Platform.arch())
    w = maximum(length(r[1].name) for r in rows)
    for (item, st, detail) in rows
        println(io, rpad(LABELS[st], 12), rpad(item.name, w + 2),
            item.required ? "required  " : "optional  ",
            isempty(detail) ? item.what : detail)
    end
    todo = [r for r in rows if r[2] in (:missing, :optional)]
    if !isempty(todo)
        println(io, "\nto install what is missing:")
        manager_note(io, os)
        for (item, st, detail) in todo
            plan = item.plan(os)
            println(io, "  ", item.name, ":")
            if startswith(detail, "installed at")
                println(io, "    add its folder to the PATH (a new shell may be needed)")
                continue
            end
            for (k, p) in enumerate([plan; plan.fallbacks]), c in p.commands
                println(io, "    ", k > 1 ? "if that fails: " : "", command_text(c),
                    p.admin ? "    (needs an administrator: run it yourself)" : "")
            end
            isempty(plan.route) || println(io, "    ", plan.route)
            isempty(plan.commands) && isempty(plan.route) &&
                println(io, "    ", no_route_text(item, os))
        end
    end
    return any(r -> r[2] == :missing, rows) ? 1 : 0
end

# --- installing

"""
    default_runner(cmd, dir) -> Int

Runs the argument list `cmd` in `dir` (or the current folder) with our terminal; its exit
status (0 when it succeeded). The program is looked up with `Platform.which`, which also
finds the `.cmd` scripts of Windows.
"""
function default_runner(cmd::Vector{String}, dir)::Int
    c = copy(cmd)
    exe = which_script(c[1])
    exe === nothing && return (println(stderr, WHO, ": $(c[1]) is not on the PATH"); 127)
    c[1] = exe
    return Common.with(Common.CMD_DIR => dir) do
        try
            run_cmd(c) ? 0 : 1
        catch e
            e isa ProcessFailedException ? e.procs[1].exitcode : rethrow()
        end
    end
end

# A runner answers `true` or the exit status 0 when the command succeeded.
succeeded(r) = r === true || r === 0

"""
    install!(io, item, os; runner = default_runner, probe = item.detect) -> Symbol

Installs `item` on `os` through `runner(cmd, dir)`, which returns `true` or the exit status
(0 is success). The routes of the plan are walked in order (the preferred package manager,
then its fallbacks): a route that needs an administrator is printed, not run (when it is
the first, nothing else runs; a later one is skipped), a command
that fails is reported with its exit status and the next route is tried, the walk stops at
the first route after which the item is found. Returns `:ok` (already there), `:installed`,
`:failed` (a command ran and the item is still absent), `:admin` (the first route needs an
administrator: printed, not run), `:no_route` (nothing to run; the route was printed),
`:na` or `:unavailable` (never offered).
"""
function install!(io::IO, item::Item, os::Symbol; runner = default_runner,
    probe = item.detect)::Symbol
    st, detail = state(item, os; probe)
    st == :unavailable && return (println(io, item.name, ": ", detail); :unavailable)
    st == :na && return (println(io, item.name, ": not for ", os); :na)
    st == :ok && return (println(io, item.name, ": already there"); :ok)
    startswith(detail, "installed at") && return (
        println(io, item.name, ": ", detail, "; add its folder to the PATH"); :no_route)
    plan = item.plan(os)
    routes = filter(p -> !isempty(p.commands), [plan; plan.fallbacks])
    if isempty(routes)
        println(io, item.name, ": no command for this system. ",
            isempty(plan.route) ? no_route_text(item, os) : plan.route)
        return :no_route
    end
    for (k, p) in enumerate(routes)
        if p.admin
            println(io, item.name, ": needs an administrator, run it yourself:")
            foreach(c -> println(io, "    ", command_text(c)), p.commands)
            k == 1 && return :admin  # the preferred manager cannot fail: no fallback
            continue
        end
        failed = false
        for c in p.commands
            println(io, "\$ ", command_text(c))
            r = runner(c, p.dir)
            succeeded(r) && continue
            println(io, item.name, ": the command failed",
                r isa Integer ? " (exit status $r)" : "")
            failed = true
            break
        end
        failed && continue
        isempty(plan.route) || println(io, item.name, ": ", plan.route)
        state(item, os; probe)[1] == :ok &&
            return (println(io, item.name, ": installed"); :installed)
        println(io, item.name, ": the command ran but ", item.name,
            " is still not found (a new shell may be needed for the PATH)")
    end
    return :failed
end

"""
    bootstrap!(io, os; runner = default_runner) -> Symbol

Gets a package manager when `os` has none: prints the way (`Platform.bootstrap`) and runs
its official command when there is one and it needs no administrator. `:ok` (one is there),
`:installed`, `:failed`, `:admin` (the command was printed, not run) or `:no_route` (a text
only).
"""
function bootstrap!(io::IO, os::Symbol; runner = default_runner)::Symbol
    isempty(available(os)) ||
        return (println(io, "a package manager is there: ", join(available(os), ", ")); :ok)
    b = Platform.bootstrap(os)
    println(io, "no package manager found: ", b.text)
    b.command === nothing && return :no_route
    if b.admin
        println(io, "    ", command_text(b.command), "    (run it yourself)")
        return :admin
    end
    println(io, "\$ ", command_text(b.command))
    r = runner(b.command, nothing)
    println(
        io,
        succeeded(r) ? "installed; open a new shell so the PATH is updated" :
        "the command failed" * (r isa Integer ? " (exit status $r)" : ""),
    )
    return succeeded(r) ? :installed : :failed
end

"""
    run_install(io, os, names, all; runner, probes, install_manager) -> Int

Installs the items `names`, and with `all` every missing required item that applies; with
`install_manager` first gets a package manager when there is none ([`bootstrap!`](@ref));
prints what happened and returns 1 if a required item is still missing, else 0.
"""
function run_install(io::IO, os::Symbol, names, all::Bool; items = ITEMS,
    runner = default_runner, probes = Dict(), install_manager::Bool = false)
    byname = Dict(i.name => i for i in items)
    for n in names
        haskey(byname, n) || fail(
            WHO,
            "no item named $n (one of: " *
            join(getfield.(items, :name), ", ") * ")",
        )
    end
    chosen = Item[byname[n] for n in names]
    if all
        for (item, st, _) in survey(os; items, probes)
            st == :missing && !(item in chosen) && push!(chosen, item)
        end
    end
    install_manager && bootstrap!(io, os; runner)
    for item in chosen
        install!(io, item, os; runner, probe = get(probes, item.name, item.detect))
    end
    println(io)
    return report(io, os, survey(os; items, probes))
end

"The tool's main program for the argument list `argv`; returns the exit status."
function run(argv::Vector{String})::Int
    if any(a -> a in ("--help", "-h"), argv)
        usage(USAGE)
        return 0
    end
    a = split_args(WHO, ["--install", "--manager"], ["--yes", "--install-manager"], argv)
    isempty(a.specs) || fail(WHO, "unexpected argument $(first(a.specs))")
    names = [v for (k, v) in a.opts if k == "--install"]
    os = Platform.os()
    for (k, v) in a.opts
        k == "--manager" && (PREFERRED[] = Symbol(v))
    end
    note = Platform.preference_note(os, preferred())
    isempty(note) || println(stderr, WHO, ": ", note)
    manager = "--install-manager" in a.flags
    if isempty(names) && !("--yes" in a.flags) && !manager
        return report(stdout, os, survey(os))
    end
    return run_install(stdout, os, names, "--yes" in a.flags; install_manager = manager)
end
