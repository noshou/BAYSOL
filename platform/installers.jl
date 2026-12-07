# SPDX-License-Identifier: LGPL-3.0-or-later

# `Platform`: the shell texts of the Linux and macOS installers, from the tables.

# ---- the install hint of the Linux `.run` header (POSIX sh, generated from the tables)

# What the Linux header knows: every Linux manager but the two for apps.
const SH_MANAGERS = Tuple(m for m in MANAGERS[:linux] if !(m in (:flatpak, :snap)))

"""
The managers whose command the header offers to run (root, no build, no profile of its
own); every other manager only prints the command. The `offer` column of `MANAGER_TABLE`.
"""
const SH_OFFER_MANAGERS = Tuple(r.manager for r in MANAGER_TABLE if r.offer)

"""
The programs a table tool is found by when they are not named like the tool; the tool is
there when one of them is on the `PATH` (`fuse3`: its helper `fusermount3`).
"""
const TOOL_PROGRAMS = Dict("fuse3" => ["fusermount3"])

"""
The shared libraries a table tool needs besides its programs, as `grep -E` patterns of the
file names (`fuse3`: the `libfuse3` of the `squashfuse` the `.run` carries, whichever
major version the distribution has; `libatomic`: the library of `baysol-tui`). The tool
is there when its programs are on the `PATH` and one pattern is found by `have_lib`.
"""
const TOOL_LIBRARIES =
    Dict("fuse3" => ["libfuse3\\.so\\.[34]"], "libatomic" => ["libatomic\\.so\\.1"])

const SH_MISSING_TEMPLATE = raw"""
have_lib() {
    PATH="$PATH:/sbin:/usr/sbin" ldconfig -p 2>/dev/null | grep -q -E "$1" && return 0
    for d in /lib /lib64 /usr/lib /usr/lib64 /usr/lib/*-linux-gnu /lib/*-linux-gnu; do
        ls "$d" 2>/dev/null | grep -q -E "^$1" && return 0
    done
    return 1
}
have_tool() {
    case $1 in
@ALIASES@
        *) command -v "$1" >/dev/null 2>&1 ;;
    esac
}
find_missing() {
    missing=
    for t in @TOOLS@; do have_tool "$t" || missing="$missing $t"; done
}
find_missing
if [ -n "$missing" ]; then
    # the system says which manager it has: the programs found; of several, the one whose
    # database installed the shell
    found=
@PROGRAMS@
    owns() {
        case $1 in
@OWNERS@
            *) false ;;
        esac >/dev/null 2>&1
    }
    manager=
    count=0
    for m in $found; do count=$((count+1)); done
    if [ "$count" -gt 1 ]; then
        shell=$(command -v sh)
        shell=$(readlink -f "$shell" 2>/dev/null || echo "$shell")
        for m in $found; do
            if owns "$m" "$shell" || owns "$m" "${shell#/usr}"; then manager=$m; break; fi
        done
    fi
    if [ -z "$manager" ]; then
        for m in $found; do manager=$m; break; done
    fi
    pkgs=; cmd=; admin=0; refresh=
    for t in $missing; do
        case $manager:$t in
@PACKAGES@
        esac
    done
    case $manager in
@COMMANDS@
    esac
    echo "missing:$missing (@NEEDS@)" >&2
    if [ -n "$cmd" ] && [ -n "$pkgs" ]; then
        sudo=; noroot=0
        if [ "$admin" = 1 ] && [ "$(id -u 2>/dev/null)" != 0 ]; then
            if command -v sudo >/dev/null 2>&1; then sudo="sudo "
            elif command -v doas >/dev/null 2>&1; then sudo="doas "
            else noroot=1; fi
        fi
        line=$sudo$cmd$pkgs
        [ -z "$refresh" ] || line="$sudo$refresh && $line"
        if [ "$noroot" = 1 ]; then
            echo "there is no sudo or doas here; an administrator has to run, as root:" >&2
            echo "    $line" >&2
        else
            echo "install them with: $line" >&2
@OFFER@
        fi
    else
        echo "install the packages that provide:$missing" >&2
    fi
    if [ -n "$missing" ]; then
        echo "still missing:$missing" >&2
        @LEAVE@
    fi
fi
"""

# The offer to run the install command: only at a terminal, only for `SH_OFFER_MANAGERS`,
# the answer Enter takes yes; afterwards the tools are looked for again.
const SH_OFFER_TEMPLATE = raw"""
        case $manager in
            @OFFERED@)
                if [ -t 0 ] && [ -t 2 ]; then
                    printf 'Install them now with that command? [Y/n] ' >&2
                    read -r reply
                    case $reply in
                        ""|y|Y|yes|Yes|YES)
                            # a failed refresh (one broken source) does not stop the try
                            [ -z "$refresh" ] || $sudo$refresh
                            if $sudo$cmd$pkgs; then find_missing; fi ;;
                    esac
                fi ;;
        esac"""

"""
    sh_missing_tools(tools; leave = "exit 1", offer = false, needs) -> String

POSIX `sh` text that checks that the programs `tools` (ids of [`package_tools`](@ref))
are on the `PATH` and, when some are not, prints their names and the install command of
the detected manager (the decision of [`package_managers`](@ref): the manager programs
on the `PATH`, and of several the one whose database installed the shell) and runs
`leave`. A tool whose program is named otherwise is found by [`TOOL_PROGRAMS`](@ref)
(`fuse3`: `fusermount3`). `needs` is the reason in the message. With `offer`, at a
terminal and for the managers of [`SH_OFFER_MANAGERS`](@ref), the text asks "Install
them now with that command? [Y/n]" (Enter is yes), runs the printed command, and looks
for the tools again: `leave` runs only when some are still missing (the answer no, no
terminal, a failed command, any other manager).
"""
function sh_missing_tools(tools;
    leave::AbstractString = "exit 1", offer::Bool = false,
    needs::AbstractString = "the unpack needs " * join(tools, " "))::String
    aliases = String[]
    for t in tools
        parts = String[]
        haskey(TOOL_PROGRAMS, t) && push!(parts,
            join(["command -v $p >/dev/null 2>&1" for p in TOOL_PROGRAMS[t]], " || "))
        haskey(TOOL_LIBRARIES, t) && push!(parts,
            join(["have_lib '$r'" for r in TOOL_LIBRARIES[t]], " || "))
        isempty(parts) || push!(aliases, "        $t) " * join(parts, " && ") * " ;;")
    end
    # `program:manager` pairs for the loop that looks for them
    pairs = ["$(MANAGER_PROGRAMS[m]):$m" for m in SH_MANAGERS]
    programs = [
        "    for p in " * join(pairs, " ") * "; do",
        "        command -v \"\${p%:*}\" >/dev/null 2>&1 && found=\"\$found \${p#*:}\"",
        "    done",
    ]
    owners = [
        "            $m) $(join(OWNER_QUERIES[m], " ")) \"\$2\" ;;" for
        m in SH_MANAGERS if haskey(OWNER_QUERIES, m)
    ]
    packages = String[]
    for m in SH_MANAGERS, t in tools
        names = package_names(t, m)
        names === nothing && continue
        names = m == :nix ? "nixpkgs#" .* names : names
        push!(packages, "            $m:$t) pkgs=\"\$pkgs $(join(names, " "))\" ;;")
    end
    commands = String[]
    for m in SH_MANAGERS
        head = join(INSTALL_SHAPES[m][1], " ")
        push!(
            commands,
            "        $m) cmd=\"$head\"; " *
            "admin=$(m in ADMIN_MANAGERS ? 1 : 0); " *
            "refresh=\"$(get(REFRESH_COMMANDS, m, ""))\" ;;",
        )
    end
    offered = replace(SH_OFFER_TEMPLATE, "@OFFERED@" => join(SH_OFFER_MANAGERS, "|"))
    return replace(SH_MISSING_TEMPLATE,
        "@OFFER@" => offer ? offered : "", "@ALIASES@" => join(aliases, "\n"),
        "@NEEDS@" => needs,
        "@TOOLS@" => join(tools, " "), "@LEAVE@" => leave,
        "@OWNERS@" => join(owners, "\n"), "@PROGRAMS@" => join(programs, "\n"),
        "@PACKAGES@" => join(packages, "\n"), "@COMMANDS@" => join(commands, "\n"))
end

# ---- the package managers of the macOS installer (zsh, generated from the tables)

"Where a macOS manager lives when it is not on the `PATH` (an app started from Finder)."
const MACOS_MANAGER_HOMES = Dict(
    :brew => ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"],
    :port => ["/opt/local/bin/port"],
)

"The folder of Homebrew's official scripts, read from the command of `bootstrap(:macos)`."
function homebrew_scripts_url()::String
    command = join(bootstrap(:macos).command, " ")
    m = match(r"https://[^\s)]*/HEAD(?=/install\.sh)", command)
    m === nothing && error("no Homebrew script URL in bootstrap(:macos)")
    return m.match
end

# A word of a command in zsh text: as it is when it has no special character.
zsh_word(w::AbstractString) =
    occursin(r"^[A-Za-z0-9_./=+@:-]+$", w) ? String(w) :
    "'" * replace(w, "'" => "'\\''") * "'"

"""
    zsh_macos_managers(tools) -> String

zsh text for the macOS installer: `pm_known` (the managers of macOS in the order of
preference), `brew_url` (the folder of Homebrew's official scripts), `pm_path MANAGER`
(prints where the manager is, on the `PATH` or in its usual folders) and
`pm_command MANAGER TOOL` (sets the array `pm_cmd` to the install command of the table
for `tool`, `sudo` first for a manager that needs administrator rights, the program as
`"\$brew_bin"`, `"\$port_bin"`; fails when the manager has no package for `tool`).
"""
function zsh_macos_managers(tools)::String
    managers = MANAGERS[:macos]
    out = ["pm_known=($(join(managers, ' ')))", "brew_url=\"$(homebrew_scripts_url())\"",
        "pm_path() {", "    local b", "    case \$1 in"]
    for m in managers
        push!(
            out,
            "        $m) set -- $(MANAGER_PROGRAMS[m]) " *
            join(MACOS_MANAGER_HOMES[m], ' ') * " ;;",
        )
    end
    append!(
        out,
        ["    esac",
            "    b=\$(command -v \$1) && [[ -n \$b ]] && { print -r -- \"\$b\"; return 0 }",
            "    shift", "    for b in \"\$@\"; do",
            "        [[ -e \$b ]] && { print -r -- \"\$b\"; return 0 }", "    done",
            "    return 1", "}", "pm_command() {", "    pm_cmd=()", "    case \$1:\$2 in"],
    )
    for m in managers, t in tools
        cmds = install_commands(t, m)
        isempty(cmds) && continue
        cmd = only(cmds)
        words = [["\"\$$(m)_bin\""]; zsh_word.(cmd[2:end])]
        m in ADMIN_MANAGERS && pushfirst!(words, "sudo")
        push!(out, "        $m:$t) pm_cmd=($(join(words, ' '))) ;;")
    end
    append!(
        out,
        ["    esac", "    (( \$#pm_cmd )) || return 1",
            "    (( EUID == 0 )) && [[ \$pm_cmd[1] == sudo ]] && shift pm_cmd",
            "    return 0", "}"],
    )
    return join(out, "\n")
end
