# SPDX-License-Identifier: GPL-3.0-or-later

# The apply step of the update: the staging in the wizard and the finisher that runs after
# it. The program runs from its own folder, so the wizard does not replace it. The wizard
# writes a plan, starts a detached finisher and exits with `UPDATING`. The finisher waits
# until the wizard has ended, moves the old folder aside, runs the verified installer and
# removes the old folder only when the installer passed. Every system access is a keyword
# argument, or a plain command value, so the tests run offline.

# the prefix of the temp folder of one staged update
const TEMP_PREFIX = "baysol-update-"
# the files of the temp folder: the plan (a record), the shell finisher and the log
const PLAN_FILE = "update-plan.txt"
const FINISH_SCRIPT = "update-finish.sh"
const UPDATE_LOG = "update.log"
# the suffix of the folder that keeps the old install until the new one is in place
const OLD_SUFFIX = ".old"
# the tries of the finisher to move a folder that is still in use, one second apart
const FINISH_TRIES = 60
# the seconds that the wizard waits for the update check before it shows the menu
const UPDATE_CHECK_WAIT = 10
# the names of the systems in the finisher and the plan
const SYSTEM_NAMES = Dict(:linux => "linux", :macos => "macos", :windows => "windows")

"""
The shell finisher of Linux and macOS. It is written as text, and its paths are arguments.
The installer of Linux is started with `BAYSOL_IN_TERMINAL` set, so it opens no window.
"""
function _finishScript()::String
    return """
    # BAYSOL update finisher, written by the setup wizard. Arguments: the wizard process ID,
    # the install folder, the folder for the old one, the parent folder, the verified
    # installer, the log file, the system (linux or macos) and the temp folder. Paths are
    # arguments only; this text holds none.
    pid=\$1
    folder=\$2
    old=\$3
    parent=\$4
    installer=\$5
    log=\$6
    system=\$7
    dir=\$8
    export BAYSOL_IN_TERMINAL=1

    fail() {
        printf '%s\\n' "BAYSOL update failed: \$1 Start \$installer by hand." >> "\$log"
        exit 1
    }

    # put the old folder back, then stop with a line in the log
    undo() {
        rm -rf -- "\$folder" 2>/dev/null
        mv -- "\$old" "\$folder" 2>/dev/null
        fail "\$1"
    }

    # wait until the wizard process has ended
    while kill -0 "\$pid" 2>/dev/null; do
        sleep 1
    done

    # move the old folder aside; a folder that a process still uses is tried again
    tries=0
    until mv -- "\$folder" "\$old" 2>/dev/null; do
        tries=\$((tries + 1))
        [ "\$tries" -lt $(FINISH_TRIES) ] || fail "the old folder could not be moved."
        sleep 1
    done

    if [ "\$system" = macos ]; then
        mnt="\$dir/mount"
        mkdir -p "\$mnt" || undo "the disk image folder could not be made."
        opts="-nobrowse -noautoopen"
        hdiutil attach \$opts -mountpoint "\$mnt" "\$installer" >> "\$log" 2>&1
        [ "\$?" -eq 0 ] || undo "the disk image did not open."
        export BAYSOL_INSTALL_DIR="\$folder"
        "\$mnt/Install BAYSOL.command" --no-setup >> "\$log" 2>&1
        status=\$?
        hdiutil detach "\$mnt" >> "\$log" 2>&1
        [ "\$status" -eq 0 ] || undo "the installer ended with an error."
    else
        sh "\$installer" --no-setup "\$parent" >> "\$log" 2>&1 ||
            undo "the installer ended with an error."
    fi

    # the new install is in place: the old folder and the temp folder go
    rm -rf -- "\$old" "\$dir"
    exit 0
    """
end

"""
The PowerShell finisher of Windows, as one line for `-Command`. The paths are in the
environment variables that `_finishCommand` sets.
"""
const WINDOWS_FINISH = join(
    [
        "\$ErrorActionPreference = 'Stop'",
        "\$log = \$env:BAYSOL_LOG; \$folder = \$env:BAYSOL_FOLDER",
        "\$old = \$env:BAYSOL_OLD",
        "\$inst = \$env:BAYSOL_INSTALLER",
        "function Fail([string]\$why) { Add-Content -LiteralPath \$log -Value " *
        "('BAYSOL update failed: ' + \$why + ' Start ' + \$inst + ' by hand.'); exit 1 }",
        "Wait-Process -Id ([int]\$env:BAYSOL_PID) -ErrorAction SilentlyContinue",
        "\$tries = 0",
        "while (\$true) { try { Move-Item -LiteralPath \$folder -Destination \$old " *
        "-ErrorAction Stop; break } catch { \$tries++; " *
        "if (\$tries -ge $(FINISH_TRIES)) { " *
        "Fail 'the old folder could not be moved.' }; Start-Sleep -Seconds 1 } }",
        "\$info = New-Object System.Diagnostics.ProcessStartInfo",
        "\$info.FileName = \$inst; \$info.Arguments = '/S /D=' + \$env:BAYSOL_PARENT",
        "\$info.UseShellExecute = \$false",
        "\$proc = [System.Diagnostics.Process]::Start(\$info); \$proc.WaitForExit()",
        "if (\$proc.ExitCode -eq 0) { Remove-Item -LiteralPath \$old -Recurse -Force " *
        "-ErrorAction SilentlyContinue; " *
        "Remove-Item -LiteralPath \$env:BAYSOL_DIR -Recurse " *
        "-Force -ErrorAction SilentlyContinue } else { Remove-Item -LiteralPath \$folder " *
        "-Recurse -Force -ErrorAction SilentlyContinue; Move-Item -LiteralPath \$old " *
        "-Destination \$folder; " *
        "Fail ('the installer ended with status ' + \$proc.ExitCode + " *
        "'.') }",
    ], "; ")

# the system name of a `Platform.os()` symbol, or an error for another system
function _systemName(os::Symbol)::String
    haskey(SYSTEM_NAMES, os) || throw(ArgumentError("No update for system $os."))
    return SYSTEM_NAMES[os]
end

"""
    _finishCommand(os, plan) -> Cmd

The detached command that starts the finisher of `plan`. Linux and macOS run the shell
script of the temp folder with the paths as arguments. Windows runs PowerShell with the
paths in environment variables. Nothing is started here.

# Returns
The `Cmd`. It runs in the parent folder, never inside the install folder.

# Exceptions
An `ArgumentError` when `os` has no update.
"""
function _finishCommand(os::Symbol, plan)::Cmd
    _systemName(os)
    if os == :windows
        env = ["BAYSOL_PID" => string(plan.pid), "BAYSOL_FOLDER" => plan.folder,
            "BAYSOL_OLD" => plan.old, "BAYSOL_PARENT" => plan.parent,
            "BAYSOL_INSTALLER" => plan.installer, "BAYSOL_LOG" => plan.log,
            "BAYSOL_DIR" => plan.dir]
        args = String["powershell", "-NoProfile", "-NonInteractive", "-Command",
            WINDOWS_FINISH]
        cmd = addenv(Cmd(args), env...)
        return Cmd(cmd; detach = true, dir = plan.parent)
    end
    args = String[plan.script, string(plan.pid), plan.folder, plan.old, plan.parent,
        plan.installer, plan.log, _systemName(os), plan.dir]
    # the arguments of `_finishScript`, in that order
    cmd = addenv(Cmd(String["sh", args...]), "BAYSOL_IN_TERMINAL" => "1")
    return Cmd(cmd; detach = true, dir = plan.parent)
end

# the plan as lines of `key<TAB>value`: the record of what the finisher does
function _planText(plan)::String
    rows = ["version" => plan.version, "installer" => plan.installer,
        "folder" => plan.folder, "old" => plan.old, "parent" => plan.parent,
        "pid" => string(plan.pid), "system" => plan.system,
        "staged" => string(plan.staged),
        "log" => plan.log]
    return join(["$k\t$v" for (k, v) in rows], "\n") * "\n"
end

"""
    stageUpdate(release, folder; protect = String[], download, spawn, clock, tmp, os,
        arch) -> String

Stages the update of the install `folder` to `release`. It downloads and checks the
installer into a new temp folder, writes the plan and starts the finisher. The install
folder is not changed here. The finisher moves it aside only after the staging has worked.

# Returns
The path of the temp folder.

# Exceptions
An `UpdateError` when the folder must not be replaced (see [`_bundleRefusal`](@ref)), when
a folder of the old name is in the way, when the download or the check fails, or when the
finisher cannot start. Then the temp folder is removed and the install folder is kept.
"""
function stageUpdate(release::Release, folder::AbstractString;
    protect::Vector{String} = String[], download = _downloadFile,
    spawn = _spawnCleanup, clock = time, tmp::AbstractString = tempdir(),
    os::Symbol = Platform.os(), arch::Symbol = Platform.arch())::String
    why = _bundleRefusal(folder, protect)
    why === nothing || throw(UpdateError("the program folder is not replaced: $why"))
    old = String(folder) * OLD_SUFFIX
    ispath(old) && throw(UpdateError("$old is in the way: move it away first"))
    system = _systemName(os)
    dir = mktempdir(tmp; prefix = TEMP_PREFIX)
    try
        installer = downloadVerified(release, dir; download, os, arch)
        plan = (; version = release.tag, installer, folder = String(folder), old,
            parent = String(dirname(folder)), pid = Libc.getpid(), system,
            staged = clock(), dir, log = joinpath(dir, UPDATE_LOG),
            script = joinpath(dir, FINISH_SCRIPT))
        write(joinpath(dir, PLAN_FILE), _planText(plan))
        os == :windows || write(plan.script, _finishScript())
        spawn(_finishCommand(os, plan))
    catch err
        rm(dir; recursive = true, force = true)  # only the files of this staging
        err isa InterruptException && rethrow()
        err isa UpdateError && throw(err)
        throw(UpdateError("could not start the update: " * sprint(showerror, err)))
    end
    return dir
end

"""
    offerUpdate(io, release, folder; protect, ask, stage) -> Bool

Asks once whether to update to `release` (default No). On a Yes it stages the update with
[`stageUpdate`](@ref). A failure prints one line and keeps the install.

# Returns
`true` when the update is staged: the wizard then exits with `UPDATING`. Else `false`.

# Exceptions
`InterruptException` on ^c at the question.
"""
function offerUpdate(io::IO, release::Release, folder::AbstractString;
    protect::Vector{String} = String[], ask = _askYesNo, stage = stageUpdate)::Bool
    ask(io, "Update BAYSOL to $(release.tag) now?", false) ||
        (println(io, "Nothing changed."); return false)
    try
        stage(release, folder; protect)
    catch err
        err isa InterruptException && rethrow()
        println(io, "Update failed: ", replace(sprint(showerror, err), '\n' => ' '))
        return false
    end
    println(io, "The update to $(release.tag) runs after this window closes.")
    return true
end

"""
    checkForUpdate(current; check, wait) -> Union{Release,Nothing}

Runs [`updateAvailable`](@ref) for `current` in a task and waits at most `wait` seconds.
A check that is not done in time gives `nothing`, so a slow network never holds the menu.

# Returns
The newer `Release`, or `nothing` for every other case.

# Exceptions
None.
"""
function checkForUpdate(current; check = updateAvailable,
    wait::Real = UPDATE_CHECK_WAIT)::Union{Release,Nothing}
    task = @async check(current)
    timedwait(() -> istaskdone(task), wait; pollint = 0.05)
    istaskdone(task) || return nothing
    try
        return fetch(task)
    catch
        return nothing
    end
end
