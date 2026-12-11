# SPDX-License-Identifier: LGPL-3.0-or-later

# The Windows installer: the NSIS template, its tool checks and the NSIS run.

"""
The NSIS script of the Windows installer, a template: `@SOURCE@` is the folder `baysol` to
pack, `@OUT@` the installer file, `@VERSION@` the version, `@BS@` a backslash. One file
(no zip); no uninstaller, no shortcuts (the setup wizard owns those). The per-user uninstall
entry of Settings > Apps is the one registry write: it is written after `compact.exe`
(`NSIS_MEASURE`), and the wizard's uninstall removes it. Default
folder: the folder of the `.exe`, changeable on the directory page or with `/D=`; the
installer makes `baysol` in it. `/S` is silent. After the files are installed, unless `/S`
or `/NOSETUP` (any position), it runs `<dir>\\baysol\\bin\\baysol.exe setup --installer`
with `ExecWait` (a console program in its own window) and keeps the file unless the exit
status is 0 (setup accepted: 23 cancelled, 22 uninstalled, 130, 1, a crash and a program
that cannot start all keep it). The finish page has no checkbox: the switch is the option.
A successful install then deletes the installer file without asking: a hidden `cmd`
retries `del /F /Q` on it up to 60 times, 1 s apart, until it is gone (a running file
cannot be deleted, so the delete succeeds when the installer has ended; the order comes
from the file lock, the second is only the pace of the retries). `--keep` or `/KEEP` (any
position) never deletes. A failure, also a `/D=` folder NSIS would silently replace by the
default one, exits with status 2 and keeps the file. BAYSOL needs an NTFS volume
(`compact.exe` compresses the files in place): the directory page does not accept a folder
on another volume (its Next explains why), and a silent install into one exits with status
3 before anything is written. A folder that already holds `baysol` is never installed
into: the directory page does not accept it (its Next explains why), and a silent install
into one exits with status 4 before anything is written or deleted, so the earlier install
is left alone (uninstall it with its setup wizard first). The folder is written
uncompressed before it is compressed, so the volume needs the unpacked size plus
[`INSTALL_MARGIN_MIB`](@ref) free: a silent install into a volume with less exits with
status 5 before anything is written or deleted, and prints on standard output how much is
needed and how much is free (`WriteStdout`: the text is converted to ANSI, then written to
the handle). The directory page says the same in a message box, and its Next does not go
on. A `compact.exe` that cannot run or fails also exits with status 3, after the folder
`baysol` that this run made is removed; the installer file is kept. Compression is a hard
requirement: BAYSOL is never left installed uncompressed.
"""
const NSIS_TEMPLATE = raw"""
Unicode true
ManifestDPIAware true
RequestExecutionLevel user
SetCompressor /SOLID lzma
SetCompressorDictSize 64
Name "BAYSOL @VERSION@"
Caption "BAYSOL @VERSION@ setup"
OutFile "@OUT@"
InstallDir "$LOCALAPPDATA@BS@Programs"
AllowRootDirInstall true
ShowInstDetails show
BrandingText " "
!define DIR_TEXT_1 "BAYSOL needs an NTFS drive."
!define DIR_TEXT_2 "Creates the folder baysol, runs the setup, then deletes this file."
DirText "${DIR_TEXT_1}$\n${DIR_TEXT_2}"

!include "LogicLib.nsh"
!include "WordFunc.nsh"
!include "FileFunc.nsh"
!insertmacro GetParameters
!insertmacro WordFind

Page directory
Page instfiles

Var Keep
Var NoSetup
Var Delete
Var Made

Function .onInit
  ${GetParameters} $0
  StrCpy $Keep 0
  StrCpy $NoSetup 0
  StrCpy $Delete 1
  ClearErrors
  ${WordFind} $0 " " "#" $2
  ${If} ${Errors}
    StrCpy $2 1
  ${EndIf}
  StrCpy $3 1
  ${While} $3 <= $2
    ${WordFind} $0 " " "+$3" $4
    ${If} $4 == "--keep"
    ${OrIf} $4 == "/KEEP"
      StrCpy $Keep 1
    ${EndIf}
    ${If} $4 == "/NOSETUP"
      StrCpy $NoSetup 1
    ${EndIf}
    IntOp $3 $3 + 1
  ${EndWhile}
  ; NSIS drops a /D= folder it cannot use and takes the default: refuse instead
  System::Call 'kernel32::GetCommandLineW()w.r6'
  ClearErrors
  ${WordFind} $6 "/D=" "E+1}" $7
  ${IfNot} ${Errors}
    StrCpy $8 $7 1 -1
    ${While} $8 == " "
      StrCpy $7 $7 -1
      StrCpy $8 $7 1 -1
    ${EndWhile}
    ${If} $8 == "@BS@"
      StrCpy $7 $7 -1
    ${EndIf}
    StrCpy $8 $INSTDIR 1 -1
    ${If} $8 == "@BS@"
      StrCpy $9 $INSTDIR -1
    ${Else}
      StrCpy $9 $INSTDIR
    ${EndIf}
    ${If} $7 != $9
      SetErrorLevel 2
      IfSilent +2
      MessageBox MB_OK|MB_ICONSTOP "Cannot use the folder $7"
      Abort
    ${EndIf}
  ${EndIf}
  ; a silent install into a folder that is not on NTFS stops here, before anything is made
  ${If} ${Silent}
    StrCpy $0 $INSTDIR
    Call VolumeFs
    ${If} $1 != "NTFS"
      SetErrorLevel 3
      Abort
    ${EndIf}
  ${EndIf}
  ; a silent install into a folder that already holds baysol stops here too: the earlier
  ; install is left alone, nothing is written or deleted
  ${If} ${Silent}
    ${If} ${FileExists} "$INSTDIR@BS@baysol"
      SetErrorLevel 4
      Abort
    ${EndIf}
  ${EndIf}
  ; a silent install into a volume without room for the folder (written before it is
  ; compressed) stops here too, before anything is made
  ${If} ${Silent}
    StrCpy $0 $INSTDIR
    Call FreeRoom
    ${If} $1 >= 0
    ${AndIf} $1 < @NEED_MIB@
      Call RoomMessage
      Call WriteStdout
      SetErrorLevel 5
      Abort
    ${EndIf}
  ${EndIf}
FunctionEnd

; The folder chosen on the directory page must be on an NTFS volume (compact.exe) and must
; not hold an earlier install of BAYSOL
Function .onVerifyInstDir
  StrCpy $0 $INSTDIR
  Call VolumeFs
  ${If} $1 != "NTFS"
    MessageBox MB_OK|MB_ICONSTOP "BAYSOL needs NTFS: $INSTDIR is on $1, not NTFS."
    Abort
  ${EndIf}
  ${If} ${FileExists} "$INSTDIR@BS@baysol"
    StrCpy $0 "BAYSOL is already installed in $INSTDIR.$\r$\n"
    StrCpy $0 "$0Uninstall it with its setup wizard or choose another folder."
    MessageBox MB_OK|MB_ICONSTOP $0
    Abort
  ${EndIf}
  StrCpy $0 $INSTDIR
  Call FreeRoom
  ${If} $1 >= 0
  ${AndIf} $1 < @NEED_MIB@
    Call RoomMessage
    MessageBox MB_OK|MB_ICONSTOP $2
    Abort
  ${EndIf}
FunctionEnd

; VolumeFs: $0 in, a folder (it may not exist yet); $1 out, the file system of its volume,
; "unknown" when Windows cannot tell
!define VOL_ROOT_ARGS "w r0, w .r2, i 1024"
!define VOL_INFO_ARGS "w r2, i 0, i 0, i 0, i 0, i 0, w .r4, i 1024"
Function VolumeFs
  StrCpy $1 "unknown"
  System::Call 'kernel32::GetVolumePathNameW(${VOL_ROOT_ARGS}) i .r3'
  ${If} $3 <> 0
    System::Call 'kernel32::GetVolumeInformationW(${VOL_INFO_ARGS}) i .r3'
    ${If} $3 <> 0
      StrCpy $1 $4
    ${EndIf}
  ${EndIf}
FunctionEnd

; FreeRoom: $0 in, a folder (it may not exist yet); $1 out, the MiB free on its volume,
; -1 when Windows cannot tell (then nothing is refused for room)
Function FreeRoom
  StrCpy $1 -1
  System::Call 'kernel32::GetVolumePathNameW(${VOL_ROOT_ARGS}) i .r3'
  ${If} $3 <> 0
    System::Call 'kernel32::GetDiskFreeSpaceExW(w r2, *l .r4, *l, *l) i .r3'
    ${If} $3 <> 0
      ; the byte count is 64 bits: System::Int64Op divides it, IntOp is not used here
      System::Int64Op $4 / 1048576
      Pop $1
    ${EndIf}
  ${EndIf}
FunctionEnd

; RoomMessage: $0 the folder, $1 the MiB free; $2 out, the text that says what is needed
Function RoomMessage
  StrCpy $2 "Not enough free space on $0: BAYSOL needs @NEED_MIB@ MB, $1 MB is free."
  StrCpy $2 "$2$\r$\nThe folder is written uncompressed before it is compressed."
FunctionEnd

; WriteStdout: $2 out, to standard output with a line end, as ANSI text (a console or a pipe
; the caller gave the program; a GUI program with no such handle writes nothing)
!define WCMB_ARGS "i 0, i 0, t r2, i -1"
Function WriteStdout
  StrCpy $2 "$2$\r$\n"
  System::Call 'kernel32::GetStdHandle(i -11) p.r4'
  System::Call 'kernel32::WideCharToMultiByte(${WCMB_ARGS}, p 0, i 0, p 0, p 0) i .r3'
  System::Alloc $3
  Pop $8
  System::Call 'kernel32::WideCharToMultiByte(${WCMB_ARGS}, p r8, i r3, p 0, p 0) i .r9'
  IntOp $3 $3 - 1
  System::Call 'kernel32::WriteFile(p r4, p r8, i r3, *i .r6, p 0) i .r5'
  System::Free $8
FunctionEnd

@MEASURE_FN@Section
  ClearErrors
  ${IfNot} ${FileExists} "$INSTDIR@BS@baysol"
    StrCpy $Made 1
  ${EndIf}
  CreateDirectory "$INSTDIR@BS@baysol"
  ${If} ${Errors}
  ${OrIfNot} ${FileExists} "$INSTDIR@BS@baysol@BS@*.*"
    SetErrorLevel 2
    Abort
  ${EndIf}
  SetOutPath "$INSTDIR@BS@baysol"
  SetOverwrite on
  ClearErrors
  File /r "@SOURCE@@BS@*.*"
  ${If} ${Errors}
    SetErrorLevel 2
    Abort
  ${EndIf}
@COMPRESS@@MEASURE@  ${IfNot} ${Silent}
  ${AndIf} $NoSetup = 0
    DetailPrint "Starting the BAYSOL setup"
    ExecWait '"$INSTDIR@BS@baysol@BS@bin@BS@baysol.exe" setup --installer' $5
    ${If} $5 != "0"
      StrCpy $Delete 0
      DetailPrint "The setup did not finish ($5): this file is kept"
    ${EndIf}
  ${EndIf}
SectionEnd

Function .onInstSuccess
  ${If} $Keep = 0
  ${AndIf} $Delete = 1
    SetOutPath "$WINDIR"
    StrCpy $0 'for /L %i in (1,1,60) do if exist "$EXEPATH"'
    StrCpy $1 ' (del /F /Q "$EXEPATH" 2>nul & ping -n 2 127.0.0.1 >nul)'
    StrCpy $0 '/S /C "$0$1"'
    ExecShell "" "$SYSDIR@BS@cmd.exe" $0 SW_HIDE
  ${EndIf}
FunctionEnd
"""

"""
    installer_checks(os = Platform.os(); find = find_makensis, ensure = ensure_makensis)
        -> Vector

The preflight rows `(ok, name, detail)` of the Windows installer's tools
([`windows_installer_tools`](@ref)): `program makensis` on `:windows`, no row on any other
system. `ensure` finds the compiler or downloads the pinned NSIS
([`ensure_makensis`](@ref)), so a missing download or a wrong sum fails the preflight
before the build starts.
"""
function installer_checks(os::Symbol = Platform.os(); find = find_makensis,
    ensure = ensure_makensis)
    os === :windows || return Tuple{Bool,String,String}[]
    try
        found = ensure(os; find)
        return [(found !== nothing, "program makensis", something(found, "not found"))]
    catch e
        e isa ToolError || rethrow()
        return [(false, "program makensis", sprint(showerror, e))]
    end
end

"""
The NSIS lines of the installer, after the files are installed: `compact.exe`
(part of Windows) compresses the installed folder in place with the transparent NTFS
compression of executables (LZX, the most compact; Windows decompresses what is read, once
per read, with no unpack at the start of the program). A `compact.exe` that cannot run or
exits with a status other than 0 fails the install: the reason is printed (and shown,
unless silent), the folder `baysol` this run made is removed, the status is 3 and the
installer file is kept. Nothing is left installed uncompressed.
"""
const NSIS_COMPRESS = raw"""
  DetailPrint "Compressing the installed files (NTFS, LZX)"
  nsExec::ExecToLog '"$SYSDIR@BS@compact.exe" /C /EXE:LZX /S:"$INSTDIR@BS@baysol" /I /Q'
  Pop $R0
  ${If} $R0 != "0"
    DetailPrint "compact.exe failed ($R0): BAYSOL is not installed, the installer is kept"
    ${IfNot} ${Silent}
      MessageBox MB_OK|MB_ICONSTOP "compact.exe failed (status $R0).$\nNot installed."
    ${EndIf}
    ${If} $Made = 1
      SetOutPath "$INSTDIR"
      RMDir /r "$INSTDIR@BS@baysol"
    ${EndIf}
    SetErrorLevel 3
    Abort
  ${EndIf}
"""

"""
The NSIS lines that measure the installed folder after `compact.exe` (inside the section):
Explorer's Size (the logical size, from `GetSize`) and the size on disk (KiB, summed over
the files by [`BaysolMeasure`](@ref)). Both go into the folder's `desktop.ini`: its
`InfoTip` is the tooltip Explorer shows for the folder, and the folder and the file are then
marked system (Explorer reads the tooltip only so). A file that cannot be measured counts
at its logical size, the note says so, and the install goes on.
"""
const NSIS_MEASURE = raw"""
  ${GetSize} "$INSTDIR@BS@baysol" "/S=0K" $R0 $R1 $R2
  StrCpy $Logical $R0
  StrCpy $Disk 0
  StrCpy $Missing 0
  ${Locate} "$INSTDIR@BS@baysol" "/L=F" "BaysolMeasure"
  ${If} $Missing > 0
    DetailPrint "The size on disk of $Missing files is not known: the logical size is shown"
    StrCpy $Disk $Logical
  ${EndIf}
  IntOp $R0 $Disk / 1024
  IntOp $R1 $Logical * 10
  IntOp $R1 $R1 / 1048576
  IntOp $R2 $R1 / 10
  IntOp $R3 $R1 % 10
  ${If} $Missing > 0
    StrCpy $R4 "Explorer's Size column shows $R2.$R3 GB (the size on disk is not known)"
  ${Else}
    StrCpy $R4 "Stored compressed: $R0 MB on disk "
    StrCpy $R4 "$R4(Explorer's Size column shows $R2.$R3 GB, "
    StrCpy $R4 "$R4the size it would take uncompressed)"
  ${EndIf}
  ClearErrors
  FileOpen $R5 "$INSTDIR@BS@baysol@BS@desktop.ini" w
  ${IfNot} ${Errors}
    FileWrite $R5 "[.ShellClassInfo]$\r$\n"
    FileWrite $R5 "InfoTip=$R4$\r$\n"
    FileClose $R5
    SetFileAttributes "$INSTDIR@BS@baysol@BS@desktop.ini" "HIDDEN|SYSTEM"
    SetFileAttributes "$INSTDIR@BS@baysol" "READONLY|SYSTEM"
  ${Else}
    DetailPrint "The folder tooltip (desktop.ini) could not be written"
  ${EndIf}
  DetailPrint "$R4"
  ; the uninstall entry of Settings > Apps (per user, no administrator rights), written
  ; before the setup runs, so a wizard uninstall (status 22) finds it and removes it
  !define BAYSOL_UNINST "@UNINST@"
  ClearErrors
  WriteRegStr HKCU "${BAYSOL_UNINST}" "DisplayName" "BAYSOL"
  WriteRegStr HKCU "${BAYSOL_UNINST}" "DisplayVersion" "@VERSION@"
  WriteRegStr HKCU "${BAYSOL_UNINST}" "Publisher" "BAYSOL"
  WriteRegStr HKCU "${BAYSOL_UNINST}" "InstallLocation" "$INSTDIR@BS@baysol"
  WriteRegStr HKCU "${BAYSOL_UNINST}" "DisplayIcon" "$INSTDIR@BS@baysol@BS@baysol.ico"
  StrCpy $R6 '"$INSTDIR@BS@baysol@BS@bin@BS@baysol.exe" setup'
  WriteRegStr HKCU "${BAYSOL_UNINST}" "UninstallString" $R6
  WriteRegDWORD HKCU "${BAYSOL_UNINST}" "NoModify" 1
  WriteRegDWORD HKCU "${BAYSOL_UNINST}" "NoRepair" 1
  ; the size on disk in KiB, only when every file was measured: the logical size is not
  ; the size on disk, so no size is written otherwise
  ${If} $Missing = 0
    WriteRegDWORD HKCU "${BAYSOL_UNINST}" "EstimatedSize" $Disk
  ${Else}
    DeleteRegValue HKCU "${BAYSOL_UNINST}" "EstimatedSize"
  ${EndIf}
  ${If} ${Errors}
    DetailPrint "The uninstall entry of Settings > Apps could not be written"
  ${EndIf}
"""

"""
The NSIS definitions of [`NSIS_MEASURE`](@ref): the macros, the variables and the callback
`BaysolMeasure`, which `Locate` calls for each file with the path in `\$R9`. The path goes
through a variable: a register argument to `GetCompressedFileSizeW` came back as -1 in the
callback. It adds the size on disk in KiB (a failure is counted in `Missing`).
"""
const NSIS_MEASURE_FN = raw"""
!insertmacro GetSize
!insertmacro Locate
Var Logical
Var Disk
Var Missing
Var MeasurePath

Function BaysolMeasure
  StrCpy $MeasurePath $R9
  System::Call 'kernel32::GetCompressedFileSizeW(t "$MeasurePath", i 0) i .r0'
  ${If} $0 = -1
    IntOp $Missing $Missing + 1
  ${Else}
    IntOp $0 $0 / 1024
    IntOp $Disk $Disk + $0
  ${EndIf}
  Push "LocateNext"
FunctionEnd

"""

"The MiB added to the unpacked size when the installer checks the free space."
const INSTALL_MARGIN_MIB = 64

"""
    install_room_mib(source) -> Int

The MiB the installer needs free on its volume: the folder `source` as it is written
uncompressed (its files' sizes, rounded up to MiB), plus [`INSTALL_MARGIN_MIB`](@ref).
A `source` that is not a folder counts as empty.
"""
function install_room_mib(source)::Int
    unpacked = sum(values(tree_sizes(String(source))); init = 0)
    return cld(unpacked, 1024^2) + INSTALL_MARGIN_MIB
end

"""
    nsis_script(source, out; version = "", room_mib = install_room_mib(source)) -> String

The NSIS script ([`NSIS_TEMPLATE`](@ref)) that packs the folder `source` into the
installer `out`; the installer compresses the installed files ([`NSIS_COMPRESS`](@ref)).
The installer refuses, before it writes anything, a volume with fewer than `room_mib` MiB
free ([`install_room_mib`](@ref) by default). The number is written into the script as text.
"""
function nsis_script(
    source,
    out;
    version::AbstractString = "",
    room_mib::Integer = install_room_mib(source),
    uninstall_key::AbstractString = Platform.UNINSTALL_KEY_NAME,
)::String
    occursin(r"^[A-Za-z0-9._-]+$", uninstall_key) ||
        throw(ArgumentError("the uninstall key name $(repr(uninstall_key)) is not plain"))
    s = replace(NSIS_TEMPLATE, "@COMPRESS@" => NSIS_COMPRESS, "@MEASURE@" => NSIS_MEASURE,
        "@MEASURE_FN@" => NSIS_MEASURE_FN, "@NEED_MIB@" => string(room_mib))
    s = replace(s, "@SOURCE@" => rstrip(String(source), ['/', '\\']))
    s = replace(s, "@OUT@" => String(out), "@VERSION@" => String(version),
        "@UNINST@" => UNINSTALL_ROOT * "\\" * uninstall_key)
    return replace(s, "@BS@" => "\\")
end

"The registry path under HKCU of the uninstall entries (no key name; the script adds it)."
const UNINSTALL_ROOT = "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall"

"The command that compiles the NSIS `script` (quiet: errors and warnings only)."
nsis_create_command(makensis, script) = `$makensis -V2 $script`

"""
    windows_installer_tools() -> Vector{String}

The programs the Windows installer is built with, by name (the list is the same on every
system; only a Windows build needs them).
"""
windows_installer_tools() = ["makensis"]

"""
    nsis_run_command(exe, dest; keep = true, nosetup = true, cwd = pwd()) -> Cmd

The installer `exe` started silently into the folder `dest` from the folder `cwd`:
`exe /S [--keep] [/NOSETUP] /D=dest`. The command line is verbatim (NSIS wants `/D=`
last and unquoted, spaces in `dest` included).
"""
function nsis_run_command(exe, dest; keep::Bool = true, nosetup::Bool = true, cwd = pwd())
    args = String[exe, "/S"]
    keep && push!(args, "--keep")
    nosetup && push!(args, "/NOSETUP")
    push!(args, "/D=" * dest)
    return Cmd(Cmd(args); windows_verbatim = true, dir = cwd)
end

"""
    tree_sizes(root) -> Dict{String,Int}

Every file below `root` as a path relative to it (with `/`) and its size in bytes.
"""
function tree_sizes(root::AbstractString)::Dict{String,Int}
    d = Dict{String,Int}()
    isdir(root) || return d
    for (dir, _, files) in walkdir(root), f in files
        p = joinpath(dir, f)
        d[replace(relpath(p, root), '\\' => '/')] = filesize(p)
    end
    return d
end

"""
    file_attributes(path) -> UInt32

The Windows attributes of `path` (`GetFileAttributesW`), `0xffffffff` if unreadable.
"""
function file_attributes(path::AbstractString)::UInt32
    return ccall((:GetFileAttributesW, "kernel32"), UInt32, (Cwstring,), path)
end

"""
    folder_tip_problems(dir; os = Platform.os(), attributes = file_attributes)
        -> Vector{String}

What is wrong with the folder tooltip of the installed folder `dir`: its root `desktop.ini`
must exist and hold an `InfoTip=` line. On Windows (`os`) the file must also be hidden and
system, and the folder read-only and system: Explorer reads the tooltip only then. Other
systems have no tooltip to check. `attributes` reads the attributes of a path.

# Returns
One line per problem; empty when the folder is right.
"""
function folder_tip_problems(
    dir::AbstractString;
    os::Symbol = Platform.os(),
    attributes = file_attributes,
)::Vector{String}
    ini = joinpath(dir, "desktop.ini")
    isfile(ini) || return ["no desktop.ini in $dir"]
    occursin("InfoTip=", read(ini, String)) || return ["the desktop.ini has no InfoTip"]
    os === :windows || return String[]
    hidden, system, readonly = 0x02, 0x04, 0x01
    problems = String[]
    a = attributes(ini)
    (a & (hidden | system)) == (hidden | system) ||
        push!(problems, "desktop.ini is not hidden and system")
    d = attributes(dir)
    (d & (readonly | system)) == (readonly | system) ||
        push!(problems, "the folder is not read-only and system")
    return problems
end

"""
    nsis_smoke(exe, bundle; timeout = 900, wait_gone = 30, run = smoke_run)
        -> (ok, message)

Runs copies of the finished installer `exe` silently from another working directory into
folders with spaces in their names. The first copy (`/S /D=...`) must unpack a folder
`baysol` with the same files and sizes as `bundle` and then be gone within `wait_gone`
seconds; the second (`/S --keep /D=...`) must unpack the same and stay. The original `exe`
is never run.

# Returns
`ok` and a text that says what failed (or what was seen).

# Exceptions
None: a failure is `ok = false`.
"""
function nsis_smoke(
    exe,
    bundle;
    timeout::Real = 900,
    wait_gone::Real = 30,
    run = smoke_run,
    attributes = file_attributes,
    key::AbstractString = Platform.UNINSTALL_KEY_NAME,
    entry = uninstall_entry_problems,
)
    return keep_uninstall_entry(key) do
        nsis_smoke_runs(exe, bundle; timeout, wait_gone, run, attributes, key, entry)
    end
end

function nsis_smoke_runs(
    exe,
    bundle;
    timeout::Real,
    wait_gone::Real,
    run,
    attributes,
    key::AbstractString,
    entry,
)
    want = tree_sizes(bundle)
    mktempdir(dirname(abspath(exe))) do scratch
        cwd = mkpath(joinpath(scratch, "other cwd"))
        for keep in (false, true)
            tag = keep ? "keep" : "delete"
            inst = joinpath(scratch, "setup copy $tag.exe")
            dest = joinpath(scratch, "dest folder $tag")
            cp(exe, inst)
            ok, out, code = run(nsis_run_command(inst, dest; keep, cwd); timeout)
            ok || return (false, "the installer ended with status $code: $out")
            tip = folder_tip_problems(joinpath(dest, "baysol"); attributes)
            isempty(tip) || return (false, join(tip, "; "))
            wrong = entry(key, joinpath(dest, "baysol"))
            isempty(wrong) || return (false, "the uninstall entry: " * join(wrong, "; "))
            got = tree_sizes(joinpath(dest, "baysol"))
            delete!(got, "desktop.ini")   # the folder tooltip, checked just above
            if got != want
                miss = length(setdiff(keys(want), keys(got)))
                return (
                    false,
                    "the installed folder differs: $miss files missing " *
                    "or sizes differ ($(length(got)) of $(length(want)))",
                )
            end
            t0 = time()
            while !keep && isfile(inst) && time() - t0 < wait_gone
                sleep(0.25)
            end
            keep && sleep(min(wait_gone, 6))   # long enough for a delete to show
            if keep != isfile(inst)
                return (
                    false,
                    keep ? "the installer deleted itself despite --keep" :
                    "the installer did not delete itself in $wait_gone s",
                )
            end
        end
        return (
            true,
            "installed the same $(length(want)) files, deleted itself, " *
            "kept itself with --keep",
        )
    end
end

"""
    keep_uninstall_entry(f, key)

Runs `f` and then puts the uninstall entry `key` back as it was before: the copies of an
installer write it, and a smoke run must not leave it on the machine of the build. A key
that was there is imported again from a file saved first, one that was not is deleted.
Windows only (on other systems the registry calls do nothing).
"""
function keep_uninstall_entry(f, key::AbstractString)
    path = Platform.uninstall_key(key)
    file = tempname() * ".reg"
    had = Platform.registry_export(path, file)
    try
        return f()
    finally
        had ? Platform.registry_import(file) : Platform.registry_delete(path)
        rm(file; force = true)
    end
end

"""
    size_on_disk_kib(dir) -> Union{Int,Nothing}

The size on disk of the files below `dir` in KiB, summed the way the installer sums it
(`GetCompressedFileSizeW` of each file, rounded down to KiB, then added), without the
folder tooltip `desktop.ini` at the top, which the installer writes after it measures.
`nothing` when Windows cannot tell the size of one file (the installer then writes no
size). Windows only.
"""
function size_on_disk_kib(dir::AbstractString)::Union{Int,Nothing}
    total = 0
    tip = joinpath(dir, "desktop.ini")
    for (d, _, files) in walkdir(dir), f in files
        p = joinpath(d, f)
        p == tip && continue
        n = ccall((:GetCompressedFileSizeW, "kernel32"), UInt32,
            (Cwstring, Ptr{UInt32}), p, C_NULL)
        n == 0xffffffff && return nothing
        total += Int(n) ÷ 1024
    end
    return total
end

"""
    uninstall_entry_problems(key, dir; text, dword, size) -> Vector{String}

What is wrong with the uninstall entry `key` for the installed folder `dir` (Windows): the
name, the install location, the two flags, the uninstall command, the icon file and the
size. `EstimatedSize` must equal [`size_on_disk_kib`](@ref) of `dir`, or be absent when
that is `nothing`. `text`, `dword` and `size` read the registry and the folder (a test
passes its own).

# Returns
One line per problem; empty when the entry is right.
"""
function uninstall_entry_problems(
    key::AbstractString,
    dir::AbstractString;
    text = Platform.registry_value,
    dword = Platform.registry_dword,
    size = size_on_disk_kib,
)::Vector{String}
    path = Platform.uninstall_key(key)
    problems = String[]
    text(path, "DisplayName") == "BAYSOL" || push!(problems, "no DisplayName BAYSOL")
    where = text(path, "InstallLocation")
    lowercase(normpath(something(where, ""))) == lowercase(normpath(dir)) ||
        push!(problems, "InstallLocation is not $dir")
    dword(path, "NoModify") == 1 || push!(problems, "NoModify is not 1")
    dword(path, "NoRepair") == 1 || push!(problems, "NoRepair is not 1")
    cmd = text(path, "UninstallString")
    occursin("bin\\baysol.exe\" setup", something(cmd, "")) ||
        push!(problems, "UninstallString does not run the wizard")
    isfile(joinpath(dir, "baysol.ico")) || push!(problems, "no baysol.ico for DisplayIcon")
    est = dword(path, "EstimatedSize")
    want = size(dir)
    if want === nothing
        est === nothing || push!(problems, "EstimatedSize without a measured size")
    else
        est == want || push!(problems, "EstimatedSize is $est, the size on disk is $want")
    end
    return problems
end
