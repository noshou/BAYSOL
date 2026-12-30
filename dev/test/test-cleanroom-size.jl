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

@testset "the user-namespace runs overlap; the output keeps the order of the plan" begin
    names = ["a", "b", "c", "d", "e", "f"]
    now, most = Ref(0), Ref(0)
    function work(name, out)
        most[] = max(most[], now[] += 1)
        println(out, "start ", name)
        sleep(name == "a" ? 0.4 : 0.1)
        println(out, "end ", name)
        now[] -= 1
        return name != "c"
    end
    io = IOBuffer()
    passed = C.userns_results(work, names, io; jobs = 3)
    @test most[] == 3
    @test String(take!(io)) == join("start $n\nend $n\n" for n in names)
    @test passed == Dict(n => n != "c" for n in names)
    # a run that throws: the others end first, then the error comes out
    ran = String[]
    bad = (n, out) -> (n == "a" && error("no network"); push!(ran, n); true)
    @test_throws ErrorException C.userns_results(bad, names, io)
    @test ran == names[2:end]
    @test occursin("FAIL    a: no network", String(take!(io)))
    @test isempty(C.userns_results(bad, String[], io))
end
