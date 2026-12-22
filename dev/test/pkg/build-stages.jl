# SPDX-License-Identifier: GPL-3.0-or-later

# Build stages: machine memory, strip and juliac fixes, cold caches, bundle.

@testset "the machine memory is given on every system" begin
    m = P.machine_memory()
    @test m.ram > 0
    @test m.swap === nothing || m.swap >= 0
    @test P.mib_or_unknown(nothing) == "unknown" && P.mib_or_unknown(8) == "8 MiB"
end

@testset "merged statements" begin
    lines = [
        "precompile(Tuple{typeof(BAYSOL.f), Int64})",
        "precompile(Tuple{typeof(BAYSOL.f), Int64})",     # twice
        "not a statement",
        "precompile(Tuple{typeof(Main.g), Int64})",       # a script's closure
        "precompile(Tuple{typeof(Test.@test), Int64})",
        "precompile(Tuple{typeof(BAYSOL.h), Float64})",
    ]
    @test P.merge_statements(lines) == [
        "precompile(Tuple{typeof(BAYSOL.f), Int64})",
        "precompile(Tuple{typeof(BAYSOL.h), Float64})",
    ]
end

@testset "statements of modules the app does not hold are dropped" begin
    allowed = Set(["Base", "Core", "BAYSOL", "BAYSOLRun", "Printf"])
    lines = [
        "precompile(Tuple{typeof(BAYSOL.f), Int64})",
        "precompile(Tuple{typeof(BAYSOL.f), NtTest_x.T})",
        "precompile(Tuple{typeof(JET.report), Int64})",
        "precompile(Tuple{typeof(BAYSOLRun.runProjectCli), Vector{String}})",
        "precompile(Tuple{typeof(Base.string), Base.SubString{String}})",
    ]
    kept = P.merge_statements(lines; allowed)
    @test length(kept) == 3
    @test all(l -> !occursin(r"NtTest_|JET", l), kept)
    @test any(occursin("BAYSOLRun", l) for l in kept)
    @test "BAYSOLRun" in P.app_modules() && "Base" in P.app_modules()
end

@testset "the Platform module in the statements" begin
    # every app package holds its own copy of platform/:
    # BAYSOL.Platform, SetupWizard.Platform, BAYSOLRun.Platform;
    # Dev.Platform belongs to the development tools only
    app = [
        "precompile(Tuple{typeof(BAYSOL.Platform.exe), String})",
        "precompile(Tuple{typeof(BAYSOL.Platform.which), String})",
        "precompile(Tuple{typeof(SetupWizard.Platform.data_home)})",
        "precompile(Tuple{typeof(SetupWizard.Platform.iswindows)})",
        "precompile(Tuple{typeof(BAYSOLRun.Platform.exe), String})",
        "precompile(Tuple{typeof(BAYSOLRun.Platform.shell)})",
        "precompile(Tuple{typeof(SetupWizard.Platform.which), String})",
    ]
    dev = [
        "precompile(Tuple{typeof(Dev.Platform.exe), String})",
        "precompile(Tuple{typeof(Dev.Platform.which), String})",
        "precompile(Tuple{typeof(Dev.PkgTool.find_7z)})",
        "precompile(Tuple{typeof(Dev.Common.run_cmd), Cmd})",
        # an app function with a Dev-only argument type, and a script's alias
        "precompile(Tuple{typeof(BAYSOL.Platform.exe), Dev.Common.ToolError})",
        "precompile(Tuple{typeof(Main.Platform.exe), String})",
        "precompile(Tuple{typeof(Main.SetupWizard.Platform.exe), String})",
    ]
    allowed = Set(["Base", "Core", "BAYSOL", "SetupWizard", "BAYSOLRun"])
    @test P.merge_statements(vcat(dev, app, dev)) == app
    @test P.merge_statements(vcat(dev, app); allowed) == app
    @test P.merge_statements(dev; allowed) == String[]
    # the modules an app statement names are the first one only: `Platform` is a submodule
    @test all(l -> [m[1] for m in eachmatch(P._MODULE_NAME, l)] ⊆ allowed, app)
    # the manifest of the app lists the three packages
    @test issubset(["BAYSOL", "SetupWizard", "BAYSOLRun"], P.app_modules())
end

@testset "a printed Char literal becomes evaluable" begin
    l = "precompile(Tuple{Printf.Spec{Base.Val{Char(0x67000000)}}})"
    out = only(P.merge_statements([l]))
    @test occursin("reinterpret(Char, 0x67000000)", out)
    @test !occursin(r"\bChar\(0x", out)
    @test Meta.parse(out) isa Expr
end

@testset "the scratch folder is removed only when it is ours" begin
    @test_throws Dev.Common.ToolError P.remove_work(mktempdir())
    dir = mkpath(joinpath(mktempdir(), "baysol-pkg-work"))
    @test_throws Dev.Common.ToolError P.remove_work(dir)       # no marker
    P.finish(dir, "pytools")
    P.remove_work(dir)
    @test !ispath(dir)
end

@testset "a folder with paths over 260 characters is removed (Windows)" begin
    base = mkpath(joinpath(mktempdir(), "baysol-pkg-work", "depot"))
    deep = base
    while length(deep) < 300
        deep = joinpath(deep, "a_long_folder_name_" * "x"^30)
    end
    # Windows creates and fills such a path only by its prefixed name
    full = Platform.iswindows() ? P.LONG_PATH_PREFIX * abspath(deep) : deep
    mkpath(full)
    write(joinpath(full, "f.hpp"), "1")
    P.rm_tree(base)
    @test !ispath(base)
end

# A 64-bit little-endian ELF header with the given
# PT_LOAD segments `(offset, vaddr, align)`.
function fake_elf64(segments)
    io = IOBuffer()
    write(io, UInt8[0x7f, 0x45, 0x4c, 0x46, 2, 1, 1, 0])
    write(io, zeros(UInt8, 8))                       # e_ident padding
    write(io, UInt16(3), UInt16(62), UInt32(1))      # type, machine, version
    write(io, UInt64(0), UInt64(64), UInt64(0))      # entry, phoff, shoff
    write(io, UInt32(0), UInt16(64), UInt16(56), UInt16(length(segments)))
    write(io, UInt16(64), UInt16(0), UInt16(0))      # shentsize, shnum, shstrndx
    for (offset, vaddr, align) in segments
        write(io, UInt32(1), UInt32(5), UInt64(offset), UInt64(vaddr), UInt64(vaddr))
        write(io, UInt64(0x100), UInt64(0x100), UInt64(align))
    end
    return take!(io)
end

@testset "a file the strip tool left unloadable is put back" begin
    dir = mktempdir()
    good = joinpath(dir, "good.so")
    # libunwind.so.8 of Julia: the third segment at offset 0x7d000 for address 0x233000
    write(
        good,
        fake_elf64([(0, 0, 0x200000), (0x27e78, 0x227e78, 0x200000),
            (0x7d000, 0x233000, 0x1000)]),
    )
    bad = joinpath(dir, "bad.so")                    # after llvm-strip 18.1.3: 0x285f8
    write(
        bad,
        fake_elf64([(0, 0, 0x200000), (0x27e78, 0x227e78, 0x200000),
            (0x285f8, 0x233000, 0x1000)]),
    )
    text = joinpath(dir, "script.sh")
    write(text, "#!/bin/sh\n")
    @test P.elf_load_ok(good) && !P.elf_load_ok(bad) && P.elf_load_ok(text)
    # the "strip" replaces good.so by the broken layout and shrinks the script
    original = read(good)
    runner(l) = (write(good, read(bad)); write(text, "#"); true)
    r = P.strip_checked([["strip", good, text]], [good, text]; os = :linux, runner)
    @test r.restored == [good] && r.failed == String[]
    @test read(good) == original && read(text) == codeunits("#")
    @test !any(endswith(".pre-strip"), readdir(dir))
    # no check (and no copy) on the other systems
    r = P.strip_checked([["strip", good]], [good]; os = :windows, runner)
    @test isempty(r.restored) && read(good) == read(bad)
    # the fallback strip program gets a library the first tool broke; if it breaks it too,
    # the original is put back
    write(good, original)
    calls = String[]
    function both(l)
        push!(calls, first(l))
        l[1] == "gnu-strip" ? write(good, original) : write(good, read(bad))
        return true
    end
    r = P.strip_checked(
        [["llvm-strip", good]], [good]; os = :linux, runner = both,
        fallback = "gnu-strip",
    )
    @test isempty(r.restored) && calls == ["llvm-strip", "gnu-strip"]
    @test !any(endswith(".pre-strip"), readdir(dir))
    write(good, original)
    r = P.strip_checked(
        [["llvm-strip", good]], [good]; os = :linux,
        runner = l -> (write(good, read(bad)); true),
        fallback = "gnu-strip",
    )
    @test r.restored == [good] && read(good) == original
    # a read-only file is made writable before it is stripped
    ro = joinpath(dir, "ro.so")
    write(ro, "x")
    chmod(ro, 0o444)
    seen = Ref(false)
    P.strip_checked(
        [["strip", ro]],
        [ro];
        os = :windows,
        runner = l -> (seen[] = filemode(ro) & 0o200 != 0; true),
    )
    @test seen[]
end

@testset "pe_drop_debug cuts the trailing debug sections of a PE file" begin
    # a minimal PE32+ file: headers (0x200), .text (0x200, address 0x1000, 0x100 long),
    # a debug section named `dbg` (0x300, address 0x2000)
    function pe_bytes(names)
        d = zeros(UInt8, 0x200 + 0x200 + 0x300)
        put(o, v, n) =
            for i in 0:(n-1)
                d[o+i+1] = UInt8((v >> 8i) & 0xff)
            end
        put(0x3c, 0x40, 4)
        d[0x41:0x44] = UInt8[0x50, 0x45, 0, 0]
        put(0x40 + 6, 2, 2)                          # sections
        put(0x40 + 12, 0x400, 4)                     # symbol table
        put(0x40 + 16, 3, 4)
        put(0x40 + 20, 240, 2)                       # optional header size
        opt = 0x40 + 24
        put(opt, 0x20b, 2)
        put(opt + 32, 0x1000, 4)                     # SectionAlignment
        put(opt + 56, 0x5000, 4)                     # SizeOfImage
        put(opt + 64, 0x1234, 4)                     # CheckSum
        secs = opt + 240
        rows = [
            (names[1], 0x100, 0x1000, 0x200, 0x200),
            (names[2], 0x300, 0x2000, 0x300, 0x400),
        ]
        for (i, (name, vsz, va, rsz, rptr)) in enumerate(rows)
            o = secs + 40 * (i - 1)
            d[(o+1):(o+length(name))] = Vector{UInt8}(name)
            put(o + 8, vsz, 4)
            put(o + 12, va, 4)
            put(o + 16, rsz, 4)
            put(o + 20, rptr, 4)
        end
        return d
    end
    dir = mktempdir()
    f = joinpath(dir, "a.dll")
    write(f, pe_bytes([".text", ".debug_info"]))
    @test P.pe_drop_debug(f)
    d = read(f)
    @test length(d) == 0x400
    @test d[0x40+6+1] == 1 && d[0x40+12+1] == 0 && d[0x40+16+1] == 0
    @test d[0x40+24+56+1] == 0x00 && d[0x40+24+56+2] == 0x20     # SizeOfImage 0x2000
    @test d[0x40+24+64+1] == 0 && d[0x40+24+64+2] == 0           # CheckSum
    @test !P.pe_drop_debug(f)                                    # nothing left to drop
    # a long section name (`/4`) is a debug section as well
    write(f, pe_bytes([".text", "/4"]))
    @test P.pe_drop_debug(f) && length(read(f)) == 0x400
    # debug first, code last: not trailing, so the file is left alone
    write(f, pe_bytes([".debug_info", ".text"]))
    before = read(f)
    @test !P.pe_drop_debug(f) && read(f) == before
    write(f, "not a PE file at all")
    @test !P.pe_drop_debug(f)
    @test !P.pe_drop_debug(joinpath(dir, "missing.dll"))
end

@testset "juliac links with -lm" begin
    w = mktempdir()
    p = P.link_wrapper(w)
    @test isfile(p) && endswith(read(p, String), "exec gcc \"\$@\" -lm\n")
    if Platform.iswindows()
        skipped("the executable bit of the link wrapper",
            "Windows files carry no Unix mode")
    else
        @test Sys.isexecutable(p)
    end
end

@testset "the threads of the juliac build process" begin
    GiB = 1024^3
    @test P.build_cores(8) == 7
    @test P.build_cores(2) == 1
    @test P.build_cores(1) == 1                          # never below 1
    @test P.auto_juliac_threads(8, 16GiB; rosetta = true) == 1
    @test P.auto_juliac_threads(6, 13GiB) == 5           # cores - 1, RAM is plenty
    @test P.auto_juliac_threads(16, 16GiB) == 8          # free RAM gates it
    @test P.auto_juliac_threads(32, 128GiB) == 31        # no fixed cap
    @test P.auto_juliac_threads(2, 64GiB) == 1
    @test P.auto_juliac_threads(1, 1GiB) == 1
    @test P.auto_juliac_threads(8, 0) == 1               # never below 1
    # the default is within [1, cores - 1] whatever the free RAM is
    default = P.juliac_threads()
    withenv("BAYSOL_JULIAC_THREADS" => nothing) do
        @test 1 <= P.juliac_threads() <= P.build_cores()
    end
    withenv("BAYSOL_JULIAC_THREADS" => "6") do
        @test P.juliac_threads() == 6
    end
    for bad in ("0", "-2", "many", "")
        withenv("BAYSOL_JULIAC_THREADS" => bad) do
            @test 1 <= P.juliac_threads() <= P.build_cores()
        end
    end
    # a copy of juliac.jl whose build process takes its threads from the environment
    root = mktempdir()
    bin = mkpath(joinpath(root, "bin"))
    juliac = mkpath(joinpath(root, "share", "julia", "juliac"))
    line = "cmd = addenv(`x`, \"OPENBLAS_NUM_THREADS\" => 1, \"JULIA_NUM_THREADS\" => 1)
"
    write(joinpath(juliac, "juliac.jl"), "# juliac
" * line * "run(cmd)
")
    write(
        joinpath(juliac, "Artifacts.toml"),
        "# artifacts
",
    )
    write(
        joinpath(root, "share", "julia", "julia-config.jl"),
        "# config
",
    )
    work = mktempdir()
    path = P.patched_juliac(work; bindir = bin)
    text = read(path, String)
    @test occursin("get(ENV, \"BAYSOL_JULIAC_THREADS\", \"1\")", text)
    @test occursin("\"OPENBLAS_NUM_THREADS\" => 1", text)
    @test !occursin("\"JULIA_NUM_THREADS\" => 1)", text)
    @test isfile(joinpath(dirname(path), "Artifacts.toml"))
    @test isfile(joinpath(dirname(dirname(path)), "julia-config.jl"))
    @test read(joinpath(juliac, "juliac.jl"), String) == "# juliac
" * line * "run(cmd)
"
    P.patched_juliac(work; bindir = bin)             # a second call replaces the copy
    # another juliac.jl (no such line, or two): the stage stops instead of running unpatched
    write(
        joinpath(juliac, "juliac.jl"),
        "run(cmd)
",
    )
    @test_throws Dev.Common.ToolError P.patched_juliac(work; bindir = bin)
    write(joinpath(juliac, "juliac.jl"), line * line)
    @test_throws Dev.Common.ToolError P.patched_juliac(work; bindir = bin)
end

@testset "the strip mode of the juliac compile command" begin
    text = "strip_args = String[]\ncmd = addenv(`x`, \"JULIA_NUM_THREADS\" => 1)\n"
    threaded = "\"JULIA_NUM_THREADS\" => get(ENV, \"BAYSOL_JULIAC_THREADS\", \"1\"))"
    @test P.patch_juliac_text(text) ==
          replace(text, "\"JULIA_NUM_THREADS\" => 1)" => threaded)
    @test occursin(
        "strip_args = String[\"--strip-metadata\"]",
        P.patch_juliac_text(text, "metadata"),
    )
    ir = P.patch_juliac_text(text, "ir")
    @test occursin("String[\"--strip-metadata\", \"--strip-ir\"]", ir)
    @test_throws Dev.Common.ToolError P.patch_juliac_text(text, "bogus")
    nostrip = replace(text, "strip_args = String[]" => "x = 1")
    @test P.patch_juliac_text(nostrip) isa String
    @test_throws Dev.Common.ToolError P.patch_juliac_text(nostrip, "ir")
    @test_throws Dev.Common.ToolError P.patch_juliac_text(text * text, "ir")
    # fixed: no variable changes what a build strips
    for v in (nothing, "none", "ir", "all")
        withenv("BAYSOL_JULIAC_STRIP" => v) do
            @test P.juliac_strip() == "metadata"
        end
    end
end

@testset "a stage line without a swap figure still parses" begin
    b = P.parse_build_log("--- stages ---\nstage x ok   1.0 s   peak RAM 5 MiB\n")
    @test b.stages[1].ram == 5 && b.stages[1].swap === nothing
end

@testset "cold caches" begin
    env = P.cold_env("/w/baysol-pkg-work")
    @test env["JULIA_DEPOT_PATH"] == joinpath("/w/baysol-pkg-work", "depot")
    @test startswith(env["BAYSOL_CACHE"], "/w/baysol-pkg-work")
    # the downloads are kept between builds: the uv cache is in the store beside the work
    store = joinpath(abspath("/w"), P.DOWNLOAD_STORE)    # abspath: `\w` on Windows
    @test env["UV_CACHE_DIR"] == joinpath(store, "uv-cache")
    @test P.download_store("/w/baysol-pkg-work/") == store
    @test "uv-cache" ∉ P.COLD_CACHES && "depot" in P.COLD_CACHES
    dir = mkpath(joinpath(mktempdir(), "baysol-pkg-work"))
    @test_throws Dev.Common.ToolError P.remove_caches(dir)        # not ours yet
    mkpath(joinpath(dir, "logs"))
    for c in P.COLD_CACHES
        write(joinpath(mkpath(joinpath(dir, c)), "x"), "1")
    end
    mkpath(joinpath(dir, "pytools"))
    @test P.remove_caches(dir) == length(P.COLD_CACHES)
    @test !any(c -> ispath(joinpath(dir, c)), P.COLD_CACHES)
    @test isdir(joinpath(dir, "pytools"))                          # only the caches
    @test !P.looks_like_work(mktempdir())
end

@testset "a cold build reuses nothing compiled from the download store" begin
    mktempdir() do store
        built = ["uv-cache/sdists-v9/pypi/numpy", "squashfuse-aarch64"]
        kept = ["uv-cache/wheels-v6", "uv-cache/archive-v0", "depot/packages", "rootfs"]
        foreach(f -> mkpath(joinpath(store, f)), vcat(built, kept))
        @test P.remove_built(store) == 2
        @test !any(f -> ispath(joinpath(store, f)), built)
        @test !ispath(joinpath(store, "uv-cache", "sdists-v9"))
        @test all(f -> isdir(joinpath(store, f)), kept)
        @test P.remove_built(joinpath(store, "none")) == 0
    end
end

@testset "downloads survive, the compiled caches do not" begin
    base = mktempdir()
    work = mkpath(joinpath(base, "baysol-pkg-work"))
    mkpath(joinpath(work, "logs"))
    if Platform.iswindows()
        skipped("the depot links to the download store", "links need a privilege here")
    else
        @test P.link_downloads(work)
        store = joinpath(P.download_store(work), "depot")
        for d in P.DEPOT_DOWNLOAD_DIRS
            @test islink(joinpath(work, "depot", d)) && isdir(joinpath(store, d))
        end
        @test P.link_downloads(work)    # twice is the same
        # a download and a compiled cache of a build
        write(joinpath(work, "depot", "packages", "pkg.jl"), "source")
        mkpath(joinpath(work, "depot", "compiled"))
        write(joinpath(work, "depot", "compiled", "x.ji"), "cache")
        @test P.remove_caches(work) >= 1
        @test !ispath(joinpath(work, "depot"))                 # the compiled cache is gone
        @test read(joinpath(store, "packages", "pkg.jl"), String) == "source"   # kept
        # the next build links the same downloads again
        @test P.link_downloads(work)
        @test isfile(joinpath(work, "depot", "packages", "pkg.jl"))
        @test !ispath(joinpath(work, "depot", "compiled"))
    end
end

@testset "plan" begin
    @test P.STAGES == ["pytools", "tui", "trace", "julia", "bundle"]
    @test P.WORKLOAD == unique(P.WORKLOAD)
end

@testset "the program of a bundle and the user of a smoke test" begin
    @test Platform.program("/b") ==
          (
        Platform.iswindows() ? joinpath("/b", "bin", "baysol.exe") :
        joinpath("/b", P.exe("baysol"))
    )
    withenv("JULIA_DEPOT_PATH" => "/depot-of-the-build") do
        c = P.fresh_user(`prog x`, "/h")
        @test !any(startswith("JULIA_DEPOT_PATH="), c.env)
        @test "HOME=/h" in c.env && "USERPROFILE=/h" in c.env
        @test c.exec == ["prog", "x"]
    end
end

@testset "launcher and icon of this system" begin
    name, text = P.launcher()
    @test occursin(r"baysol(\.exe\"|\s)", text) && !occursin("baysol-tui", text)
    mktempdir() do dir      # the real icons of the repository pack into this system's file
        dest =
            P.pack_icon(joinpath(dir, P.icon_file()), joinpath(Dev.Common.root(), "icons"))
        @test Platform.islinux() ? isdir(joinpath(dest, "hicolor")) : filesize(dest) > 1000
    end
    @test startswith(text, Platform.iswindows() ? "@echo off" : "#!")
end

@testset "the embedded Python entry is valid and complete" begin
    @test occursin("def main() -> int:", P.PYTOOLS_ENTRY)
    @test occursin("m.REPAIR_LIMIT = float(\"inf\")", P.PYTOOLS_ENTRY)
    # a `python3` that is only a Windows app-execution alias does not run: ask it
    python_runs = try
        success(`python3 --version`)
    catch
        false
    end
    if python_runs
        f = tempname() * ".py"
        write(f, P.PYTOOLS_ENTRY)
        @test success(
            `python3 -I -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" $f`,
        )
    end
end

@testset "the reduced trace list names real, distinct entries" begin
    @test allunique(P.TRACE_FITS)
    @test all(in(Dev.Common.ids()), P.TRACE_FITS)
    # the real runs' projects are traced too
    @test all(in(P.TRACE_FITS), P.WORKLOAD)
    @test P.TRACE_FITS == [e.id for e in P.TRACE_ENTRIES]
    @test length(P.TRACE_FITS) < length(Dev.Common.ids()) ÷ 10
    @test Meta.parse("begin\n" * P.OUTPUT_DRIVER * "\nend") isa Expr
end

@testset "mirror_entry copies an entry into a scratch tree" begin
    root = Dev.Common.root()
    for id in (first(P.TRACE_FITS), first(Dev.Common.synthetic_ids()))
        scratch = mktempdir()
        script = Dev.Fits.Fit.mirror_entry(id, scratch)
        tree =
            id in Dev.Common.synthetic_ids() ? Dev.Common.SYNTHETIC_DIR :
            Dev.Common.FIT_DIR
        @test script == joinpath(scratch, tree, id, basename(Dev.Common.script_of(id)))
        @test isfile(script)
        @test isfile(joinpath(scratch, Dev.Common.FIT_DIR, "common.jl"))
        @test ispath(joinpath(scratch, "test", "fixtures"))
        names = readdir(joinpath(scratch, tree, id))
        @test !("plots" in names)
        @test !any(n -> endswith(n, ".xlsx") || endswith(n, ".LOG"), names)
        # everything else of the source folder is there
        kept = filter(
            n -> n != "plots" && !endswith(n, ".xlsx") && !endswith(n, ".LOG"),
            readdir(joinpath(root, tree, id)),
        )
        @test sort(names) == sort(kept)
    end
end

@testset "sea_config: every asset goes into the executable" begin
    assets = joinpath(Dev.Common.root(), "tui", "assets")
    config = JSON3.read(P.sea_config(assets), Dict{String,Any})     # valid JSON
    @test config["main"] == "baysol-tui.mjs"
    keys_ = sort!(collect(keys(config["assets"])))
    # keyed by the path below assets/ with `/`, the way `readAssetText` asks
    @test "data/default_settings.json" in keys_
    @test "logo/logo-large.txt" in keys_
    @test all(k -> isfile(config["assets"][k]), keys_)
    n = sum(length(names) for (_, _, names) in walkdir(assets))
    @test length(keys_) == n
end

@testset "native_assets: the files of the system being built on" begin
    mktempdir() do dir
        mk(parts...) = (p = joinpath(dir, parts...); mkpath(dirname(p)); write(p, "x"); p)
        mk("@resvg", "resvg-js-linux-arm64-gnu", "resvgjs.linux-arm64-gnu.node")
        mk("pdf-raster-linux-arm64-gnu", "pdf-raster.linux-arm64-gnu.node")
        mk("pdf-raster-linux-arm64-gnu", "libpdfium.so")
        mk("7zip-bin", "linux", "arm64", "7za")
        got = P.native_assets(dir; os = "linux", arch = "arm64")
        @test sort!(collect(keys(got))) ==
              ["native/7za", "native/pdf-raster.node", "native/pdfium", "native/resvg.node"]
        @test all(isfile, values(got))
        # another system has other files, and a missing one is named
        err = try
            P.native_assets(dir; os = "win", arch = "x64")
        catch e
            sprint(showerror, e)
        end
        @test occursin("resvg-js-win32-x64-msvc", err)
        mk("@resvg", "resvg-js-darwin-arm64", "resvgjs.darwin-arm64.node")
        mk("pdf-raster-darwin-arm64", "pdf-raster.darwin-arm64.node")
        mk("pdf-raster-darwin-arm64", "libpdfium.dylib")
        mk("7zip-bin", "mac", "arm64", "7za")
        mac = P.native_assets(dir; os = "darwin", arch = "arm64")
        @test endswith(mac["native/pdfium"], "libpdfium.dylib")
    end
end

@testset "jll_search_env: bare names resolve while the build runs" begin
    mktempdir() do d
        src = joinpath(d, "hash", "lib")
        mkpath(src)
        write(joinpath(src, "libearcut.so"), "e")
        libs = [("EarCut_jll", "u", "libearcut_path", joinpath(src, "libearcut.so"))]
        var, value = P.jll_search_env(joinpath(d, "jll-lib"), libs)
        @test var in ("LD_LIBRARY_PATH", "DYLD_FALLBACK_LIBRARY_PATH", "PATH")
        @test startswith(value, joinpath(d, "jll-lib"))
        @test read(joinpath(d, "jll-lib", "libearcut.so"), String) == "e"
    end
end

@testset "icon: the hand-made sizes are packed as they are" begin
    mktempdir() do dir
        be(n) = collect(reinterpret(UInt8, [hton(UInt32(n))]))
        png(px) = vcat(UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], be(13),
            codeunits("IHDR"), be(px), be(px), zeros(UInt8, 5))
        for (name, px) in ("icon_16x16.png" => 16, "icon_16x16@2x.png" => 32,
            "icon_22x22.png" => 22, "icon_32x32.png" => 32, "icon_256x256.png" => 256,
            "icon_512x512@2x.png" => 1024, "notes.txt" => 0)
            write(joinpath(dir, name), px == 0 ? UInt8[1] : png(px))
        end
        sizes = P.icon_sizes(dir)
        @test first.(sizes) == [16, 22, 32, 256, 1024]           # @2x only where no plain
        @test endswith(last(sizes[3]), "icon_32x32.png")
        # Linux: the PNGs go into the folder as they are, one hicolor folder per size
        dest = P.pack_icon(joinpath(dir, "icons"), dir; system = :linux)
        @test sort(readdir(joinpath(dest, "hicolor"))) ==
              sort(["16x16", "22x22", "32x32", "256x256", "512x512@2"])
        @test read(joinpath(dest, "hicolor", "32x32", "baysol.png")) ==
              read(joinpath(dir, "icon_32x32.png"))
        @test P.hicolor_folder(1024) == "512x512@2" && P.hicolor_folder(48) == "48x48"
        ico = P.ico_bytes(sizes)
        # 4 entries: 1024 is left out
        @test ico[1:6] == UInt8[0, 0, 1, 0, 4, 0]
        @test ico[6+16*3+1] == 0                            # the 256 entry's side byte
        write(joinpath(dir, "icon_64x64.png"), png(32))           # name and header disagree
        @test_throws ErrorException P.icon_sizes(dir)
        @test isempty(P.icon_sizes(joinpath(dir, "nowhere")))
    end
end

@testset "icon: macOS ships the hand-made icns verbatim, the others are built" begin
    mktempdir() do dir
        be(n) = collect(reinterpret(UInt8, [hton(UInt32(n))]))
        png(px) = vcat(UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], be(13),
            codeunits("IHDR"), be(px), be(px), zeros(UInt8, 5))
        for (name, px) in ("icon_16x16.png" => 16, "icon_22x22.png" => 22,
            "icon_256x256.png" => 256)
            write(joinpath(dir, name), png(px))
        end
        icns(entries) = (
            body = reduce(vcat,
                [vcat(codeunits(t), be(8 + length(d)), d) for (t, d) in entries];
                init = UInt8[]);
            vcat(codeunits("icns"), be(8 + length(body)), body)
        )
        # no hand-made icns: macOS is an error, never the PNG-built file
        @test_throws ErrorException P.icon_bytes(:macos, dir)
        @test_throws ErrorException P.pack_icon(joinpath(dir, "x"), dir; system = :macos)
        @test !isfile(joinpath(dir, "x"))
        @test !P._icon_ready(:macos, dir) && P._icon_ready(:linux, dir)
        # an unusual but valid file (TOC, ARGB, mask and PNG entries) is copied as it is
        mac = icns([
            "TOC " => zeros(UInt8, 8),
            "ic04" => vcat(codeunits("ARGB"), zeros(UInt8, 9)),
            "s8mk" => zeros(UInt8, 5), "ic11" => png(32), "ic10" => png(1024),
        ])
        write(joinpath(dir, "icon.icns"), mac)
        @test P.icon_bytes(:macos, dir) == mac
        dest = P.pack_icon(joinpath(dir, "baysol.icns"), dir; system = :macos)
        @test read(dest) == mac && P._icon_ready(:macos, dir)
        # broken files: bad header, wrong length field, truncated entry, no entry
        for bad in (vcat(codeunits("junk"), mac[5:end]),
            vcat(mac[1:4], be(length(mac) + 1), mac[9:end]),
            mac[1:(end-3)],
            icns([]))
            write(joinpath(dir, "icon.icns"), bad)
            @test_throws ErrorException P.icon_bytes(:macos, dir)
            @test !P._icon_ready(:macos, dir)
        end
        write(joinpath(dir, "icon.icns"), mac)
        # Windows and Linux ignore it and use the PNG sizes (Linux has no single file)
        sizes = P.icon_sizes(dir)
        @test P.icon_bytes(:windows, dir) == P.ico_bytes(sizes)
        @test_throws ErrorException P.icon_bytes(:linux, dir)
        @test_throws ErrorException P.icon_bytes(:plan9, dir)
    end
end

@testset "runtime_files: one real file per library, no symlinks" begin
    mktempdir() do dir
        write(joinpath(dir, "libjulia.so.1.12.7"), "j")
        symlink("libjulia.so.1.12.7", joinpath(dir, "libjulia.so.1.12"))
        symlink("libjulia.so.1.12.7", joinpath(dir, "libjulia.so"))
        write(joinpath(dir, "libblastrampoline.so.5"), "b")
        symlink("libblastrampoline.so.5", joinpath(dir, "libblastrampoline.so.5.15.0"))
        symlink("libblastrampoline.so.5", joinpath(dir, "libblastrampoline.so"))
        write(joinpath(dir, "libgcc_s.so"), "linker script")   # left out: link time only
        write(joinpath(dir, "sys.so"), "system image")        # left out: never loaded
        write(joinpath(dir, "README"), "not a library")
        for n in ("libccalltest.so", "libccalltest.so.debug", "libllvmcalltest.so")
            write(joinpath(dir, n), "test library")      # the app never loads these
        end
        files = P.runtime_files(dir)
        @test first.(files) == ["libblastrampoline.so.5", "libjulia.so.1.12"]
        out = joinpath(dir, "out")
        for (n, from) in files
            mkpath(out)
            cp(from, joinpath(out, n); follow_symlinks = true)
        end
        @test read(joinpath(out, "libjulia.so.1.12"), String) == "j"
        @test !any(islink, readdir(out; join = true))
    end
end

@testset "copy_runtime: libjulia beside, the rest nested, bare names real" begin
    mktempdir() do d
        P.copy_runtime(d)
        nested = joinpath(d, "julia")
        all = [joinpath(r, f) for (r, _, fs) in walkdir(d) for f in fs]
        @test !any(islink, all)
        @test isfile(joinpath(d, "libjulia.so.1.12")) || !Platform.islinux()
        if Platform.islinux()
            @test isfile(joinpath(nested, "libjulia-internal.so.1.12"))
            @test isfile(joinpath(nested, "libopenlibm.so"))
            @test isfile(joinpath(nested, "libopenblas64_.so"))
            @test !isfile(joinpath(nested, "libopenblas64_.so.0"))
            @test isfile(joinpath(nested, "libpcre2-8.so"))
        end
    end
end

@testset "baked_artifacts: the hashes inside a binary, across chunk borders" begin
    h1, h2 = "a"^40, "0123456789abcdef0123456789abcdef01234567"
    h3 = "b"^40
    mktempdir() do d
        f = joinpath(d, "exe")
        write(
            f,
            vcat(rand(UInt8, 100), Vector{UInt8}("/home/u/.julia/artifacts/$h1/lib/x.so"),
                zeros(UInt8, 50), Vector{UInt8}("/artifacts/$h2"),
                Vector{UInt8}("/artifacts/short"),
                Vector{UInt8}("C:\\u\\.julia\\artifacts\\$h3\\bin"),    # a Windows exe
                Vector{UInt8}("\\artifacts\\short")),
        )
        @test P.baked_artifacts(f) == sort([h1, h2, h3])
    end
end

@testset "jll preferences: the library of each JLL by its bare name" begin
    libs = [
        (
            "A_jll",
            "11111111-1111-1111-1111-111111111111",
            "libA_path",
            "/d/artifacts/h/lib/libA.so",
        ),
        (
            "A_jll",
            "11111111-1111-1111-1111-111111111111",
            "libB_path",
            "/d/artifacts/h/lib/libB.so",
        )]
    mktempdir() do d
        lp = P.write_jll_preferences(d, libs)
        @test occursin(d, lp) && endswith(lp, "@stdlib")
        prefs = TOML.parsefile(joinpath(d, "LocalPreferences.toml"))
        @test prefs["A_jll"] == Dict("libA_path" => "libA.so", "libB_path" => "libB.so")
        @test TOML.parsefile(joinpath(d, "Project.toml"))["extras"]["A_jll"] ==
              "11111111-1111-1111-1111-111111111111"
        exe = joinpath(d, "exe")
        write(exe, "xx/artifacts/" * "b"^40 * "/lib/libA.so")
        lib = joinpath(d, "libA.so")
        write(lib, "so")
        out = joinpath(d, "out")
        @test P.install_jll_libraries(exe, [("A_jll", "u", "k", lib)], out) == ["b"^40]
        @test isfile(joinpath(P.runtime_layout(out).private, "libA.so"))
        @test isdir(joinpath(out, "share", "julia", "artifacts", "b"^40))
    end
end

@testset "handover: a part starts only when it can end before the deadline" begin
    reset() = (P.HANDED_OVER[] = "")
    reset()
    @test P.time_for("fit", "fit A1"; env = Dict(), now = 0.0)
    env = Dict(P.DEADLINE_ENV => "10000")
    @test P.time_for("fit", "fit A1"; env, now = 10000.0 - P.EXPECTED_SECONDS["fit"])
    @test !P.time_for("julia"; env, now = 9000.0) && P.HANDED_OVER[] == "julia"
    # after a stop no later part starts
    @test !P.time_for("tui"; env = Dict(), now = 0.0)
    reset()
    at = Dict(P.HANDOVER_AT_ENV => "fit A1")
    @test P.time_for("fit", "fit B2"; env = at, now = 0.0)
    @test !P.time_for("fit", "fit A1"; env = at, now = 0.0)
    reset()
    # a project run of the trace stage (the longest section) is checked one by one
    run = P.EXPECTED_SECONDS["trace-run"]
    @test P.time_for("trace-run", "cli run A"; env, now = 10000.0 - run)
    @test !P.time_for("trace-run", "tui run A"; env, now = 10000.0 - run + 1)
    @test P.HANDED_OVER[] == "tui run A"
    reset()
    @test issubset(P.STAGES, keys(P.EXPECTED_SECONDS))
end

@testset "one program holds the Python tools and the scaffold chain" begin
    @test P.pytools_rootfs().name == "almalinux-9"
    script = P.pytools_guest_script(P.py_packages(:linux))
    # oxpy is built in the guest, linked with the runtime of the compiler inside it
    @test occursin("-DPython=ON", script) && occursin("--target core", script)
    @test occursin("-DCMAKE_MODULE_LINKER_FLAGS=-static-libstdc++'", script)
    @test occursin("--no-deps /mnt/host/src/oxDNA-", script)
    @test occursin("'--include-package=oxpy'", script)
    @test occursin(
        "cp -a /opt/venv/lib/python$(P.PY_VERSION)/site-packages/OpenMM.libs",
        script,
    )
    # the licenses of the parts, and none of the build tools
    @test occursin("licenses/oxDNA.txt", script) && occursin("nuitka-*", script)
    @test P.py_packages(:macos; macosx64 = true) ⊇ [P.PY_OPENMM_MACOS_X64]
    @test !("openmm==8.6.1" in P.py_packages(:macos; macosx64 = true))
    @test "openmm==8.6.1" in P.py_packages(:macos; macosx64 = false)
    for tool in ("propka3", "pdb2pqr", "tacoxdna", "oxdna", "ox2cif", "check")
        @test occursin("tool == \"$tool\"", P.PYTOOLS_ENTRY)
    end
    @test occursin("run_complete", P.scaffold_program(:_OXDNA_PY))
    @test occursin("oxpy.Context()", P.scaffold_program(:_OXDNA_PY))
end

@testset "the oxDNA source is patched for oxpy, and a changed source is refused" begin
    mktempdir() do d
        oxpy = mkpath(joinpath(d, "src", "oxpy"))
        write(joinpath(oxpy, "CMakeLists.txt"), "head\n" * P.OXPY_LINK_OLD * "tail\n")
        write(joinpath(oxpy, "__init__.py"), "import sys, os\n" * P.OXPY_INIT_OLD * "\n")
        @test P.patch_oxdna(d; windows = false) == ""
        lists = read(joinpath(oxpy, "CMakeLists.txt"), String)
        @test occursin("tinyexpr", lists) && !occursin(P.OXPY_LINK_OLD, lists)
        @test occursin(
            "hasattr(sys, 'setdlopenflags')",
            read(joinpath(oxpy, "__init__.py"), String),
        )
        @test_throws P.ToolError P.patch_oxdna(d; windows = false)    # already changed
        # Windows: the generator line, the signal manager and the header
        write(joinpath(oxpy, "CMakeLists.txt"), P.OXPY_LINK_OLD)
        write(joinpath(oxpy, "__init__.py"), P.OXPY_INIT_OLD)
        write(joinpath(d, "CMakeLists.txt"), "x\n" * P.PYTOOLS_CMAKE_LINE)
        mkpath(joinpath(d, "src", "Utilities"))
        header = P.patch_oxdna(d; windows = true)
        @test isfile(header) && !occursin('\\', header)
        @test occursin("drand48", read(header, String))
        @test occursin("pinned", read(joinpath(d, "CMakeLists.txt"), String))
    end
end

@testset "a build without the license files of a part is refused" begin
    mktempdir() do dist
        @test_throws P.ToolError P.check_licenses(dist)
        licenses = mkpath(joinpath(dist, "licenses"))
        for f in ("NOTICE.txt", "oxDNA.txt", "tacoxDNA.txt")
            write(joinpath(licenses, f), "x")
        end
        libraries = mkpath(joinpath(licenses, "oxDNA-libraries"))
        for n in 1:5
            write(joinpath(libraries, "$n.txt"), "x")
        end
        err = try
            P.check_licenses(dist)
        catch e
            e
        end
        @test err isa P.ToolError && occursin("propka", err.message) &&
              occursin("scadnano", err.message)
        for p in P.PYTOOLS_LICENSED
            write(joinpath(mkpath(joinpath(licenses, "$p-1.0")), "LICENSE"), "x")
        end
        @test P.check_licenses(dist) === nothing
    end
end

@testset "the mild strip keeps what the full strip removes" begin
    libs, exes = ["a.so"], ["prog"]
    @test P.strip_linux("s", libs, exes; mode = :mild) ==
          [["s", "--strip-unneeded", "a.so"], ["s", "--strip-unneeded", "prog"]]
    @test P.strip_command_lines(:windows, "s", libs, exes; mode = :mild)[1][2] ==
          "--strip-debug"
    @test P.strip_command_lines(:linux, "s", libs, exes)[1][2] == "--strip-all"
    # macOS has one mode
    @test P.strip_command_lines(:macos, "s", libs, exes; mode = :mild) ==
          P.strip_macos("s", libs, exes)
end

@testset "the frozen tools are stripped in the safest mode that passes the check" begin
    mktempdir() do d
        out, work = joinpath(d, "bundle", "baysol"), joinpath(d, "work")
        dist = mkpath(joinpath(work, "pytools", "baysol-pytools.dist"))
        write(joinpath(dist, P.exe("baysol-pytools")), "program")
        calls = Ref(0)
        checker(fails) = function (program)
            calls[] += 1
            calls[] <= fails && throw(P.ToolError("check: broken\nmore text", 1))
            return true
        end
        run(fails) = (calls[] = 0; P.strip_pytools(out, work; os = :linux,
            check = checker(fails)))
        @test run(0) == :all && calls[] == 1
        @test run(1) == :mild && calls[] == 2
        @test run(2) == :none && calls[] == 3
        # a check that fails without any strip is not the strip's fault: the build stops
        @test_throws P.ToolError run(3)
        # every try starts from a fresh copy
        @test read(joinpath(out, "lib", "pytools", P.exe("baysol-pytools")), String) ==
              "program"
    end
end

@testset "the smoke test runs the scaffold chain on the ring sample" begin
    text = P.smoke_oxdna_input("ring.top", "ring.dat", "relaxed.dat")
    @test occursin("sim_type = min", text) && occursin("lastconf_file = relaxed.dat", text)
    @test isfile(joinpath(Dev.Common.root(), "test", "fixtures", "scaffold", "ring.top"))
    @test isfile(joinpath(Dev.Common.root(), "test", "fixtures", "scaffold", "ring.dat"))
end

@testset "the licenses of Julia and of its libraries go into lib/licenses" begin
    mktempdir() do d
        julia = joinpath(d, "LICENSE.md")
        write(julia, "julia terms")
        lib = joinpath(d, "artifacts", "abc", "lib", "libx.so")
        mkpath(dirname(lib))
        write(lib, "")
        mkpath(joinpath(d, "artifacts", "abc", "share", "licenses", "X_jll"))
        write(joinpath(d, "artifacts", "abc", "share", "licenses", "X_jll", "LICENSE"), "x")
        nolicense = joinpath(d, "own", "libjulia.so")
        mkpath(dirname(nolicense))
        write(nolicense, "")
        @test P.runtime_license_folders([lib, nolicense]) ==
              [realpath(joinpath(d, "artifacts", "abc", "share", "licenses"))]
        out = joinpath(d, "out")
        P.install_runtime_licenses(out, [lib, nolicense]; julia_license = julia)
        @test read(joinpath(out, "lib", "licenses", "julia-LICENSE.md"), String) ==
              "julia terms"
        @test isfile(joinpath(out, "lib", "licenses", "libraries", "X_jll", "LICENSE"))
        @test_throws Dev.Common.ToolError P.install_runtime_licenses(
            out, String[]; julia_license = joinpath(d, "none"))
    end
end

@testset "the licenses of the interface and of Julia are both in lib/licenses" begin
    mktempdir() do d
        julia = joinpath(d, "LICENSE.md")
        write(julia, "julia terms")
        tui = joinpath(d, "tui-licenses")
        mkpath(joinpath(tui, "node"))
        write(joinpath(tui, "node", "LICENSE"), "node terms")
        mkpath(joinpath(tui, "npm", "react"))
        write(joinpath(tui, "npm", "react", "LICENSE"), "react terms")
        out = joinpath(d, "out")
        P.install_bundle_licenses(out, tui, String[]; julia_license = julia)
        folder = joinpath(out, "lib", "licenses")
        @test read(joinpath(folder, "julia-LICENSE.md"), String) == "julia terms"
        @test read(joinpath(folder, "node", "LICENSE"), String) == "node terms"
        @test isfile(joinpath(folder, "npm", "react", "LICENSE"))
    end
end

@testset "the license text of OpenMM is pinned and reaches the guest and the check" begin
    @test length(P.OPENMM_LICENSE.sha256) == 64
    @test startswith(P.OPENMM_LICENSE.url, "https://")
    script = P.pytools_guest_script(P.py_packages(:linux))
    @test occursin("/mnt/host/src/openmm-Licenses.txt", script)
    @test occursin("licenses/openmm/Licenses.txt", script)
end

@testset "the licenses of Node and of the npm packages in the bundle" begin
    mktempdir() do d
        modules = joinpath(d, "node_modules")
        for (name, files) in ("react" => ["LICENSE"], "@scope/pkg" => ["COPYING.txt"],
            "bare" => String[])
            dir = mkpath(joinpath(modules, split(name, '/')...))
            write(joinpath(dir, "package.json"), """{"name": "$name", "license": "MIT"}""")
            foreach(f -> write(joinpath(dir, f), "text of $name"), files)
        end
        meta = joinpath(d, "meta.json")
        write(
            meta,
            """{"inputs": {
    "node_modules/react/index.js": {}, "node_modules/react/cjs/a.js": {},
    "node_modules/@scope/pkg/lib/b.js": {}, "node_modules/bare/x.js": {},
    "src/main.tsx": {}}}""",
        )
        @test P.npm_package_folders(meta, modules) ==
              joinpath.(modules, [joinpath("@scope", "pkg"), "bare", "react"])
        node = mkpath(joinpath(d, "node"))
        @test_throws Dev.Common.ToolError P.write_tui_licenses(d, node, meta, modules)
        write(joinpath(node, "LICENSE"), "node terms")
        folder = P.write_tui_licenses(d, node, meta, modules)
        @test read(joinpath(folder, "node", "LICENSE"), String) == "node terms"
        @test read(joinpath(folder, "npm", "react", "LICENSE"), String) == "text of react"
        @test isfile(joinpath(folder, "npm", "@scope", "pkg", "COPYING.txt"))
        @test occursin(
            "license MIT",
            read(joinpath(folder, "npm", "bare", "LICENSE"), String),
        )
    end
end

@testset "a .tar.gz file unpacks on this system (cmake on Windows, tar elsewhere)" begin
    mktempdir() do d
        src = mkpath(joinpath(d, "src", "inner"))
        write(joinpath(src, "file.txt"), "content")
        archive = joinpath(d, "a.tar.gz")
        cmake = something(P.Platform.find_tool("cmake"), "cmake")
        cd(joinpath(d, "src")) do
            run(`$cmake -E tar czf $archive inner`)
        end
        # the system of this machine (`tar` of Git for Windows takes `C:` for a host name)
        out = joinpath(d, "out")
        P.untar(archive, out)
        @test read(joinpath(out, "inner", "file.txt"), String) == "content"
    end
end

@testset "OpenMM plugins on macOS get the rpaths they need and a new signature" begin
    mktempdir() do d
        plugins = mkpath(joinpath(d, "OpenMM.libs", "lib", "plugins"))
        for n in ("libOpenMMCPU.dylib", "libOpenMMOpenCL.dylib", "notes.txt")
            write(joinpath(plugins, n), "x")
        end
        calls = String[]
        runner = cmd -> (push!(calls, join(cmd.exec, " ")); true)
        reader = f -> "cmd LC_RPATH\n path \$ORIGIN (offset 12)\n"
        done = P.openmm_plugin_rpaths(d; os = :macos, runner, reader)
        @test basename.(done) == ["libOpenMMCPU.dylib", "libOpenMMOpenCL.dylib"]
        added = filter(startswith("install_name_tool"), calls)
        @test length(added) == 4
        @test any(occursin("-add_rpath @loader_path/../../.. ", c) for c in added)
        @test count(startswith("codesign --force"), calls) == 2
        # an rpath that exists is not added again
        calls = String[]
        have =
            f -> "path @loader_path (offset 12)\n path @loader_path/../../.. (offset 12)\n"
        P.openmm_plugin_rpaths(d; os = :macos, runner, reader = have)
        @test isempty(filter(startswith("install_name_tool"), calls))
        # other systems do nothing
        calls = String[]
        @test isempty(P.openmm_plugin_rpaths(d; os = :linux, runner, reader))
        @test isempty(calls)
        @test_throws Dev.Common.ToolError P.openmm_plugin_rpaths(
            d; os = :macos, runner = cmd -> false, reader)
    end
end
