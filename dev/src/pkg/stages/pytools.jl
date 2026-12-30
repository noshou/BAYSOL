# SPDX-License-Identifier: GPL-3.0-or-later

# The stage helpers (rc, done markers) and the pytools stage: one Nuitka program,
# `baysol-pytools`, with propka, pdb2pqr, tacoxDNA, oxDNA (through oxpy), OAT and OpenMM.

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
# Nuitka (stage `pytools`). The converters of tacoxDNA run their code under `__main__`, so
# they are data files that the program runs, not compiled modules. The `oxdna` and `ox2cif`
# steps are the programs of `src/hydrogenator/scaffold-python-programs.jl`, compiled as
# modules.
const PYTOOLS_ENTRY = raw"""
# The Python tools of BAYSOL in one executable (compiled by `bysl pkg` with Nuitka):
#   baysol-pytools propka3 ARGS...        propka 3.5.1
#   baysol-pytools pdb2pqr ARGS...        pdb2pqr 3.7.1, its repair limit lifted
#   baysol-pytools tacoxdna NAME ARGS...  the converter NAME of tacoxDNA
#   baysol-pytools oxdna INPUT            oxDNA (oxpy) runs the input file INPUT
#   baysol-pytools ox2cif ARGS...         OAT and OpenMM: oxDNA files to atomistic mmCIF
#   baysol-pytools check                  every part loads
# The Julia side runs them as `<baysol-pytools> <tool> ARGS`; no Python is installed.
import os
import runpy
import sys

USAGE = "usage: baysol-pytools propka3|pdb2pqr|tacoxdna|oxdna|ox2cif|check ARGS...\n"

def main() -> int:
    here = os.path.dirname(os.path.abspath(sys.argv[0]))
    # OpenMM looks for its plugins (the CPU and OpenCL platforms) beside the library it
    # loaded. The frozen program may load a copy of the library from another folder, so
    # the folder of the plugins is named here.
    plugins = os.path.join(here, "OpenMM.libs", "lib", "plugins")
    if os.path.isdir(plugins):
        os.environ.setdefault("OPENMM_PLUGIN_DIR", plugins)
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
    elif tool == "tacoxdna" and len(sys.argv) > 1:
        name = sys.argv.pop(1)
        sys.argv[0] = name
        runpy.run_path(os.path.join(here, "tacoxdna", name + ".tac"), run_name="__main__")
        return 0
    elif tool == "oxdna":
        import baysol_oxdna  # noqa: F401  (its top level is the program)
        return 0
    elif tool == "ox2cif":
        import baysol_ox2cif  # noqa: F401  (its top level is the program)
        return 0
    elif tool == "check":
        import openmm
        from openmm import app
        import oxpy  # noqa: F401
        import pdb2pqr.main  # noqa: F401
        import propka.run  # noqa: F401
        import scadnano  # noqa: F401
        from oxDNA_analysis_tools import oxDNA_PDB  # noqa: F401
        from libs import base, cadnano_utils, readers, topology, utils  # noqa: F401

        names = [
            openmm.Platform.getPlatform(i).getName()
            for i in range(openmm.Platform.getNumPlatforms())
        ]
        if "CPU" not in names:
            raise RuntimeError(
                f"no CPU platform; platforms {names}; "
                f"plugin folder {openmm.Platform.getDefaultPluginsDirectory()}; "
                f"load failures {openmm.Platform.getPluginLoadFailures()}; "
                f"files {sorted(os.listdir(here))[:80]}"
            )
        app.ForceField("amber14/DNA.OL15.xml", "amber14/RNA.OL3.xml", "implicit/obc2.xml")
        return 0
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
falls back to numpy's own loops. pdb2pqr uses numpy only for 3-vector geometry, OAT and
OpenMM for small arrays, so no BLAS speed is lost. Linux only: the macOS wheels use
Accelerate and Windows needs MSVC.
"""
const NUMPY_NOBLAS_FLAGS = [
    "--reinstall-package", "numpy", "--no-binary", "numpy",
    "--config-setting=setup-args=-Dblas=none",
    "--config-setting=setup-args=-Dlapack=none",
    "--config-setting=setup-args=-Dallow-noblas=true",
]

"""
The source archives of the GPL parts, at fixed revisions: `name`, `rev`, `url`, `sha256`.
oxDNA holds oxpy and OAT (`analysis/`) in the same repository.
"""
const PYTOOLS_SOURCES = (
    (name = "oxDNA", rev = "d8885ba8a6058332d5d64b36d271b3c2dae3b1e1",
        url = "https://github.com/lorenzo-rovigatti/oxDNA",
        sha256 = "aeec5fd04f94395ead0c547b8853ed87737289c103782fe38688701a628ab7ff"),
    (name = "tacoxDNA", rev = "d1a7488ecf07478a86248c99db9906c5ddef4721",
        url = "https://github.com/lorenzo-rovigatti/tacoxDNA",
        sha256 = "e0633fc42c10fda295464642458df4854f7864de5813e9b45f05c619cf4d7769"),
)

"The `dlfcn-win32` release that the Windows build of oxpy links."
const DLFCN_TAG = "v1.4.1"

"""
The license text of OpenMM. The wheel holds none; the text of its source tag covers the
parts of OpenMM (MIT, BSD, zlib and others). Checked by its SHA-256.
"""
const OPENMM_LICENSE = (
    url = "https://raw.githubusercontent.com/openmm/openmm/8.6.1/" *
          "docs-source/licenses/Licenses.txt",
    sha256 = "437b7168cc997abea3b5f2a9e0fb6894f96de77b9c69be428ccfcfe9bed58293",
)

# Windows only. MinGW has no `drand48` and no `getline`: this header gives them. The random
# generator is the POSIX one; its state is in an inline function, so all files share it.
const PYTOOLS_POSIX48 = raw"""
#pragma once
#include <stdio.h>
#include <stdlib.h>
#include <sys/types.h>
inline unsigned long long &baysol_state48() {
    static unsigned long long state = 0x1234abcd330eULL;
    return state;
}
inline void srand48(long seed) {
    baysol_state48() = ((unsigned long long) (seed & 0xffffffffL) << 16) | 0x330eULL;
}
inline unsigned long long baysol_next48() {
    unsigned long long &x = baysol_state48();
    x = (0x5deece66dULL * x + 0xbULL) & 0xffffffffffffULL;
    return x;
}
inline double drand48() {
    return (double) baysol_next48() / 281474976710656.0;
}
inline long lrand48() {
    return (long) (baysol_next48() >> 17);
}
inline ssize_t getline(char **line, size_t *size, FILE *file) {
    size_t n = 0;
    int c = EOF;
    if (*line == NULL) *size = 0;  // the caller may leave the size unset
    while ((c = fgetc(file)) != EOF) {
        if (n + 2 > *size) {
            size_t more = *size < 64 ? 128 : *size * 2;
            char *grown = (char *) realloc(*line, more);
            if (grown == NULL) return -1;
            *line = grown;
            *size = more;
        }
        (*line)[n++] = (char) c;
        if (c == '\n') break;
    }
    if (n == 0) return -1;
    (*line)[n] = '\0';
    return (ssize_t) n;
}
inline unsigned short *seed48(unsigned short seed[3]) {
    static unsigned short old[3];
    unsigned long long &x = baysol_state48();
    for (int i = 0; i < 3; i++) old[i] = (unsigned short) (x >> (16 * i));
    x = (unsigned long long) seed[0] | ((unsigned long long) seed[1] << 16) |
        ((unsigned long long) seed[2] << 32);
    return old;
}
"""

# Windows only. The signal manager of oxDNA uses Unix headers; BAYSOL does not need it.
const PYTOOLS_SIGNAL_H = raw"""
#pragma once
namespace SignalManager {
void manage_segfault();
}
"""
const PYTOOLS_SIGNAL_CPP = raw"""
#include "SignalManager.h"
void SignalManager::manage_segfault() {}
"""

# Windows only. The line of the oxDNA `CMakeLists.txt` that
# quotes its definitions for a Unix shell, and its replacement.
const PYTOOLS_CMAKE_LINE = raw"""
ADD_DEFINITIONS(-D'RELEASE="${tag}"' -D'GIT_COMMIT="${revision}"' -D'BUILD_TIME="${today}"')
"""
const PYTOOLS_CMAKE_WINDOWS = raw"""
add_compile_definitions([[RELEASE="pinned"]] [[GIT_COMMIT="pinned"]] [[BUILD_TIME="-"]])
"""

# CMake lines of oxDNA are indented with tabs; the source holds four spaces for each.
# A line that ends in `<<` goes on in the next line, which starts with `>>` (no blanks).
function tabbed(text)
    joined = replace(text, "<<\n>>" => "")
    return replace(joined, r"^( {4})+"m => m -> "\t"^(length(m) ÷ 4))
end

# Every system. The link block of the oxpy module (`src/oxpy/CMakeLists.txt`): it links
# `libpython` on Linux and Windows and leaves `tinyexpr` out, so `te_interp` is missing. A
# Python module must not name `libpython` (the frozen program has none by that name); only
# Windows needs the import library. `tinyexpr` is a static library of oxDNA.
const OXPY_LINK_OLD = tabbed(raw"""
    if(APPLE)
        target_link_libraries(core PUBLIC oxdna_common pybind11::headers)
        set_target_properties(core PROPERTIES LINK_FLAGS "-undefined dynamic_lookup")
    else()
        target_link_libraries(core PUBLIC oxdna_common pybind11::headers <<
>>${Python_LIBRARIES})
    endif()
""")
const OXPY_LINK_NEW = tabbed(raw"""
    set_target_properties(tinyexpr PROPERTIES POSITION_INDEPENDENT_CODE ON)
    target_link_libraries(core PUBLIC oxdna_common tinyexpr pybind11::headers)
    if(APPLE)
        set_target_properties(core PROPERTIES LINK_FLAGS "-undefined dynamic_lookup")
    elseif(WIN32)
        target_link_libraries(core PUBLIC ${Python_LIBRARIES})
    endif()
""")

# Every system. `sys.setdlopenflags` does not exist on Windows.
const OXPY_INIT_OLD = "sys.setdlopenflags(os.RTLD_GLOBAL | os.RTLD_LAZY)"
const OXPY_INIT_NEW = "if hasattr(sys, 'setdlopenflags'):\n    $OXPY_INIT_OLD"

"""
    patch_oxdna(oxdna; windows = Platform.iswindows()) -> String

Changes the oxDNA source in `oxdna` so that the `oxpy` module builds with the compilers of
this build, and returns the path of the header that Windows needs in each file (empty
elsewhere). Every system: the link block and the `oxpy` start file. Windows: MinGW source
changes.

# Returns
The header path with `/` separators, or `""`.

# Exceptions
`ToolError` when a text that the patch replaces is not in the source (the revision changed).
"""
function patch_oxdna(oxdna; windows::Bool = Platform.iswindows())::String
    edit(file, old, new) = begin
        text = replace(read(file, String), "\r\n" => "\n")
        need(occursin(old, text), "oxDNA $(basename(file)) has no text to change")
        write(file, replace(text, old => new))
    end
    oxpy = joinpath(oxdna, "src", "oxpy")
    edit(joinpath(oxpy, "CMakeLists.txt"), OXPY_LINK_OLD, OXPY_LINK_NEW)
    edit(joinpath(oxpy, "__init__.py"), OXPY_INIT_OLD, OXPY_INIT_NEW)
    windows || return ""
    edit(joinpath(oxdna, "CMakeLists.txt"), PYTOOLS_CMAKE_LINE, PYTOOLS_CMAKE_WINDOWS)
    utilities = joinpath(oxdna, "src", "Utilities")
    write(joinpath(utilities, "SignalManager.h"), PYTOOLS_SIGNAL_H)
    write(joinpath(utilities, "SignalManager.cpp"), PYTOOLS_SIGNAL_CPP)
    header = joinpath(oxdna, "baysol-posix48.h")
    write(header, PYTOOLS_POSIX48)
    return replace(header, '\\' => '/')
end

"The converters of tacoxDNA that the program runs."
const PYTOOLS_CONVERTERS = [
    "cadnano_oxDNA", "scadnano_oxDNA", "CanDo_oxDNA", "rpoly_oxDNA", "vHelix_oxDNA",
    "Tiamat_oxDNA", "PDB_oxDNA", "LAMMPS_oxDNA", "XYZ_oxDNA",
]

"The packages of the build venv whose license files are not shipped (build tools). Nuitka
is not one of them: its runtime is compiled into the program, so its license ships."
const PYTOOLS_UNSHIPPED = [
    "patchelf", "ordered_set", "pip", "setuptools", "wheel",
]

"What Nuitka is told about the tools, on every system."
const NUITKA_FLAGS = [
    "--standalone",
    [
        "--include-package=$p" for p in
        ("pdb2pqr", "propka", "openmm", "oxDNA_analysis_tools", "scadnano", "oxpy", "libs")
    ]...,
    [
        "--include-package-data=$p" for p in
        ("pdb2pqr", "propka", "openmm", "oxDNA_analysis_tools")
    ]...,
    # the modules that only the converter files import
    [
        "--include-module=$m" for m in
        ("argparse", "collections", "copy", "getopt", "inspect", "itertools", "json",
            "math", "pickle", "random", "re")
    ]...,
    "--python-flag=no_docstrings", "--noinclude-unittest-mode=nofollow",
    "--noinclude-setuptools-mode=nofollow", "--noinclude-pytest-mode=nofollow",
    "--noinclude-pydoc-mode=nofollow", "--assume-yes-for-downloads",
]

"""
The system that the Linux `squashfuse` programs are built in (`squashfs.jl`): Ubuntu 20.04,
whose glibc is `glibc` (`Platform.MIN_VERSIONS.build`, 2.31). The Python tools are built in
the AlmaLinux 9 image of [`pytools_rootfs`](@ref) instead, because the OpenMM wheels need
glibc 2.34, the minimum of a user's system.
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
    pytools_rootfs()

The system the Linux Python tools are built in: the AlmaLinux 9 image of the clean room.
Its glibc is 2.34: the OpenMM wheels need that version, and it is the minimum of a user's
system (`Platform.MIN_VERSIONS.system`). Built on the host, numpy and the Nuitka program
take the host's glibc (2.44 on Fedora 45) and fail to start on older systems.

# Returns
The image, as [`run_in_rootfs`](@ref) takes it.

# Exceptions
None.
"""
pytools_rootfs() = only(
    t for t in cleanroom_module().LINUX_TARGETS if t.name == "almalinux-9"
)

"The folder of the source archive of `source` once unpacked."
source_folder(source) = source.name * "-" * source.rev

"""
The source archive of `source` in `store`, downloaded once and checked.

# Returns
The path.

# Exceptions
`ToolError` when the checksum differs; the download errors.
"""
function pytools_source(source, store)::String
    mkpath(store)
    path = joinpath(store, source.name * "-" * source.rev * ".tar.gz")
    isfile(path) ||
        download_retry(source.url * "/archive/$(source.rev).tar.gz", path)
    got = cleanroom_module().sha256_file(path)
    got == source.sha256 || (rm(path; force = true);
        need(false, "$(source.name): wrong checksum $got"))
    return path
end

"""
The license text of OpenMM in `store` ([`OPENMM_LICENSE`](@ref)), downloaded once.

# Exceptions
`ToolError` when the checksum differs; the download errors.
"""
function openmm_license(store)::String
    mkpath(store)
    path = joinpath(store, "openmm-Licenses.txt")
    isfile(path) || download_retry(OPENMM_LICENSE.url, path)
    got = cleanroom_module().sha256_file(path)
    got == OPENMM_LICENSE.sha256 || (rm(path; force = true);
        need(false, "OpenMM license: wrong checksum $got"))
    return path
end

"""
    untar(archive, folder; os = Platform.os())

Unpacks the `.tar.gz` file `archive` into `folder`. Windows uses `cmake -E tar` (its own
reader, the build needs `cmake` there anyway): the `tar` of Git for Windows pipes the file
through a `gzip` of its own, which ended with `unexpected end of file` on a runner.
"""
function untar(archive, folder; os = Platform.os())::Nothing
    mkpath(folder)
    if os === :windows
        cmake = something(Platform.find_tool("cmake"), "cmake")
        cd(folder) do
            Base.run(`$cmake -E tar xzf $archive`)
        end
    else
        Base.run(`tar -xzf $archive -C $folder`)
    end
    return nothing
end

"""
Unpacks the source archives into `folder`, patches oxDNA ([`patch_oxdna`](@ref)).

# Returns
`(oxdna, taco, header)`: the two source folders and the header path of Windows.
"""
function unpack_sources(folder, store)
    for source in PYTOOLS_SOURCES
        untar(pytools_source(source, store), folder)
    end
    cp(openmm_license(store), joinpath(folder, "openmm-Licenses.txt"); force = true)
    oxdna, taco = joinpath.(folder, source_folder.(PYTOOLS_SOURCES))
    return oxdna, taco, patch_oxdna(oxdna)
end

"""
    pytools_guest_script(packages) -> String

The commands that build the Python tools inside [`pytools_rootfs`](@ref). The work folder
`/mnt/host` holds `uv`, the program files and `src/` (the unpacked and patched sources) and
gets `pytools/` and `pyvenv/` (with `patchelf`, which the `bundle` stage uses);
`/mnt/workload` holds the `uv` cache. No LTO: the linker of some systems crashes on it.
The module `oxpy` holds its `libstdc++`, so the system's is not asked for. It does not
hold `libgcc`: the unwinder of the image's `libgcc` needs `_dl_find_object` of glibc 2.35
(AlmaLinux adds it to its 2.34), and each system has a `libgcc_s` of its own.

# Returns
The `sh` text.

# Exceptions
None.
"""
function pytools_guest_script(packages)::String
    sh(words) = join(["'$w'" for w in words], " ")
    venv = "/opt/venv/bin/python"
    oxdna, taco = "/mnt/host/src/" .* source_folder.(PYTOOLS_SOURCES)
    site = "/opt/venv/lib/python$PY_VERSION/site-packages"
    dist = "/mnt/host/pytools/baysol-pytools.dist"
    skip = join(["$(replace(p, '_' => '?'))-*" for p in PYTOOLS_UNSHIPPED], "|")
    return join(
        [
            "set -e",
            "export PATH=$GUEST_BUILD_PATH HOME=/root",
            "export UV_CACHE_DIR=/mnt/workload/uv-cache UV_PYTHON_INSTALL_DIR=/opt/uvpy",
            "dnf install -y -q --enablerepo=crb gcc gcc-c++ libstdc++-static make cmake " *
            "tar gzip findutils",
            "U=/mnt/host/uv",
            "\$U venv -q --python $PY_VERSION /opt/venv",
            "\$U pip install --python $venv " * sh(packages),
            "\$U pip install --python $venv " * sh(NUMPY_NOBLAS_FLAGS) * " numpy==2.5.5",
            "\$U pip install --python $venv --no-deps $oxdna/analysis",
            "cmake -S $oxdna -B /opt/oxdna -DCMAKE_BUILD_TYPE=Release " *
            "-DNATIVE_COMPILATION=OFF -DPython=ON -DDEFAULT_PYTHON=$venv " *
            "'-DCMAKE_MODULE_LINKER_FLAGS=-static-libstdc++'",
            "cmake --build /opt/oxdna -j \$(nproc) --target core",
            "cp -r /opt/oxdna/python/oxpy $site/oxpy",
            "PYTHONPATH=$taco/src:/mnt/host PATH=/opt/venv/bin:\$PATH " *
            "$venv -m nuitka " * sh(NUITKA_FLAGS) *
            " --lto=no --output-dir=/mnt/host/pytools" *
            " --output-filename=baysol-pytools /mnt/host/baysol-pytools.py",
            # OpenMM loads its platforms from the folder beside the package
            "cp -a $site/OpenMM.libs $dist/",
            # the image's libgcc_s needs a symbol that AlmaLinux adds to glibc 2.34
            # (version 2.35); each Linux system has a libgcc_s of its own
            "rm -f $dist/libgcc_s.so.1",
            "mkdir -p $dist/tacoxdna $dist/licenses/oxDNA-libraries",
            join(
                [
                    "cp $taco/src/$n.py $dist/tacoxdna/$n.tac" for
                    n in PYTOOLS_CONVERTERS
                ],
                "\n",
            ),
            "cp $oxdna/LICENSE $dist/licenses/oxDNA.txt",
            "cp $taco/LICENSE $dist/licenses/tacoxDNA.txt",
            "mkdir -p $dist/licenses/openmm",
            "cp /mnt/host/src/openmm-Licenses.txt $dist/licenses/openmm/Licenses.txt",
            "for f in $oxdna/src/extern/*/LICENSE* $oxdna/src/oxpy/pybind11/LICENSE; do " *
            "d=\$(basename \$(dirname \$f)); " *
            "cp \$f $dist/licenses/oxDNA-libraries/\$d.txt; done",
            # each package's own license files, as its wheel holds them; when it holds
            # none, the License lines of its METADATA (check_licenses needs a text)
            "for d in $site/*.dist-info; do " *
            "n=\$(basename \$d .dist-info); " *
            "case \$n in $skip) continue;; esac; " *
            "mkdir -p $dist/licenses/\$n; " *
            "for f in \$d/LICENSE* \$d/licenses; do " *
            "[ -e \$f ] && cp -r \$f $dist/licenses/\$n/; " *
            "done; " *
            "[ -n \"\$(ls $dist/licenses/\$n)\" ] || " *
            "grep -E '^License(-Expression)?:' \$d/METADATA 2>/dev/null " *
            "| grep -v UNKNOWN > $dist/licenses/\$n/LICENSE || true; " *
            "done; true",
            "for d in " *
            join(["$dist/licenses/$p-*" for p in PYTOOLS_LICENSE_IN_OXDNA], " ") *
            "; do [ -d \$d ] && cp $dist/licenses/oxDNA.txt \$d/LICENSE; done; true",
            "mkdir -p /mnt/host/pyvenv/bin",
            "cp /opt/venv/bin/patchelf /mnt/host/pyvenv/bin/patchelf",
        ],
        "\n",
    )
end

"""
    guest_backend(; userns, wslhost, wsl) -> Symbol

How a script runs in [`pytools_rootfs`](@ref) on this build machine: `:userns` (rootless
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

Runs the `sh` text `script` as root in a fresh `rootfs` ([`pytools_rootfs`](@ref)). The
files of `folder` are at `/mnt/host`; the entries `outputs` that the script writes there are
in `folder` afterwards. `store` keeps the downloads, `log` gets the script's output. The
system is removed again.

# Returns
`nothing`.

# Exceptions
`ToolError` when this machine has no way to run it or the script fails.
"""
function run_in_rootfs(folder, script; outputs, store, log,
    rootfs = pytools_rootfs(), backend::Symbol = guest_backend())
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
function run_in_wsl(folder, script; outputs, log, rootfs = pytools_rootfs())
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

"Writes the Python files of the program into `folder`: the entry and the two step modules."
function write_pytools_programs(folder)
    spdx = "# SPDX-License-Identifier: $(project_license())\n\n"
    write(joinpath(folder, "baysol-pytools.py"), spdx * PYTOOLS_ENTRY)
    write(joinpath(folder, "baysol_oxdna.py"), spdx * scaffold_program(:_OXDNA_PY))
    write(joinpath(folder, "baysol_ox2cif.py"), spdx * scaffold_program(:_OX2CIF_PY))
    return nothing
end

"""
The program text `name` of `src/hydrogenator/scaffold-python-programs.jl`,
read from the\nBAYSOL sources.
"""
function scaffold_program(name::Symbol)::String
    file = joinpath(Common.root(), "src", "hydrogenator", "scaffold-python-programs.jl")
    scope = Module()
    Base.include(scope, file)
    return Base.invokelatest(getglobal, scope, name)::String
end

"""
The notice of the tools: what is in the folder, where its licenses are, and where the
sources of the GPL parts are. It states no license terms of its own: the files are the
terms.
"""
function pytools_notice()::String
    sources = join(
        [
            "  $(s.name): $(s.url)/archive/$(s.rev).tar.gz\n    SHA-256 $(s.sha256)"
            for s in PYTOOLS_SOURCES
        ],
        "\n",
    )
    return """
    BAYSOL is free software (see the file LICENSE of the folder `baysol`). The program
    `baysol-pytools` holds these third-party parts. The terms of each part are in its
    license files; read them, not this list.

      oxDNA and oxpy, its Python binding   licenses/oxDNA.txt
      oxDNA_analysis_tools (OAT)           licenses/oxDNA.txt (the same repository)
      libraries inside oxDNA               licenses/oxDNA-libraries/
      tacoxDNA                             licenses/tacoxDNA.txt
      Nuitka (its runtime is compiled into the program)
                                           licenses/nuitka-*/
      propka, pdb2pqr, OpenMM, numpy, zstandard, scadnano and their dependencies
                                           licenses/<package>/

    The source of each GPL part is at a fixed revision:
    $sources
    The commands that build the program and the changes to the oxDNA source are in
    dev/src/pkg/stages/pytools.jl of BAYSOL.
    """
end

"Packages that hold no license text: their license is the one of oxDNA (`oxDNA.txt`)."
const PYTOOLS_LICENSE_IN_OXDNA = ["oxdna_analysis_tools"]

"""
The license files that the build of the tools must have made: the three texts, the libraries
of oxDNA, and a folder for each of these packages.
"""
const PYTOOLS_LICENSED =
    ["propka", "pdb2pqr", "openmm", "numpy", "zstandard", "scadnano", "nuitka"]

"""
    check_licenses(dist) -> Nothing

Fails the build when the license files of `dist/licenses` are not complete
([`PYTOOLS_LICENSED`](@ref)): a program that ships a part without its license is not
shipped.

# Exceptions
`ToolError` that names what is missing.
"""
function check_licenses(dist)::Nothing
    folder = joinpath(dist, "licenses")
    names = isdir(folder) ? lowercase.(readdir(folder)) : String[]
    lacking = [f for f in ("notice.txt", "oxdna.txt", "tacoxdna.txt") if !(f in names)]
    libraries = joinpath(folder, "oxDNA-libraries")
    (isdir(libraries) && length(readdir(libraries)) >= 5) ||
        push!(lacking, "oxDNA-libraries/")
    for p in PYTOOLS_LICENSED
        any(startswith(n, p) && n != "$p.txt" for n in names) || push!(lacking, p)
    end
    # every package folder holds a file with text, not only an empty file
    for name in (isdir(folder) ? readdir(folder) : String[])
        path = joinpath(folder, name)
        name == "oxDNA-libraries" && continue
        isdir(path) && !has_license_text(path) && push!(lacking, "$name (no text)")
    end
    need(isempty(lacking), "license files missing in $folder: $(join(lacking, ", "))")
    return nothing
end

"True when `folder` holds a file with at least one byte, below it."
function has_license_text(folder)::Bool
    for (dir, _, files) in walkdir(folder), f in files
        filesize(joinpath(dir, f)) > 0 && return true
    end
    return false
end

"""
    metadata_license(info) -> String

The `License:` and `License-Expression:` lines of the METADATA file of the dist-info folder
`info`, without the lines that say `UNKNOWN`; `""` when none is left. It is the license
text of a package that ships no license file.
"""
function metadata_license(info)::String
    file = joinpath(info, "METADATA")
    isfile(file) || return ""
    lines = [
        l for l in eachline(file) if
        (startswith(l, "License:") || startswith(l, "License-Expression:")) &&
            !occursin("UNKNOWN", l)
    ]
    return isempty(lines) ? "" : join(lines, "\n") * "\n"
end

"""
    oxdna_package_licenses(licenses) -> Vector{String}

Gives each package of [`PYTOOLS_LICENSE_IN_OXDNA`](@ref) its own license file: a copy of
`oxDNA.txt`, the license of the repository that holds it. Returns the folders.
"""
function oxdna_package_licenses(licenses)::Vector{String}
    text = joinpath(licenses, "oxDNA.txt")
    isfile(text) || throw(ToolError("$WHO: no license of oxDNA: $text", 1))
    folders = [
        joinpath(licenses, n) for
        n in readdir(licenses) if isdir(joinpath(licenses, n)) &&
            any(startswith(lowercase(n), p) for p in PYTOOLS_LICENSE_IN_OXDNA)
    ]
    foreach(d -> cp(text, joinpath(d, "LICENSE"); force = true), folders)
    return folders
end

"Builds the Linux Python tools in [`pytools_rootfs`](@ref) ([`run_in_rootfs`](@ref))."
function build_pytools_linux(work)
    folder = joinpath(work, "pytools-guest")
    rm(folder; recursive = true, force = true)
    mkpath(joinpath(folder, "src"))
    cp(Platform.which("uv"), joinpath(folder, "uv"))
    write_pytools_programs(folder)
    unpack_sources(joinpath(folder, "src"), download_store(work))
    outputs = ["pytools", "pyvenv"]
    run_in_rootfs(folder, pytools_guest_script(py_packages()); outputs,
        store = download_store(work), log = joinpath(work, "pytools.log"),
        rootfs = pytools_rootfs())
    for name in outputs
        rm(joinpath(work, name); recursive = true, force = true)
        mv(joinpath(folder, name), joinpath(work, name))
    end
    write(joinpath(work, "pytools", "baysol-pytools.dist", "licenses", "NOTICE.txt"),
        pytools_notice())
    return
end

"""
    pytools_native_env(work) -> Vector{Pair{String,String}}

The environment of the native build of the tools. On Windows the folders of the MinGW-w64
compiler and of `cmake` (found by `Platform.find_tool`, so a tool that its installer left
off the PATH counts) come first on the `PATH`, and setuptools builds the C extension of OAT
with MinGW-w64 (`DIST_EXTRA_CONFIG`), so no Visual Studio is needed. Empty elsewhere.
"""
function pytools_native_env(work)::Vector{Pair{String,String}}
    Platform.iswindows() || return Pair{String,String}[]
    dirs = String[]
    for tool in ("gcc", "g++", "cmake", "mingw32-make")
        found = Platform.find_tool(tool)
        found === nothing || push!(dirs, dirname(found))
    end
    config = joinpath(mkpath(work), "distutils-mingw.cfg")
    write(config, "[build]\ncompiler=mingw32\n[build_ext]\ncompiler=mingw32\n")
    return [
        "PATH" => join(unique(dirs), Platform.PATH_SEP) * Platform.PATH_SEP * ENV["PATH"],
        "DIST_EXTRA_CONFIG" => config,
    ]
end

"""
Builds the tools on macOS and Windows with the compilers of the build machine (`cmake`,
and on Windows MinGW with `dlfcn-win32`, linked statically). No system of either kind has
run it as one program.
"""
function build_pytools_native(work)
    withenv(pytools_native_env(work)...) do
        _build_pytools_native(work)
    end
end

function _build_pytools_native(work)
    folder = joinpath(work, "pytools-native")
    rm(folder; recursive = true, force = true)
    mkpath(folder)
    write_pytools_programs(folder)
    oxdna, taco, header = unpack_sources(folder, download_store(work))
    venv = joinpath(work, "pyvenv")
    py = joinpath(venv, Platform.iswindows() ? "Scripts" : "bin", exe("python"))
    ok = isdir(venv) || rc(`uv venv --python $PY_VERSION $venv`)
    ok &= rc(`uv pip install --python $py $(py_packages())`)
    ok &= rc(`uv pip install --python $py --no-deps $(joinpath(oxdna, "analysis"))`)
    need(ok, "the Python environment failed")
    # oxpy, the Python binding of oxDNA, in the venv, so that Nuitka finds it
    build = joinpath(folder, "oxpy-build")
    flags = ["-DCMAKE_BUILD_TYPE=Release", "-DNATIVE_COMPILATION=OFF", "-DPython=ON",
        "-DDEFAULT_PYTHON=$(replace(py, '\\' => '/'))"]
    if Platform.iswindows()
        prefix = build_dlfcn(folder, download_store(work))
        append!(flags,
            [
                "-G", "MinGW Makefiles",
                "-DCMAKE_CXX_FLAGS=-I$prefix/include -include \"$header\" " *
                "-DSIGUSR2=SIGBREAK",
                # the MinGW runtime inside the module: no DLL of it is shipped
                "-DCMAKE_MODULE_LINKER_FLAGS=-static",
                "-DCMAKE_CXX_STANDARD_LIBRARIES=$prefix/lib/libdl.a -lpsapi",
            ])
    end
    need(rc(`cmake -S $oxdna -B $build $flags`), "cmake of oxpy failed")
    cmake = `cmake --build $build --config Release --target core --parallel`
    need(rc(`$cmake $(logical_cores())`), "oxpy failed")
    site = strip(
        read(
            `$py -c "import sysconfig; print(sysconfig.get_paths()['purelib'])"`, String,
        ),
    )
    package = joinpath(site, "oxpy")
    rm(package; recursive = true, force = true)
    cp(joinpath(build, "python", "oxpy"), package)
    Platform.iswindows() && mv(joinpath(package, "core.so"), joinpath(package, "core.pyd"))
    out = joinpath(work, "pytools")
    rm(out; recursive = true, force = true)
    paths = join([joinpath(taco, "src"), folder], Platform.iswindows() ? ";" : ":")
    ok = guarded(
        `$py -m nuitka $NUITKA_FLAGS --output-dir=$out
        --output-filename=$(exe("baysol-pytools"))
        $(joinpath(folder, "baysol-pytools.py"))`;
        log = joinpath(work, "pytools.log"),
        env = Dict("PYTHONPATH" => paths,
            "PATH" => dirname(py) * Platform.PATH_SEP * ENV["PATH"]))
    need(ok, "Nuitka failed (see $(joinpath(work, "pytools.log")))")
    dist = joinpath(out, "baysol-pytools.dist")
    cp(joinpath(site, "OpenMM.libs"), joinpath(dist, "OpenMM.libs"))
    openmm_plugin_rpaths(dist)
    mkpath(joinpath(dist, "tacoxdna"))
    for n in PYTOOLS_CONVERTERS
        cp(joinpath(taco, "src", n * ".py"), joinpath(dist, "tacoxdna", n * ".tac"))
    end
    licenses = joinpath(dist, "licenses")
    mkpath(joinpath(licenses, "oxDNA-libraries"))
    cp(joinpath(oxdna, "LICENSE"), joinpath(licenses, "oxDNA.txt"))
    cp(joinpath(taco, "LICENSE"), joinpath(licenses, "tacoxDNA.txt"))
    mkpath(joinpath(licenses, "openmm"))
    cp(
        joinpath(folder, "openmm-Licenses.txt"),
        joinpath(licenses, "openmm", "Licenses.txt"),
    )
    for (d, _, names) in walkdir(joinpath(oxdna, "src")), n in names
        (startswith(n, "LICENSE") && (occursin("extern", d) || endswith(d, "pybind11"))) ||
            continue
        cp(joinpath(d, n), joinpath(licenses, "oxDNA-libraries", basename(d) * ".txt"))
    end
    for info in filter(endswith(".dist-info"), readdir(site; join = true))
        name = splitext(basename(info))[1]
        any(startswith(lowercase(name), p * "-") for p in PYTOOLS_UNSHIPPED) && continue
        target = mkpath(joinpath(licenses, name))
        for f in readdir(info; join = true)
            (startswith(basename(f), "LICENSE") || basename(f) == "licenses") || continue
            cp(f, joinpath(target, basename(f)); force = true)
        end
        if isempty(readdir(target))    # no license file: the METADATA names it
            write(joinpath(target, "LICENSE"), metadata_license(info))
        end
    end
    oxdna_package_licenses(licenses)
    write(joinpath(licenses, "NOTICE.txt"), pytools_notice())
    return
end

"""
    openmm_plugin_rpaths(dist; os = Platform.os(), runner = rc, reader = readchomp)

The OpenMM wheel for macOS names its libraries `@rpath/libOpenMM.dylib` and
sets the rpath `\$ORIGIN`, which dyld does not know. No plugin loads, and
OpenMM then has no `CPU` platform. Each plugin gets the rpaths `@loader_path`
(its sister plugins) and `@loader_path/../../..` (the libraries at the root of
`dist`), and a new ad-hoc signature, because `install_name_tool` invalidates
the old one. Does nothing on other systems. Returns the plugin files.
"""
function openmm_plugin_rpaths(
    dist;
    os = Platform.os(),
    runner = rc,
    reader = f -> readchomp(`otool -l $f`),
)
    os === :macos || return String[]
    folder = joinpath(dist, "OpenMM.libs", "lib", "plugins")
    isdir(folder) || return String[]
    plugins = sort!(filter(endswith(".dylib"), readdir(folder; join = true)))
    wanted = ["@loader_path", "@loader_path/../../.."]
    for f in plugins
        have = [m.captures[1] for m in eachmatch(r"path (\S+) \(offset", reader(f))]
        for path in wanted
            path in have && continue
            need(runner(`install_name_tool -add_rpath $path $f`),
                "install_name_tool failed: $(basename(f))")
        end
    end
    sign_macos(plugins; runner)
    return plugins
end

"Builds `dlfcn-win32` as a static library under `folder`; returns its prefix."
function build_dlfcn(folder, store)::String
    archive = joinpath(store, "dlfcn-win32-$DLFCN_TAG.tar.gz")
    isfile(archive) || download_retry(
        "https://github.com/dlfcn-win32/dlfcn-win32/archive/refs/tags/$DLFCN_TAG.tar.gz",
        archive)
    untar(archive, folder)
    source = joinpath(folder, "dlfcn-win32-" * DLFCN_TAG[2:end])
    build, prefix = joinpath(folder, "dlfcn-build"), joinpath(folder, "dlfcn")
    ok = rc(
        `cmake -S $source -B $build -G "MinGW Makefiles" -DBUILD_SHARED_LIBS=OFF
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=$prefix`,
    )
    ok &= rc(`cmake --build $build --target install`)
    need(ok, "dlfcn-win32 failed")
    return replace(prefix, '\\' => '/')
end

"""
Fails the `pytools` stage when a frozen tool does not start, when the scaffold
chain does not run on the sample, when the license files are incomplete, or on
Linux when one of the files needs a glibc newer than the bundle may.
"""
function check_pytools(work)
    dist = joinpath(work, "pytools", "baysol-pytools.dist")
    check_licenses(dist)
    Platform.islinux() && glibc_floor_step(dist)
    start_pytools(joinpath(dist, exe("baysol-pytools")))
    return
end

"""
Stage `pytools`: propka, pdb2pqr, tacoxDNA, oxDNA (oxpy), OAT and OpenMM as one Nuitka
standalone program. The files that no tool loads are left out of the folder here
([`prune_pytools`](@ref)), before the check, so that the check runs on what ships.
"""
function stage_pytools(work)
    Platform.which("uv") === nothing && need(false, "uv is needed for the Python tools")
    Platform.islinux() ? build_pytools_linux(work) : build_pytools_native(work)
    dist = joinpath(work, "pytools", "baysol-pytools.dist")
    freed = prune_pytools(dist)
    note("  pytools: $(round(freed / 2^20; digits = 1)) MiB of unused numpy files left out")
    check_pytools(work)
    finish(work, "pytools")
end
