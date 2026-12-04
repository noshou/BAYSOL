# SPDX-License-Identifier: LGPL-3.0-or-later

# Tests of `pkg-probe.jl` (`bysl pkg probe`, the macOS compression measurements): canned
# runners and a fake clock, so they run on any system and never call `ditto`/`hdiutil`.

using Test
using Dev

const P = Dev.PkgTool

@testset "the probe's small parsers" begin
    @test P.parse_du("1234\t/x/y\n") == 1234 * 1024
    @test_throws ArgumentError P.parse_du("du: no such file")
    @test P.median_seconds([3, 1, 2]) == 2.0
    @test P.median_seconds([1, 2, 3, 4]) == 2.5
    @test_throws ArgumentError P.median_seconds(Float64[])
    @test P.is_compressed_listing(
        "-rwxr-xr-x  1 u  staff  compressed 5 Jan  1 00:00 baysol",
    )
    @test !P.is_compressed_listing("-rwxr-xr-x  1 u  staff  - 5 Jan  1 00:00 baysol")
    row = P.ProbeRow("a", 1.234, 3 * 2^20, "n")
    @test P.format_probe([row, P.ProbeRow("bb", nothing, nothing, "")]) ==
          ["a      1.23 s       3.0 MiB  n", "bb"]
end

@testset "the probe runs its commands in order and reports what they say" begin
    mktempdir() do d
        bundle = mkpath(joinpath(d, "b"))
        write(joinpath(bundle, P.exe("baysol")), "x")
        work = mkpath(joinpath(d, "w"))
        seen = String[]
        run(cmd) = (push!(seen, string(cmd)); true)
        capture(cmd) =
            startswith(string(cmd), "`du") ? "200\tout\n" :
            "-rwx------ 1 u s compressed 1 Jan 1 baysol"
        t = Ref(0)
        clock() = (t[] += 10^9; t[])
        rows = P.compression_probe(
            bundle, work; images = true, runs = 1, run, capture, clock)
        whats = [r.what for r in rows]
        @test whats[1] == "bundle (logical)" && rows[1].bytes == 1
        @test any(startswith(s, "`ditto --hfsCompression") for s in seen)
        @test any(
            startswith(s, "`ditto ") && !occursin("--hfsCompression", s) for s in seen
        )
        @test any(occursin("-format ULFO", s) for s in seen) &&
              any(occursin("-format ULMO", s) for s in seen)
        @test any(startswith(s, "`codesign --verify --strict") for s in seen)
        @test "apfs: program flagged compressed" in whats
        @test rows[findfirst(==("apfs: program flagged compressed"), whats)].note == "yes"
        disk = rows[findfirst(==("apfs copy (allocated)"), whats)]
        @test disk.bytes == 200 * 1024
        # the images were never really made: both rows say so, and nothing was attached
        @test count(r -> r.note == "hdiutil create failed", rows) == 2
        @test !any(occursin("hdiutil attach", s) for s in seen)
        # no program in the folder is an error
        @test_throws Dev.Common.ToolError P.compression_probe(work, work; run, capture)
    end
    # a failing copy is an error, and a failing start has no time
    mktempdir() do d
        write(joinpath(d, P.exe("baysol")), "x")
        @test_throws Dev.Common.ToolError P.compression_probe(
            d, mkpath(joinpath(d, "w")); run = _ -> false, capture = _ -> "1")
        @test P.probe_start("/no/program"; run = _ -> false) === nothing
    end
end

@testset "the probe tries applesauce and afsctool on copies" begin
    @test string(P.probe_tool_command(:applesauce, "/a/as", "LZFSE", "/o")) ==
          "`/a/as compress -c lzfse /o`"
    @test string(P.probe_tool_command(:afsctool, "/a/af", "ZLIB", "/o")) ==
          "`/a/af -c -T ZLIB /o`"
    @test_throws ArgumentError P.probe_tool_command(:x, "/x", "ZLIB", "/o")
    mktempdir() do d
        bundle = mkpath(joinpath(d, "b"))
        write(joinpath(bundle, P.exe("baysol")), "x")
        write(joinpath(bundle, P.exe("baysol-tui")), "x")
        work = mkpath(joinpath(d, "w"))
        seen = String[]
        run(cmd) = (push!(seen, string(cmd)); !occursin("-c lzvn", string(cmd)))
        capture(cmd) =
            startswith(string(cmd), "`du") ? "7\tout\n" :
            "-rwx------ 1 u s compressed 1 Jan 1 baysol"
        rows = P.compression_probe(bundle, work; runs = 1, run, capture,
            applesauce = "/a/as", afsctool = nothing)
        whats = [r.what for r in rows]
        @test any(startswith(s, "`/a/as compress -c zlib") for s in seen)
        @test any(startswith(s, "`/a/as compress -c lzfse") for s in seen)
        @test "applesauce-zlib: compress" in whats
        @test "applesauce-zlib copy (allocated)" in whats
        # a failing compression leaves no variant, only its row
        @test "applesauce-lzvn: compress" in whats
        @test !("applesauce-lzvn copy (allocated)" in whats)
        # afsctool is absent: one note row, nothing run
        note = rows[findfirst(==("afsctool"), whats)]
        @test startswith(note.note, "skipped")
        @test !any(occursin("afsctool", s) for s in seen)
        # per-program sizes for every variant, only for the programs present
        @test "plain: $(P.exe("baysol")) (allocated)" in whats
        @test "applesauce-lzfse: $(P.exe("baysol-tui")) (allocated)" in whats
        @test !any(occursin("pytools", w) for w in whats)
        @test "applesauce-lzfse: program flagged compressed" in whats
        @test "plain: program flagged compressed" ∉ whats
        @test rows[findfirst(==("plain: $(P.exe("baysol")) (allocated)"), whats)].bytes ==
              7 * 1024
    end
end

@testset "the probe command refuses outside macOS" begin
    if !Sys.isapple()
        @test_throws Dev.Common.ToolError P.probe_command(["/tmp"])
    end
    @test_throws Dev.Common.ToolError P.probe_command(String[])
end
