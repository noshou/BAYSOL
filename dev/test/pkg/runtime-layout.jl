# SPDX-License-Identifier: GPL-3.0-or-later

# Runtime layout per system, strip commands, reference fits, log reader.

@testset "pkg: the runtime layout per system" begin
    @test P.runtime_layout("/o", :linux) ==
          (; libjulia = joinpath("/o", "julia"), private = joinpath("/o", "julia", "julia"))
    @test P.runtime_layout("/o", :macos) == P.runtime_layout("/o", :linux)
    # Windows: every DLL beside the exe, in bin (no RUNPATH, `juliac --relative-rpath` is
    # refused; Julia looks for the artifact folders in ../part of the folder of libjulia)
    bin = joinpath("/o", "bin")
    @test P.runtime_layout("/o", :windows) == (; libjulia = bin, private = bin)
    @test P.juliac_flags(:windows) == String[]
    @test P.juliac_flags(:linux) == ["--relative-rpath"]
    @test P.juliac_flags(:macos) == ["--relative-rpath"]
    @test P.juliac_flags() == P.juliac_flags(Platform.os())
    # the bare names carry the extension of this system
    @test all(endswith("." * Base.BinaryPlatforms.platform_dlext()), P.BARE_RUNTIME_NAMES)
    @test "libopenblas64_." * Base.BinaryPlatforms.platform_dlext() in P.BARE_RUNTIME_NAMES
end

@testset "pkg: what a Windows runtime folder ships and prunes" begin
    # the DLLs of Julia's `bin` (1.12, Windows): the test libraries, libgit2, libdSFMT and
    # libgmpxx go; libuv-2.dll and every mingw runtime DLL the others import stay
    mktempdir() do dir
        keep = ["libjulia.dll", "libjulia-internal.dll", "libjulia-codegen.dll",
            "libLLVM-18jl.dll", "libopenblas64_.dll", "libopenlibm.dll",
            "libgcc_s_seh-1.dll",
            "libgfortran-5.dll", "libquadmath-0.dll", "libstdc++-6.dll",
            "libwinpthread-1.dll", "libgmp-10.dll", "libmpfr-6.dll", "libpcre2-8-0.dll",
            "libuv-2.dll", "libatomic-1.dll", "libssp-0.dll", "libz.dll"]
        skip = ["libccalltest.dll", "libccalllazyfoo.dll", "libccalllazybar.dll",
            "libllvmcalltest.dll", "libgit2.dll", "libdSFMT.dll", "libgmpxx.dll"]
        for n in vcat(keep, skip, ["julia.exe", "README.txt"])
            write(joinpath(dir, n), "x")
        end
        @test first.(P.runtime_files(dir)) == sort(keep)
        out = mkpath(joinpath(dir, "out"))
        bin = mkpath(P.runtime_layout(out, :windows).libjulia)
        for (name, from) in P.runtime_files(dir)
            cp(from, joinpath(bin, name))
        end
        @test sort(readdir(bin)) == sort(keep)
    end
end

@testset "pkg: Windows and Python details of the stages" begin
    # the Linux tools are built in an old system, numpy without its OpenBLAS
    script = P.pytools_guest_script(P.py_packages(:linux))
    @test occursin("'--no-binary' 'numpy'", script) && occursin("-Dblas=none", script)
    @test occursin("--lto=no", script) && occursin("'nuitka==4.3.5'", script)
    @test occursin("cp /opt/venv/bin/patchelf /mnt/host/pyvenv/bin/patchelf", script)
    @test occursin("20.04", P.PYTOOLS_ROOTFS.file) &&
          occursin("20.04", P.PYTOOLS_ROOTFS.arm64.file)
    # which route runs the older system: no distribution is named
    @test P.guest_backend(userns = true, wslhost = false, wsl = nothing) == :userns
    @test P.guest_backend(userns = true, wslhost = true, wsl = "wsl.exe") == :userns
    @test P.guest_backend(userns = false, wslhost = true, wsl = "wsl.exe") == :wsl
    @test P.guest_backend(userns = false, wslhost = true, wsl = nothing) == :none
    @test P.guest_backend(userns = false, wslhost = false, wsl = "wsl.exe") == :none
    mktempdir() do d
        @test_throws Dev.Common.ToolError P.run_in_rootfs(d, "true";
            outputs = String[], store = d, log = joinpath(d, "log"), backend = :none)
    end
    @test occursin("export PATH=/usr/local/sbin", script)
    # a file that needs a newer glibc than the floor is named
    mktempdir() do d
        write(joinpath(d, "new.so"), b"\x7fELF....")
        write(joinpath(d, "text"), "GLIBC_2.99")
        needs(v) = _ -> "Name: GLIBC_2.17  Name: GLIBC_$v"
        @test P.bundle_glibc_problems(d; run = needs("2.34")) == String[]
        @test P.bundle_glibc_problems(d; run = needs("2.44")) == ["new.so: GLIBC_2.44.0"]
    end
    @test "patchelf" in P.py_packages(:linux)
    @test !("patchelf" in P.py_packages(:windows)) && !("patchelf" in P.py_packages(:macos))
    @test all(p -> p in P.py_packages(:linux), P.py_packages(:windows))
    @test "nuitka==4.3.5" in P.py_packages(:windows)
    # the pytools stage builds oxpy (the oxDNA binding) and
    # OAT with MinGW-w64 and cmake on Windows, cmake on macOS
    @test all(in(P.preflight_programs(:windows)), ("gcc", "g++", "cmake", "mingw32-make"))
    @test "gcc" in P.preflight_programs(:linux) && "gcc" in P.preflight_programs(:macos)
    @test "cmake" in P.preflight_programs(:macos)
    @test !("cmake" in P.preflight_programs(:linux))
    mktempdir() do d
        bin = mkpath(joinpath(d, ".bin"))
        write(joinpath(bin, "esbuild"), "#!/bin/sh")
        @test P.node_tool("esbuild"; modules = d) == joinpath(bin, "esbuild")
        write(joinpath(bin, "esbuild.cmd"), "@echo off")       # npm writes it on Windows
        @test P.node_tool("esbuild"; modules = d) == joinpath(bin, "esbuild.cmd")
        @test P.node_tool("postject"; modules = d) == joinpath(bin, "postject")
    end
    nd = joinpath("x", "node-v26-win-x64")
    @test P.node_program(nd) ==
          (Platform.iswindows() ? joinpath(nd, "node.exe") : joinpath(nd, "bin", "node"))
    @test P.unpack_command("a.tar.xz", "d") == `tar -xf a.tar.xz -C d`
    zipcmd = P.unpack_command("a.zip", "d")
    @test zipcmd === nothing || any(==("-od"), zipcmd.exec)
    # a trailing separator of the work folder is no reason to refuse it
    mktempdir() do d
        work = mkpath(joinpath(d, "baysol-pkg-work"))
        mkpath(joinpath(work, "logs"))
        @test P.looks_like_work(work)
        @test P.looks_like_work(work * "/")
        Platform.iswindows() ? @test(P.looks_like_work(work * "\\")) :
        skipped("a work folder with a trailing backslash",
            "a backslash separates folders on Windows only")
    end
end

@testset "pkg: a refused strip is reported, not fatal" begin
    files = ["/b/a.dll", "/b/bad.dll", "/b/c.dll"]
    lines = P.strip_windows("s", files, String[])
    ran = Vector{String}[]
    runner(l) = (push!(ran, l); !("/b/bad.dll" in l))
    @test P.run_strip(lines, files; runner) == ["/b/bad.dll"]
    @test ran[1] == lines[1]
    @test ran[2:end] == [
        ["s", "--strip-all", "/b/a.dll"], ["s", "--strip-all", "/b/bad.dll"],
        ["s", "--strip-all", "/b/c.dll"],
    ]
    @test P.run_strip(lines, files; runner = _ -> true) == String[]
end

@testset "pkg: libraries and frozen files the app never loads" begin
    for n in ("libgit2.so.1.9", "libuv.so.2", "libdSFMT.so", "libgmpxx.so.4", "sys.so")
        @test occursin(P.RUNTIME_SKIP, n)
    end
    for n in ("libgmp.so.10", "libjulia.so.1.12", "libopenblas64_.so")
        @test !occursin(P.RUNTIME_SKIP, n)
    end
    mktempdir() do dir
        mkpath(joinpath(dir, "numpy", "random"))
        mkpath(joinpath(dir, "numpy", "_core"))
        mkpath(joinpath(dir, "numpy", "fft"))
        write(joinpath(dir, "numpy", "fft", "_pocketfft_umath.pyd"), "fft!")
        write(joinpath(dir, "numpy", "random", "mtrand.so"), "12345")
        write(joinpath(dir, "numpy", "random", "note.txt"), "x")
        write(joinpath(dir, "numpy", "_core", "_multiarray_umath.so"), "y")
        write(joinpath(dir, "numpy", "_core", "_multiarray_tests.so"), "abc")
        write(joinpath(dir, "libscipy_openblas64_-1b7162d6.so"), "z")
        data = joinpath(dir, "openmm", "app", "data")
        mkpath(joinpath(data, "amber14"))
        mkpath(joinpath(data, "amber19"))
        for n in ("charmm36_2024.xml", "charmm36.xml", "charmm_polar_2023.xml",
            "amoeba2018_gk.xml", "iamoeba.xml", "DOPC.pdb", "amber99sb.xml",
            "amber14-all.xml", joinpath("amber14", "GLYCAM_06j-1.xml"),
            joinpath("amber14", "protein.ff14SB.xml"), joinpath("amber19", "lipid21.xml"))
            write(joinpath(data, n), "12345")
        end
        mkpath(joinpath(dir, "OpenMM.libs", "lib"))
        write(joinpath(dir, "OpenMM.libs", "lib", "OpenMM.lib"), "12345")
        write(joinpath(dir, "OpenMM.libs", "lib", "OpenMM.dll"), "keep")
        for n in ("hydrogens.xml", "residues.xml", "tip3p.xml", "tip3p.pdb",
            joinpath("amber14", "DNA.OL15.xml"))
            write(joinpath(data, n), "keep")
        end
        @test P.prune_pytools(dir) == 7 + 12 * 5
        @test !isfile(joinpath(dir, "numpy", "fft", "_pocketfft_umath.pyd"))
        @test !isfile(joinpath(dir, "numpy", "_core", "_multiarray_tests.so"))
        # the tacoxDNA converters import numpy.random: it stays
        @test isfile(joinpath(dir, "numpy", "random", "mtrand.so"))
        @test isfile(joinpath(dir, "numpy", "random", "note.txt"))
        @test isfile(joinpath(dir, "numpy", "_core", "_multiarray_umath.so"))
        @test isfile(joinpath(dir, "libscipy_openblas64_-1b7162d6.so"))
        @test !isfile(joinpath(data, "charmm36_2024.xml"))
        @test !isfile(joinpath(data, "DOPC.pdb"))
        @test !isfile(joinpath(data, "amber14", "GLYCAM_06j-1.xml"))
        @test !isfile(joinpath(dir, "OpenMM.libs", "lib", "OpenMM.lib"))
        @test isfile(joinpath(dir, "OpenMM.libs", "lib", "OpenMM.dll"))
        @test all(
            isfile,
            joinpath.(
                data,
                ["hydrogens.xml", "residues.xml", "tip3p.xml",
                    "tip3p.pdb", joinpath("amber14", "DNA.OL15.xml")],
            ),
        )
    end
end

@testset "pkg: the app is built for the generic CPU" begin
    @test P.CPU_TARGET == "generic"
end

@testset "pkg: strip command lines per platform" begin
    libs = ["/b/a.so", "/b/c.so.1"]
    exes = ["/b/baysol"]
    @test P.strip_linux("strip", libs, exes) == [
        ["strip", "--strip-all", "/b/a.so", "/b/c.so.1"],
        ["strip", "--strip-all", "/b/baysol"],
    ]
    @test P.strip_macos("strip", ["/b/a.dylib"], exes) ==
          [["strip", "-x", "/b/a.dylib"], ["strip", "-S", "-x", "/b/baysol"]]
    @test P.strip_windows("strip", ["/b/a.dll"], exes) ==
          [["strip", "--strip-all", "/b/a.dll"], ["strip", "--strip-all", "/b/baysol"]]
    @test P.strip_command_lines(:windows, "s", libs, exes) ==
          P.strip_windows("s", libs, exes)
    @test P.STRIP_TOOL == "llvm-strip"
    @test_throws P.ToolError P.strip_command_lines(:plan9, "strip", libs, exes)
    @test P.strip_command_lines(:linux, "s", libs, exes) == P.strip_linux("s", libs, exes)
    @test P.strip_command_lines(:macos, "s", libs, exes) == P.strip_macos("s", libs, exes)
    many = ["/b/l$i.so" for i in 1:(2*P.STRIP_CHUNK+1)]
    lines = P.strip_linux("strip", many, String[])
    @test length(lines) == 3
    @test all(l -> length(l) <= P.STRIP_CHUNK + 2, lines)
    @test reduce(vcat, [l[3:end] for l in lines]) == many
    @test P.strip_linux("strip", String[], String[]) == []
end

@testset "pkg: strip targets and the bundle step" begin
    mktempdir() do dir
        elf = UInt8[0x7f, 0x45, 0x4c, 0x46, 1, 2, 3]
        write(joinpath(dir, "libx.so"), elf)
        write(joinpath(dir, "libx.so.1.2"), elf)
        write(joinpath(dir, "libLLVM.so.18.1jl"), elf)    # Julia's LLVM: a non-numeric tail
        write(joinpath(dir, "libscript.so"), "GROUP ( libgcc_s.so.1 )")
        write(joinpath(dir, "readme.txt"), elf)
        write(joinpath(dir, "baysol"), elf)
        write(joinpath(dir, "baysol-tui"), elf)
        try
            symlink("libx.so", joinpath(dir, "liblink.so"))
        catch e
            Platform.iswindows() || rethrow()
            skipped("the symbolic link among the strip targets",
                "creating a link needs a Windows privilege: $(sprint(showerror, e))")
        end
        libs, exes = P.strip_targets(dir, [joinpath(dir, "baysol"), joinpath(dir, "nope")])
        @test basename.(libs) == ["libLLVM.so.18.1jl", "libx.so", "libx.so.1.2"]
        @test basename.(exes) == ["baysol"]
        @test P.tree_bytes(dir) > 0

        empty!(P.REPORT)
        P.REAL_OUT[] = devnull
        before = read(joinpath(dir, "libx.so"))
        # a system without a command: reported, not a failure
        empty!(P.REPORT)
        @test !P.strip_bundle(dir, [joinpath(dir, "baysol")]; os = :plan9, tool = "x")
        @test any(l -> occursin("left unstripped", l) && occursin("plan9", l), P.REPORT)
        @test read(joinpath(dir, "libx.so")) == before
    end
end

@testset "reference fits of the trace projects" begin
    mktempdir() do dir
        @test P.unpack_references(dir) == 0       # no archive: nothing to unpack
        sz = P.find_7z()
        sz === nothing && error("install 7z: run `bysl deps`")
        begin
            stage = mkpath(joinpath(dir, "stage"))
            write(joinpath(stage, "CRYSOL_fit1.tsv"), "0.1\t1.0\t0.1\n")
            archive = joinpath(dir, "reference-fit.7z")
            run(
                pipeline(`$sz a $archive $(joinpath(stage, "CRYSOL_fit1.tsv"))`;
                    stdout = devnull),
            )
            @test P.unpack_references(dir) == 1
            @test isfile(joinpath(dir, "reference-fit", "CRYSOL_fit1.tsv"))
            @test P.unpack_references(dir) == 0   # the folder is there: left alone
        end
    end
    mktempdir() do logs
        old = P.LOG_DIR[]
        P.LOG_DIR[] = logs
        try
            write(joinpath(logs, "run-a.log"), "fine\n")
            @test P.check_no_skipped_reference("run a") === nothing
            write(joinpath(logs, "run-b.log"), "model x: the reference fit was skipped\n")
            @test_throws Dev.Common.ToolError P.check_no_skipped_reference("run b")
        finally
            P.LOG_DIR[] = old
        end
    end
end

@testset "build log reader: stages, peaks and the short view" begin
    text = join(
        [
            "datetime        \t2026-11-24 23:06:42 -0500",
            "version \tv0.5.1 pẽnegda",
            "revision        \tf0f169c4-dirty",
            "julia   \t1.12.7",
            "node    \t26.13.1",
            "python  \t3.12",
            "system  \tlinux-arm64, Fedora Linux Asahi Remix 45",
            "",
            "--- stages ---",
            "pytools skipped (done before)",
            "stage julia ok      2020.3 s   peak RAM 11961 MiB, swap 16019 MiB",
            "  juliac              ok     1500.0 s   peak RAM 11000 MiB, swap 15000 MiB",
            "stage bundle FAIL      13.2 s   peak RAM 1403 MiB, swap 0 MiB",
            "  pytools: 4.0 MiB of unused numpy files left out",
            "total      33.7 min",
            "",
            "--- step: stage julia ---",
            "datetime\tnot a row of the head",
            "",
            "--- machine ---",
            "cpu     \tBlizzard-M2",
            "threads \t8",
            "ram     \t15624 MiB",
            "swap    \t49147 MiB",
        ],
        "\n",
    )
    b = P.parse_build_log(text)
    @test b.rows["version"] == "v0.5.1 pẽnegda"
    @test b.rows["datetime"] == "2026-11-24 23:06:42 -0500"    # not the step's row
    @test b.rows["cpu"] == "Blizzard-M2"
    @test [(s.name, s.top, s.ok) for s in b.stages] ==
          [("stage julia", true, true), ("juliac", false, true),
        ("stage bundle", true, false)]
    @test b.stages[1].seconds == 2020.3
    @test (b.stages[1].ram, b.stages[1].swap) == (11961, 16019)
    @test b.skipped == ["pytools"]
    @test b.total == 33.7
    short = P.format_build_log(b)
    @test any(l -> occursin("total", l) && occursin("33.7 min", l), short)
    @test any(l -> occursin("julia", l) && occursin("11.7 GiB", l), short)
    @test any(l -> occursin("bundle FAIL", l), short)
    @test !any(l -> occursin("juliac", l), short)
    @test any(l -> occursin("juliac", l), P.format_build_log(b; steps = true))
    @test any(l -> occursin("Blizzard-M2", l) && occursin("RAM 15.3 GiB", l), short)
    summary = P.format_build_summary(["a.LOG" => b])
    @test occursin("11.7 GiB", summary[2]) && occursin("15.6 GiB", summary[2])
    @test endswith(summary[2], "FAIL")
    # the reader copes with a log that has no stage table
    @test P.parse_build_log("").total === nothing
    @test P.duration_text(59.6) == "60 s" && P.duration_text(180) == "3.0 min"
    @test P.size_text(nothing) == "-" && P.size_text(512) == "512 MiB"
    mktempdir() do dir
        write(joinpath(dir, "baysol-0.5.1-linux-arm64.LOG"), text)
        write(joinpath(dir, "baysol-0.5.1-windows-x64.LOG"), text)
        write(joinpath(dir, "notes.txt"), "")
        @test length(P.build_log_files(dir, String[])) == 2
        @test basename.(P.build_log_files(dir, ["WINDOWS"])) ==
              ["baysol-0.5.1-windows-x64.LOG"]
        @test isempty(P.build_log_files(joinpath(dir, "none"), String[]))
    end
    # one folder per release: `v<version>-<release name>/`, found whatever its name
    mktempdir() do dir
        for (folder, name) in ("v0.5.1-pẽnegda" => "baysol-0.5.1-linux-arm64.LOG",
            "v0.5.2-yãoonda" => "baysol-0.5.2-windows-x64.LOG")
            mkpath(joinpath(dir, folder))
            write(joinpath(dir, folder, name), text)
        end
        write(joinpath(dir, "FINDINGS.md"), "")
        @test basename.(P.all_build_logs(dir)) ==
              ["baysol-0.5.1-linux-arm64.LOG", "baysol-0.5.2-windows-x64.LOG"]
        @test basename.(P.build_log_files(dir, ["windows"])) ==
              ["baysol-0.5.2-windows-x64.LOG"]
        @test length(P.earlier_peaks(dir)) >= 0
    end
    # the release folder of this checkout: version, a hyphen, the release name
    @test occursin(r"^v\d+\.\d+\.\d+-.+", P.build_log_folder())
end

@testset "macOS: the Mach-O files of a bundle and their signatures" begin
    mktempdir() do dir
        mkpath(joinpath(dir, "lib"))
        macho = [0xcf, 0xfa, 0xed, 0xfe, 0x00]
        for f in ("baysol", joinpath("lib", "b.dylib"), joinpath("lib", "a.so"))
            write(joinpath(dir, f), macho)
        end
        write(joinpath(dir, "note.txt"), "text")
        write(joinpath(dir, "empty.so"), "")
        # the libraries before the executable, nothing else
        files = P.macho_files(dir)
        @test relpath.(files, dir) ==
              [joinpath("lib", "a.so"), joinpath("lib", "b.dylib"), "baysol"]
        ran = Vector{String}[]
        P.sign_macos(files; runner = c -> (push!(ran, collect(c.exec)); true))
        @test length(ran) == 6
        @test ran[1] == ["codesign", "--force", "--sign", "-", files[1]]
        @test ran[2] == ["codesign", "--verify", "--strict", files[1]]
        # a refused signature stops the build
        @test_throws Exception P.sign_macos(files; runner = _ -> false)
    end
end

@testset "macOS: the names the runtime libraries are shipped under" begin
    names(file, bare, id) = P.macos_names(file, bare; id)
    @test names("libz.1.3.1.dylib", nothing, "@rpath/libz.1.dylib") == ["libz.1.dylib"]
    @test names("libopenlibm.4.0.dylib", "libopenlibm.dylib",
        "@rpath/libopenlibm.4.dylib") == ["libopenlibm.4.dylib", "libopenlibm.dylib"]
    v = "$(VERSION.major).$(VERSION.minor)"
    # one name only: two copies would be two runtimes
    @test names("libjulia-internal.$v.7.dylib", nothing,
        "@rpath/libjulia-internal.dylib") == ["libjulia-internal.$v.dylib"]
    @test names("/x/libfoo.dylib", nothing, nothing) == ["libfoo.dylib"]
    ran = Vector{String}[]
    P.relink_macos(["/b/libjulia-codegen.$v.dylib", "/b/baysol"];
        runner = c -> (push!(ran, collect(c.exec)); true))
    @test "@rpath/libjulia-internal.$v.dylib" in ran[2] && !("-id" in ran[2])
    @test "-id" in ran[1] && ran[1][end] == "/b/libjulia-codegen.$v.dylib"
    @test_throws Exception P.relink_macos(["/b/x"]; runner = _ -> false)
end

@testset "trace fits: resume reruns a fit with no marker or no workbook" begin
    mktempdir() do d
        fits, results = mkpath(joinpath(d, "fits")), mkpath(joinpath(d, "results"))
        @test P.fit_pending(fits, results, "A")             # no marker
        write(joinpath(fits, "A.done"), "")
        @test P.fit_pending(fits, results, "A")             # marker, no workbook
        mkpath(joinpath(results, "test", "fitting_tests", "A"))
        write(joinpath(results, "test", "fitting_tests", "A", "res.xlsx"), "")
        @test !P.fit_pending(fits, results, "A")            # both: done
        @test P.fit_pending(fits, results, "B")
        # a fit of another job (a trace part): marker and `.part`, and no workbook
        write(joinpath(fits, "B.done"), "")
        @test P.fit_pending(fits, results, "B")
        write(joinpath(fits, "B.part"), "")
        @test !P.fit_pending(fits, results, "B")
        @test P.fit_pending(fits, results, "C")             # `.part` alone is no marker
        write(joinpath(fits, "C.part"), "")
        @test P.fit_pending(fits, results, "C")
    end
end

@testset "trace parts: the variable, the units and who runs what" begin
    @test P.trace_part(Dict{String,String}()) === nothing
    @test P.trace_part(Dict("BAYSOL_TRACE_PART" => "2/4")) == (2, 4)
    for bad in ("0/4", "5/4", "2", "a/b", "2/0", "1/2/3", " 1/2")
        @test_throws Exception P.trace_part(Dict("BAYSOL_TRACE_PART" => bad))
    end
    # the parts of the same units are the same in every job, and each unit is in one
    units = [("a", 5.0), ("b", 3.0), ("c", 3.0), ("d", 1.0), ("e", 1.0)]
    owner = P.split_units(units, 2)
    @test owner == P.split_units(reverse(units), 2)
    @test sort(collect(keys(owner))) == ["a", "b", "c", "d", "e"]
    load = [sum(s for (n, s) in units if owner[n] == k) for k in 1:2]
    @test abs(load[1] - load[2]) <= 2.0
    @test P.split_units(units, 1) == Dict(n => 1 for (n, _) in units)
    # a unit brings the fit that it needs, and that fit belongs to one part
    dep = [("cli run X", 9.0), ("tui run X", 8.0), ("fit X", 5.0), ("fit Y", 1.0)]
    @test P.unit_need("cli run X") == "fit X" && P.unit_need("fit X") === nothing
    @test P.split_units(dep, 2) ==
          Dict("cli run X" => 1, "tui run X" => 2, "fit X" => 1, "fit Y" => 2)
    @test [P.part_owner((k, 2); units = dep)("fit X") for k in 1:2] == [true, true]
    # the real units: every one is in exactly one part, except the workload fits
    real = P.trace_units(; sys = (:linux, false))
    names = first.(real)
    @test length(unique(names)) == length(names)
    @test "cli run SASDVA2" in names && "tui run SASDVA2" in names
    @test "scaffold run" in names && "scaffold formats" in names
    @test "output variants" in names
    @test any(startswith("tui test "), names) && any(startswith("fit "), names)
    parts = [P.part_owner((k, P.TRACE_PARTS); units = real) for k in 1:P.TRACE_PARTS]
    for sys in P.UNIT_SYSTEMS
        units_of = P.trace_units(; sys)
        owners =
            [P.part_owner((k, P.TRACE_PARTS); units = units_of) for k in 1:P.TRACE_PARTS]
        for n in names
            fit = chopprefix(n, "fit ")
            in_parts = count(f -> f(n), owners)
            @test fit in P.WORKLOAD ? in_parts >= 1 : in_parts == 1
            # the fit whose project a unit copies runs in the part of the unit
            f = P.unit_need(n)
            @test f === nothing || all(o -> !o(n) || o(f), owners)
        end
        # every workload project comes from exactly one part, and that part has its fit
        ks = 1:P.TRACE_PARTS
        given = [P.part_projects((k, P.TRACE_PARTS); units = units_of) for k in ks]
        @test sort(reduce(vcat, given)) == sort(P.WORKLOAD)
        @test all(owners[k]("fit $id") for k in 1:P.TRACE_PARTS for id in given[k])
    end
    @test P.part_projects(nothing) == P.WORKLOAD
    # every name of the seconds table is a unit
    @test all(n -> n in names, keys(P.UNIT_SECONDS))
    # the two slow project runs are in two parts, so neither waits for the other
    @test findfirst(f -> f("cli run SASDVA2"), parts) !=
          findfirst(f -> f("tui run SASDVA2"), parts)
    @test_throws ArgumentError parts[1]("not a unit")
    @test P.part_owner(nothing)("anything")
end

@testset "trace fits: a failed fit fails the stage unless its c1 saturated" begin
    @test P.trace_failures(String[]) == (String[], String[])
    # no fit is tolerated on any system: the compile coverage is never given up
    @test P.trace_failures(["SASDX52", "SASDAP8", "SASDP74", "SASDJ66"]) ==
          (["SASDX52", "SASDAP8", "SASDP74", "SASDJ66"], String[])
    @test !isdefined(P, :TRACE_MAY_FAIL) && !isdefined(P, :trace_tolerated)
    # a fit that ended with a saturated c1 is a warning on every system, not a workload fit
    @test P.trace_failures(["SASDJ66"]; saturated = ["SASDJ66"]) ==
          (String[], ["SASDJ66"])
    @test P.trace_failures(["SASDMJ9"]; saturated = ["SASDMJ9"]) ==
          (["SASDMJ9"], String[])
    mktempdir() do d
        log = joinpath(d, "fit.log")
        @test P.c1_saturated(log) === nothing
        write(
            log,
            "ERROR: C1SaturatedError: the excluded-volume correction c1 is " *
            "saturated at the upper sampling bound (c1 = 1.212, range 0.8 to 1.3)",
        )
        @test P.c1_saturated(log) == "1.212"
        write(log, "NotConvergedError: the run did not converge")
        @test P.c1_saturated(log) === nothing
    end
end

@testset "logical cores, macOS deployment target, MiB rows" begin
    @test P.logical_cores(; os = :macos, sysctl = () -> "8\n") == 8
    @test P.logical_cores(; os = :macos, sysctl = () -> "x") == Sys.CPU_THREADS
    @test P.logical_cores(; os = :macos, sysctl = () -> error("no")) == Sys.CPU_THREADS
    @test P.logical_cores(; os = :linux, sysctl = () -> "8") == Sys.CPU_THREADS
    withenv("MACOSX_DEPLOYMENT_TARGET" => nothing) do
        @test P.macos_deployment_target(:macos) == "14.0"
        @test P.macos_deployment_target(:linux) === nothing
    end
    withenv("MACOSX_DEPLOYMENT_TARGET" => "15.2") do
        @test P.macos_deployment_target(:macos) == "15.2"
    end
    macos = Platform.ismacos()
    @test haskey(P.cold_env("/w"), "MACOSX_DEPLOYMENT_TARGET") == macos
end

@testset "pkg: a second copy of a library becomes a link" begin
    # Windows may refuse symbolic links, and the build only links on macOS
    Sys.iswindows() || mktempdir() do dir
        write(joinpath(dir, "libz.1.dylib"), "same")
        write(joinpath(dir, "libz.dylib"), "same")
        write(joinpath(dir, "libother.dylib"), "diff")
        @test P.link_copies!(dir) == 4
        @test readlink(joinpath(dir, "libz.dylib")) == "libz.1.dylib"
        @test read(joinpath(dir, "libz.dylib"), String) == "same"
        @test !islink(joinpath(dir, "libz.1.dylib"))
        @test !islink(joinpath(dir, "libother.dylib"))
        @test P.link_copies!(dir) == 0
        @test P.link_copies!(joinpath(dir, "nothing")) == 0
    end
end
