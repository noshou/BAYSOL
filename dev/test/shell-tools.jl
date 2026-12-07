# SPDX-License-Identifier: LGPL-3.0-or-later

# Support of the tests that run shell scripts. Plain code, included by `helpers.jl` and by
# the setup wizard's `runtests.jl`; the including scope binds `Test` and `Platform`.
#
# Policy: a test that needs `bash`, `zsh`, `sh`, `tar`, `xz`, `7z` or PowerShell runs on
# every system and fails with "install <tool>: run `bysl deps`" when the tool is missing. A
# part is skipped only for another operating system or processor, and prints a line
# (`skipped`). On Windows the tools are those of Git for Windows or MSYS2
# (`Platform.posix_tool`); the paths given to them are `Platform.posix_path`.
#
# The fake programs of the tests are Julia: one generic script (`SHIM_SOURCE`) and, per fake
# program, a launcher named like the program that starts it with the program's name.
# A spec (a Julia `Dict`, written by the test) says what each program logs, prints and
# returns.

"Prints the line that says a part of a test did not run, and why."
skipped(what, why) = println("skipped: ", what, " (", why, ")")

"`path` with `/` as the only separator on Windows (the form the shims log)."
slash(path) = Platform.iswindows() ? replace(String(path), '\\' => '/') : String(path)

"""
    need_tool(name) -> String

The path of the program `name` (a POSIX tool, `7z` or `powershell`); an error that says how
to get it when it is missing.
"""
function need_tool(name::AbstractString)::String
    found =
        name == "powershell" ? Platform.find_tool("powershell", "pwsh") :
        name == "7z" ? Platform.find_tool("7z", "7zz") : Platform.posix_tool(name)
    found === nothing && error("install $name: run `bysl deps`")
    return found
end

"""
The `PATH` value that holds `dirs` first, then the POSIX tools (`/usr/bin:/bin` elsewhere).
"""
tools_path(dirs...) = join(
    vcat(String[dirs...],
        Platform.iswindows() ? Platform.posix_tool_dirs() : ["/usr/bin", "/bin"]),
    Platform.PATH_SEP)

"""
    tools_on_path!() -> String

Puts the POSIX tool folders in front of the `PATH` of this process (Windows; nothing
elsewhere) and returns the old value for [`restore_path!`](@ref). Windows has `tar.exe`
(bsdtar) in System32; the tests want the GNU `tar` and `xz` of Git for Windows.
"""
function tools_on_path!()
    old = get(ENV, "PATH", "")
    Platform.iswindows() &&
        (ENV["PATH"] = join(vcat(Platform.posix_tool_dirs(), [old]), Platform.PATH_SEP))
    return old
end

"Sets the `PATH` of this process back to `old`."
restore_path!(old) = (ENV["PATH"] = old; nothing)

"""
    isolated_tools(dir, names) -> Vector{String}

The `PATH` folders that give a program exactly the tools `names` and no other: a folder of
links in `dir` (Unix), the POSIX tool folders (Windows, where a link needs a privilege).
"""
function isolated_tools(dir, names)
    Platform.iswindows() && return Platform.posix_tool_dirs()
    mkpath(dir)
    for t in names
        symlink(need_tool(t), joinpath(dir, t))
    end
    return [String(dir)]
end

"Writes `text` to `path` and makes the file executable."
function write_exe(path, text)
    mkpath(dirname(path))
    write(path, text)
    chmod(path, 0o755)
    return path
end

"""
The generic fake program. Arguments: the spec file, the program's name, its arguments. The
spec is `Dict("log" => file, "launcher" => text, "tools" => Dict(name => rules))`; a rule
is `Dict("when" => Dict(...), "do" => actions, "rc" => status)` and the first rule whose
`when` holds is run (`args`: the first arguments, `has`: a text in the joined arguments,
`exists` / `missing`: a path). An action is a vector: `print TEXT`, `print_args`,
`print_file PATH`, `print_if_exists PATH TEXT`, `log [TEXT]`, `log_args PREFIX`,
`log_exists PATH YES NO`, `sleep SECONDS`, `kill SIGNAL`, `launcher DIR NAME`,
`remove PATH`, `mkdir_last`, `copy_args`, `write_args PATH`, `exec_args DROP_E`,
`gio_exec`. TEXT may hold `{tool}`, `{args}`, `{arg1}`, `{env:NAME}`. Paths of Git Bash
(`/c/x`)
become `C:/x` on Windows.
"""
const SHIM_SOURCE = raw"""
# Generic fake program of the tests (written by dev/test/shell-tools.jl).
const spec = include_string(Main, read(ARGS[1], String))
const tool = ARGS[2]
np(p) = begin
    m = Sys.iswindows() ? match(r"^/([A-Za-z])(/.*)?$", p) : nothing
    m === nothing ? String(p) : string(uppercase(m[1]), ":", something(m[2], "/"))
end
const args = String[np(a) for a in ARGS[3:end]]
# O_APPEND, one write: the two programs of a pipeline (`tail | tar`) log at the same time,
# and `open(.., "a")` only seeks to the end, so one line could overwrite the other
function logline(text)
    flags = Base.Filesystem.JL_O_WRONLY | Base.Filesystem.JL_O_APPEND |
            Base.Filesystem.JL_O_CREAT
    f = Base.Filesystem.open(spec["log"], flags, 0o644)
    write(f, string(text, "\n"))
    close(f)
end
function fill(t)
    t = replace(t, "{tool}" => tool, "{args}" => join(args, " "))
    for (i, a) in enumerate(args)
        t = replace(t, "{arg$i}" => a)
    end
    return replace(t, r"\{env:\w+\}" => s -> get(ENV, s[6:(end-1)], ""))
end
function holds(w)
    a = get(w, "args", nothing)
    a === nothing || (length(args) >= length(a) && args[1:length(a)] == a) || return false
    h = get(w, "has", nothing)
    h === nothing || occursin(h, join(args, " ")) || return false
    e = get(w, "exists", nothing)
    e === nothing || ispath(np(e)) || return false
    m = get(w, "missing", nothing)
    return m === nothing || !ispath(np(m))
end
function kill_self(sig)
    Sys.iswindows() && exit(128 + sig)
    ccall(:raise, Cint, (Cint,), sig)
end
function main()
    rc = 0
    rules = get(spec["tools"], tool, Any[])
    i = findfirst(r -> holds(get(r, "when", Dict())), rules)
    if i !== nothing
        rule = rules[i]
        rc = get(rule, "rc", 0)
        for a in get(rule, "do", Any[])
            k = a[1]
            if k == "print"
                print(fill(a[2]))
            elseif k == "print_args"
                foreach(println, args)
            elseif k == "print_file"
                print(read(np(a[2]), String))
            elseif k == "print_if_exists"
                ispath(np(a[2])) && print(a[3])
            elseif k == "log"
                logline(fill(length(a) > 1 ? a[2] : "{tool} {args}"))
            elseif k == "log_args"
                foreach(x -> logline(a[2] * x), args)
            elseif k == "log_exists"
                logline(ispath(np(a[2])) ? a[3] : a[4])
            elseif k == "sleep"
                sleep(a[2])
            elseif k == "kill"
                kill_self(a[2])
            elseif k == "launcher"
                f = joinpath(np(a[2]), a[3])
                write(f, replace(spec["launcher"], "{tool}" => a[3]))
                chmod(f, 0o755)
            elseif k == "remove"
                rm(np(a[2]); force = true, recursive = true)
            elseif k == "mkdir_last"
                mkpath(args[end])
            elseif k == "copy_args"
                plain = filter(x -> !startswith(x, "-"), args)
                cp(first(plain), last(plain); force = true)
            elseif k == "write_args"
                write(np(a[2]), join(args, "\n") * "\n")
            elseif k == "exec_args"
                cmd = copy(args)
                a[2] && !isempty(cmd) && cmd[1] == "-e" && popfirst!(cmd)
                rc = run(ignorestatus(Cmd(cmd))).exitcode
            elseif k == "gio_exec"
                desktop = args[2]
                # a Git Bash path such as /tmp/x is made native by cygpath
                Sys.iswindows() && (desktop = readchomp(`cygpath -w $desktop`))
                lines = readlines(desktop)
                logline("desktop:" * desktop)
                foreach(logline, lines)
                exec = [l[6:end] for l in lines if startswith(l, "Exec=")]
                bs = string(Char(92))
                line = join(exec, " ")
                line = replace(replace(line, bs * bs => bs), "%%" => "%")
                rc = run(ignorestatus(`sh -c $line`)).exitcode
            else
                error("unknown shim action $k")
            end
        end
    end
    return rc
end
exit(main())
"""

"""
The fake programs of one test: where the shim script and the spec live (`dir`), the log
file the shims write, and the rules of each program. Build one with [`Shims`](@ref), add
programs with [`fake!`](@ref), read the log with [`shim_log`](@ref).
"""
mutable struct Shims
    dir::String
    shim::String
    spec::String
    log::String
    tools::Dict{String,Any}
end

"""
    Shims(dir; log = joinpath(dir, "shim.log")) -> Shims

Writes the generic shim script into `dir`.
"""
function Shims(dir; log = joinpath(dir, "shim.log"))
    mkpath(dir)
    shim = joinpath(dir, "shim.jl")
    write(shim, SHIM_SOURCE)
    s = Shims(String(dir), shim, joinpath(dir, "spec.jl"), String(log),
        Dict{String,Any}())
    write(s.log, "")
    save!(s)
    return s
end

# The text of a launcher; `{tool}` is the program's name (also filled in by the shim).
launcher_template(s::Shims) = string(
    "#!/bin/sh\nMSYS2_ARG_CONV_EXCL='*' exec '",
    slash(joinpath(Sys.BINDIR, Base.julia_exename())),
    "' --startup-file=no --compile=min -O0 '", slash(s.shim), "' '", slash(s.spec),
    "' {tool} \"\$@\"\n")

function save!(s::Shims)
    spec = Dict{String,Any}("log" => slash(s.log), "launcher" => launcher_template(s),
        "tools" => s.tools)
    write(s.spec, repr(spec))
    return s
end

"""
    fake!(s, bindir, name, rules = []) -> String

Makes the program `name` in `bindir` (a launcher: an sh one-liner for the shim, found by a
`PATH` lookup of a shell) with the `rules` (see `SHIM_SOURCE`); returns its path. On
Windows a `name.cmd` beside it lets Julia start the program itself (see [`runnable`](@ref)).
"""
function fake!(s::Shims, bindir, name, rules = Any[])
    s.tools[name] = Any[rules...]
    save!(s)
    mkpath(bindir)
    if Platform.iswindows()
        julia = joinpath(Sys.BINDIR, Base.julia_exename())
        write(joinpath(bindir, name * ".cmd"),
            "@\"$julia\" --startup-file=no --compile=min -O0 \"$(s.shim)\" " *
            "\"$(s.spec)\" $name %*\r\n")
    end
    return write_exe(joinpath(bindir, name),
        replace(launcher_template(s), "{tool}" => name))
end

"The path by which Julia starts a program made by [`fake!`](@ref) (its `.cmd` on Windows)."
runnable(path) = Platform.iswindows() ? path * ".cmd" : String(path)

"Replaces the rules of the program `name` (its launcher stays)."
function rules!(s::Shims, name, rules)
    s.tools[name] = Any[rules...]
    return save!(s)
end

"The lines the shims have logged."
shim_log(s::Shims) = isfile(s.log) ? readlines(s.log) : String[]

"A rule: when `cond` holds (`args`, `has`, `exists`, `missing`), run `acts`, end with `rc`."
rule(acts...; rc = 0, cond...) =
    Dict{String,Any}("when" => Dict{String,Any}(string(k) => v for (k, v) in cond),
        "do" => Any[acts...], "rc" => rc)
