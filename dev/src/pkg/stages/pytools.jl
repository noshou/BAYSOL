# SPDX-License-Identifier: GPL-3.0-or-later

# The stage helpers (rc, done markers) and the pytools stage: propka and pdb2pqr.

# --- stages

"Runs a command written as a backtick `Cmd` through the tools' runner."
rc(cmd::Cmd) = Common.track_cache(() -> success(spawn_active(Common.to_cmd(cmd.exec))))

"""
    unaccounted(cmd) -> Bool

Runs `cmd` as a plain child of this process, outside the cgroup of the running step (`rc`
puts it inside, and the cgroup is stopped, with every process in it, when the step ends).
For a command whose daemon must live on, the FUSE mount of the `squashfs` smoke test.
"""
unaccounted(cmd::Cmd) = success(Base.run(ignorestatus(Common.to_cmd(cmd.exec))))

marker(work, stage) = joinpath(work, stage * ".done")
done(work, stage) = isfile(marker(work, stage))
finish(work, stage) = write(marker(work, stage), string(time()))

function need(ok, what)
    ok || throw(ToolError("$WHO: $what", 1))
    return nothing
end

# The Python side of the packaged program, written to the scratch folder and compiled by
# Nuitka (stage `pytools`): propka3 and pdb2pqr are Python packages, so their entry point
# has to be Python.
const PYTOOLS_ENTRY = raw"""
# The Python tools of BAYSOL in one executable (compiled by `bysl pkg` with Nuitka):
#   baysol-pytools propka3 ARGS...    propka 3.5.1
#   baysol-pytools pdb2pqr ARGS...    pdb2pqr 3.7.1, its repair limit lifted
# The Julia side runs them as `<baysol-pytools> <tool> ARGS`; no Python is installed.
import sys

USAGE = "usage: baysol-pytools propka3|pdb2pqr ARGS...\n"


def main() -> int:
    tool = sys.argv.pop(1) if len(sys.argv) > 1 else ""
    if tool == "propka3":
        from propka.run import main as run
    elif tool == "pdb2pqr":
        import pdb2pqr.main as m

        # pdb2pqr repairs missing heavy atoms only while at most 10 % are missing; the limit
        # is a module constant without an option (`PDB2PQR_NO_REPAIR_LIMIT` of BAYSOL).
        m.REPAIR_LIMIT = float("inf")
        sys.argv[0] = "pdb2pqr"
        run = m.main
    else:
        sys.stderr.write(USAGE)
        return 2
    result = run()
    return result if isinstance(result, int) else 0


if __name__ == "__main__":
    sys.exit(main())
"""

"""
The `uv pip` flags that build numpy from its source release without BLAS and LAPACK. The
Linux wheel carries its own OpenBLAS (23 MiB, 40 % of `lib/pytools`); the source build
falls back to numpy's own loops. pdb2pqr uses numpy only for 3-vector geometry, so no BLAS
speed is lost. Linux only: the macOS wheels use Accelerate and Windows needs MSVC.
"""
const NUMPY_NOBLAS_FLAGS = [
    "--reinstall-package", "numpy", "--no-binary", "numpy",
    "--config-setting=setup-args=-Dblas=none",
    "--config-setting=setup-args=-Dlapack=none",
    "--config-setting=setup-args=-Dallow-noblas=true",
]

"What Nuitka is told about the Python tools, on every system."
const NUITKA_FLAGS = [
    "--standalone", "--include-package=pdb2pqr", "--include-package=propka",
    "--include-package-data=pdb2pqr", "--include-package-data=propka",
    "--python-flag=no_docstrings", "--noinclude-unittest-mode=nofollow",
    "--noinclude-setuptools-mode=nofollow", "--noinclude-pytest-mode=nofollow",
    "--noinclude-pydoc-mode=nofollow", "--assume-yes-for-downloads",
]

"""
The system the Linux Python tools are built in: Ubuntu 20.04, whose glibc is
`glibc` (`Platform.MIN_VERSIONS.build`, 2.31), so that they run on every system that runs
`baysol` itself (the minimum a user's system must provide, `Platform.MIN_VERSIONS.system`).
Built on the host, numpy and the Nuitka program take the host's glibc (2.44 on Fedora 45)
and fail to start on older systems. The image is an implementation detail: any image at or
below the minimum would do.
"""
const PYTOOLS_ROOTFS = (
    glibc = Platform.MIN_VERSIONS.build.glibc,
    file = "ubuntu-base-20.04.5-base-amd64.tar.gz",
    url = "https://cdimage.ubuntu.com/ubuntu-base/releases/20.04/release/" *
          "ubuntu-base-20.04.5-base-amd64.tar.gz",
    sha256 = "60e216b60947653dc8989be3821380268315b99b2959c29882781541bfe5a426",
    arm64 = (file = "ubuntu-base-20.04.5-base-arm64.tar.gz",
        url = "https://cdimage.ubuntu.com/ubuntu-base/releases/20.04/release/" *
              "ubuntu-base-20.04.5-base-arm64.tar.gz",
        sha256 = "f9b999afb4c4b10193087ea8c11be36d688f19e609b05179b571f29357954b52"),
)

"""
    pytools_guest_script(packages) -> String

The commands that build the Python tools inside [`PYTOOLS_ROOTFS`](@ref). The work folder
`/mnt/host` holds `uv` and `baysol-pytools.py` and gets `pytools/` and `pyvenv/` (with
`patchelf`, which the `bundle` stage uses); `/mnt/workload` holds the `uv` cache. No LTO:
the linker of that system crashes on it (arm64).

# Returns
The `sh` text.

# Exceptions
None.
"""
function pytools_guest_script(packages)::String
    sh(words) = join(["'$w'" for w in words], " ")
    venv = "/opt/venv/bin/python"
    return join(
        [
            "set -e",
            "export PATH=$GUEST_BUILD_PATH HOME=/root",
            "export DEBIAN_FRONTEND=noninteractive CC=gcc-10 CXX=g++-10",
            "export UV_CACHE_DIR=/mnt/workload/uv-cache UV_PYTHON_INSTALL_DIR=/opt/uvpy",
            "apt-get update -qq",
            "apt-get install -y -qq gcc-10 g++-10 libc6-dev make ca-certificates",
            "U=/mnt/host/uv",
            "\$U venv -q --python $PY_VERSION /opt/venv",
            "\$U pip install --python $venv " * sh(packages),
            "\$U pip install --python $venv " * sh(NUMPY_NOBLAS_FLAGS) * " numpy",
            "PATH=/opt/venv/bin:\$PATH $venv -m nuitka " * sh(NUITKA_FLAGS) *
            " --lto=no --output-dir=/mnt/host/pytools" *
            " --output-filename=baysol-pytools /mnt/host/baysol-pytools.py",
            "mkdir -p /mnt/host/pyvenv/bin",
            "cp /opt/venv/bin/patchelf /mnt/host/pyvenv/bin/patchelf",
        ],
        "\n",
    )
end

"""
    guest_backend(; userns, wslhost, wsl) -> Symbol

How a script runs in [`PYTOOLS_ROOTFS`](@ref) on this build machine: `:userns` (rootless
user namespaces), else `:wsl` on a WSL machine that reaches `wsl.exe` (a throwaway
distribution), else `:none`. No distribution is named: only what the machine can do.

# Returns
`:userns`, `:wsl` or `:none`.

# Exceptions
None.
"""
function guest_backend(;
    userns::Bool = cleanroom_module().userns_available(),
    wslhost::Bool = Platform.iswsl(),
    wsl::Union{AbstractString,Nothing} = Platform.wsl_exe(),
)::Symbol
    userns && return :userns
    return wslhost && wsl !== nothing ? :wsl : :none
end

"The `PATH` of a build script in the old system (a WSL one would add the Windows folders)."
const GUEST_BUILD_PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

"The name of the throwaway WSL distribution of a build."
const GUEST_WSL_NAME = "baysol-build"

"""
    run_in_rootfs(folder, script; outputs, store, log, rootfs, backend = guest_backend())

Runs the `sh` text `script` as root in a fresh `rootfs` ([`PYTOOLS_ROOTFS`](@ref)). The
files of `folder` are at `/mnt/host`; the entries `outputs` that the script writes there are
in `folder` afterwards. `store` keeps the downloads, `log` gets the script's output. The
system is removed again.

# Returns
`nothing`.

# Exceptions
`ToolError` when this machine has no way to run it or the script fails.
"""
function run_in_rootfs(folder, script; outputs, store, log,
    rootfs = PYTOOLS_ROOTFS, backend::Symbol = guest_backend())
    cr = cleanroom_module()
    need(
        backend !== :none,
        "the build runs parts in an older system: " * cr.USERNS_SKIP *
        " (or build on WSL with wsl.exe reachable)",
    )
    mkpath(store)
    backend === :wsl && return run_in_wsl(folder, script; outputs, log, rootfs)
    rootfs_file = cr.ensure_rootfs(rootfs, store)
    root = folder * "-root"
    scratch = mkpath(folder * "-scratch")
    cr.userns_remove(root)
    mkpath(root)
    try
        cr.userns_unpack(rootfs_file, root)
        code, out = cr.userns_exec(root, "root", script, scratch;
            host = abspath(folder), workload = abspath(store))
        write(log, out)
        need(code == 0, "the build in the older system failed (see $log)")
    finally
        cr.userns_remove(root)    # its files belong to subordinate ids
    end
    return
end

"""
The WSL route of [`run_in_rootfs`](@ref): the distribution cannot see the file system of
the build machine, so the files go in and come out as `tar` streams (which keep the modes
and links that a Windows drive would lose).
"""
function run_in_wsl(folder, script; outputs, log, rootfs = PYTOOLS_ROOTFS)
    cr = cleanroom_module()
    exe_path = Platform.wsl_exe()
    host = cr.wsl_host(exe_path)
    name = GUEST_WSL_NAME
    need(
        !(name in cr.wsl_names(host)),
        "the distribution $name exists: `wsl --unregister $name` first",
    )
    windows_side = mkpath(cr.wsl_cache(exe_path))    # `wsl --import` needs a Windows path
    rootfs_file = cr.ensure_rootfs(rootfs, windows_side)
    vhd = joinpath(windows_side, "vhd-" * name)
    rm(vhd; recursive = true, force = true)
    mkpath(vhd)
    guest(words...) = cr.wsl_cmd(host.prog, "-d", name, "-u", "root", "--", words...)
    try
        Base.run(
            cr.wsl_cmd(host.prog, "--import", name, host.windows(vhd),
                host.windows(rootfs_file), "--version", "2"),
        )
        Base.run(guest("mkdir", "-p", "/mnt/host", "/mnt/workload"))
        Base.run(
            pipeline(`tar -cf - -C $(abspath(folder)) .`,
                guest("tar", "-xf", "-", "-C", "/mnt/host")),
        )
        code, out = cr.wsl_exec(host, name, "root", script, folder)
        write(log, out)
        need(code == 0, "the build in the older system failed (see $log)")
        packed = folder * ".out.tar"
        Base.run(pipeline(guest("tar", "-cf", "-", "-C", "/mnt/host", outputs...), packed))
        Base.run(`tar -xf $packed -C $(abspath(folder))`)
        rm(packed)
    finally
        Base.run(ignorestatus(cr.wsl_cmd(host.prog, "--unregister", name)))
        rm(vhd; recursive = true, force = true)
    end
    return
end

"Builds the Linux Python tools in [`PYTOOLS_ROOTFS`](@ref) ([`run_in_rootfs`](@ref))."
function build_pytools_linux(work)
    folder = joinpath(work, "pytools-guest")
    rm(folder; recursive = true, force = true)
    mkpath(folder)
    cp(Platform.which("uv"), joinpath(folder, "uv"))
    cp(joinpath(work, "baysol-pytools.py"), joinpath(folder, "baysol-pytools.py"))
    outputs = ["pytools", "pyvenv"]
    run_in_rootfs(folder, pytools_guest_script(py_packages()); outputs,
        store = download_store(work), log = joinpath(work, "pytools.log"))
    for name in outputs
        rm(joinpath(work, name); recursive = true, force = true)
        mv(joinpath(folder, name), joinpath(work, name))
    end
    return
end

"""
Fails the `pytools` stage when a frozen tool does not start, or on Linux when one of their
files needs a glibc newer than the bundle may.
"""
function check_pytools(work)
    dist = joinpath(work, "pytools", "baysol-pytools.dist")
    Platform.islinux() && glibc_floor_step(dist)
    start_pytools(joinpath(dist, exe("baysol-pytools")))
    return
end

"Stage `pytools`: propka3 and pdb2pqr as one Nuitka standalone program."
function stage_pytools(work)
    Platform.which("uv") === nothing && need(false, "uv is needed for the Python tools")
    entry = joinpath(work, "baysol-pytools.py")
    write(entry, "# SPDX-License-Identifier: $(project_license())\n\n" * PYTOOLS_ENTRY)
    if Platform.islinux()
        build_pytools_linux(work)
        check_pytools(work)
        return finish(work, "pytools")
    end
    venv = joinpath(work, "pyvenv")
    py = joinpath(venv, Platform.iswindows() ? "Scripts" : "bin", exe("python"))
    ok = isdir(venv) || rc(`uv venv --python $PY_VERSION $venv`)
    ok &= rc(`uv pip install --python $py $(py_packages())`)
    need(ok, "the Python environment failed")
    out = joinpath(work, "pytools")
    ok = guarded(
        `$py -m nuitka $NUITKA_FLAGS --output-dir=$out
        --output-filename=$(exe("baysol-pytools")) $entry`;
        log = joinpath(work, "pytools.log"),
        env = Dict("PATH" => dirname(py) * Platform.PATH_SEP * ENV["PATH"]))
    need(ok, "Nuitka failed (see $(joinpath(work, "pytools.log")))")
    check_pytools(work)
    finish(work, "pytools")
end
