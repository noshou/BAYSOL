# SPDX-License-Identifier: GPL-3.0-or-later

# The Windows host (pure parts): rootfs download, Sandbox XML and batch text.

# --- the Windows host: the rootfs, the WSL distributions, the Sandbox (pure parts)

"The distribution name of a target: `baysol-clean-<target>`."
wsl_name(t)::String = "baysol-clean-" * t.name

"The WSL path of a Windows path (`C:\\x\\y` is `/mnt/c/x/y`)."
function wsl_path(p::AbstractString)::String
    m = match(r"^([A-Za-z]):[\\/](.*)$", p)
    m === nothing && return replace(p, "\\" => "/")
    return "/mnt/" * lowercase(m[1]) * "/" * replace(m[2], "\\" => "/")
end

"The XML escape of `s` (the five predefined entities)."
function xml_escape(s::AbstractString)::String
    return replace(s, "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;",
        "'" => "&apos;")
end

const SANDBOX_ROOT = "C:\\Users\\WDAGUtilityAccount\\Desktop"
const SANDBOX_INSTALL = "C:\\Users\\WDAGUtilityAccount\\baysol-test"

"The Sandbox configuration text: the installer folder (read-only), the result folder
(writable), the workload folder (read-only, when given), no network, and the logon
command that runs the result folder's run.cmd. Every host path is XML-escaped."
function sandbox_xml(; installer_dir::AbstractString, result_dir::AbstractString,
    workload_dir = nothing)::String
    folders = [
        (installer_dir, SANDBOX_ROOT * "\\installer", true),
        (result_dir, SANDBOX_ROOT * "\\result", false),
    ]
    workload_dir === nothing ||
        push!(folders, (workload_dir, SANDBOX_ROOT * "\\workload", true))
    mapped = join(
        map(folders) do (host, guest, ro)
            "    <MappedFolder>\n" *
            "      <HostFolder>" * xml_escape(host) * "</HostFolder>\n" *
            "      <SandboxFolder>" * xml_escape(guest) * "</SandboxFolder>\n" *
            "      <ReadOnly>" * (ro ? "true" : "false") * "</ReadOnly>\n" *
            "    </MappedFolder>"
        end, "\n")
    command = xml_escape(SANDBOX_ROOT * "\\result\\run.cmd")
    return join(
        [
            "<Configuration>",
            "  <Networking>Disable</Networking>",
            "  <MappedFolders>",
            mapped,
            "  </MappedFolders>",
            "  <LogonCommand>",
            "    <Command>" * command * "</Command>",
            "  </LogonCommand>",
            "</Configuration>",
            "",
        ], "\n")
end

"""
    sandbox_cmd(installer_name, project; fit = true) -> String

The batch file the Sandbox logon runs. The installer is copied from its read-only folder
into a writable one and that copy is run silently (no `/KEEP`) into `SANDBOX_INSTALL` (the
`/D=` folder last and unquoted): it must delete itself, which the result reports as
`SELFDELETE 0` (gone, the retry of the delete is waited for, up to 90 s). Then the version,
the TUI help and, when `fit`, the short fit (on a copy of the project, the workload folder
is read-only). Each step is followed by its `KEY status` line in the result folder; the
last line is `EXIT`, which the host waits for. The wizard path (`setup --installer`, a
window) is not run here: the Sandbox has no terminal the test can drive.
"""
function sandbox_cmd(installer_name::AbstractString, project::AbstractString;
    fit::Bool = true)::String
    res = SANDBOX_ROOT * "\\result"
    src = SANDBOX_ROOT * "\\installer\\" * installer_name
    self = SANDBOX_ROOT * "\\selfdelete"
    copy = self * "\\" * installer_name
    bin = SANDBOX_INSTALL * "\\baysol\\bin\\baysol.exe"
    tui = SANDBOX_INSTALL * "\\baysol\\baysol-tui.exe"
    proj = SANDBOX_INSTALL * "\\work\\" * project
    wait =
        "powershell -NoProfile -Command \"for (\$i = 0; \$i -lt 90 -and " *
        "(Test-Path -LiteralPath '" * copy * "'); \$i++) { Start-Sleep -Seconds 1 }\""
    lines = [
        "@echo off",
        "mkdir \"$self\"",
        "copy /Y \"$src\" \"$copy\" >nul",
        "\"$copy\" /S /D=$SANDBOX_INSTALL",
        "echo INSTALL %errorlevel% >> \"$res\\result.txt\"",
        wait,
        "if exist \"$copy\" (echo SELFDELETE 1 >> \"$res\\result.txt\") " *
        "else (echo SELFDELETE 0 >> \"$res\\result.txt\")",
        "\"$bin\" version > \"$res\\version.txt\" 2>&1",
        "echo VERSION %errorlevel% >> \"$res\\result.txt\"",
        "\"$tui\" --help > \"$res\\tui.txt\" 2>&1",
        "echo TUI %errorlevel% >> \"$res\\result.txt\"",
        size_cmd(SANDBOX_INSTALL, res),
    ]
    if fit
        append!(
            lines,
            [
                "xcopy /E /I /Q \"$SANDBOX_ROOT\\workload\\$project\" \"$proj\" >nul",
                "mkdir \"$res\\runs\"",    # `--run-dir` must exist
                "\"$bin\" run \"$proj\" --temperature 20 --run-dir \"$res\\runs\"" *
                " --n-adapt 100 --n-samples 300 --ladder off > \"$res\\fit.txt\" 2>&1",
                "echo FIT %errorlevel% >> \"$res\\result.txt\"",
            ],
        )
    end
    push!(lines, "echo EXIT %errorlevel% >> \"$res\\result.txt\"", "")
    return join(lines, "\r\n")
end

"""
    size_cmd(install, result) -> String

The batch line that writes the size of the installed `baysol` folder into
`<result>\\size.txt`. `compact /S` without `/C` changes nothing: its last line says how many
bytes of data the files hold and how many bytes they take on disk (the NTFS compression).
"""
size_cmd(install, result) =
    "compact /S:\"" * install * "\\baysol\" > \"" * result * "\\size.txt\" 2>&1"

"""
    report_size(io, result)

Prints the totals line of `<result>\\size.txt` (see [`size_cmd`](@ref)) as a `size` line.
Nothing is printed when the file or the line is missing.
"""
function report_size(io::IO, result::AbstractString)
    file = joinpath(result, "size.txt")
    isfile(file) || return
    for l in split(read(file, String), r"\r?\n")
        occursin("total bytes of data are stored in", l) &&
            println(io, "size    ", strip(l))
    end
end

"""
    sandbox_result(text; fit = true) -> (ok, detail)

Reads the Sandbox result file: every `KEY status` line must be 0, the install, the
self-delete (`SELFDELETE 0`: the installer is gone), the version, the TUI and, when `fit`,
the fit must be present, and the file must end with `EXIT`.
"""
function sandbox_result(text::AbstractString; fit::Bool = true)
    lines = filter(!isempty, strip.(split(text, r"\r?\n")))
    rows = [split(l) for l in lines]
    any(p -> length(p) != 2, rows) && return (false, "malformed result: $text")
    keys = [p[1] for p in rows]
    bad = [p for p in rows if p[2] != "0"]
    needed =
        fit ? ("INSTALL", "SELFDELETE", "VERSION", "TUI", "FIT", "EXIT") :
        ("INSTALL", "SELFDELETE", "VERSION", "TUI", "EXIT")
    for need in needed
        need in keys || return (false, "no $need line in the result")
    end
    isempty(bad) || return (false, "failed: " * join(join.(bad, " "), ", "))
    keys[end] == "EXIT" || return (false, "the result does not end with EXIT")
    return (
        true,
        "install, self-delete, version, TUI" * (fit ? " and fit" : "") *
        " ran (" * join(keys, " ") * ")",
    )
end

"The sha-256 of the file `path` as hex."
sha256_file(path::AbstractString)::String = open(io -> bytes2hex(sha256(io)), path, "r")

"""
    rootfs_headers(t; read = fetch_text) -> Vector{Pair{String,String}}

The request headers for downloading the root file system of target `t`: none, or, for
a target with a `token_url` (a container registry that hands out anonymous pull tokens),
the `Authorization: Bearer` header of the token it gives.
"""
function rootfs_headers(t; read = fetch_text)
    hasproperty(t, :token_url) || return Pair{String,String}[]
    m = match(r"\"token\"\s*:\s*\"([^\"]+)\"", read(t.token_url))
    m === nothing && fail(WHO, "no token from $(t.token_url)")
    return ["Authorization" => "Bearer " * m.captures[1]]
end

"The text at `url`."
function fetch_text(url::AbstractString)
    io = IOBuffer()
    Downloads.download(url, io)
    return String(take!(io))
end

"""
    ensure_rootfs(t, work) -> String

The root file system of the target in `work/rootfs`: a file with the right SHA-256 is
kept, otherwise it is downloaded again. A download that fails the check is removed (the
file is never kept with a wrong sum). Prints the sum.
"""
function ensure_rootfs(t, work::AbstractString)::String
    t = for_arch(t)
    dir = joinpath(work, "rootfs")
    mkpath(dir)
    path = joinpath(dir, t.file)
    if !(isfile(path) && sha256_file(path) == t.sha256)
        rm(path; force = true)
        Downloads.download(t.url, path; headers = rootfs_headers(t))
        got = sha256_file(path)
        got == t.sha256 || (rm(path; force = true);
            fail(WHO, "sha256 of $(t.file) is $got, not $(t.sha256)"))
    end
    println("rootfs ", t.file, " sha256 ", sha256_file(path))
    return path
end

"Runs the steps; each prints its line, stops at the first failure. Returns the results."
function execute(steps::Vector{Step}, exec::Function; io::IO = stdout)::Vector{Result}
    results = Result[]
    for s in steps
        if !isempty(s.skip)
            println(io, "skipped: ", s.name, ": ", s.skip)
            push!(results, Result(s.name, :skipped, s.skip, 0.0))
            continue
        end
        t0 = time()
        code, text = exec(s.user, s.script)
        secs = round(time() - t0; digits = 1)
        ok, detail = s.check(code, text)
        status = ok ? :ok : :fail
        println(io, ok ? "ok      " : "FAIL    ", s.name, " (", secs, " s): ", detail)
        ok || println(io, first(strip(text), 2000))
        push!(results, Result(s.name, status, detail, secs))
        ok || break
    end
    return results
end
