# SPDX-License-Identifier: GPL-3.0-or-later

# Stripping the bundle with llvm-strip, its load checks, signing and the bundle stage.

using TOML

# --- strip: the symbols of the bundle's own copies

"The one strip program, LLVM's: it reads ELF, Mach-O and PE, so no system needs another."
const STRIP_TOOL = "llvm-strip"

"Most files one `strip` command line takes (a long list is split, never one huge line)."
const STRIP_CHUNK = 100

"""
The names of the shared libraries to strip: `.so`, `.so.N...` with
any dotted suffix (Julia's LLVM is `libLLVM.so.18.1jl`, whose last
part is not a number: stripping it frees 15 MiB), `.dylib`, `.dll`.
"""
const STRIP_LIB_NAME = r"\.(so(\.[0-9A-Za-z_]+)*|dylib|dll)$"i

"The first bytes of the files strip can handle: ELF, Mach-O (thin and fat) and PE."
const BINARY_MAGIC = [
    UInt8[0x7f, 0x45, 0x4c, 0x46],
    UInt8[0xfe, 0xed, 0xfa, 0xce], UInt8[0xfe, 0xed, 0xfa, 0xcf],
    UInt8[0xce, 0xfa, 0xed, 0xfe], UInt8[0xcf, 0xfa, 0xed, 0xfe],
    UInt8[0xca, 0xfe, 0xba, 0xbe],
    UInt8[0x4d, 0x5a],  # PE (Windows): "MZ"
]

"""
    binary_file(path) -> Bool

True when `path` is a regular file (not a link) that starts with an ELF, Mach-O or PE magic
number, so that scripts and linker scripts named `.so` are left alone.

# Returns
`true` or `false`.

# Exceptions
None: an unreadable file is not a binary.
"""
function binary_file(path::AbstractString)::Bool
    (isfile(path) && !islink(path)) || return false
    head = try
        open(io -> read(io, 4), path)
    catch
        return false
    end
    return any(m -> length(head) >= length(m) && head[1:length(m)] == m, BINARY_MAGIC)
end

"""
    strip_targets(dir, exes) -> (libs, exes)

The files of `dir` to strip: every shared library (`.so`, `.so.N`,
`.dylib`, `.dll`) that is a binary, and the executables named in `exes`
(paths) that are binaries. Links are skipped, so a file is stripped once.

# Returns
Two sorted vectors of paths.

# Exceptions
Whatever `walkdir` throws for an unreadable folder.
"""
function strip_targets(dir::AbstractString, exes)
    libs = String[]
    for (d, _, names) in walkdir(dir), n in names
        occursin(STRIP_LIB_NAME, n) || continue
        path = joinpath(d, n)
        binary_file(path) && push!(libs, path)
    end
    return sort!(libs), sort!(String[e for e in exes if binary_file(e)])
end

"""
    frozen_tool_binaries(pytools, tool) -> Vector{String}

The binaries of the frozen tools that can hold a build path: the executable `tool` and
every shared library beside it in the folder `pytools` (on macOS libpython is a `.dylib`
of its own, and the build's Python is in it). Found by [`strip_targets`](@ref).
"""
function frozen_tool_binaries(pytools::AbstractString, tool::AbstractString)
    libs, tools = strip_targets(pytools, [tool])
    return vcat(tools, libs)
end

"The `files` in lists of at most `STRIP_CHUNK`, each behind `head` (an argument vector)."
function strip_lines(head::Vector{String}, files)
    files = String.(files)
    return [
        vcat(head, files[i:min(i+STRIP_CHUNK-1, end)]) for
        i in 1:STRIP_CHUNK:length(files)
    ]
end

"""
    strip_linux(tool, libs, exes) -> Vector{Vector{String}}

The `llvm-strip` command lines: `--strip-all` on the libraries and on the executables
(measured on linux-aarch64: the Julia metadata, hence the stack-trace file:line, is not
DWARF and survives; 12 fit runs of each variant passed; llvm's `--strip-all` removes only
17 KB more than `--strip-unneeded`, which is free). Pure: nothing is run.

# Returns
Argument vectors, `tool` first. With `mode = :mild` the flag is `--strip-unneeded`, which
keeps the symbols a relocation needs (the second try of [`strip_pytools`](@ref)).

# Exceptions
None.
"""
function strip_linux(tool::AbstractString, libs, exes; mode::Symbol = :all)
    tool = String(tool)
    flag = mode === :mild ? "--strip-unneeded" : "--strip-all"
    return vcat(strip_lines([tool, flag], libs), strip_lines([tool, flag], exes))
end

"""
    strip_macos(tool, libs, exes) -> Vector{Vector{String}}

The macOS `llvm-strip` command lines: `-x` (local symbols) on the dylibs, `-S -x` (debug
and local symbols) on the executables. Pure. Best effort, untested until the owner builds
on a Mac (stripping also invalidates a code signature, so sign after it).

# Returns
Argument vectors, `tool` first.

# Exceptions
None.
"""
function strip_macos(tool::AbstractString, libs, exes)
    tool = String(tool)
    return vcat(strip_lines([tool, "-x"], libs), strip_lines([tool, "-S", "-x"], exes))
end

"""
    strip_windows(tool, libs, exes) -> Vector{Vector{String}}

The Windows `llvm-strip` command lines (it reads PE/COFF): `--strip-all` on the
DLLs and the executables. Pure. Best effort, untested until the owner builds on Windows.

# Returns
Argument vectors, `tool` first.

# Exceptions
None.
"""
function strip_windows(tool::AbstractString, libs, exes; mode::Symbol = :all)
    tool = String(tool)
    flag = mode === :mild ? "--strip-debug" : "--strip-all"
    return vcat(strip_lines([tool, flag], libs), strip_lines([tool, flag], exes))
end

"""
    strip_command_lines(os, tool, libs, exes; mode = :all) -> Vector{Vector{String}}

The command lines for `os` (`:linux`, `:macos` or `:windows`) in `mode` (`:all`, or `:mild`
for the safer strip; macOS has one mode); each platform has its own function
([`strip_linux`](@ref), [`strip_macos`](@ref), [`strip_windows`](@ref)).

# Returns
Argument vectors.

# Exceptions
A `ToolError` for an unknown `os`.
"""
function strip_command_lines(os::Symbol, tool, libs, exes; mode::Symbol = :all)
    os === :linux && return strip_linux(tool, libs, exes; mode)
    os === :macos && return strip_macos(tool, libs, exes)
    os === :windows && return strip_windows(tool, libs, exes; mode)
    throw(ToolError("$WHO: no strip for the system $os", 1))
end

"The system as [`strip_command_lines`](@ref) names it."
this_os() = Platform.os() === :other ? :linux : Platform.os()

"Total size in bytes of the files below `dir` (links not followed)."
function tree_bytes(dir::AbstractString)
    total = 0
    for (d, _, names) in walkdir(dir), n in names
        p = joinpath(d, n)
        islink(p) || (total += filesize(p))
    end
    return total
end

"Bytes as MiB with one decimal."
mib_text(bytes) = round(bytes / 2^20; digits = 1)

"""
    strip_binary(path; os = this_os(), tool = nothing) -> Bool

Strips one executable with the command of [`strip_command_lines`](@ref). The Node binary
of the terminal interface goes through here BEFORE `postject` injects the blob: any strip
of the finished `baysol-tui` moves the injected segment and the program prints nothing
(measured), while a stripped Node takes the blob and runs.

# Returns
`true` when stripped, `false` (with a warning in the report) when there is no `llvm-strip`.

# Exceptions
A `ToolError` when the strip command fails.
"""
function strip_binary(path::AbstractString; os::Symbol = this_os(), tool = nothing)
    tool === nothing && (tool = Platform.find_tool(STRIP_TOOL))
    if tool === nothing
        note("  strip: WARNING, $(basename(path)) left unstripped (no $STRIP_TOOL)";
            terminal = true)
        return false
    end
    for l in strip_command_lines(os, tool, String[], [path])
        need(rc(Cmd(l)), "strip failed: $(basename(path))")
    end
    return true
end

"""
    run_strip(lines, files; runner = l -> rc(Cmd(l))) -> Vector{String}

Runs the strip command lines of `strip_command_lines` (`files` are the files they name).
Stripping only saves space, so a file the tool refuses (a signed PE file, say) must not fail
a build that took hours: when a line fails, each of its files is retried alone (the tool
leaves a file it refuses as it was) and the refused files are returned.

# Returns
The refused files; empty when every command succeeded.

# Exceptions
None.
"""
function run_strip(lines, files; runner = l -> rc(Cmd(l)))::Vector{String}
    named = Set(String.(files))
    failed = String[]
    for l in lines
        runner(l) && continue
        mine = [f for f in l if f in named]
        head = l[1:(length(l)-length(mine))]
        for f in mine
            runner(vcat(head, [f])) || push!(failed, f)
        end
    end
    return failed
end

"""
    elf_load_ok(path) -> Bool

`false` when `path` is a 64-bit little-endian ELF file whose loadable segments the loader
would refuse: for each `PT_LOAD` segment the file offset and the virtual address must agree
modulo the alignment of the segment (`ld.so` stops with "ELF load command address/offset
not page-aligned" otherwise). `llvm-strip` 18.1.3 (Ubuntu 24.04) breaks `libunwind.so.8` of
Julia this way (measured: segment 3 moved from offset 0x7d000 to 0x285f8 at address
0x233000). `true` for everything else, so a file that is no ELF file is left alone.
"""
function elf_load_ok(path::AbstractString)::Bool
    return open(path) do io
        magic = read(io, 4)
        magic == UInt8[0x7f, 0x45, 0x4c, 0x46] || return true
        read(io, UInt8) == 2 || return true          # ELFCLASS64 only
        read(io, UInt8) == 1 || return true          # little endian only
        seek(io, 0x20)
        phoff = read(io, UInt64)
        seek(io, 0x36)
        phentsize = Int(read(io, UInt16))
        phnum = Int(read(io, UInt16))
        for i in 0:(phnum-1)
            seek(io, phoff + i * phentsize)
            ptype = read(io, UInt32)
            skip(io, 4)                              # p_flags
            offset = read(io, UInt64)
            vaddr = read(io, UInt64)
            skip(io, 8 + 8 + 8)                      # p_paddr, p_filesz, p_memsz
            align = read(io, UInt64)
            ptype == 1 && align > 1 && (vaddr % align != offset % align) && return false
        end
        return true
    end
end

"""
    strip_checked(lines, files; os, runner, fallback = nothing) -> NamedTuple

[`run_strip`](@ref), and on Linux a check of each stripped file with
[`elf_load_ok`](@ref): a file the strip tool left unloadable is put back as it
was (the copies made before stripping are removed afterwards), then given to the
`fallback` strip program (`strip --strip-all`) if there is one, and put back again if
that fails too. Every file is made writable first (the copies of JLL artifacts are
read-only). Stripping only saves space, so an unstripped library is better than one
that does not load.

# Returns
`(failed, restored)`: the files the tool refused, and the files that were put back.

# Exceptions
None.
"""
function strip_checked(
    lines,
    files;
    os::Symbol = this_os(),
    runner = l -> rc(Cmd(l)),
    fallback = nothing,
)
    check = os === :linux
    backup(f) = f * ".pre-strip"
    # The copies of JLL artifacts keep the artifact's read-only attribute, and the strip
    # tool answers "permission denied" on them (Windows).
    for f in files
        isfile(f) && !islink(f) && filemode(f) & 0o200 == 0 &&
            chmod(f, filemode(f) | 0o200)
    end
    check && for f in files
        isfile(f) && !islink(f) && cp(f, backup(f); force = true)
    end
    failed = run_strip(lines, files; runner)
    restored = String[]
    if check
        for f in files
            isfile(backup(f)) || continue
            if !elf_load_ok(f)
                mv(backup(f), f; force = true)
                # llvm-strip before 19 moves the last PT_LOAD segment off its page. The GNU
                # strip keeps it, so it gets the file once more.
                if fallback !== nothing
                    cp(f, backup(f); force = true)
                    if runner([fallback, "--strip-all", f]) && elf_load_ok(f)
                        rm(backup(f); force = true)
                        continue
                    end
                    mv(backup(f), f; force = true)
                end
                push!(restored, f)
            else
                rm(backup(f); force = true)
            end
        end
    end
    return (; failed, restored)
end

"""
    pe_drop_debug(path) -> Bool

Removes the DWARF sections (`.debug*`, and the `/N` names of long section names that
MinGW uses for them) and the COFF symbol table from the PE file `path`, in place, when
they are the LAST sections of the file in both the file and the image: the raw data is cut
off at the end of the last other section and the header fields (`NumberOfSections`,
symbol table pointer and count, `SizeOfImage`, `CheckSum`) are set to match. This is for the
DLLs `llvm-strip` refuses (`libstdc++-6.dll` of Julia: "invalid SymbolTableIndex", 21 MB of
DWARF). `false`, and the file untouched, for a file that is no PE file, has no such
sections, has them anywhere but at the end, or whose headers do not fit.

# Returns
`true` when the file was shortened.

# Exceptions
None.
"""
function pe_drop_debug(path::AbstractString)::Bool
    isfile(path) || return false
    d = read(path)
    n = length(d)
    n > 0x40 || return false
    u16(o) = o + 2 <= n ? Int(d[o+1]) | Int(d[o+2]) << 8 : -1
    u32(o) = o + 4 <= n ? u16(o) | u16(o + 2) << 16 : -1
    function put!(o, v, bytes)
        for i in 0:(bytes-1)
            d[o+i+1] = UInt8((v >> (8i)) & 0xff)
        end
    end
    pe = u32(0x3c)
    (pe > 0 && pe + 24 <= n && d[(pe+1):(pe+4)] == UInt8[0x50, 0x45, 0, 0]) || return false
    nsec = u16(pe + 6)
    opt = pe + 24
    secs = opt + u16(pe + 20)
    (nsec > 0 && secs + 40 * nsec <= n && opt + 68 <= n) || return false
    keep = Int[]
    drop = Int[]
    end_raw = 0
    img_end = 0
    for i in 0:(nsec-1)
        o = secs + 40i
        name = String(d[(o+1):(o+8)])
        isdebug = startswith(name, "/") || startswith(name, ".debug")
        if isdebug
            push!(drop, i)
        else
            push!(keep, i)
            end_raw = max(end_raw, u32(o + 20) + u32(o + 16))
            img_end = max(img_end, u32(o + 12) + u32(o + 8))
        end
    end
    isempty(drop) && return false
    keep == collect(0:(length(keep)-1)) || return false     # the dropped ones are last
    (0 < end_raw <= n) || return false
    align = u32(opt + 32)
    align > 0 || return false
    put!(pe + 6, length(keep), 2)
    put!(pe + 12, 0, 4)                                   # PointerToSymbolTable
    put!(pe + 16, 0, 4)                                   # NumberOfSymbols
    put!(opt + 56, cld(img_end, align) * align, 4)        # SizeOfImage
    put!(opt + 64, 0, 4)                                  # CheckSum
    for i in drop
        d[(secs+40i+1):(secs+40i+40)] .= 0x00
    end
    write(path, d[1:end_raw])
    return true
end

"""
    strip_bundle(out, exes; os, tool, mode = :all, skip = []) -> Bool

Strips the copies in the bundle folder `out` (never the Julia installation they came
from): every shared library and the executables `exes`, except the files below the folders
`skip`, and adds the size before and after to the report. Without a `strip` program, or
on a system with none, it warns in the
report and on the terminal and leaves the files as they are.

# Returns
`true` when stripped, `false` when skipped.

# Exceptions
None: a file the strip tool refuses is reported (see [`run_strip`](@ref)) and left as it is.
"""
function strip_bundle(
    out::AbstractString,
    exes;
    os::Symbol = this_os(),
    tool = nothing,
    mode::Symbol = :all,
    skip = String[],
)
    before = tree_bytes(out)
    libs, bins = strip_targets(out, exes)
    inside(f) = any(
        d -> startswith(normpath(f), normpath(d) * Base.Filesystem.path_separator), skip,
    )
    libs, bins = filter(!inside, libs), filter(!inside, bins)
    lines = try
        tool === nothing && (tool = Platform.find_tool(STRIP_TOOL))
        tool === nothing &&
            throw(
                ToolError(
                    "$WHO: no $STRIP_TOOL program on the PATH or in the usual install " *
                    "folders",
                    1,
                ),
            )
        strip_command_lines(os, tool, libs, bins; mode)
    catch e
        e isa ToolError || rethrow()
        note(
            "  strip: WARNING, left unstripped ($(e.message)); " *
            "the bundle is $(mib_text(before)) MiB";
            terminal = true,
        )
        return false
    end
    # The GNU strip, where there is one, takes the libraries llvm-strip broke (Linux).
    fallback = os === :linux ? Platform.find_tool("strip") : nothing
    (; failed, restored) = strip_checked(lines, vcat(libs, bins); os, fallback)
    isempty(restored) || note(
        "  strip: WARNING, $(length(restored)) files put back unstripped (the strip tool " *
        "left them unloadable): " *
        join(basename.(first(restored, 8)), ", ") *
        (length(restored) > 8 ? ", ..." : "");
        terminal = true,
    )
    if os === :windows
        # A DLL that llvm-strip refuses can still lose its trailing DWARF sections.
        trimmed = [f for f in failed if pe_drop_debug(f)]
        failed = setdiff(failed, trimmed)
        isempty(trimmed) || note(
            "  strip: $(length(trimmed)) PE files the tool refused lost their debug " *
            "sections: " * join(basename.(first(trimmed, 8)), ", ");
            terminal = true,
        )
    end
    isempty(failed) || note(
        "  strip: WARNING, $(length(failed)) files left unstripped (the tool refused " *
        "them): " *
        join(basename.(first(failed, 8)), ", ") * (length(failed) > 8 ? ", ..." : "");
        terminal = true,
    )
    after = tree_bytes(out)
    note(
        "  strip: $(length(libs)) libraries, $(length(bins)) executables, " *
        "$(mib_text(before)) MiB -> $(mib_text(after)) MiB " *
        "(saved $(mib_text(before - after)) MiB)",
    )
    return true
end

"""
    pytools_binaries(dir) -> Vector{String}

The binaries of the frozen tools in `dir` that no library name finds: the program, and the
files of the oxpy package (`core.pyd` of Windows, built with MinGW, has the extension of no
shared library). They are stripped and scrubbed by name.
"""
function pytools_binaries(dir::AbstractString)::Vector{String}
    own = [joinpath(dir, exe("baysol-pytools"))]
    package = joinpath(dir, "oxpy")
    isdir(package) && append!(own, joinpath.(package, readdir(package)))
    return sort!(String[f for f in own if binary_file(f)])
end

# Windows holds the files of a program that has just ended for a short time.
function remove_folder(path; tries = 10)
    for i in 1:tries
        try
            return rm(path; recursive = true, force = true)
        catch
            i == tries && rethrow()
            sleep(1)
        end
    end
end

"""
    strip_pytools(out, work; os, tool, check) -> Symbol

Puts the frozen tools in `out/lib/pytools` and strips them, in the safest way that works:
a copy of `work/pytools/baysol-pytools.dist` with its build paths scrubbed, stripped in mode
`:all`, then `check` runs the scaffold chain on it (`start_pytools`: propka, pdb2pqr, every
import, oxDNA through oxpy, OAT and OpenMM). When the check fails, the copy is made again
and stripped in mode `:mild`, and the check runs again; then once more without any strip.
The tools hold many compiled programs (numpy, OpenMM and its plugins, oxpy, OAT), and a
strip tool that breaks one of them breaks it only at run time.

# Returns
`:all`, `:mild` or `:none`: the mode that passed. A mode other than `:all` is a warning on
the terminal and in the report.

# Exceptions
`ToolError` when the check fails on the copy that was not stripped at all (the strip is
not the cause).
"""
function strip_pytools(
    out::AbstractString,
    work::AbstractString;
    os::Symbol = this_os(),
    tool = nothing,
    check = start_pytools,
)::Symbol
    target = joinpath(out, "lib", "pytools")
    program = joinpath(target, exe("baysol-pytools"))
    source = joinpath(work, "pytools", "baysol-pytools.dist")
    for mode in (:all, :mild, :none)
        remove_folder(target)
        mkpath(dirname(target))
        cp(source, target)
        path_scrub_step(
            unique(vcat(pytools_binaries(target), frozen_tool_binaries(target, program)));
            work,
        )
        mode === :none ||
            strip_bundle(target, pytools_binaries(target); os, tool, mode)
        os === :macos && sign_macos(macho_files(target))
        ok = try
            check(program)
        catch e
            e isa ToolError || rethrow()
            mode === :none && rethrow()
            note(
                "  strip: the frozen tools failed their check after strip mode $mode: " *
                join(last(split(strip(e.message), '\n'), 4), " | "); terminal = true)
            false
        end
        ok || continue
        mode === :all || note(
            "  strip: WARNING, the frozen tools are stripped in mode $mode, not :all " *
            "(the check failed after the full strip)"; terminal = true,
        )
        return mode
    end
    return :none
end

"""
    macho_files(dir) -> Vector{String}

The Mach-O files (thin 64-bit or universal, by their first four bytes) below `dir`, links
left out: the libraries first, the files without a library extension (the executables) last.
"""
function macho_files(dir::AbstractString)::Vector{String}
    magics = ([0xcf, 0xfa, 0xed, 0xfe], [0xca, 0xfe, 0xba, 0xbe])
    found = String[]
    for (d, _, names) in walkdir(dir), n in names
        path = joinpath(d, n)
        (islink(path) || !isfile(path)) && continue
        open(io -> read(io, 4), path) in magics && push!(found, path)
    end
    return sort!(found; by = f -> (!occursin(r"\.(so|dylib)$", f), f))
end

"""
    sign_macos(files; runner = rc)

Signs each of `files` ad hoc (no certificate) and verifies it. Stripping, `postject` and
`install_name_tool` invalidate a signature, and Apple Silicon kills a program whose
signature is not valid. An ad-hoc signature does NOT satisfy Gatekeeper: a copy that was
downloaded needs `xattr -dr com.apple.quarantine`, or a Developer ID and notarization.
"""
function sign_macos(files; runner = rc)
    for f in files
        need(runner(`codesign --force --sign - $f`), "codesign failed: $(basename(f))")
        need(runner(`codesign --verify --strict $f`),
            "the signature is not valid: $(basename(f))")
    end
    return nothing
end

"""
    runtime_license_folders(libraries) -> Vector{String}

The `share/licenses` folders of the artifacts that the library files come from: the
folder above a library file that holds `share/licenses`. A library that is not in an
artifact (a library of Julia itself) has none; the license of Julia covers it.
"""
function runtime_license_folders(libraries)
    found = String[]
    for path in libraries
        dir = dirname(realpath(path))
        while dirname(dir) != dir
            folder = joinpath(dir, "share", "licenses")
            if isdir(folder)
                folder in found || push!(found, folder)
                break
            end
            dir = dirname(dir)
        end
    end
    return found
end

"""
    install_runtime_licenses(out, libraries; julia_license)

Writes the license files of Julia and of its libraries into `<out>/lib/licenses`, where
the terminal interface reads them (`show l`).

A `ToolError` when the license file of Julia is missing.
"""
function install_runtime_licenses(
    out,
    libraries;
    julia_license = normpath(joinpath(Sys.BINDIR, "..", "LICENSE.md")),
)
    isfile(julia_license) ||
        throw(ToolError("$WHO: the license of Julia is missing: $julia_license", 1))
    folder = mkpath(joinpath(out, "lib", "licenses"))
    cp(julia_license, joinpath(folder, "julia-LICENSE.md"); force = true)
    for source in runtime_license_folders(libraries)
        mkpath(joinpath(folder, "libraries"))
        for name in readdir(source)    # one folder for each package: no overwrite
            cp(joinpath(source, name), joinpath(folder, "libraries", name); force = true)
        end
    end
    return folder
end

"""
    julia_package_folder(name, entry, manifest_dir, depots) -> Union{String,Nothing}

The source folder of one package of a Julia manifest: the `path` of a package in
development (relative to `manifest_dir`), or the folder of its registered version in the
first depot of `depots` that holds it (`packages/NAME/<slug>`). `nothing` when neither
is in the manifest or on disk.
"""
function julia_package_folder(name, entry, manifest_dir, depots)
    haskey(entry, "path") && return normpath(joinpath(manifest_dir, entry["path"]))
    (haskey(entry, "uuid") && haskey(entry, "git-tree-sha1")) || return nothing
    slug = Base.version_slug(
        Base.UUID(entry["uuid"]),
        Base.SHA1(entry["git-tree-sha1"]),
    )
    for depot in depots
        folder = joinpath(depot, "packages", name, slug)
        isdir(folder) && return folder
    end
    return nothing
end

"""
    install_julia_licenses(out, manifests; depots) -> Vector{String}

Copies the `LICENSE*` and `COPYING*` files of every package of the Julia manifests
`manifests` into `<out>/lib/licenses/julia/NAME/`, one folder for each package name. The
standard libraries are skipped: the license of Julia covers them. A package of this
repository with no license file of its own gets the `LICENSE` of the repository. Every
package is checked first: none is skipped.

# Returns
The names of the packages that were copied.

# Exceptions
`ToolError` that lists every package with no folder in the depots or no license
file, and when the manifests list no package, before anything is copied.
"""
function install_julia_licenses(out, manifests; depots = DEPOT_PATH)
    found = Dict{String,String}()    # name => folder; the first version of a name wins
    missing = String[]
    for manifest in manifests
        dir = dirname(manifest)
        for (name, entries) in get(TOML.parsefile(manifest), "deps", Dict())
            isdir(joinpath(Sys.STDLIB, name)) && continue
            haskey(found, name) && continue
            folder = julia_package_folder(name, first(entries), dir, depots)
            if folder !== nothing && !isempty(package_license_files(folder))
                found[name] = folder
            elseif folder !== nothing && startswith(folder, Common.root())
                found[name] = Common.root()    # a package of this repository
            else
                push!(missing, name)
            end
        end
    end
    filter!(name -> !haskey(found, name), missing)
    need(!isempty(found) || !isempty(missing), "the Julia manifests list no package")
    need(
        isempty(missing),
        "the Julia packages have no license file: $(join(sort!(unique(missing)), ", "))",
    )
    for (name, folder) in sort!(collect(found))
        target = mkpath(joinpath(out, "lib", "licenses", "julia", name))
        for file in package_license_files(folder)
            cp(joinpath(folder, file), joinpath(target, file); force = true)
        end
    end
    return sort!(collect(keys(found)))
end

"The `LICENSE*` and `COPYING*` files at the top of `folder`, by name."
function package_license_files(folder)::Vector{String}
    isdir(folder) || return String[]
    return sort!(
        filter(
            f -> occursin(r"^(licen[sc]e|copying)"i, f) && isfile(joinpath(folder, f)),
            readdir(folder),
        ),
    )
end

"""
    install_bundle_licenses(out, tui_licenses, libraries; manifests, depots, kwargs...)

Writes every license file of the bundle into `<out>/lib/licenses`: those of Julia and of its
libraries ([`install_runtime_licenses`](@ref)), those of the Julia packages of the
`manifests` ([`install_julia_licenses`](@ref), from the build's `depots`) and those of the
terminal interface, the folder `tui_licenses` that the `tui` stage wrote. The sets do not
share a name, and the terminal interface is merged entry by entry: a copy of the whole
folder would remove the first.
"""
function install_bundle_licenses(
    out,
    tui_licenses,
    libraries;
    manifests = [joinpath(Common.root(), "tui", "julia", "Manifest.toml")],
    depots = DEPOT_PATH,
    kwargs...,
)
    folder = install_runtime_licenses(out, libraries; kwargs...)
    for name in readdir(tui_licenses)
        cp(joinpath(tui_licenses, name), joinpath(folder, name); force = true)
    end
    install_julia_licenses(out, manifests; depots)
    return folder
end

"Stage `bundle`: puts the parts together in `<work>/bundle/baysol`."
function stage_bundle(work)
    root = Common.root()
    out = joinpath(work, "bundle", "baysol")
    rm(dirname(out); recursive = true, force = true)    # our own folder, rebuilt each time
    mkpath(out)
    program = Platform.program(out)
    cp(
        joinpath(work, "julia", exe("baysol")),
        joinpath(mkpath(dirname(program)), exe("baysol")),
    )
    set_runtime_rpath(work, program)
    libs = [
        Tuple(split(l, '\t')) for
        l in eachline(joinpath(work, "julia", "jll-libraries.tsv"))
    ]
    install_jll_libraries(Platform.program(out), libs, out)
    mkpath(joinpath(out, "lib"))
    cp(joinpath(work, "tui", exe("baysol-tui")), joinpath(out, exe("baysol-tui")))
    copy_runtime(runtime_layout(out).libjulia)
    if Platform.ismacos()
        layout = runtime_layout(out)
        freed = sum(link_copies!, (layout.libjulia, layout.private))
        note("  runtime: $(round(freed / 2^20; digits = 1)) MiB of second copies linked")
    end
    # only the icon of this system, and the script that starts the terminal interface
    pack_icon(joinpath(out, icon_file()), joinpath(root, "icons"))
    name, text = launcher()
    write(joinpath(out, name), text)
    Platform.iswindows() || chmod(joinpath(out, name), 0o755)
    cp(joinpath(root, "LICENSE"), joinpath(out, "LICENSE"))
    install_bundle_licenses(
        out,
        joinpath(work, "tui", "licenses"),
        [l[4] for l in libs];
        depots = [joinpath(work, "depot")],
    )
    julia_files(dir) = filter(!startswith(joinpath(dir, "lib")), macho_files(dir))
    Platform.ismacos() && relink_macos(
        filter(f -> basename(f) != exe("baysol-tui"), julia_files(out)),
    )
    # Last: every file is in place and patchelf is done. Only the bundle's copies are
    # touched, never the Julia installation they came from. The frozen tools have a strip
    # of their own: it holds a build path of their own (the build's Python, in the
    # executable and in the libpython beside it on macOS), which is scrubbed first, and a
    # check of the whole scaffold chain runs on the stripped copy ([`strip_pytools`](@ref)).
    strip_bundle(out, [Platform.program(out)]; skip = [joinpath(out, "lib", "pytools")])
    strip_pytools(out, work)
    # after everything that changes a binary
    Platform.ismacos() && sign_macos(macho_files(out))
    finish(work, "bundle")
end
