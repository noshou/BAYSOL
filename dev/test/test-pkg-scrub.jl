# SPDX-License-Identifier: GPL-3.0-or-later

# Tests of the build-path scrub on macOS: a fake `.dylib` (a Mach-O header and paths) in a
# temporary folder. The scrub keeps the length and the header, removes every path string,
# and the report names the file that still holds one. Nothing here runs a build.

using Test
using Dev

const P = Dev.PkgTool

# `note` writes to the terminal of the tool: here nowhere
P.REAL_OUT[] = devnull

@testset "macOS dylib scrub: every path, same length, report names the rest" begin
    home, work, root = "/Users/ann", "/var/folders/bysl-work", "/Volumes/src/BAYSOL"
    needles = P.path_needles([home, work, root])
    head = UInt8[0xcf, 0xfa, 0xed, 0xfe]    # a 64-bit Mach-O header
    pad = zeros(UInt8, 9)
    # the home path twice, the work path, the repository path, and a NUL in the middle of
    # a home path (`/Users` NUL `ann`): that is not a path string, so it stays
    parts = Vector{UInt8}.([
        head,
        zeros(UInt8, 20),
        "/Users/ann/.pyenv/3.12",
        pad,
        "/var/folders/bysl-work/t",
        pad,
        "/Volumes/src/BAYSOL/lib",
        pad,
        "/Users/ann",
        pad,
        "/Users\0ann/x",
    ])
    blob = reduce(vcat, parts)
    split = Vector{UInt8}("/Users\0ann")

    mktempdir() do d
        lib = joinpath(d, "libpython3.12.dylib")
        # the chunk sizes put a path across a chunk border
        for chunk in (7, 16, 50, 10_000)
            write(lib, blob)
            @test P.scrub_file(lib, needles; chunk) == 4
            after = read(lib)
            @test length(after) == length(blob)
            @test after[1:4] == head
            @test P.scan_file(lib, [last(n) for n in needles]) ==
                  zeros(Int, length(needles))
            @test P.find_bytes(Vector{UInt8}("/xxxxx/xxx/.pyenv"), after, 1) !== nothing
            @test P.find_bytes(split, after, 1) !== nothing
        end

        # the frozen tools: the dylib and the executable are scrubbed; a text file beside
        # them keeps its path, and the report names it
        pytools = joinpath(d, "pytools")
        mkpath(pytools)
        tool = joinpath(pytools, "baysol-pytools")
        lib2 = joinpath(pytools, "libpython3.12.dylib")
        write(tool, vcat(head, codeunits("/Users/ann/bin")))
        write(lib2, blob)
        write(joinpath(pytools, "README.txt"), "built in /Users/ann/work\n")
        @test sort(P.macho_files(pytools)) == sort([tool, lib2])
        @test P.scan_paths(pytools, needles).total == 4 + 1 + 1
        @test P.path_scrub_step(P.frozen_tool_binaries(pytools, tool);
            home, work, root)
        @test P.scan_paths(pytools, needles).total == 1
        @test filesize(lib2) == length(blob)
        @test read(lib2)[1:4] == head
        n0 = length(P.REPORT)
        @test P.path_scan_step(pytools; home, work, root)
        report = P.REPORT[(n0+1):end]
        @test any(l -> occursin("build paths: 1 strings", l), report)
        @test any(l -> occursin("1 x README.txt", l), report)
    end
end
