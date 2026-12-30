# SPDX-License-Identifier: GPL-3.0-or-later

# The guest: shell text (pure) of the steps, wsl.conf, the home listing, checks.

# --- the guest: shell text (pure)

const GUEST_DIR = "/opt/cleanroom"
const GUEST_HOME = "/home/tester"
const GUEST_PATH =
    "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:" *
    "/root/.nix-profile/bin:/nix/var/nix/profiles/default/bin"

"The shell word of `s`, single-quoted."
sq(s::AbstractString) = "'" * replace(s, "'" => "'\\''") * "'"

"A command that runs with an empty environment and the home `home`: nothing of the
machine's own (JULIA_DEPOT_PATH, DISPLAY, the Windows PATH) reaches it."
clean_env(home::AbstractString) =
    "env -i HOME=" * sq(home) * " PATH=" * GUEST_PATH * " BAYSOL_IN_TERMINAL=1"

"""
    expected_install(manager, tools) -> String

The install command the header of the `.run` prints for the missing `tools`: the packages of
each tool for `manager` (the package table), in the manager's own shape.
"""
function expected_install(manager::Symbol, tools)::String
    names = String[]
    for tool in tools
        n = Platform.package_names(String(tool), manager)
        n === nothing || append!(names, n)
    end
    return join(Platform.install_words(manager, names), " ")
end

"""
The `sh` function `walk DIR`: prints every entry below `DIR`, hidden ones too, without
following links. Plain shell, because a bare system may have no `find`.
"""
const SH_WALK =
    "walk() { for e in \"\$1\"/* \"\$1\"/.[!.]*; do " *
    "[ -e \"\$e\" ] || [ -L \"\$e\" ] || continue; printf '%s\\n' \"\$e\"; " *
    "if [ -d \"\$e\" ] && [ ! -L \"\$e\" ]; then ( walk \"\$e\" ); fi; done; }"

"The root step that makes the tester user and the installer folder."
function prepare_script(t)::String
    # the guest says which tool it has: no list of distributions here
    # an image with neither tool gets the two lines by hand
    adduser =
        "if command -v useradd >/dev/null 2>&1; then useradd -m tester; " *
        "elif command -v adduser >/dev/null 2>&1; then adduser -D tester; " *
        "else echo tester:x:1000:1000::$GUEST_HOME:/bin/sh >>/etc/passwd && " *
        "echo tester:x:1000: >>/etc/group && mkdir -p $GUEST_HOME && " *
        "chown 1000:1000 $GUEST_HOME; fi"
    return join(
        [
            "id -u tester >/dev/null 2>&1 || { $adduser; }",
            "mkdir -p " * GUEST_DIR,
            # an image may ship /tmp closed: a running system opens it at boot
            "mkdir -p /tmp && chmod 1777 /tmp",
            # and links the mount table: a container image may hold an empty file, which
            # makes `fusermount3` run a `mount` that the image does not have
            "ln -sfn /proc/self/mounts /etc/mtab",
        ], "\n")
end

"""
    wsl_conf_script(; wslhost = Platform.iswsl()) -> String

The shell line that writes the `wsl.conf` keeping the Windows PATH (and, on a Windows
host, the interop) out of a clean distribution. On a WSL host the interop stays on: the
`binfmt_misc` entry of Windows programs is shared by every distribution of the VM, so a
distribution that disables it removes it for the host too, and the host's next `wsl.exe`
fails with "Exec format error". No Windows folder is on the guest PATH either way.
"""
function wsl_conf_script(; wslhost::Bool = Platform.iswsl())
    enabled = wslhost ? "" : "enabled=false\\n"
    return "printf '[interop]\\n" * enabled * "appendWindowsPath=false\\n' > /etc/wsl.conf"
end

"The shell line that lists the tester's home (for the before and after check)."
listing_script() = SH_WALK * "\nwalk " * GUEST_HOME

"A check that wants exit code `code` and every marker of `markers` in the output."
function want(code::Int, markers::Vector{String} = String[])
    return function (c::Int, text::AbstractString)
        bad = String[]
        c == code || push!(bad, "exit $c, not $code")
        for m in markers
            occursin(m, text) || push!(bad, "no \"$m\" in the output")
        end
        isempty(bad) && return (true, "exit $code")
        return (false, join(bad, "; "))
    end
end

"""
    retry_script(body; attempts = 5, pause = 45) -> String

Shell text that runs `body` until the last command of it exits 0, at most `attempts`
times and `pause` seconds apart, then exits with the status of the last try. A package
repository of a rolling distribution can be out of sync for a short time (openSUSE
Tumbleweed: a metadata file "not found on medium"). A repository that stays broken still
fails the step.
"""
function retry_script(body::AbstractString; attempts::Integer = 5, pause::Real = 45)::String
    return join(
        [
            "try=1",
            "while :; do",
            body,
            "rc=\$?",
            "[ \$rc -eq 0 ] && exit 0",
            "[ \$try -ge $attempts ] && exit \$rc",
            "try=\$((try + 1))",
            "echo \"RETRY \$try of $attempts: the package repository gave an error\"",
            "sleep $pause",
            "done",
        ],
        "\n",
    )
end

"""
    scenario(target; installer, workload, project) -> Vector{Step}

The steps of a Linux target on a cold system. `installer` and `workload` are the guest
paths of the copies (`/mnt/c/...` in WSL). The steps:
(a) the .run without fuse3 exits 1 with the install command and unpacks nothing;
(b) what the header names is installed as root (the printed command, run as printed) and
    the .run unpacks with
    `--keep --no-setup`;
(c) `baysol version` in an empty home with no JULIA_DEPOT_PATH: the first and the next
    run, timed;
(d) `baysol-tui --help`, then the short fit (`baysol run`, few draws) when a workload is
    given;
(e) the install is removed; the home must list as it did before.
(h) the image is mounted by hand with ro,nodev,nosuid and holds no device node and no
    set-id file;
(f)/(g) on copies of the .run: without --keep it removes itself after the install, with
--keep it stays. The wizard path (`baysol setup --installer`, a terminal) is not run here.
A musl target runs only the glibc check: the .run must stop and name glibc.
"""
function scenario(t; installer::AbstractString, workload = nothing,
    project::AbstractString = "SASDMJ9")::Vector{Step}
    name = basename(installer)
    guest = GUEST_DIR * "/" * name
    dir = GUEST_HOME * "/baysol-clean"
    bin = dir * "/baysol/baysol"
    copies = [
        Step("copy the installer", "root",
            "mkdir -p " * GUEST_DIR * "\ncp -- " * sq(installer) * " " * sq(guest) *
            "\nchmod 0644 " * sq(guest),
            want(0), ""),
    ]
    if workload !== nothing
        push!(
            copies,
            Step("copy the workload", "root",
                "mkdir -p " * GUEST_DIR * "/workload\ncp -r -- " *
                sq(workload * "/" * project) * " " * sq(GUEST_DIR * "/workload/" * project),
                want(0), ""),
        )
    end
    prep = Step("prepare the tester user", "root", prepare_script(t), want(0), "")
    if refused(t)
        return [prep; copies;
            Step("(refuse) the .run stops and names glibc", "tester",
                clean_env(GUEST_HOME) * " sh " * sq(guest) * " " * sq(dir) *
                " </dev/null; rc=\$?\ntest -e " * sq(dir) *
                " && echo UNPACKED\nexit \$rc",
                function (c, text)
                    occursin("UNPACKED", text) && return (false, "the .run unpacked")
                    c != 0 && occursin(r"glibc"i, text) &&
                        return (true, "exit $c, names glibc")
                    return (false, "exit $c, glibc not named")
                end, "")]
    end
    before = Ref("")
    home_before = Step("home before the install", "tester", listing_script(),
        function (c, text)
            before[] = text
            return c == 0 ? (true, "listed") : (false, "exit $c")
        end, "")
    a = Step("(a) the .run without fuse3 stops", "tester",
        clean_env(GUEST_HOME) * " sh " * sq(guest) * " " * sq(dir) *
        " </dev/null; rc=\$?\ntest -e " * sq(dir) * " && echo UNPACKED\nexit \$rc",
        function (c, text)
            occursin("UNPACKED", text) && return (false, "the .run unpacked")
            m = match(r"missing:([^\n(]*)", text)
            m === nothing && return (false, "exit $c; no \"missing:\" line")
            if t.manager === :unknown
                said = c == 1 && occursin("install the packages that provide:", text)
                return said ? (true, "exit 1, names:" * m.captures[1]) :
                       (false, "exit $c; the missing tools are not asked for")
            end
            cmd = expected_install(t.manager, split(strip(m.captures[1])))
            c == 1 && occursin(cmd, text) && return (true, "exit 1, names: $cmd")
            return (false, "exit $c; the install command \"$cmd\" is not named")
        end, "")
    b_update = hasproperty(t, :refresh) ? t.refresh * "\n" : ""
    # (b) as root (the user's permission): the command the header printed, whatever
    # packages it names, run as printed (without `sudo`: a bare system has none)
    b_manual = Step("(b) install by the system's own means, as root", "root",
        b_update * (hasproperty(t, :provide) ? t.provide : "false"), want(0), "")
    b_install = Step("(b) install what the .run names, as root", "root",
        join(
            [
                "probe=/tmp/cleanroom-probe",
                "out=\$(BAYSOL_IN_TERMINAL=1 sh " * sq(guest) *
                " \"\$probe\" </dev/null 2>&1); rc=\$?",
                "printf '%s\\n' \"\$out\"",
                "rm -rf \"\$probe\"",
                "[ \$rc -eq 0 ] && exit 0",
                "cmd=\$(printf '%s\\n' \"\$out\" | " *
                "sed -n 's/^install them with: //p' | head -n 1)",
                "cmd=\${cmd#sudo }",
                "[ -n \"\$cmd\" ] || { echo 'NO INSTALL COMMAND'; exit 1; }",
                retry_script(b_update * "echo \"RUN: \$cmd\"\nsh -c \"\$cmd\""),
            ],
            "\n",
        ),
        want(0), "")
    b = Step("(b) the .run unpacks with --keep --no-setup", "tester",
        clean_env(GUEST_HOME) * " sh " * sq(guest) * " --keep --no-setup " * sq(dir) *
        " </dev/null",
        want(0, ["unpacked into"]), "")
    # (f)/(g): the installer deletes itself after a successful install without --keep, and
    # keeps itself with --keep. Each runs on a copy in the tester's home: the file in
    # GUEST_DIR belongs to root, and the tester could neither delete nor keep a test of it.
    self = GUEST_HOME * "/selfdelete"
    f_copy = self * "/one/" * name
    f = Step("(f) the .run without --keep removes itself", "tester",
        join(
            [
                "rm -rf " * sq(self) * " && mkdir -p " * sq(self * "/one"),
                "cp -- " * sq(guest) * " " * sq(f_copy),
                clean_env(GUEST_HOME) * " sh " * sq(f_copy) * " --no-setup " *
                sq(self * "/one/out") * " </dev/null; rc=\$?",
                "test -e " * sq(f_copy) * " && echo STILL-THERE || echo GONE",
                "echo \"RC \$rc\"",
                "rm -rf " * sq(self),
            ], "\n"),
        function (c, text)
            occursin("STILL-THERE", text) && return (false, "the installer is still there")
            occursin("GONE", text) && occursin(r"RC 0\b", text) &&
                return (true, "removed itself after the install (exit 0)")
            return (false, "exit $c; the installer was not removed")
        end, "")
    g_copy = self * "/two/" * name
    g = Step("(g) the .run with --keep keeps itself", "tester",
        join(
            [
                "rm -rf " * sq(self) * " && mkdir -p " * sq(self * "/two"),
                "cp -- " * sq(guest) * " " * sq(g_copy),
                clean_env(GUEST_HOME) * " sh " * sq(g_copy) * " --keep --no-setup " *
                sq(self * "/two/out") * " </dev/null; rc=\$?",
                "test -e " * sq(g_copy) * " && echo KEPT || echo MISSING",
                "echo \"RC \$rc\"",
                "rm -rf " * sq(self),
            ], "\n"),
        function (c, text)
            occursin("MISSING", text) &&
                return (false, "--keep did not keep the installer")
            occursin("KEPT", text) && occursin(r"RC 0\b", text) &&
                return (true, "kept (exit 0)")
            return (false, "exit $c; no KEPT line")
        end, "")
    c_script = join(
        [
            "EH=\$(mktemp -d)",
            "for i in first next; do",
            "  s=\$(date +%s%N)",
            # the output goes into a variable: a helper process that outlives the run
            # (the mount of the image) can never write into the middle of the next line
            "  out=\$(env -i HOME=\"\$EH\" PATH=" * GUEST_PATH *
            " BAYSOL_IN_TERMINAL=1 " *
            sq(bin) * " version 2>&1); rc=\$?",
            "  e=\$(date +%s%N)",
            "  printf '%s\\n' \"\$out\"",
            "  echo \"TIME \$i \$(( (e - s) / 1000000 )) ms rc=\$rc\"",
            "done",
            "rm -rf \"\$EH\"",
        ], "\n")
    c = Step("(c) baysol version in an empty home", "tester", c_script,
        function (c, text)
            times = [m.captures for m in eachmatch(r"TIME (\w+) (\d+) ms rc=(\d+)", text)]
            length(times) == 2 || return (false, "exit $c; no two timed runs")
            all(x -> x[3] == "0", times) || return (false, "a version run failed")
            occursin(r"v\d", text) || return (false, "no version line")
            return (true, "first $(times[1][2]) ms, next $(times[2][2]) ms")
        end, "")
    # the TUI is inside the SquashFS image: the launcher reaches it as `baysol tui`
    d_tui = Step("(d) baysol tui --help", "tester",
        clean_env(GUEST_HOME) * " " * sq(bin) * " tui --help </dev/null",
        function (c, text)
            ok = c == 0 && occursin(r"BAYSOL v\d", text) && occursin("Usage:", text)
            return ok ? (true, "the title and Usage") : (false, "exit $c, no title")
        end, "")
    fit_skip =
        workload === nothing ?
        "no workload folder given (--workload DIR): the short fit did not run" : ""
    fit_dir = GUEST_HOME * "/fit-work"
    fit = Step("(d) short fit (baysol run)", "tester",
        join(
            [
                "rm -rf " * sq(fit_dir) * " && mkdir -p " * sq(fit_dir * "/runs") *
                " " * sq(fit_dir * "/home"),
                "cp -r -- " * sq(GUEST_DIR * "/workload/" * project) * " " *
                sq(fit_dir * "/" * project),
                # a home of its own: the caches of a fit are no leftover of the install
                clean_env(fit_dir * "/home") * " " * sq(bin) * " run " *
                sq(fit_dir * "/" * project) * " --temperature 20 --run-dir " *
                sq(fit_dir * "/runs") * " --n-adapt 100 --n-samples 300 --ladder off" *
                " </dev/null; rc=\$?",
                SH_WALK,
                "walk " * sq(fit_dir * "/runs") *
                " | while read -r f; do case \$f in *.xlsx) echo XLSX ;; esac; done",
                "rm -rf " * sq(fit_dir),
                "echo \"RUN \$rc\"",
            ], "\n"),
        function (c, text)
            crash = match(SMOKE_CRASH, text)
            crash === nothing || return (false, "a crash signature: " * crash.match)
            occursin(r"RUN 0", text) && occursin("XLSX", text) &&
                return (true, "the fit wrote its results")
            return (false, "exit $c; no results written")
        end, fit_skip)
    mnt = GUEST_HOME * "/mount-check"
    h = Step("(h) the image mounts ro,nodev,nosuid, no device or suid file", "tester",
        join(
            [
                "mkdir -p " * sq(mnt),
                "for f in " * sq(dir) * "/baysol/squashfuse " * sq(dir) *
                "/baysol/squashfuse-fuse4; do",
                "  [ -x \"\$f\" ] || continue",
                "  \"\$f\" -o ro,nodev,nosuid " * sq(dir * "/baysol/baysol.sqsh") *
                " " *
                sq(mnt) * " 2>/dev/null && break",
                "done",
                # no awk: a bare system may lack it
                "while read -r _ at _ opts _; do [ \"\$at\" = " * sq(mnt) *
                " ] && echo \"OPTIONS \$opts\"; done < /proc/mounts",
                SH_WALK,
                "walk " * sq(mnt) * " | while read -r f; do",
                "  if [ -b \"\$f\" ] || [ -c \"\$f\" ] || [ -u \"\$f\" ] || " *
                "[ -g \"\$f\" ]; then echo \"BAD \$f\"; fi",
                "done",
                # the installed folder takes its disk size; the image holds the logical one
                "echo \"DISK \$(du -sk " * sq(dir * "/baysol") * " | cut -f1)\"",
                "echo \"LOGICAL \$(du -sk " * sq(mnt) * " | cut -f1)\"",
                "fusermount3 -u " * sq(mnt) * " && rmdir " * sq(mnt),
            ], "\n"),
        function (c, text)
            m = match(r"OPTIONS (\S+)", text)
            m === nothing && return (false, "exit $c; the image did not mount")
            opts = split(m.captures[1], ",")
            all(o -> o in opts, ("ro", "nodev", "nosuid")) ||
                return (false, "mounted with $(m.captures[1])")
            occursin("BAD ", text) &&
                return (false, "a device or suid file in the image")
            c == 0 || return (false, "exit $c")
            return (true, "ro,nodev,nosuid" * size_note(text))
        end, "")
    e = Step("(e) remove the install", "tester",
        "rm -rf " * sq(dir) * "\n" * listing_script(),
        function (c, text)
            c == 0 || return (false, "exit $c")
            text == before[] && return (true, "the home is as it was")
            return (false, "the home differs from before the install")
        end, "")
    install = t.manager === :unknown ? b_manual : b_install
    return [prep; copies; home_before; a; install; b; f; g; c; d_tui; fit; h; e]
end

"""
    size_note(text) -> String

The text `; N MiB on disk, M MiB logical` for the `DISK` and `LOGICAL` lines (KiB) of a
step's output, or an empty string when a line is missing.
"""
function size_note(text::AbstractString)::String
    d = match(r"DISK (\d+)", text)
    l = match(r"LOGICAL (\d+)", text)
    (d === nothing || l === nothing) && return ""
    mib(m) = round(parse(Int, m.captures[1]) / 1024; digits = 1)
    return "; $(mib(d)) MiB on disk, $(mib(l)) MiB logical"
end

"""
    describe(steps) -> String

The steps as text (the dry run): each with its user, its skip reason and its script.
"""
function describe(steps::Vector{Step})::String
    io = IOBuffer()
    for s in steps
        println(io, "== ", s.name, " (as ", s.user, ")")
        isempty(s.skip) || println(io, "skipped: ", s.skip)
        println(io, s.script)
    end
    return String(take!(io))
end
