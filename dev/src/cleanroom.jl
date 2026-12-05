# SPDX-License-Identifier: LGPL-3.0-or-later

# The clean-room install tests (`bysl cleanroom`). The SHIPPED installer is installed on a
# cold system that never had BAYSOL: a fresh WSL distribution per Linux target (`wsl
# --import`, Windows host) or a Windows Sandbox (Windows x64 host with the feature on).
# There BAYSOL starts, runs a short fit and uninstalls. The plan, the commands and their
# checks are pure functions of the system and the architecture, so the unit tests
# (dev/test/test-cleanroom.jl) run on any machine; a live run needs the machine it names.
module Cleanroom

using ..Common
using ..Platform: Platform
using ..PkgTool: SMOKE_CRASH
using Downloads
using SHA

const WHO = "bysl cleanroom"

const USAGE = """
Installs the shipped installer on a cold system (a fresh WSL distribution, a Windows
Sandbox), starts BAYSOL there, runs a short fit and uninstalls. Not part of `bysl
precommit`: it needs the built installer and downloads root file systems.

    bysl cleanroom [--target NAME]... [--installer FILE] [--workload DIR]
                   [--project NAME] [--cache DIR] [--dry-run]

    --target NAME     a target, repeatable: ubuntu, fedora, opensuse-tumbleweed,
                      debian (the default: these four); alpine runs the glibc check
                      only (a musl system must refuse the .run)
    --installer FILE  the shipped installer: the squashfs .run (it needs FUSE) on
                      Linux, the .exe on Windows
    --workload DIR    the folder of the workload projects (bysl fits export); the fit
                      runs --project from it; without it the fit is skipped (on the
                      Sandbox too)
    --project NAME    the workload project of the fit (default SASDMJ9)
    --cache DIR       root file systems and the scratch of the runs (default: a
                      cleanroom folder in the structure cache; on a WSL host a folder
                      on the Windows side, /mnt/<drive>/...)
    --dry-run         prints the plan and every command; runs nothing

Gating: the file decides. An .exe runs in the Windows Sandbox (a Windows x64 host); a .run
runs in the WSL targets (a Windows host, or a WSL host through wsl.exe); a Linux host that
is not WSL plans its targets through systemd-nspawn (the runner is not written yet). A
skipped run is a FAILURE (`FAILED (skipped)`), so a run that cannot happen on this host
exits 1. The dry run lists every plan and exits 0. macOS is not implemented.
"""

"""
The Linux targets. `file`/`url`/`sha256`: the root file system, its publisher's address
and the SHA-256 of the file (checked on every download). `manager`: the package manager of
the distribution (`Platform.install_command` gives the `fuse3` command). `musl`: a musl
system (only the glibc check runs there).

Verified by an HTTP GET/HEAD and the publisher's checksum file:
- ubuntu: cloud-images.ubuntu.com/wsl/noble holds only manifests now, so the WSL root file
  system is taken from the Ubuntu Base release (cdimage.ubuntu.com/ubuntu-base, 24.04.5);
  SHA256SUMS of releases/noble/release lists the sum.
- fedora: dl.fedoraproject.org releases/45/Container/x86_64/images, Fedora-WSL-Base-45-1.4
  (gzip tar); the sum is in Fedora-Container-45-1.4-x86_64-CHECKSUM.
- opensuse-tumbleweed: download.opensuse.org tumbleweed/appliances, the plain lxc
  rootfs (zypper); the sum is in its .sha256 file.
- debian: cdimage.debian.org cloud/trixie/latest, debian-13-nocloud-amd64.tar.xz; the
  sum is the SHA-512 of SHA512SUMS, the SHA-256 here is of the downloaded file.
- alpine: dl-cdn.alpinelinux.org v3.25 minirootfs (latest-releases.yaml lists the sum).
"""
const LINUX_TARGETS = [
    (name = "ubuntu", label = "Ubuntu 24.04", manager = :apt, musl = false,
        file = "ubuntu-base-24.04.5-base-amd64.tar.gz",
        url = "https://cdimage.ubuntu.com/ubuntu-base/releases/noble/release/" *
              "ubuntu-base-24.04.5-base-amd64.tar.gz",
        sha256 = "e77b6f10c2590cef872b33ee9f635a0e3fd1f57fb074c0e52b5c7f56147a0c86"),
    (name = "fedora", label = "Fedora 45", manager = :dnf, musl = false,
        file = "Fedora-WSL-Base-45-1.4.x86_64.wsl",
        url = "https://dl.fedoraproject.org/pub/fedora/linux/releases/45/Container/" *
              "x86_64/images/Fedora-WSL-Base-45-1.4.x86_64.wsl",
        sha256 = "d20e476140d4cb121b85b1ad2b8fd6bf9fc2750140a7212ad4051ae3c6bd1e23"),
    (name = "opensuse-tumbleweed", label = "openSUSE Tumbleweed", manager = :zypper,
        musl = false,
        file = "opensuse-tumbleweed-image.x86_64-1.0.0-lxc-Snapshot20261203.tar.xz",
        url = "https://download.opensuse.org/tumbleweed/appliances/" *
              "opensuse-tumbleweed-image.x86_64-1.0.0-lxc-Snapshot20261203.tar.xz",
        sha256 = "3c1787798ab12bfafc170744fc132eab580312e7a4a4e979aa44ebf0dfd2b8a7"),
    # the layer of the official debian:trixie-slim image (amd64), by its content digest
    (name = "debian", label = "Debian 13 (trixie)", manager = :apt, musl = false,
        file = "debian-trixie-slim-40748add.tar.gz",
        url = "https://registry-1.docker.io/v2/library/debian/blobs/sha256:" *
              "40748add9f4f6f944f334cbfc286590d6e93f60fb06f6ee7ffa1b894080ad861",
        token_url = "https://auth.docker.io/token?service=registry.docker.io&" *
                    "scope=repository:library/debian:pull",
        sha256 = "40748add9f4f6f944f334cbfc286590d6e93f60fb06f6ee7ffa1b894080ad861"),
    (name = "alpine", label = "Alpine 3.25 (musl)", manager = :apk, musl = true,
        file = "alpine-minirootfs-3.25.0-x86_64.tar.gz",
        url = "https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/x86_64/" *
              "alpine-minirootfs-3.25.0-x86_64.tar.gz",
        sha256 = "2ca566adec81d9e0002c2a50366c3a139236bfc9b5763165fd02809613bab568"),
]

"The targets a run plans when none is named (alpine and opensuse-tumbleweed are named
explicitly: the pinned rolling image of the latter is gone from its server)."
const DEFAULT_TARGETS = ["ubuntu", "fedora", "debian"]

"One planned run: `kind` is :wsl, :musl, :nspawn, :sandbox or :skip; `skip` the reason."
struct Run
    target::String
    kind::Symbol
    skip::String
    installer::String
end

"One command of a scenario: `user` runs `script` (sh); `check(code, text)` gives
`(ok, detail)`; a nonempty `skip` says why it does not run."
struct Step
    name::String
    user::String
    script::String
    check::Function
    skip::String
end

"The outcome of a step: `status` is :ok, :fail or :skipped."
struct Result
    name::String
    status::Symbol
    detail::String
    seconds::Float64
end

const MACOS_SKIP = "needs a Tart or UTM machine, not implemented"
const SANDBOX_ENABLE =
    "Enable-WindowsOptionalFeature -Online " *
    "-FeatureName Containers-DisposableClientVM -All"
const SANDBOX_SKIP_LINE =
    "the Windows Sandbox is not installed (WindowsSandbox.exe is missing): enable it " *
    "in an administrator PowerShell with `$SANDBOX_ENABLE`, then reboot (not run here)"

"The Windows Sandbox program (`WindowsSandbox.exe` in System32 of this Windows)."
sandbox_exe()::String = joinpath(get(ENV, "SystemRoot", "C:\\Windows"), "System32",
    "WindowsSandbox.exe")

"Whether the Windows Sandbox is installed on this machine."
sandbox_installed()::Bool = isfile(sandbox_exe())

"The target named `name`; a ToolError for an unknown name."
function target_named(name::AbstractString)
    i = findfirst(t -> t.name == name, LINUX_TARGETS)
    i === nothing && fail(
        WHO,
        "unknown target $name (ubuntu, fedora, " *
        "opensuse-tumbleweed, debian, alpine)",
    )
    return LINUX_TARGETS[i]
end

"""
    plan(system, arch; targets, installer, nspawn, wsl, sandbox) -> Vector{Run}

The runs this host can do. The file decides: an `.exe` is planned in the Windows Sandbox
(a Windows host only), a `.run` in the WSL targets (a Windows host, or a WSL host: `wsl`
is true there); an empty `installer` (the dry run) plans both. A Linux host that is not
WSL plans its targets through systemd-nspawn; a macOS host plans one skipped line; any
other system plans nothing. Only an x86-64 host runs anything (an arm64 host gets the
skip reasons). `nspawn` tells whether systemd-nspawn is installed on a Linux host and
`sandbox` whether the Windows Sandbox is (a missing Sandbox is a skip with its enabling
command). Every skip is a failure of the run.
"""
function plan(system::Symbol = Platform.os(), arch::Symbol = Platform.arch();
    targets = nothing, installer::AbstractString = "", nspawn::Bool = false,
    wsl::Bool = false, sandbox::Bool = false)::Vector{Run}
    names = targets === nothing ? DEFAULT_TARGETS : String.(targets)
    foreach(target_named, names)
    inst = basename(installer)
    system === :macos && return [Run("macos", :skip, MACOS_SKIP, inst)]
    system in (:windows, :linux) ||
        return [Run(string(system), :skip, "no clean-room run on this system", inst)]
    x64 = arch === :x86_64
    notx64 = "needs an x86-64 host, this is $arch"
    ext = lowercase(splitext(inst)[2])
    file = isempty(inst) ? :any : ext == ".exe" ? :exe : ext == ".run" ? :run : :other
    file === :other &&
        return [Run("installer", :skip, "the installer must be a .exe or a .run", inst)]
    if file === :exe && system !== :windows
        return [
            Run("installer", :skip,
                "the .exe is the Windows installer: run it on a " *
                "Windows host", inst),
        ]
    end
    wsl_runs() = [
        Run(n, target_named(n).musl ? :musl : :wsl, x64 ? "" : notx64, inst) for n in names
    ]
    if system === :windows
        runs = Run[]
        if file in (:any, :exe)
            why = !x64 ? notx64 : sandbox ? "" : SANDBOX_SKIP_LINE
            push!(runs, Run("sandbox", :sandbox, why, inst))
        end
        file in (:any, :run) && append!(runs, wsl_runs())
        return runs
    end
    wsl && return wsl_runs()
    return [
        Run(
            n,
            :nspawn,
            !x64 ? notx64 :
            !nspawn ? "needs systemd-nspawn (a container or a fresh namespace)" :
            "the systemd-nspawn runner is not written yet",
            inst,
        ) for n in names
    ]
end

"Prints the plan: a run line, or a `skipped:` line with its reason."
function print_plan(io::IO, runs::Vector{Run})
    for r in runs
        if r.kind === :skip
            println(io, "skipped: ", r.skip)
        elseif !isempty(r.skip)
            println(io, "skipped: ", r.target, ": ", r.skip)
        else
            println(io, "run     ", rpad(r.target, 22), " ", r.kind)
        end
    end
end

# --- the guest: shell text (pure)

const GUEST_DIR = "/opt/cleanroom"
const GUEST_HOME = "/home/tester"
const GUEST_PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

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

"The install command of `fuse3` for the manager `manager` (no administrator prefix)."
function fuse_install(manager::Symbol)::String
    words = Platform.install_command("fuse3", manager)
    words === nothing && fail(WHO, "no fuse3 package for $manager")
    return join(words, " ")
end

"The root step that makes the tester user and the installer folder."
function prepare_script(t)::String
    adduser = t.manager === :apk ? "adduser -D tester" : "useradd -m tester"
    return join([
        "id -u tester >/dev/null 2>&1 || $adduser",
        "mkdir -p " * GUEST_DIR,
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
listing_script() = "find " * GUEST_HOME * " | sort"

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
    if t.musl
        return [prep; copies;
            Step("(musl) the .run stops and names glibc", "tester",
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
            cmd = expected_install(t.manager, split(strip(m.captures[1])))
            c == 1 && occursin(cmd, text) && return (true, "exit 1, names: $cmd")
            return (false, "exit $c; the install command \"$cmd\" is not named")
        end, "")
    b_update = t.manager === :apt ? "apt-get update -qq\n" : ""
    # (b) as root (the user's permission): the command the header printed, whatever
    # packages it names, run as printed (without `sudo`: a bare system has none)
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
                b_update * "echo \"RUN: \$cmd\"",
                "sh -c \"\$cmd\"",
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
            "  env -i HOME=\"\$EH\" PATH=" * GUEST_PATH * " BAYSOL_IN_TERMINAL=1 " *
            sq(bin) * " version; rc=\$?",
            "  e=\$(date +%s%N)",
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
                "rm -rf " * sq(fit_dir) * " && mkdir -p " * sq(fit_dir),
                "cp -r -- " * sq(GUEST_DIR * "/workload/" * project) * " " *
                sq(fit_dir * "/" * project),
                clean_env(GUEST_HOME) * " " * sq(bin) * " run " *
                sq(fit_dir * "/" * project) * " --temperature 20 --run-dir " *
                sq(fit_dir * "/runs") * " --n-adapt 100 --n-samples 300 --ladder off" *
                " </dev/null; rc=\$?",
                "find " * sq(fit_dir * "/runs") *
                " -name '*.xlsx' 2>/dev/null | grep -q . " *
                "&& echo XLSX",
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
    e = Step("(e) remove the install", "tester",
        "rm -rf " * sq(dir) * "\n" * listing_script(),
        function (c, text)
            c == 0 || return (false, "exit $c")
            text == before[] && return (true, "the home is as it was")
            return (false, "the home differs from before the install")
        end, "")
    return [prep; copies; home_before; a; b_install; b; f; g; c; d_tui; fit; e]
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
    ]
    if fit
        append!(
            lines,
            [
                "xcopy /E /I /Q \"$SANDBOX_ROOT\\workload\\$project\" \"$proj\" >nul",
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

# --- the live runs

"""
How a run reaches WSL: `prog` is the `wsl` program (`wsl` on Windows, the path of
`wsl.exe` on a WSL host) and `windows(path)` the Windows path of a path of this machine
(identity on Windows, `wslpath -w` on a WSL host).
"""
struct WslHost
    prog::String
    windows::Function
end

"The host of a Windows machine: `wsl` on the PATH, the paths are Windows paths already."
const WINDOWS_HOST = WslHost("wsl", identity)

"The Windows path of the WSL path `path` (`wslpath -w`)."
wslpath_windows(path::AbstractString)::String = strip(read(`wslpath -w $path`, String))

"The host of a WSL machine: the Windows `wsl.exe` at `exe`, the paths through `wslpath`."
wsl_host(exe::AbstractString) = WslHost(exe, wslpath_windows)

"""
    wsl_cmd(prog, args...; wslhost = Platform.iswsl()) -> Cmd

The `wsl` command line `prog args...` with `WSL_UTF8=1` (UTF-8 output). `WSLENV` lists the
variable, so a WSL host passes it to `wsl.exe` (the Windows side reads only what WSLENV
names). On a WSL host the command runs from `/mnt/c` (a Windows program started in the
Linux file system must translate the folder, "Failed to translate") and through `/init`
itself, as the kernel's `binfmt_misc` entry does (`/init exe exe args`): that entry of
Windows programs is shared by the VM and a clean distribution that runs systemd (Fedora)
removes it when it stops, after which a plain spawn fails with "Exec format error".
"""
function wsl_cmd(prog::AbstractString, args::AbstractString...;
    wslhost::Bool = Platform.iswsl())
    prior = filter(!isempty, split(get(ENV, "WSLENV", ""), ':'))
    wslenv = join(unique([prior; "WSL_UTF8"]), ":")
    words = wslhost ? ["/init", prog, prog, args...] : [prog, args...]
    cmd = wslhost ? Cmd(Cmd(words); dir = "/mnt/c") : Cmd(words)
    return addenv(cmd, "WSL_UTF8" => "1", "WSLENV" => wslenv)
end

"""
    wsl_cache(exe) -> String

The default clean-room cache of a WSL host, on the Windows side, as a `/mnt` path: the
`cleanroom` folder of the structure cache a Windows machine has (`Platform.cache_dir` is
`%LOCALAPPDATA%\baysol-cache`, its structures in `_structures`), so both kinds of host
share it. The folder comes from `cmd.exe`, run from `/mnt/c`.
"""
function wsl_cache(exe::AbstractString)::String
    out = IOBuffer()
    words = [joinpath(dirname(exe), "cmd.exe"), "/c", "echo %LOCALAPPDATA%"]
    cmd = Cmd(Cmd(words); dir = "/mnt/c")
    Base.run(pipeline(ignorestatus(cmd); stdout = out, stderr = devnull))
    local_app = strip(String(take!(out)))
    isempty(local_app) &&
        fail(WHO, "cmd.exe gives no %LOCALAPPDATA%: give --cache DIR on /mnt/<drive>")
    unix = strip(read(`wslpath -u $local_app`, String))
    return joinpath(unix, "baysol-cache", "_structures", "cleanroom")
end

"""
    default_cache(; wsl = Platform.iswsl()) -> String

The clean-room cache of this host (see [`wsl_cache`](@ref) on a WSL host, else the
`cleanroom` folder of the structure cache).
"""
function default_cache(; wsl::Bool = Platform.iswsl())::String
    wsl || return joinpath(cache_root(), "cleanroom")
    exe = Platform.wsl_exe()
    exe === nothing && fail(WHO, "wsl.exe is not reachable through interop")
    return wsl_cache(exe)
end

"The distributions WSL has now (UTF-8 output)."
function wsl_names(host::WslHost = WINDOWS_HOST)::Vector{String}
    out = IOBuffer()
    Base.run(
        pipeline(ignorestatus(wsl_cmd(host.prog, "-l", "-q"));
            stdout = out, stderr = devnull),
    )
    names = [
        strip(replace(l, '\0' => "", '\ufeff' => "", '\r' => ""))
        for l in split(String(take!(out)), '\n')
    ]
    return filter(!isempty, names)
end

"Runs `script` (sh, on stdin) in the distribution as `user`: exit code and output."
function wsl_exec(host::WslHost, name::AbstractString, user::AbstractString,
    script::AbstractString, work::AbstractString)::Tuple{Int,String}
    file = joinpath(work, "script.sh")
    write(file, script)
    out = joinpath(work, "out.txt")
    proc = Base.run(
        pipeline(
            ignorestatus(wsl_cmd(host.prog, "-d", name, "-u", user, "--", "sh", "-s"));
            stdin = file, stdout = out, stderr = out),
    )
    return proc.exitcode, read(out, String)
end

"""
    run_wsl(t, installer, work; workload, project, host, io) -> Bool

Imports a fresh distribution of the target, runs its steps and removes it (in a `finally`).
Fails before anything when a distribution of that name exists. `installer` and `workload`
are paths the Windows side sees (the host copies them, see `run`).
"""
function run_wsl(t, installer::AbstractString, work::AbstractString;
    workload = nothing, project::AbstractString = "SASDMJ9", host::WslHost = WINDOWS_HOST,
    io::IO = stdout)::Bool
    name = wsl_name(t)
    name in wsl_names(host) &&
        fail(WHO, "the distribution $name exists: `wsl --unregister $name` first")
    rootfs = ensure_rootfs(t, work)
    vhd = joinpath(work, "vhd-" * t.name)
    rm(vhd; recursive = true, force = true)
    mkpath(vhd)
    ok = false
    try
        Base.run(
            wsl_cmd(host.prog, "--import", name, host.windows(vhd),
                host.windows(rootfs), "--version", "2"),
        )
        exec = (user, script) -> wsl_exec(host, name, user, script, work)
        exec("root", "true")    # the first start, before the config is written
        exec("root", wsl_conf_script(; wslhost = host !== WINDOWS_HOST))
        Base.run(ignorestatus(wsl_cmd(host.prog, "--terminate", name)))
        steps = scenario(t; installer = wsl_path(installer),
            workload = workload === nothing ? nothing : wsl_path(workload),
            project)
        results = execute(steps, exec; io)
        ok = all(r -> r.status !== :fail, results) &&
             length(results) == length(steps)
    finally
        Base.run(ignorestatus(wsl_cmd(host.prog, "--unregister", name)))
        rm(vhd; recursive = true, force = true)
        println(io, "removed ", name, ": ",
            name in wsl_names(host) ? "STILL PRESENT" : "gone")
    end
    return ok
end

const SANDBOX_TASK = "baysol-cleanroom-sandbox"

"""
    sandbox_launch(config; session, exe, user) -> (; setup, teardown, wait)

The commands that start the Sandbox on `config`. It opens only on a desktop, and a
process of session 0 (a service, `ssh`, WMI: a detached build) has none: the Sandbox
is then started through a one-off task of `user` on the interactive logon (`schtasks
/IT`), and the task is deleted when the run is over. From a desktop session it is
started directly.
"""
function sandbox_launch(config::AbstractString;
    session = Platform.windows_session(), exe::AbstractString = sandbox_exe(),
    user::AbstractString = string(get(ENV, "USERDOMAIN", ""), "\\",
        get(ENV, "USERNAME", "")))
    if session === nothing || session != 0
        return (; setup = [`$exe $config`], teardown = Cmd[], wait = false)
    end
    task = SANDBOX_TASK
    program = "\"$exe\" \"$config\""
    return (;
        setup = [
            `schtasks /Create /TN $task /TR $program /SC ONCE /ST 00:00 /IT /RU $user /F`,
            `schtasks /Run /TN $task`,
        ],
        teardown = [`schtasks /Delete /TN $task /F`],
        wait = true,
    )
end

"""
    run_sandbox(installer, work; workload, project, io) -> Bool

Starts the Windows Sandbox with the configuration of [`sandbox_xml`](@ref) and waits (polls)
for the result file to end with `EXIT`. The plan has checked that the Sandbox is installed.
The fit runs only with a workload folder (as on Linux).
"""
function run_sandbox(installer::AbstractString, work::AbstractString;
    workload = nothing, project::AbstractString = "SASDMJ9", io::IO = stdout,
    timeout::Real = 3600)::Bool
    dir = joinpath(work, "sandbox")
    rm(dir; recursive = true, force = true)
    result = joinpath(dir, "result")
    mkpath(result)
    name = basename(installer)
    fit = workload !== nothing
    write(joinpath(result, "run.cmd"), sandbox_cmd(name, project; fit))
    config = joinpath(dir, "baysol-clean.wsb")
    write(
        config,
        sandbox_xml(; installer_dir = dirname(installer), result_dir = result,
            workload_dir = workload),
    )
    launch = sandbox_launch(config)
    for c in launch.setup
        Base.run(c; wait = launch.wait)
    end
    file = joinpath(result, "result.txt")
    done = () -> isfile(file) && occursin(r"(?m)^EXIT ", read(file, String))
    finished = timedwait(done, timeout; pollint = 2.0) === :ok
    for c in launch.teardown
        Base.run(ignorestatus(c))
    end
    finished ||
        (println(io, "FAIL    sandbox: no EXIT line in $timeout s"); return false)
    ok, detail = sandbox_result(read(file, String); fit)
    println(io, ok ? "ok      " : "FAIL    ", "sandbox: ", detail)
    return ok
end

"""
    run(argv) -> Int

The `bysl cleanroom` entry point. Returns 0 when every planned run passed, 1 when a run
failed or was skipped (a skip is a failure: the install was not tested here).
"""
function run(argv::Vector{String})::Int
    if any(a -> a in ("--help", "-h"), argv)
        usage(USAGE)
        return 0
    end
    args = split_args(WHO, ["--target", "--installer", "--workload", "--project",
        "--cache"], ["--dry-run"], argv)
    isempty(args.specs) || fail(WHO, "unexpected argument $(first(args.specs))")
    o = Dict{String,Any}()
    for (k, v) in args.opts
        k == "--target" ? push!(get!(o, k, String[]), v) : (o[k] = v)
    end
    targets = get(o, "--target", nothing)
    dry = "--dry-run" in args.flags
    installer = get(o, "--installer", "")
    isempty(installer) && !dry &&
        fail(WHO, "give the shipped installer with --installer FILE")
    dry || isfile(installer) || fail(WHO, "no installer $installer")
    workload = get(o, "--workload", nothing)
    project = get(o, "--project", "SASDMJ9")
    system, arch = Platform.os(), Platform.arch()
    wsl_here = Platform.iswsl()
    exe = wsl_here ? Platform.wsl_exe() : nothing
    wsl_here && exe === nothing &&
        fail(
            WHO,
            "wsl.exe is not reachable through interop " *
            "(/mnt/c/Windows/System32/wsl.exe): the WSL " *
            "runs need it",
        )
    nspawn = system === :linux && !wsl_here && Sys.which("systemd-nspawn") !== nothing
    runs = plan(system, arch; targets, installer, nspawn, wsl = wsl_here,
        sandbox = sandbox_installed())
    print_plan(stdout, runs)
    dry && return dry_run(runs, installer, workload, project)
    cache = get(o, "--cache", nothing)
    cache = cache === nothing ? default_cache(; wsl = wsl_here) : cache
    wsl_here && !startswith(cache, "/mnt/") &&
        fail(
            WHO,
            "on a WSL host --cache is a " *
            "folder on the Windows side " *
            "(/mnt/<drive>/...): $cache",
        )
    mkpath(cache)
    staged = joinpath(cache, "staged")
    try
        inst, wl = installer, workload
        if wsl_here && any(r -> r.kind in (:wsl, :musl) && isempty(r.skip), runs)
            # the distributions read the Windows drives only: the copies go there
            inst = windows_side(installer, staged)
            wl = workload === nothing ? nothing : workload_side(workload, project, staged)
        end
        host = wsl_here ? wsl_host(exe) : WINDOWS_HOST
        return execute_plan(runs, inst, cache; workload = wl, project, host)
    finally
        rm(staged; recursive = true, force = true)
    end
end

"""
    execute_plan(runs, installer, cache; workload, project, host, io, ...) -> Int

Runs the planned runs in order. A skipped run prints `FAILED (skipped)` with its reason and
counts as a failure, as does a run that fails. Returns 0 when every run passed, else 1.
The runners are arguments, so the tests need no VM.
"""
function execute_plan(runs::Vector{Run}, installer::AbstractString, cache::AbstractString;
    workload = nothing, project::AbstractString = "SASDMJ9", host::WslHost = WINDOWS_HOST,
    io::IO = stdout, wsl_run = run_wsl, sandbox_run = run_sandbox)::Int
    failed = false
    for r in runs
        if !isempty(r.skip)
            println(io, "FAILED (skipped): ", r.target, ": ", r.skip)
            failed = true
        elseif r.kind === :wsl || r.kind === :musl
            failed |=
                !wsl_run(target_named(r.target), installer, cache;
                    workload, project, host, io)
        elseif r.kind === :sandbox
            failed |= !sandbox_run(installer, cache; workload, project, io)
        else
            println(io, "FAILED: ", r.target, ": no runner for ", r.kind)
            failed = true
        end
    end
    return failed ? 1 : 0
end

"""
    windows_side(path, dir) -> String

The path the Windows side sees of `path`: `path` itself when it is on the Windows drives
(`/mnt/<drive>/...`), else a copy in `dir` (a WSL host's distributions read the Windows
drives only).
"""
function windows_side(path::AbstractString, dir::AbstractString)::String
    startswith(path, "/mnt/") && return String(path)
    full = abspath(path)
    mkpath(dir)
    dest = joinpath(dir, basename(full))
    cp(full, dest; force = true)
    return dest
end

"""
    workload_side(workload, project, dir) -> String

The workload folder the Windows side sees, holding the project `project` (see
[`windows_side`](@ref)): a copy of that one project in `dir`, not the whole folder.
"""
function workload_side(workload::AbstractString, project::AbstractString,
    dir::AbstractString)::String
    startswith(workload, "/mnt/") && return String(workload)
    full = abspath(workload)
    dest = joinpath(dir, "workload")
    mkpath(dest)
    cp(joinpath(full, project), joinpath(dest, project); force = true)
    return dest
end

"Prints the commands of every run that would go, with no run (the dry run)."
function dry_run(runs::Vector{Run}, installer::AbstractString, workload, project)::Int
    for r in runs
        (r.kind === :wsl || r.kind === :musl) && isempty(r.skip) || continue
        t = target_named(r.target)
        println("== ", r.target, " in ", wsl_name(t))
        steps = scenario(t; installer = wsl_path(installer == "" ?
                                         "<installer>" : installer),
            workload = workload === nothing ? nothing : wsl_path(workload), project)
        print(describe(steps))
    end
    return 0
end

end # module Cleanroom
