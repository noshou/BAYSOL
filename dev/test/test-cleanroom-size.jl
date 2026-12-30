# SPDX-License-Identifier: GPL-3.0-or-later

# Tests of the installed size that the clean-room runs report: the Linux note, the macOS
# step and the Windows batch line with the report of its totals.

using Test
using Dev

const C = Dev.Cleanroom

@testset "the installed size of a clean-room run" begin
    note = C.size_note("DISK 2048\nLOGICAL 5120\n")
    @test note == "; 2.0 MiB on disk, 5.0 MiB logical"
    @test C.size_note("DISK 2048\n") == ""
    steps = C.macos_scenario("/t"; installer = "/b/x.dmg", home = "/h")
    size = only(filter(s -> s.name == "installed size", steps))
    @test occursin("du -skA", size.script) && occursin("du -sk ", size.script)
    @test size.check(0, "DISK 1024\nLOGICAL 4096\n")[1]
    @test !size.check(0, "")[1]
    cmd = C.size_cmd("C:\\i", "C:\\r")
    @test occursin("compact /S:\"C:\\i\\baysol\" > \"C:\\r\\size.txt\"", cmd)
    dir = mktempdir()
    totals = "300 total bytes of data are stored in 100 bytes."
    write(joinpath(dir, "size.txt"), "x\r\n 1.0 to 1 files\r\n$totals\r\n")
    io = IOBuffer()
    C.report_size(io, dir)
    @test occursin("size    $totals", String(take!(io)))
    C.report_size(io, mktempdir())
    @test isempty(take!(io))
end
