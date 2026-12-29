# SPDX-License-Identifier: GPL-3.0-or-later

# The Linux .run installer: its tool and FUSE checks, the glibc check and the header.

"""
The programs the header of the Linux `.run` needs besides `sh`: `tar` unpacks the payload (a
plain tar archive: the image is zstd-compressed already), `tail` skips the header, and
`fuse3` (`Platform.TOOL_PROGRAMS`: `fusermount3`) is what the launcher's `squashfuse`
mounts the image with. A missing one is offered for install.
"""
const RUN_TOOLS = ["tar", "tail", "gzip", "fuse3", "libatomic"]

"The reason the header gives when a tool is missing."
const RUN_NEEDS = "the .run needs tar, tail, gzip, FUSE (fusermount3, libfuse3), libatomic"

"""
    fuse_device_check(device = "/dev/fuse") -> String

The check of the header that the FUSE device is there and writable. No package fixes a
missing device (a container, a kernel without the module), so it stops before any install
is offered. `device` is quoted for the `sh` text.
"""
function fuse_device_check(device::AbstractString = "/dev/fuse")::String
    quoted = "'" * replace(device, "'" => "'\''") * "'"
    return replace(FUSE_DEVICE_TEMPLATE, "@DEVICE@" => quoted)
end

const FUSE_DEVICE_TEMPLATE = raw"""
    if [ ! -e @DEVICE@ ] || [ ! -w @DEVICE@ ]; then
        echo "baysol: /dev/fuse is missing or cannot be written by this user." >&2
        echo "BAYSOL mounts its program through FUSE. A container or a kernel without" >&2
        echo "FUSE cannot run it, and no package installs that: nothing was unpacked." >&2
        return 1
    fi"""

"""
    arch_check(arch) -> String

`sh` text of the `.run` header: stops, before anything is unpacked, on another processor
than `arch`, which the package was built for. A system whose `uname` says nothing goes on.

# Returns
The text, ending with a newline.

# Exceptions
None.
"""
function arch_check(arch::Symbol)::String
    names = join(Platform.uname_machines(arch), "|")
    return """
    machine=\$(uname -m 2>/dev/null)
    case \$machine in
        $names|"") ;;
        *)
            echo "This BAYSOL package is for $arch processors; this one is \$machine." \\
                "Nothing was unpacked." >&2
            exit 1 ;;
    esac
    """
end

"""
    loader_check(loader) -> String

`sh` text of the `.run` header: stops when the dynamic loader the programs of the package
name is missing or does not work (NixOS). It runs after `glibc_check`, because a loader
older than glibc 2.33 does not know `--version`.

# Returns
The text, empty when `loader` is `nothing`.

# Exceptions
None.
"""
function loader_check(loader::Union{AbstractString,Nothing})::String
    loader === nothing && return ""
    return """
    if ! $loader --version >/dev/null 2>&1; then
        echo "BAYSOL needs the standard glibc loader $loader, which this system does" \\
            "not provide (NixOS keeps its loader elsewhere). Nothing was unpacked." >&2
        exit 1
    fi
    """
end

"""
The part of the `.run` header that stops before anything is unpacked on a musl system
(Alpine): the program is a glibc program, and the bundle has no musl build.
"""
const LINUX_LIBC_CHECK = raw"""
if ldd --version 2>&1 | grep -qi musl; then
    echo "BAYSOL needs a glibc system; this one is musl (Alpine). Nothing was unpacked." >&2
    exit 1
fi
"""

"""
The `sh` text that stops before anything is unpacked when the system's glibc is older
than the minimum (`@MAJOR@` and `@MINOR@`, filled in by [`glibc_check`](@ref)). The version
comes from `getconf GNU_LIBC_VERSION`, else the last word of the first line of
`ldd --version`. When neither gives a `major.minor` number, the check goes on and the
program decides. Only POSIX `sh` tools (`getconf` or `ldd`, `sed`) and numbers are used.
"""
const GLIBC_CHECK_TEMPLATE = raw"""
glibc_have=$(getconf GNU_LIBC_VERSION 2>/dev/null | sed -n 's/^glibc //p')
[ -n "$glibc_have" ] || glibc_have=$(ldd --version 2>/dev/null | sed -n '1s/.* //p')
case "$glibc_have" in
    [0-9]*.[0-9]*)
        glibc_major=${glibc_have%%.*}
        glibc_minor=${glibc_have#*.}
        glibc_minor=${glibc_minor%%[!0-9]*}
        case "$glibc_major" in
            *[!0-9]*) ;;
            *)
                if [ "$glibc_major" -lt @MAJOR@ ] ||
                    { [ "$glibc_major" -eq @MAJOR@ ] && [ "$glibc_minor" -lt @MINOR@ ]; }
                then
                    echo "BAYSOL needs glibc @MAJOR@.@MINOR@ or newer;" \
                        "this system has glibc $glibc_have. Nothing was unpacked." >&2
                    exit 1
                fi
                ;;
        esac
        ;;
esac
"""

"""
    glibc_check(minimum = Platform.MIN_VERSIONS.system.glibc) -> String

The part of the `.run` header that checks the glibc version before anything is unpacked:
[`GLIBC_CHECK_TEMPLATE`](@ref) with the major and minor numbers of `minimum` filled in.
The minimum defaults to the table's glibc of a user's system.

# Returns
The `sh` text.

# Exceptions
None.
"""
function glibc_check(minimum::VersionNumber = Platform.MIN_VERSIONS.system.glibc)::String
    return replace(
        GLIBC_CHECK_TEMPLATE,
        "@MAJOR@" => string(minimum.major),
        "@MINOR@" => string(minimum.minor),
    )
end

"""
The text a Linux `.run` file starts with: a POSIX `sh` script, then the tar archive of the
SquashFS image follows as binary data. `@SKIP@` stands for the byte length of the script
itself ([`linux_run_header`](@ref)); the script ends with `exit`, so `sh` never reads the
payload. It needs `sh` and the programs of [`RUN_TOOLS`](@ref) (`tar`, `tail`, FUSE);
before anything is unpacked the script checks the FUSE device ([`fuse_device_check`](@ref))
and the programs (`Platform.sh_missing_tools`, generated into `@MISSING_TOOLS@`): a missing
one is named with the install command of the package manager of the machine, offered at a
terminal, and the script stops (status 1) when it is still missing. After a successful
unpack it runs
`<dir>/baysol/baysol setup --installer` in the foreground (the setup wizard, in the terminal
the script has), waits for it to exit and removes the file only when it exited with status 0
(setup accepted). `--no-setup` skips the wizard and removes the file at once; `--keep`
never removes it. A failed unpack starts no wizard and keeps the file; so do the statuses
23 (cancelled), 22 (uninstalled), 130, 1, a crash or a signal of the wizard. A folder DIR
that already holds `baysol` exits with status 4 before anything is unpacked or written
(the earlier install is left alone), as the Windows installer does.
"""

const LINUX_RUN_HEADER = raw"""
#!/bin/sh
# BAYSOL self-extracting package: this script, then @PAYLOAD@.
# Usage: sh FILE [--keep] [--no-setup] [DIR]     (needs @NEEDS@)
# Started without a terminal (a file manager) in a graphical session, it opens the
# default terminal ($TERMINAL, xdg-terminal-exec, x-terminal-emulator, gio launch) and
# runs itself there; BAYSOL_IN_TERMINAL stops a second relaunch.
skip=@SKIP@
self=$0
[ -f "$self" ] || { echo "cannot find $self; start it as: sh FILE" >&2; exit 1; }
@LIBC_CHECK@

# a string as a .desktop Exec argument: quoted, with % and the Exec and file escapes
dq() { printf '"%s"' "$(printf '%s' "$1" | sed -e 's/%/%%/g' \
    -e 's/[\\"`$]/\\&/g' -e 's/\\/\\\\/g')"; }

launch() {
    BAYSOL_IN_TERMINAL=1; export BAYSOL_IN_TERMINAL
    if [ -n "$TERMINAL" ] && command -v "$TERMINAL" >/dev/null 2>&1; then
        "$TERMINAL" -e env BAYSOL_RUN_WAIT=1 sh "$self" "$@" && return 0
    fi
    if command -v xdg-terminal-exec >/dev/null 2>&1; then
        xdg-terminal-exec env BAYSOL_RUN_WAIT=1 sh "$self" "$@" && return 0
    fi
    if command -v x-terminal-emulator >/dev/null 2>&1; then
        x-terminal-emulator -e env BAYSOL_RUN_WAIT=1 sh "$self" "$@" && return 0
    fi
    if command -v gio >/dev/null 2>&1 && tmpd=$(mktemp -d); then
        desk=$tmpd/baysol-install.desktop
        exec_line="env BAYSOL_IN_TERMINAL=1 BAYSOL_RUN_WAIT=1 sh $(dq "$self")"
        for a in "$@"; do exec_line="$exec_line $(dq "$a")"; done
        printf '%s\n' '[Desktop Entry]' 'Type=Application' 'Name=BAYSOL install' \
            'Terminal=true' "Exec=$exec_line" > "$desk"
        chmod +x "$desk"
        gio launch "$desk"; st=$?
        rm -rf "$tmpd"
        [ "$st" = 0 ] && return 0
    fi
    return 1
}

if [ ! -t 0 ] && [ ! -t 1 ] && [ -z "$BAYSOL_IN_TERMINAL" ] &&
    { [ -n "$DISPLAY" ] || [ -n "$WAYLAND_DISPLAY" ]; }; then
    case $self in /*) ;; *) self=$PWD/$self ;; esac
    if launch "$@"; then exit 0; fi
    msg="no terminal could be opened for $self; run it in a terminal: sh $self"
    echo "$msg" >> "${HOME:-.}/baysol-install.log"
    echo "$msg" >&2
    exit 1
fi

unpack() {
    keep=0
    nosetup=0
    dir=${HOME:-.}/.local/opt
    while [ $# -gt 0 ]; do
        case $1 in
            -h|--help)
                echo "usage: sh $self [--keep] [--no-setup] [DIR]"
                echo "Unpacks the folder baysol into DIR (default: $dir),"
                echo "then runs the BAYSOL setup; the file removes itself when the setup"
                echo "was accepted. --no-setup skips the setup and removes the file at"
                echo "once; --keep never removes it."
                echo "By hand: tail -c +$((skip+1)) $self | tar @TARX@"
                return 0 ;;
            --keep) keep=1 ;;
            --no-setup) nosetup=1 ;;
            *) dir=$1 ;;
        esac
        shift
    done
@FUSE_DEVICE@
@MISSING_TOOLS@
    if [ -e "$dir/baysol" ]; then
        echo "$dir/baysol already exists: run its setup (Uninstall) or remove it," \
            "then install again." >&2
        return 4
    fi
    mkdir -p -- "$dir" || return 1
    if ! tail -c +$((skip+1)) "$self" | tar @TARXF@ - -C "$dir"; then
        echo "unpacking failed; $self is kept" >&2
        return 1
    fi
    echo "unpacked into $dir/baysol"
    # -x is false also for an executable file on a file system mounted noexec
    if [ -f "$dir/baysol/baysol" ] && [ ! -x "$dir/baysol/baysol" ]; then
        echo "programs cannot be run from $dir (a file system mounted noexec?);" \
            "unpack into another folder. $self is kept" >&2
        return 1
    fi
    if [ "$nosetup" != 1 ]; then
        "$dir/baysol/baysol" setup --installer; st=$?
        if [ "$st" != 0 ]; then
            echo "the setup did not finish (status $st); $self is kept" >&2
            return "$st"
        fi
    fi
    if [ "$keep" = 1 ]; then
        echo "kept $self"
    elif rm -f -- "$self"; then
        echo "removed $self"
    else
        echo "could not remove $self (its folder is read-only?): delete it by hand" >&2
    fi
    echo "start BAYSOL with: $dir/baysol/baysol"
    return 0
}

unpack "$@"; rc=$?
# relaunched in a terminal by the code above: keep the window until the user has read it
if [ -n "$BAYSOL_RUN_WAIT" ]; then
    printf 'Press Enter to close this window. '; read _; rc=0
fi
exit $rc
"""

"""
    linux_run_header(template = LINUX_RUN_HEADER) -> String

`template` with `@SKIP@` replaced by the decimal byte length of the result (a fixed point:
the number is part of the length; no zero padding, which `sh` would read as octal). The
payload is a plain tar archive of the folder `baysol` (the SquashFS image is compressed
already) with the mount launcher (needs `tar`, `tail` and FUSE). `device` is the FUSE
device the header checks (a test uses a file for it).

# Exceptions
`ToolError` when `template` has no `@SKIP@` or the length does not settle.
"""
function linux_run_header(
    template::AbstractString = LINUX_RUN_HEADER;
    device::AbstractString = "/dev/fuse",
    arch::Symbol = Platform.arch(),
    loader::Union{AbstractString,Nothing} = Platform.glibc_loader(arch),
)::String
    need(occursin("@SKIP@", template), "the .run header has no @SKIP@ placeholder")
    template = replace(
        template,
        "@LIBC_CHECK@" =>
            arch_check(arch) * LINUX_LIBC_CHECK * glibc_check() * loader_check(loader),
        "@FUSE_DEVICE@" => fuse_device_check(device),
        "@MISSING_TOOLS@" =>
            Platform.sh_missing_tools(
                RUN_TOOLS;
                leave = "return 1",
                offer = true,
                needs = RUN_NEEDS,
            ),
        "@PAYLOAD@" => "a gzipped tar archive of the SquashFS image and its launcher",
        "@NEEDS@" => "sh, tail, tar, gzip and FUSE",
        "@TARX@" => "-xz",
        "@TARXF@" => "-xzf",
    )
    n = 0
    for _ in 1:10
        text = replace(template, "@SKIP@" => string(n))
        m = ncodeunits(text)
        m == n && return text
        n = m
    end
    need(false, "the length of the .run header does not settle")
end

"""
    write_run(run_file, payload; device, loader)

Writes the self-extracting `run_file`: [`linux_run_header`](@ref) followed by the bytes of
the tar archive `payload`, mode 755.
"""
function write_run(
    run_file::AbstractString,
    payload::AbstractString;
    device::AbstractString = "/dev/fuse",
    loader::Union{AbstractString,Nothing} = Platform.glibc_loader(),
)
    header = linux_run_header(; device, loader)
    open(run_file, "w") do io
        write(io, header)
        open(p -> write(io, p), payload)
    end
    chmod(run_file, 0o755)
    return
end

"""
The launcher of the `squashfs` `.run`, installed as `<dir>/baysol/baysol` next to
`baysol.sqsh` (the SquashFS image of the program) and `squashfuse`. The program is not
unpacked: for the length of a run the image is mounted through FUSE (`squashfuse`, no root)
on a folder `m.<pid>` of the user's runtime folder and unmounted at exit (also after a
signal). Before it mounts, it looks for stale mounts of runs that are gone (their process
has ended, or the mount is broken and cannot be read) and unmounts them. The program writes
nothing into its own folder. `BAYSOL_LAUNCHER_DIR` tells the setup wizard where the
launcher lives, so that menu entries and links name it and not the temporary mount.
"""
const LINUX_SQUASH_LAUNCHER_TEMPLATE = raw"""
#!/bin/sh
# BAYSOL launcher: mounts the SquashFS image of the program for this run, unmounts at exit.
here=$(cd "$(dirname "$0")" && pwd -P) || exit 1
img=$here/baysol.sqsh
fuse=$here/squashfuse
fuse4=$here/squashfuse-fuse4
root=${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/baysol-$(id -u)

# unmounts $1: the plain way first, then a lazy detach (something still holds it)
unmount() {
    for flags in "-u" "-u -z"; do
        for tool in fusermount3 fusermount; do
            command -v "$tool" >/dev/null 2>&1 || continue
            # shellcheck disable=SC2086
            "$tool" $flags -- "$1" 2>/dev/null && return 0
        done
    done
    return 1
}

# the mounts of runs that are gone (killed, crashed): the folder m.<pid> of a process that
# ended, or whose mount is broken (it cannot be read: "Transport endpoint is not connected")
clean_stale() {
    [ -d "$root" ] || return 0
    for d in "$root"/m.*; do
        [ -d "$d" ] || continue
        pid=${d##*/m.}
        if kill -0 "$pid" 2>/dev/null && ls "$d" >/dev/null 2>&1; then
            continue
        fi
        unmount "$d"
        rmdir "$d" 2>/dev/null
    done
}

[ -f "$img" ] && [ -f "$fuse" ] || { echo "baysol: $img or $fuse is missing" >&2; exit 1; }
[ -x "$fuse" ] || {
    echo "baysol: cannot run programs from $here (a file system mounted noexec?)" >&2
    exit 1
}
# two builds, one per major version of libfuse3 (.so.3, .so.4): the first that loads
# (a program that cannot run ends with 126 or 127; its usage text with any other status,
# squashfuse's is 254) mounts the image
mounter=
for cand in "$fuse" "$fuse4"; do
    [ -x "$cand" ] || continue
    "$cand" -h >/dev/null 2>&1
    rc=$?
    [ "$rc" -ne 126 ] && [ "$rc" -ne 127 ] && { mounter=$cand; break; }
done
mkdir -p "$root" && chmod 700 "$root" || { echo "baysol: cannot make $root" >&2; exit 1; }
clean_stale
mnt=$root/m.$$
mkdir "$mnt" || { echo "baysol: cannot make $mnt" >&2; exit 1; }

cleanup() {
    trap - EXIT
    n=0
    while [ "$n" -lt 20 ]; do
        unmount "$mnt" && break
        n=$((n + 1))
        sleep 0.1
    done
    rmdir "$mnt" 2>/dev/null
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

if [ -z "$mounter" ]; then
    # the loader's own words: which library is missing
    "$fuse" -h >&2
    echo "baysol: squashfuse cannot start; the message above says why (usually FUSE is" \
        "missing: install fuse3)" >&2
    exit 1
fi
if ! "$mounter" -o ro "$img" "$mnt"; then
    echo "baysol: cannot mount $img; the message above says why" >&2
    command -v fusermount3 >/dev/null 2>&1 || command -v fusermount >/dev/null 2>&1 ||
        echo "baysol: FUSE is needed: install fuse3 (fusermount3)" >&2
    [ -e /dev/fuse ] ||
        echo "baysol: there is no /dev/fuse (a container without FUSE access?)" >&2
@FUSE_HINT@
    exit 1
fi
BAYSOL_LAUNCHER_DIR=$here "$mnt/baysol" "$@"
exit $?
"""

"""
    LAUNCHER_FUSE_HINT

The `sh` text that names the install command of `fuse3` for the launcher, from the
package table ([`Platform.sh_missing_tools`](@ref) with no offer: the launcher
prints the command and never runs it). It prints nothing when `fusermount3` and the
FUSE library are there. It ends the launcher with status 1 when `fuse3` is missing.
"""
const LAUNCHER_FUSE_HINT = Platform.sh_missing_tools(
    ["fuse3"]; leave = "exit 1", offer = false,
    needs = "the launcher needs FUSE (fusermount3, libfuse3)")

"The launcher of `LINUX_SQUASH_LAUNCHER_TEMPLATE` with `LAUNCHER_FUSE_HINT` filled in."
const LINUX_SQUASH_LAUNCHER =
    replace(LINUX_SQUASH_LAUNCHER_TEMPLATE, "@FUSE_HINT@" => LAUNCHER_FUSE_HINT)
