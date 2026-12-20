# SPDX-License-Identifier: GPL-3.0-or-later

# The design stage: oxDNA compiled from its source, and the Python steps of the design
# chain (tacoxDNA, OAT, OpenMM) frozen by Nuitka into one program, `baysol-design`. It is a
# program of its own: the OpenMM wheels need a newer glibc than the one the propka and
# pdb2pqr build uses.

# The entry of the frozen program. The converters of tacoxDNA run their code under
# `__main__`, so they are data files that the program runs, not compiled modules.
const DESIGN_ENTRY = raw"""
# The design tools of BAYSOL in one executable (compiled by `bysl pkg` with Nuitka):
#   baysol-design tacoxdna NAME ARGS...    the converter NAME of tacoxDNA
#   baysol-design allatom ARGS...          OAT and OpenMM: the all-atom mmCIF
#   baysol-design check                    every part loads
import os
import runpy
import sys

USAGE = "usage: baysol-design tacoxdna|allatom|check ARGS...\n"


def main() -> int:
    here = os.path.dirname(os.path.abspath(sys.argv[0]))
    tool = sys.argv.pop(1) if len(sys.argv) > 1 else ""
    if tool == "tacoxdna" and len(sys.argv) > 1:
        name = sys.argv.pop(1)
        sys.argv[0] = name
        runpy.run_path(os.path.join(here, "tacoxdna", name + ".tac"), run_name="__main__")
    elif tool == "allatom":
        import baysol_allatom  # noqa: F401  (its top level is the program)
    elif tool == "check":
        import openmm
        from openmm import app
        from oxDNA_analysis_tools import oxDNA_PDB  # noqa: F401
        from libs import base, cadnano_utils, readers, topology, utils  # noqa: F401
        import scadnano  # noqa: F401

        openmm.Platform.getPlatformByName("CPU")
        app.ForceField("amber14/DNA.OL15.xml", "amber14/RNA.OL3.xml", "implicit/obc2.xml")
    else:
        sys.stderr.write(USAGE)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
"""

"""
    design_rootfs()

The system the Linux design tools are built in: the AlmaLinux 9 image of the clean room.
Its glibc is 2.34: the OpenMM wheels need that version, and it is the minimum of a user's
system (`Platform.MIN_VERSIONS.system`).

# Returns
The image, as [`run_in_rootfs`](@ref) takes it.

# Exceptions
None.
"""
design_rootfs() = only(
    t for t in cleanroom_module().LINUX_TARGETS if t.name == "almalinux-9"
)

"""
The source archives of the design tools, at fixed revisions: `name`, `url`, `sha256`.
"""
const DESIGN_SOURCES = (
    (name = "oxDNA", rev = "d8885ba8a6058332d5d64b36d271b3c2dae3b1e1",
        url = "https://github.com/lorenzo-rovigatti/oxDNA",
        sha256 = "aeec5fd04f94395ead0c547b8853ed87737289c103782fe38688701a628ab7ff"),
    (name = "tacoxDNA", rev = "d1a7488ecf07478a86248c99db9906c5ddef4721",
        url = "https://github.com/lorenzo-rovigatti/tacoxDNA",
        sha256 = "e0633fc42c10fda295464642458df4854f7864de5813e9b45f05c619cf4d7769"),
)

"The `dlfcn-win32` release that the Windows build of oxDNA links."
const DLFCN_TAG = "v1.4.1"

"""
The pins of the frozen design tools. `oxDNA_analysis_tools` comes from the oxDNA source,
installed without its plotting and learning libraries: the converter does not use them.
"""
const DESIGN_PACKAGES = [
    "openmm==8.6.1", "numpy==2.5.5", "zstandard==0.26.0", "scadnano==0.21.1",
    "nuitka==4.3.5", "patchelf",
]

"The OpenMM of an Intel Mac: the 8.6.1 wheel for it does not load (a symbol is missing)."
const DESIGN_OPENMM_MACOS_X64 = "openmm==8.6.0"

# Windows only. MinGW has no `drand48` and no `getline`: this header gives them. The random
# generator is the POSIX one; its state is in an inline function, so all files share it.
const DESIGN_POSIX48 = raw"""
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
const DESIGN_SIGNAL_H = raw"""
#pragma once
namespace SignalManager {
void manage_segfault();
}
"""
const DESIGN_SIGNAL_CPP = raw"""
#include "SignalManager.h"
void SignalManager::manage_segfault() {}
"""

# Windows only. The line of the oxDNA `CMakeLists.txt` that
# quotes its definitions for a Unix shell, and its replacement.
const DESIGN_CMAKE_LINE = raw"""
ADD_DEFINITIONS(-D'RELEASE="${tag}"' -D'GIT_COMMIT="${revision}"' -D'BUILD_TIME="${today}"')
"""
const DESIGN_CMAKE_WINDOWS = raw"""
add_compile_definitions([[RELEASE="pinned"]] [[GIT_COMMIT="pinned"]] [[BUILD_TIME="-"]])
"""

"Changes the oxDNA source in `oxdna` for MinGW; returns the header that each file needs."
function patch_oxdna_windows(oxdna)::String
    lists = joinpath(oxdna, "CMakeLists.txt")
    text = replace(read(lists, String), "\r\n" => "\n")
    need(occursin(DESIGN_CMAKE_LINE, text), "oxDNA CMakeLists.txt has no line to change")
    write(lists, replace(text, DESIGN_CMAKE_LINE => DESIGN_CMAKE_WINDOWS))
    utilities = joinpath(oxdna, "src", "Utilities")
    write(joinpath(utilities, "SignalManager.h"), DESIGN_SIGNAL_H)
    write(joinpath(utilities, "SignalManager.cpp"), DESIGN_SIGNAL_CPP)
    header = joinpath(oxdna, "baysol-posix48.h")
    write(header, DESIGN_POSIX48)
    return replace(header, '\\' => '/')
end

"The converters of tacoxDNA that the program runs."
const DESIGN_CONVERTERS = [
    "cadnano_oxDNA", "scadnano_oxDNA", "CanDo_oxDNA", "rpoly_oxDNA", "vHelix_oxDNA",
    "Tiamat_oxDNA", "PDB_oxDNA", "LAMMPS_oxDNA", "XYZ_oxDNA",
]

"What Nuitka is told about the design tools, on every system."
const DESIGN_NUITKA_FLAGS = [
    "--standalone",
    [
        "--include-package=$p" for p in
        ("openmm", "oxDNA_analysis_tools", "scadnano", "libs")
    ]...,
    "--include-package-data=openmm", "--include-package-data=oxDNA_analysis_tools",
    # the modules that only the converter files import
    [
        "--include-module=$m" for m in
        ("argparse", "collections", "copy", "getopt", "inspect", "itertools", "json",
            "math",
            "pickle", "random", "re")
    ]...,
    "--python-flag=no_docstrings", "--noinclude-unittest-mode=nofollow",
    "--noinclude-setuptools-mode=nofollow", "--noinclude-pytest-mode=nofollow",
    "--noinclude-pydoc-mode=nofollow", "--assume-yes-for-downloads",
]

"The folder of the source archive of `source` once unpacked."
source_folder(source) = source.name * "-" * source.rev

"""
The source archive of `source` in `store`, downloaded once and checked.

# Returns
The path.

# Exceptions
`ToolError` when the checksum differs; the download errors.
"""
function design_source(source, store)::String
    mkpath(store)
    path = joinpath(store, source.name * "-" * source.rev * ".tar.gz")
    isfile(path) || Downloads.download(source.url * "/archive/$(source.rev).tar.gz", path)
    got = cleanroom_module().sha256_file(path)
    got == source.sha256 || (rm(path; force = true);
        need(false, "$(source.name): wrong checksum $got"))
    return path
end

"""
    design_guest_script() -> String

The commands that build oxDNA and the design tools inside [`design_rootfs`](@ref). The work
folder `/mnt/host` holds `uv`, the two program files and `src/` (the source archives) and
gets `design/`.

# Returns
The `sh` text.

# Exceptions
None.
"""
function design_guest_script()::String
    sh(words) = join(["'$w'" for w in words], " ")
    venv = "/opt/venv/bin/python"
    oxdna, taco = source_folder.(DESIGN_SOURCES)
    dist = "/mnt/host/design"
    return join(
        [
            "set -e",
            "export PATH=$GUEST_BUILD_PATH HOME=/root",
            "export UV_CACHE_DIR=/mnt/workload/uv-cache UV_PYTHON_INSTALL_DIR=/opt/uvpy",
            "dnf install -y -q --enablerepo=crb gcc gcc-c++ libstdc++-static make cmake " *
            "tar gzip findutils",
            "mkdir -p /opt/src",
            "for f in /mnt/host/src/*.tar.gz; do tar -xzf \$f -C /opt/src; done",
            "cmake -S /opt/src/$oxdna -B /opt/oxdna -DCMAKE_BUILD_TYPE=Release " *
            "-DNATIVE_COMPILATION=OFF " *
            "-DCMAKE_EXE_LINKER_FLAGS='-static-libstdc++'",
            "cmake --build /opt/oxdna -j \$(nproc) --target oxDNA",
            "U=/mnt/host/uv",
            "\$U venv -q --python $PY_VERSION /opt/venv",
            "\$U pip install --python $venv " * sh(DESIGN_PACKAGES),
            "\$U pip install --python $venv " * sh(NUMPY_NOBLAS_FLAGS) * " numpy==2.5.5",
            "\$U pip install --python $venv --no-deps /opt/src/$oxdna/analysis",
            "PYTHONPATH=/opt/src/$taco/src:/mnt/host PATH=/opt/venv/bin:\$PATH " *
            "$venv -m nuitka " * sh(DESIGN_NUITKA_FLAGS) *
            " --lto=no --output-dir=/mnt/host/nuitka" *
            " --output-filename=baysol-design /mnt/host/baysol-design.py",
            "mv /mnt/host/nuitka/baysol-design.dist $dist",
            # OpenMM loads its platforms from the folder beside the package
            "cp -a /opt/venv/lib/python$PY_VERSION/site-packages/OpenMM.libs $dist/",
            # the image's libgcc_s needs a symbol that AlmaLinux adds to glibc 2.34
            # (version 2.35); each Linux system has a libgcc_s of its own
            "rm -f $dist/libgcc_s.so.1",
            "cp /opt/oxdna/bin/oxDNA $dist/oxDNA",
            "mkdir -p $dist/tacoxdna $dist/licenses",
            join(
                [
                    "cp /opt/src/$taco/src/$n.py $dist/tacoxdna/$n.tac" for
                    n in DESIGN_CONVERTERS
                ],
                "\n",
            ),
            "cp /opt/src/$oxdna/LICENSE $dist/licenses/oxDNA.txt",
            "cp /opt/src/$taco/LICENSE $dist/licenses/tacoxDNA.txt",
            # each package's own license files, as its wheel holds them
            "for d in /opt/venv/lib/python$PY_VERSION/site-packages/*.dist-info; do " *
            "n=\$(basename \$d .dist-info); " *
            "for f in \$d/LICENSE* \$d/licenses; do " *
            "[ -e \$f ] && mkdir -p $dist/licenses/\$n && cp -r \$f $dist/licenses/\$n/; " *
            "done; done",
        ],
        "\n",
    )
end

"""
The notice of the design tools: what is in the folder, its licenses, and where the sources
of the GPL parts are.
"""
function design_notice()::String
    sources = join(
        [
            "  $(s.name): $(s.url)/archive/$(s.rev).tar.gz\n    SHA-256 $(s.sha256)"
            for s in DESIGN_SOURCES
        ],
        "\n",
    )
    return """
    The design tools of BAYSOL hold these third-party programs:

      oxDNA and its oxDNA_analysis_tools (GPL-3.0), licenses/oxDNA.txt
      tacoxDNA (GPL-3.0), licenses/tacoxDNA.txt
      OpenMM (MIT; its OpenCL and CUDA platforms are LGPL-3.0), https://openmm.org
      numpy, zstandard, scadnano and their dependencies, licenses/<package>/

    The source of each GPL part is at a fixed revision:
    $sources
    The commands that build them are in dev/src/pkg/stages/design.jl of BAYSOL.
    """
end

"Writes the two Python files of the design program into `folder`."
function write_design_program(folder)
    spdx = "# SPDX-License-Identifier: $(project_license())\n\n"
    write(joinpath(folder, "baysol-design.py"), spdx * DESIGN_ENTRY)
    write(joinpath(folder, "baysol_allatom.py"), spdx * design_all_atom())
    return nothing
end

"The program of the all-atom step, from the sources of BAYSOL."
function design_all_atom()::String
    file = joinpath(Common.root(), "src", "hydrogenator", "all-atom-py.jl")
    scope = Module()
    Base.include(scope, file)
    return Base.invokelatest(getglobal, scope, :_ALL_ATOM_PY)::String
end

"Builds the Linux design tools in [`design_rootfs`](@ref) ([`run_in_rootfs`](@ref))."
function build_design_linux(work)
    folder = joinpath(work, "design-guest")
    rm(folder; recursive = true, force = true)
    mkpath(joinpath(folder, "src"))
    cp(Platform.which("uv"), joinpath(folder, "uv"))
    write_design_program(folder)
    for source in DESIGN_SOURCES
        path = design_source(source, download_store(work))
        cp(path, joinpath(folder, "src", basename(path)))
    end
    run_in_rootfs(folder, design_guest_script(); outputs = ["design"],
        store = download_store(work), log = joinpath(work, "design.log"),
        rootfs = design_rootfs())
    rm(joinpath(work, "design"); recursive = true, force = true)
    mv(joinpath(folder, "design"), joinpath(work, "design"))
    write(joinpath(work, "design", "licenses", "NOTICE.txt"), design_notice())
    return
end

"""
Builds the design tools on macOS and Windows with the compilers of the build machine
(`cmake`, and on Windows MinGW with `dlfcn-win32`, linked statically). No system of either
kind has run it.
"""
function build_design_native(work)
    folder = joinpath(work, "design-native")
    rm(folder; recursive = true, force = true)
    mkpath(folder)
    write_design_program(folder)
    for source in DESIGN_SOURCES
        path = design_source(source, download_store(work))
        Base.run(`tar -xzf $path -C $folder`)
    end
    oxdna, taco = joinpath.(folder, source_folder.(DESIGN_SOURCES))
    build = joinpath(folder, "oxdna-build")
    flags = ["-DCMAKE_BUILD_TYPE=Release", "-DNATIVE_COMPILATION=OFF"]
    if Platform.iswindows()
        prefix = build_dlfcn(folder, download_store(work))
        header = patch_oxdna_windows(oxdna)
        append!(flags,
            [
                "-G", "MinGW Makefiles",
                "-DCMAKE_CXX_FLAGS=-I$prefix/include -include \"$header\" " *
                "-DSIGUSR2=SIGBREAK",
                "-DCMAKE_EXE_LINKER_FLAGS=-static",
                "-DCMAKE_CXX_STANDARD_LIBRARIES=$prefix/lib/libdl.a -lpsapi",
            ])
    end
    need(rc(`cmake -S $oxdna -B $build $flags`), "cmake of oxDNA failed")
    need(rc(`cmake --build $build --config Release --target oxDNA`), "oxDNA failed")
    venv = joinpath(folder, "venv")
    py = joinpath(venv, Platform.iswindows() ? "Scripts" : "bin", exe("python"))
    packages = filter(!=("patchelf"), DESIGN_PACKAGES)
    if Sys.isapple() && Sys.ARCH === :x86_64
        replace!(p -> startswith(p, "openmm==") ? DESIGN_OPENMM_MACOS_X64 : p, packages)
    end
    ok = rc(`uv venv --python $PY_VERSION $venv`)
    ok &= rc(`uv pip install --python $py $packages`)
    ok &= rc(`uv pip install --python $py --no-deps $(joinpath(oxdna, "analysis"))`)
    need(ok, "the Python environment of the design tools failed")
    out = joinpath(folder, "nuitka")
    paths = join([joinpath(taco, "src"), folder], Platform.iswindows() ? ";" : ":")
    ok = guarded(
        `$py -m nuitka $DESIGN_NUITKA_FLAGS --output-dir=$out
        --output-filename=$(exe("baysol-design"))
        $(joinpath(folder, "baysol-design.py"))`;
        log = joinpath(work, "design.log"),
        env = Dict("PYTHONPATH" => paths,
            "PATH" => dirname(py) * Platform.PATH_SEP * ENV["PATH"]))
    need(ok, "Nuitka failed (see $(joinpath(work, "design.log")))")
    dist = joinpath(work, "design")
    rm(dist; recursive = true, force = true)
    mv(joinpath(out, "baysol-design.dist"), dist)
    libs = strip(
        read(
            `$py -c "import openmm, os; print(os.path.dirname(openmm.__file__))"`,
            String,
        ),
    )
    cp(joinpath(dirname(libs), "OpenMM.libs"), joinpath(dist, "OpenMM.libs"))
    found = [
        joinpath(root, exe("oxDNA")) for
        (root, _, names) in walkdir(build) if exe("oxDNA") in names
    ]
    need(!isempty(found), "the oxDNA build left no program")
    cp(first(found), joinpath(dist, exe("oxDNA")))
    mkpath(joinpath(dist, "tacoxdna"))
    for n in DESIGN_CONVERTERS
        cp(joinpath(taco, "src", n * ".py"), joinpath(dist, "tacoxdna", n * ".tac"))
    end
    mkpath(joinpath(dist, "licenses"))
    cp(joinpath(oxdna, "LICENSE"), joinpath(dist, "licenses", "oxDNA.txt"))
    cp(joinpath(taco, "LICENSE"), joinpath(dist, "licenses", "tacoxDNA.txt"))
    write(joinpath(dist, "licenses", "NOTICE.txt"), design_notice())
    return
end

"Builds `dlfcn-win32` as a static library under `folder`; returns its prefix."
function build_dlfcn(folder, store)::String
    archive = joinpath(store, "dlfcn-win32-$DLFCN_TAG.tar.gz")
    isfile(archive) || Downloads.download(
        "https://github.com/dlfcn-win32/dlfcn-win32/archive/refs/tags/$DLFCN_TAG.tar.gz",
        archive)
    Base.run(`tar -xzf $archive -C $folder`)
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

"Fails the `design` stage when a part of the built tools does not load or run."
function check_design(work)
    dist = joinpath(work, "design")
    Platform.islinux() && glibc_floor_step(dist)
    need(success(`$(joinpath(dist, exe("baysol-design"))) check`), "baysol-design failed")
    # `oxDNA -v` prints its version and ends with status 255
    version = read(ignorestatus(`$(joinpath(dist, exe("oxDNA"))) -v`), String)
    need(occursin("oxDNA v", version), "oxDNA does not start")
    return
end

"Stage `design`: oxDNA, and tacoxDNA, OAT and OpenMM as one Nuitka standalone program."
function stage_design(work)
    Platform.which("uv") === nothing && need(false, "uv is needed for the design tools")
    Platform.islinux() ? build_design_linux(work) : build_design_native(work)
    check_design(work)
    finish(work, "design")
end
