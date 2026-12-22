# SPDX-License-Identifier: GPL-3.0-or-later

# The squashfs image of the Linux .run: squashfuse, its checks and the licences.

"""
    squashfs_create_command(image, source) -> Cmd

The `mksquashfs` command that writes the SquashFS `image` of the folder `source`: zstd
level 19, 1 MiB blocks, owner root (the files keep their modes), no progress bar.
"""
function squashfs_create_command(image, source)
    flags = ["-comp", "zstd", "-Xcompression-level", "19", "-b", "1M", "-noappend",
        "-all-root", "-quiet", "-no-progress"]
    return `mksquashfs $source $image $flags`
end

"The sources of the shipped squashfuse: squashfuse and the libfuse of its `.so.4` build."
const SQUASH_SOURCES = (
    (file = "squashfuse-0.6.5.tar.gz",
        url = "https://github.com/vasi/squashfuse/releases/download/0.6.5/" *
              "squashfuse-0.6.5.tar.gz",
        sha256 = "9ec44b8ee6309e09bdcdeba422edc745e876db16136acacb74ecc7e7131e5763",
        arm64 = NamedTuple()),
    (file = "fuse-3.18.3.tar.gz",
        url = "https://github.com/libfuse/libfuse/releases/download/fuse-3.18.3/" *
              "fuse-3.18.3.tar.gz",
        sha256 = "bcd19582c5e30f7fe45dd86a5540e998590aa01903afc7ebcbeea6c8ac5421ee",
        arm64 = NamedTuple()),
)

"The two builds of the shipped squashfuse: against `libfuse3.so.3` and `libfuse3.so.4`."
const SQUASH_BUILDS = ["squashfuse", "squashfuse-fuse4"]

"""
Where the squashfuse that a build made is kept: in the download store, one folder per
processor, so it is built once.
"""
squashfuse_folder()::String =
    joinpath(Platform.cache_dir(), DOWNLOAD_STORE, "squashfuse-" * string(Platform.arch()))

"""
    squashfuse_guest_script() -> String

The commands that build both squashfuse programs in [`PYTOOLS_ROOTFS`](@ref) (the recipe
of `dev/README.md`): libzstd linked in, libfuse3 the system's. `/mnt/host` holds the
sources of [`SQUASH_SOURCES`](@ref) and gets the programs of [`SQUASH_BUILDS`](@ref).

# Returns
The `sh` text, the same on every processor.

# Exceptions
None.
"""
function squashfuse_guest_script()::String
    sf, fuse = (replace(s.file, ".tar.gz" => "") for s in SQUASH_SOURCES)
    return join(
        [
            "set -e",
            "export PATH=$GUEST_BUILD_PATH HOME=/root DEBIAN_FRONTEND=noninteractive",
            "apt-get update -qq",
            "apt-get install -y -qq build-essential pkg-config libfuse3-dev libzstd-dev " *
            "python3-pip ninja-build ca-certificates",
            "pip3 install -q meson==1.4.2",
            "mkdir -p /tmp/b && cd /tmp/b",
            # one per line, so that `set -e` stops at either; the archives' owners are
            # not users of this system
            "tar --no-same-owner -xzf /mnt/host/$sf.tar.gz",
            "tar --no-same-owner -xzf /mnt/host/$fuse.tar.gz",
            "zstd=/usr/lib/\$(gcc -dumpmachine)/libzstd.a",
            "build() {",
            # -a keeps the file times: with new ones `configure` can look older than its
            # sources, and `make` then wants autoconf
            "    rm -rf sf && cp -a $sf sf && cd sf",
            "    ./configure --without-xz --without-lzo --without-lz4 --without-zlib " *
            "pkgconfig_ZSTD_LIBS=\$zstd pkgconfig_ZSTD_CFLAGS=' '",
            "    make -j\$(nproc) && strip --strip-all squashfuse",
            "    cp squashfuse /mnt/host/\$1 && cd ..",
            "}",
            "build $(SQUASH_BUILDS[1])",
            "cd $fuse",
            "meson setup build --prefix=/tmp/fuse4 --libdir=lib --buildtype=release " *
            "-Dutils=false -Dexamples=false -Dtests=false -Duseroot=false " *
            "-Denable-io-uring=false",
            "ninja -C build install && cd ..",
            "export PKG_CONFIG_PATH=/tmp/fuse4/lib/pkgconfig",
            "build $(SQUASH_BUILDS[2])",
        ],
        "\n",
    )
end

"""
    ensure_squashfuse(work; env = ENV, folder = squashfuse_folder()) -> Bool

Builds the squashfuse programs into `folder` when they are not there yet. Nothing is built
when `env` names them (`BAYSOL_SQUASHFUSE` and `BAYSOL_SQUASHFUSE_FUSE4`).

# Returns
`true`.

# Exceptions
`ToolError` when the build fails or this machine cannot run the older system.
"""
function ensure_squashfuse(work; env = ENV, folder = squashfuse_folder())::Bool
    named(key) = !isempty(strip(get(env, key, "")))
    named("BAYSOL_SQUASHFUSE") && named("BAYSOL_SQUASHFUSE_FUSE4") && return true
    all(n -> isfile(joinpath(folder, n)), SQUASH_BUILDS) && return true
    cr = cleanroom_module()
    store = download_store(work)
    guest = joinpath(work, "squashfuse-guest")
    rm(guest; recursive = true, force = true)
    mkpath(guest)
    for source in SQUASH_SOURCES
        cp(cr.ensure_rootfs(source, store), joinpath(guest, source.file))
    end
    run_in_rootfs(guest, squashfuse_guest_script(); outputs = SQUASH_BUILDS, store,
        log = joinpath(work, "squashfuse.log"), rootfs = PYTOOLS_ROOTFS)
    mkpath(folder)
    for name in SQUASH_BUILDS
        cp(joinpath(guest, name), joinpath(folder, name); force = true)
        chmod(joinpath(folder, name), 0o755)
    end
    return true
end

"""
    find_squash_tools(; which = Sys.which, env = ENV, built = squashfuse_folder())

The programs of the `squashfs` `.run`: `mksquashfs` (squashfs-tools) and the two
squashfuse builds that go into it, each a path or `nothing`. A squashfuse is the one `env`
names (`BAYSOL_SQUASHFUSE`, `BAYSOL_SQUASHFUSE_FUSE4`), else the one in `built`
([`ensure_squashfuse`](@ref)); the system's own only when a developer allows a dynamic one.

# Returns
`(; mksquashfs, squashfuse, squashfuse4)`.

# Exceptions
None.
"""
function find_squash_tools(; which = Sys.which, env = ENV, built = squashfuse_folder())
    function pick(key, name)
        named = strip(get(env, key, ""))
        isempty(named) || return isfile(named) ? String(named) : nothing
        file = joinpath(built, name)
        return isfile(file) ? file : nothing
    end
    fuse = pick("BAYSOL_SQUASHFUSE", SQUASH_BUILDS[1])
    if fuse === nothing && get(env, "BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE", "") == "1"
        fuse = which("squashfuse")
    end
    return (;
        mksquashfs = which("mksquashfs"),
        squashfuse = fuse,
        squashfuse4 = pick("BAYSOL_SQUASHFUSE_FUSE4", SQUASH_BUILDS[2]),
    )
end

"""
    squash_checks(os = Platform.os(); find = find_squash_tools,
        needed = dynamic_libraries_problems, env = ENV) -> Vector

The preflight rows `(ok, name, detail)` of the programs of the `squashfs` `.run`
([`find_squash_tools`](@ref)) on `:linux`, none on any other system. Each squashfuse
found is checked with `needed`, unless `env` sets `BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE=1`.
"""
function squash_checks(
    os::Symbol = Platform.os();
    find = find_squash_tools,
    needed = dynamic_libraries_problems,
    env = ENV,
)
    os === :linux || return Tuple{Bool,String,String}[]
    t = find()
    allowed = get(env, "BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE", "") == "1"
    # the same check the archive step makes, so a wrong squashfuse stops the build here
    function row(what, path, key)
        if path === nothing
            isempty(strip(get(env, key, ""))) &&
                return (true, what, "built by this run")
            return (false, what, "$key names no file")
        end
        problems = allowed ? String[] : needed(path)
        isempty(problems) && return (true, what, String(path))
        return (false, what, "$path needs " * join(problems, ", ") * " (dev/README.md)")
    end
    return [
        (
            t.mksquashfs !== nothing,
            "program mksquashfs",
            something(t.mksquashfs, "not found (squashfs-tools)"),
        ),
        row("program squashfuse", t.squashfuse, "BAYSOL_SQUASHFUSE"),
        row("program squashfuse (libfuse3.so.4)",
            hasproperty(t, :squashfuse4) ? t.squashfuse4 : nothing,
            "BAYSOL_SQUASHFUSE_FUSE4"),
    ]
end

"""
The newest glibc a squashfuse of the `squashfs` `.run` may need:
[`dynamic_libraries_problems`](@ref) refuses a squashfuse whose highest `GLIBC_` symbol
version is newer. It is the glibc of the build image (`Platform.MIN_VERSIONS.build`, 2.31,
the squashfuse of `dev/README.md`), and never above the glibc a user's system must provide
(`Platform.MIN_VERSIONS.system`, 2.34): the `min` keeps that true if the build image is
ever changed.
"""
const SQUASH_GLIBC_FLOOR = min(
    Platform.MIN_VERSIONS.build.glibc,
    Platform.MIN_VERSIONS.system.glibc,
)

"""
    squash_library_allowed(name) -> Bool

Whether a squashfuse may need the shared library `name`: the glibc family, the dynamic
loader and libfuse3 (the system's, installed by the guided `fuse3` install).
"""
function squash_library_allowed(name::AbstractString)::Bool
    prefixes = (
        "libc.so.", "libm.so.", "libpthread.so.", "libdl.so.", "ld-linux",
        "libfuse3.so.",
    )
    return any(p -> startswith(name, p), prefixes)
end

"""
The output of a command as text; an empty text when the command cannot run. Its error
text is not shown: the caller names the problem ("not an ELF file that readelf can read").
"""
squash_output(cmd::Cmd) =
    try
        read(pipeline(ignorestatus(cmd); stderr = devnull), String)
    catch
        ""
    end

"""
    dynamic_libraries_problems(path; run = squash_output) -> Vector{String}

What makes the ELF file `path` need more than the system has: each `DT_NEEDED` library
that [`squash_library_allowed`](@ref) refuses, and the highest `GLIBC_` symbol version
when it is above [`SQUASH_GLIBC_FLOOR`](@ref). `run` takes the commands
`readelf -d` and `readelf -W --version-info` and returns their output. An empty list is
a file that needs only the allowed libraries; a file `readelf` cannot read is a problem.
"""
function dynamic_libraries_problems(path::AbstractString; run = squash_output)
    needed = run(`readelf -d $path`)
    if !occursin("Dynamic section", needed) && !occursin("no dynamic section", needed)
        return ["not an ELF file that readelf can read"]
    end
    versions = run(`readelf -W --version-info $path`)
    problems = String[]
    for m in eachmatch(r"Shared library: \[([^\]]+)\]", needed)
        squash_library_allowed(m.captures[1]) || push!(problems, m.captures[1])
    end
    glibc = [
        VersionNumber(m.captures[1]) for m in eachmatch(r"GLIBC_(\d+(?:\.\d+)+)", versions)
    ]
    if !isempty(glibc) && maximum(glibc) > SQUASH_GLIBC_FLOOR
        push!(problems, "GLIBC_$(maximum(glibc)) (above the floor $SQUASH_GLIBC_FLOOR)")
    end
    return problems
end

"""
The newest glibc a file of the Linux bundle may need: the glibc a user's system must
provide, `Platform.MIN_VERSIONS.system.glibc` (what `baysol` itself needs).
"""
const BUNDLE_GLIBC_FLOOR = Platform.MIN_VERSIONS.system.glibc

"""
    bundle_glibc_problems(dir; floor = BUNDLE_GLIBC_FLOOR, run = squash_output) -> Vector

Every ELF file below `dir` that needs a `GLIBC_` symbol version above `floor`, as
`"path: GLIBC_x.y"`: such a file cannot be loaded on an older distribution, and nothing on
the build machine would show it.

# Returns
The files, sorted; empty when all are old enough.

# Exceptions
Those of reading a file or of `readelf`.
"""
function bundle_glibc_problems(dir; floor = BUNDLE_GLIBC_FLOOR, run = squash_output)
    problems = String[]
    for (folder, _, names) in walkdir(dir), name in names
        path = joinpath(folder, name)
        islink(path) && continue
        open(io -> read(io, 4), path) == b"\x7fELF" || continue
        text = run(`readelf -W --version-info $path`)
        versions =
            [VersionNumber(m[1]) for m in eachmatch(r"GLIBC_(\d+(?:\.\d+)+)", text)]
        isempty(versions) || maximum(versions) <= floor ||
            push!(problems, "$(relpath(path, dir)): GLIBC_$(maximum(versions))")
    end
    return sort!(problems)
end

"""
The build step of [`bundle_glibc_problems`](@ref).

# Returns
`true`.

# Exceptions
`ToolError` when a file needs too new a glibc; the files are listed first.
"""
function glibc_floor_step(dir)::Bool
    problems = bundle_glibc_problems(dir)
    foreach(p -> note("  glibc: $p (above $BUNDLE_GLIBC_FLOOR)"; terminal = true), problems)
    need(isempty(problems), "$(length(problems)) file(s) need too new a glibc")
    return true
end

"""
The files of `licenses/` in the payload: the notices of the two linked programs, the
notice of what is not in the file, and the sources with the recipe that built it.
"""
const SQUASH_LICENSES = [
    "squashfuse.txt" => raw"""
squashfuse 0.6.5 (BSD-2-Clause), from https://github.com/vasi/squashfuse

The squashfuse distribution as a whole is copyright Dave
Vasilevsky and is subject to the copyright notice reproduced at
the bottom of this file.

The file squashfs_fs.h is copyright Phillip Lougher and, with his permission,
subject to the same license.


Copyright (c) 2012 Dave Vasilevsky <dave@vasilevsky.ca>
                   Phillip Lougher <phillip@squashfs.org.uk>
All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:
1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE AUTHOR(S) ``AS IS'' AND ANY EXPRESS OR
IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES
OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.
IN NO EVENT SHALL THE AUTHOR(S) BE LIABLE FOR ANY DIRECT, INDIRECT,
INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
""",
    "zstd.txt" => raw"""
zstd 1.4.4 (libzstd, linked statically), BSD License, from
https://github.com/facebook/zstd
Dual licensed by its authors as BSD-3-Clause or GPL-2.0; BAYSOL takes the BSD licence.

BSD License

For Zstandard software

Copyright (c) 2016-present, Facebook, Inc. All rights reserved.

Redistribution and use in source and binary forms, with or without modification,
are permitted provided that the following conditions are met:

 * Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

 * Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

 * Neither the name Facebook nor the names of its contributors may be used to
   endorse or promote products derived from this software without specific
   prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR
ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
(INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
""",
    "NOTICE.txt" => raw"""
The file squashfuse in this folder's parent is squashfuse 0.6.5 with libzstd 1.4.4
linked into it. It is NOT linked with lzo, lz4, xz or zlib: no GPL code is in it.

There are two builds of squashfuse in this folder, one for each major version of libfuse3:
squashfuse (libfuse3.so.3) and squashfuse-fuse4 (libfuse3.so.4, libfuse 3.17 or newer);
the launcher uses the first that loads.

libfuse3 is not in this package. squashfuse loads the libfuse3 that the system
provides (the guided `fuse3` install of BAYSOL puts it there). libfuse3 is licensed
under the GNU LGPL version 2.1; its text is on the system (on Debian and Ubuntu:
/usr/share/doc/libfuse3-3/copyright) and at https://github.com/libfuse/libfuse.
The fusermount3 that unprivileged mounts use is a system program, not in this package.

Whether this dynamic use of libfuse3 meets LGPL-2.1 for this package is to be checked
by the owner.
""",
    "SOURCES.txt" => raw"""
Sources and build of the squashfuse in this package

squashfuse 0.6.5 (BSD-2-Clause)
  source (sha256 9ec44b8ee6309e09bdcdeba422edc745e876db16136acacb74ecc7e7131e5763):
  https://github.com/vasi/squashfuse/releases/download/0.6.5/squashfuse-0.6.5.tar.gz

libzstd 1.4.4 (BSD-3-Clause, or GPL-2.0 at the user's option; BAYSOL takes BSD)
  upstream source (sha256 59ef70ebb757ffe74a7b3fe9c305e2ba3350021a918d168a046c6300aeea9315):
  https://github.com/facebook/zstd/releases/download/v1.4.4/zstd-1.4.4.tar.gz
  the library: Ubuntu 20.04 libzstd-dev 1.4.4+dfsg-3ubuntu0.1 (libzstd.a)

libfuse3: not in this package (the system's, linked dynamically). The file squashfuse is
built against libfuse3.so.3 (Ubuntu 20.04 libfuse3-dev); the file squashfuse-fuse4 against
libfuse3.so.4 from libfuse 3.18.3 (LGPL-2.1, shared library):
  source (sha256 bcd19582c5e30f7fe45dd86a5540e998590aa01903afc7ebcbeea6c8ac5421ee):
  https://github.com/libfuse/libfuse/releases/download/fuse-3.18.3/fuse-3.18.3.tar.gz
  built with: meson setup build --prefix=PREFIX --libdir=lib --buildtype=release
    -Dutils=false -Dexamples=false -Dtests=false -Duseroot=false -Denable-io-uring=false
  then squashfuse as below with PKG_CONFIG_PATH=PREFIX/lib/pkgconfig. Replacing the
  system's libfuse3 by another build of the same version is all that relinking needs.

Build (Ubuntu 20.04.5 @DEB@ base rootfs, glibc 2.31):
1. Install the packages: build-essential pkg-config libfuse3-dev libzstd-dev.
2. Download squashfuse-0.6.5.tar.gz from the source above and check its sha256.
3. tar xzf squashfuse-0.6.5.tar.gz; cd squashfuse-0.6.5
4. ./configure --without-xz --without-lzo --without-lz4 --without-zlib
     pkgconfig_ZSTD_LIBS=/usr/lib/@TRIPLET@/libzstd.a pkgconfig_ZSTD_CFLAGS=" "
5. make
6. strip --strip-all squashfuse
7. Check: readelf -d squashfuse (NEEDED: libfuse3.so.3 or .so.4, libpthread.so.0, libc.so.6,
   and on arm64 ld-linux-aarch64.so.1) and objdump -T squashfuse
   (highest GLIBC_ version 2.31 or lower).
""",
]

"Whether a program starts: one whose libraries do not load ends with 126 or 127."
squash_loads(path::AbstractString)::Bool =
    Base.run(
        pipeline(ignorestatus(`$path -h`); stdout = devnull, stderr = devnull),
    ).exitcode ∉ (126, 127)

"""
    squash_mounter(dir; loads = squash_loads) -> String

The squashfuse of the unpacked folder `dir` that mounts on this machine, picked as
`LINUX_SQUASH_LAUNCHER` picks it: `squashfuse` (libfuse3.so.3), or `squashfuse-fuse4`
(libfuse3.so.4) when it is there and the first does not load.
"""
function squash_mounter(dir::AbstractString; loads = squash_loads)::String
    first, second = joinpath(dir, "squashfuse"), joinpath(dir, "squashfuse-fuse4")
    return !isfile(second) || loads(first) ? first : second
end

"""
    squash_licenses(arch = Platform.arch()) -> Vector{Pair{String,String}}

[`SQUASH_LICENSES`](@ref) with the build recipe of this processor: the Ubuntu rootfs and
the library folder differ between x86-64 and arm64.
"""
function squash_licenses(arch::Symbol = Platform.arch())
    deb, triplet =
        arch === :x86_64 ? ("amd64", "x86_64-linux-gnu") :
        ("arm64", "aarch64-linux-gnu")
    return [
        name => replace(text, "@DEB@" => deb, "@TRIPLET@" => triplet) for
        (name, text) in SQUASH_LICENSES
    ]
end

"""
    stage_squash_payload(bundle, dir; run = rc, tools = find_squash_tools(),
        needed = dynamic_libraries_problems, env = ENV, arch = Platform.arch()) -> String

Builds the payload folder of the `squashfs` `.run` in `dir`: `dir/baysol/` with the
launcher (`baysol`), `baysol.sqsh` (the image of the folder `bundle/baysol`),
`squashfuse` and `licenses/` ([`squash_licenses`](@ref)). The squashfuse must pass
`needed` (a list of problems, empty for a file that needs only the system's allowed
libraries); `BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE=1` in `env` lets a developer use another one.
Returns `dir` (what the tar archive is made from).
"""
function stage_squash_payload(
    bundle,
    dir;
    run = rc,
    tools = find_squash_tools(),
    needed = dynamic_libraries_problems,
    env = ENV,
    arch::Symbol = Platform.arch(),
)
    need(tools.mksquashfs !== nothing, "no mksquashfs found (squashfs-tools)")
    need(
        tools.squashfuse !== nothing,
        "no squashfuse found (install it, or set BAYSOL_SQUASHFUSE to a squashfuse " *
        "built as in dev/README.md)",
    )
    problems = needed(tools.squashfuse)
    need(
        isempty(problems) || get(env, "BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE", "") == "1",
        "the squashfuse needs " * join(problems, ", ") *
        " (set BAYSOL_SQUASHFUSE to a squashfuse built as in dev/README.md)",
    )
    out = mkpath(joinpath(dir, "baysol"))
    image = joinpath(out, "baysol.sqsh")
    need(
        run(squashfs_create_command(image, joinpath(bundle, "baysol"))),
        "mksquashfs did not write the image",
    )
    need(isfile(image), "mksquashfs wrote no image")
    cp(tools.squashfuse, joinpath(out, "squashfuse"); force = true)
    chmod(joinpath(out, "squashfuse"), 0o755)
    fuse4 = hasproperty(tools, :squashfuse4) ? tools.squashfuse4 : nothing
    if fuse4 !== nothing
        problems = needed(fuse4)
        need(
            isempty(problems) || get(env, "BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE", "") == "1",
            "the squashfuse for libfuse3.so.4 needs " * join(problems, ", "),
        )
        cp(fuse4, joinpath(out, "squashfuse-fuse4"); force = true)
        chmod(joinpath(out, "squashfuse-fuse4"), 0o755)
    end
    licenses = mkpath(joinpath(out, "licenses"))
    for (name, text) in squash_licenses(arch)
        write(joinpath(licenses, name), text)
    end
    launcher = joinpath(out, "baysol")
    write(launcher, LINUX_SQUASH_LAUNCHER)
    chmod(launcher, 0o755)
    return dir
end
