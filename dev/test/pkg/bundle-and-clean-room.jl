# SPDX-License-Identifier: GPL-3.0-or-later

# Smoke fits, bundle icons, squashfuse, minimum versions, clean room.

@testset "the smoke fits build their buffers from the recipes and custom rows" begin
    recipes = JSON3.read(
        read(joinpath(Dev.Common.root(), "test", "fixtures", "buffer",
            "recipes.json"), String),
    )
    kinds(f) = [r["kind"] for r in JSON3.read(read(f, String))["solutes"]]
    mktempdir() do d
        write(joinpath(d, "buffer.json"),
            JSON3.write(Dict("solutes" => [], "pH" => 7.0, "sigmaPh" => 0.1)))
        P.smoke_buffer(d, ("custom",), recipes)
        @test kinds(joinpath(d, "buffer.json")) ==
              ["custom-nonbio", "custom-nonbio", "custom-polymer", "custom-polymer"]
        P.smoke_buffer(d, ("recipe", "SEC buffer"), recipes)
        @test kinds(joinpath(d, "buffer.json")) == ["nonbiological", "polymer", "polymer"]
        @test JSON3.read(read(joinpath(d, "buffer.json"), String))["pH"] == 7.0
        @test_throws Dev.Common.ToolError P.smoke_buffer(d, ("recipe", "nope"), recipes)
    end
    @test all(c -> c.id in P.WORKLOAD, P.SMOKE_CASES)
    @test allunique(c.name for c in P.SMOKE_CASES)
    @test occursin(P.SMOKE_CRASH, "MethodError: no method") &&
          !occursin(P.SMOKE_CRASH, "R-hat 1.02 above the gate")
end

@testset "the macOS launcher finds its window by a unique title" begin
    text = P.MACOS_LAUNCHER
    @test startswith(text, "#!/bin/zsh")
    @test occursin("name of w contains", text) && !occursin("tty of tab", text)
    @test occursin("baysol-launch-", text)
    # the window is closed by its id, only when it has one tab and the program ended well
    @test occursin("close w saving no", text) && occursin("(count of tabs of w) is 1", text)
    Platform.ismacos() ? @test(P.launcher()[2] == text) :
    skipped("the launcher of this system is the macOS one", "macOS only")
    # The window closes for the statuses that need nothing read: 0 (clean end), 130 (^c)
    # and 22 (uninstalled). 23 (a cancelled `setup --installer`) keeps it open: the
    # installer prints there that the image and its file stay. 1 and the rest stay too.
    cond = match(r"if \[\[ \$window == <-> && \( (.*?) \) \]\]; then", text)
    @test cond !== nothing
    codes = [parse(Int, m[1]) for m in eachmatch(r"\$code == (\d+)", cond[1])]
    @test Set(codes) == Set([0, 130, 22])
    @test !(23 in codes) && !(1 in codes)
end

@testset "bundle icons: its own system's icon only, at the bundle root" begin
    function bundle(; ico = nothing, icns = nothing, sizes = String[], icons = false,
        deep = true)
        d = mktempdir()
        ico === nothing || write(joinpath(d, "baysol.ico"), ico)
        icns === nothing || write(joinpath(d, "baysol.icns"), icns)
        icons && mkpath(joinpath(d, "icons"))
        for sz in sizes
            mkpath(joinpath(d, "icons", "hicolor", sz))
            write(joinpath(d, "icons", "hicolor", sz, "baysol.png"), "png")
        end
        if deep   # third-party files inside the runtime folders are never looked at
            for rel in ("julia/share/julia/icon.png", "julia/share/julia/favicon.ico",
                "lib/pytools/site-packages/x/app.icns", "lib/pytools/icons/hicolor/a.png")
                mkpath(joinpath(d, dirname(rel)))
                write(joinpath(d, rel), "x")
            end
        end
        return d
    end
    probs = P.bundle_icon_problems
    @test P.icon_file(:windows) == "baysol.ico" && P.icon_file(:macos) == "baysol.icns"
    @test P.icon_file(:linux) == "icons" && P.icon_file() == P.icon_file(Platform.os())
    # ok cases (the third-party icon files deep inside are ignored)
    @test isempty(probs(bundle(; ico = "i"), :windows))
    @test isempty(probs(bundle(; icns = "i"), :macos))
    @test isempty(probs(bundle(; sizes = ["16x16", "512x512@2"]), :linux))
    @test P.check_bundle_icons(bundle(; ico = "i"), :windows)
    # its own icon missing or empty
    for (b, os) in ((bundle(), :windows), (bundle(), :macos), (bundle(), :linux),
        (bundle(; icons = true), :linux))
        p = probs(b, os)
        @test length(p) == 1 && occursin("has no icon", p[1])
    end
    @test occursin("is empty", only(probs(bundle(; ico = ""), :windows)))
    @test occursin("is empty", only(probs(bundle(; icns = ""), :macos)))
    b = bundle(; sizes = ["16x16", "32x32"])
    write(joinpath(b, "icons", "hicolor", "32x32", "baysol.png"), "")
    p = probs(b, :linux)
    @test length(p) == 1 && occursin("is empty", p[1]) && occursin("32x32", p[1])
    # a foreign icon entry at the root is an error, each one
    @test occursin("baysol.icns", only(probs(bundle(; ico = "i", icns = "x"), :windows)))
    p = probs(bundle(; ico = "i", icons = true), :windows)
    @test length(p) == 1 && occursin("icons", p[1])
    @test occursin("baysol.ico", only(probs(bundle(; icns = "i", ico = "x"), :macos)))
    @test occursin("icons", only(probs(bundle(; icns = "i", icons = true), :macos)))
    @test occursin("baysol.ico",
        only(probs(bundle(; sizes = ["16x16"], ico = "x"), :linux)))
    @test occursin("baysol.icns",
        only(probs(bundle(; sizes = ["16x16"], icns = "x"), :linux)))
    @test length(probs(bundle(; ico = "i", icns = "x", icons = true), :windows)) == 2
    @test_throws Dev.Common.ToolError P.check_bundle_icons(bundle(; icns = "x"), :windows)
    err = try
        P.check_bundle_icons(bundle(; ico = "i", icns = "x"), :windows)
    catch e
        sprint(showerror, e)
    end
    @test occursin("baysol.icns", err) && occursin("windows", err)
    @test probs(bundle(), :other) == ["no icon rule for the system other"]
    # the build of this system packs a bundle that passes
    mktempdir() do dir
        P.pack_icon(joinpath(dir, P.icon_file()), joinpath(Dev.Common.root(), "icons"))
        @test isempty(probs(dir, Platform.os() === :other ? :linux : Platform.os()))
    end
end

@testset "the archive name of each system, one archive each" begin
    @test P.archive_name("0.5.2", "linux", "x64") == "baysol-0.5.2-linux-x64.run"
    @test P.archive_name("0.5.2", "linux", "arm64") == "baysol-0.5.2-linux-arm64.run"
    @test P.archive_name("0.5.2", "windows", "x64") == "baysol-0.5.2-windows-x64.exe"
    @test P.archive_name("0.5.2", "macos", "arm64") == "baysol-0.5.2-macos-arm64.dmg"
    @test startswith(P.this_archive(), "baysol-$(P.semver())-$(P.archive_os())-")

    # the header: a plain tar archive (the image is compressed already), a fixed point of
    # @SKIP@
    h = P.linux_run_header()
    @test occursin("tar -xzf - -C", h) && occursin("sh, tail, tar, gzip and FUSE", h)
    @test !occursin("xz-utils", h) && !occursin(r" xz", h)
    m = match(r"skip=(\d+)", h)
    @test m !== nothing && parse(Int, m[1]) == ncodeunits(h)
    @test !occursin("@", replace(h, r"\$@|\"\$@\"|\$\{@" => ""))

    # the header checks the FUSE device, then tar, tail and fuse3, before it unpacks
    # anything
    @test P.RUN_TOOLS == ["tar", "tail", "gzip", "fuse3", "libatomic"]
    @test occursin("fusermount3", h) && occursin("Install them now with that", h)
    @test occursin("[ ! -e '/dev/fuse' ]", h)
    @test findfirst("'/dev/fuse'", h)[1] < findfirst("have_tool() {", h)[1]
    sh = need_tool("sh")
    mktempdir() do d
        # a file stands for the FUSE device (the test machine may have none)
        dev = joinpath(d, "fuse-device")
        write(dev, "")
        run_file = joinpath(d, "x.run")
        write(run_file, P.linux_run_header(; device = dev, loader = RUN_LOADER))
        @test success(`$sh -n $(Platform.posix_path(run_file))`)
        out = joinpath(d, "out")
        # runs the script `f` with the arguments and the PATH `path`: (status, out, err)
        function run_sh(f, args, path)
            so, se = joinpath(d, "stdout.txt"), joinpath(d, "stderr.txt")
            cmd = addenv(`$sh $(Platform.posix_path(f)) $args`, "PATH" => path,
                "BAYSOL_IN_TERMINAL" => "1")
            code = run(pipeline(ignorestatus(cmd); stdin = devnull, stdout = so,
                stderr = se)).exitcode
            return code, read(so, String), read(se, String)
        end
        # nothing on the PATH: the header names tar, tail and fuse3 with the reason, and
        # stops (stdin is not a terminal: it asks nothing and unpacks nothing)
        empty = mkpath(joinpath(d, "empty"))
        code, so, se = run_sh(run_file, [Platform.posix_path(out)], empty)
        @test code == 1 && occursin("missing: tar tail gzip fuse3 libatomic", se) &&
              occursin("FUSE (fusermount3, libfuse3)", se) && occursin("still missing:", se)
        @test !occursin("Install them now", se) && !occursin("unpacked", so)
        @test !isdir(out) && isfile(run_file)
        # no FUSE device: stops first, with the reason, though every tool is there
        bin = joinpath(d, "fakebin")
        shims = Shims(joinpath(d, "shims"); log = joinpath(d, "shim.log"))
        for name in ("tar", "tail", "gzip", "fusermount3")
            fake!(shims, bin, name, [rule(["log"])])
        end
        fake!(
            shims,
            bin,
            "ldconfig",
            [rule([
                "print",
                "libfuse3.so.4 (libc6,x86-64) => /usr/lib64/libfuse3.so.4
libatomic.so.1 (libc6,x86-64) => /usr/lib64/libatomic.so.1
",
            ])],
        )
        nodev_file = joinpath(d, "nodev.run")
        write(
            nodev_file,
            P.linux_run_header(; device = joinpath(d, "no-such-fuse"), loader = RUN_LOADER),
        )
        code, so, se = run_sh(nodev_file, [Platform.posix_path(out)], tools_path(bin))
        @test code == 1 && occursin("cannot be written", se) && !occursin("missing:", se)
        @test !isdir(out) && isempty(shim_log(shims))
        # all present: it unpacks (the fakes stand for tar and tail) and keeps the file
        code, so, se = run_sh(run_file, ["--keep", "--no-setup",
            Platform.posix_path(out)], tools_path(bin))
        @test code == 0 && occursin("unpacked into", so) && occursin("kept", so)
        @test isdir(out) && isfile(run_file)
        logged = shim_log(shims)
        @test any(startswith("tail "), logged) && any(startswith("tar "), logged)
        # the install hint per package manager: the generated text, run without a terminal
        for (id, program, head) in (("apt", "apt-get", "apt-get install -y"),
            ("dnf", "dnf", "dnf install -y"),
            ("pacman", "pacman", "pacman -S --needed --noconfirm"),
            ("zypper", "zypper", "zypper --non-interactive install"),
            ("apk", "apk", "apk add"))
            only_manager = mkpath(joinpath(d, "only-$id"))
            write(joinpath(only_manager, program), "#!/bin/sh\n")
            chmod(joinpath(only_manager, program), 0o755)
            text = Platform.sh_missing_tools(P.RUN_TOOLS; offer = true)
            script = joinpath(d, "hint-$id")
            write(script, "#!/bin/sh\n" * text)
            @test success(`$sh -n $(Platform.posix_path(script))`)
            code, so, se = run_sh(script, String[], only_manager)
            @test code == 1 && occursin("$head tar coreutils gzip fuse3", se)
            @test !occursin("Install them now", se)
        end
    end

    # the Windows installer always compresses the installed files (compact.exe), after the
    # files are installed and before the setup
    comp = P.nsis_script("C:/b/baysol", "C:/o/x.exe"; version = "0.5.2")
    @test occursin("compact.exe", comp) && occursin("/EXE:LZX", comp)
    @test !occursin("@COMPRESS@", comp)
    @test findfirst("File /r", comp)[1] < findfirst("/EXE:LZX", comp)[1] <
          findfirst("setup --installer", comp)[1]
    @test !occursin("@BS@", comp)
    # a compact.exe that cannot run or fails: the folder this run made is removed, status 3,
    # and nothing goes on to the wizard
    tail = comp[findfirst("/EXE:LZX", comp)[1]:end]
    @test occursin("\$R0 != \"0\"", tail) && occursin("\$Made = 1", tail)
    @test occursin("RMDir /r \"\$INSTDIR\\baysol\"", tail)
    @test occursin("SetErrorLevel 3", tail)
    @test findfirst("SetErrorLevel 3", tail)[1] < findfirst("setup --installer", tail)[1]

    # the squashfs payload: the launcher, the image, squashfuse (the tools are stand-ins)
    mktempdir() do d
        bundle = mkpath(joinpath(d, "bundle"))
        mkpath(joinpath(bundle, "baysol"))
        write(joinpath(bundle, "baysol", "baysol"), "x")
        fuse = joinpath(d, "squashfuse")
        write(fuse, "#!/bin/sh\n")
        chmod(fuse, 0o755)
        seen = String[]
        run(cmd) = (push!(seen, string(cmd)); write(cmd.exec[3], "img"); true)
        tools = (; mksquashfs = "/x/mksquashfs", squashfuse = fuse)
        stage = P.stage_squash_payload(
            bundle, joinpath(d, "stage"); run, tools, needed = _ -> String[],
        )
        @test isfile(joinpath(stage, "baysol", "baysol.sqsh"))
        @test isfile(joinpath(stage, "baysol", "squashfuse"))
        @test read(joinpath(stage, "baysol", "baysol"), String) == P.LINUX_SQUASH_LAUNCHER
        if Platform.iswindows()
            skipped("the launcher of the squashfs payload is executable",
                "Windows files have no execute mode bit")
        else
            @test (filemode(joinpath(stage, "baysol", "baysol")) & 0o111) != 0
        end
        @test occursin("-comp zstd", seen[1]) && occursin("-all-root", seen[1])
        @test_throws Dev.Common.ToolError P.stage_squash_payload(
            bundle, joinpath(d, "s2"); run,
            tools = (; mksquashfs = nothing, squashfuse = fuse),
        )
        @test_throws Dev.Common.ToolError P.stage_squash_payload(
            bundle, joinpath(d, "s3"); run,
            tools = (; mksquashfs = "/x", squashfuse = nothing),
        )
        # a squashfuse that needs a library outside the allowed set is refused, with the
        # libraries named and the hint; the developer's variable lets it through
        dyn = (; mksquashfs = "/x/mksquashfs", squashfuse = fuse)
        lib = _ -> ["liblzo2.so.2"]
        err = try
            P.stage_squash_payload(bundle, joinpath(d, "dyn"); run, tools = dyn,
                needed = lib, env = Dict{String,String}())
            nothing
        catch e
            e
        end
        @test err isa Dev.Common.ToolError
        @test occursin("liblzo2.so.2", err.message)
        @test occursin("BAYSOL_SQUASHFUSE", err.message)
        ok = P.stage_squash_payload(bundle, joinpath(d, "dyn-ok"); run, tools = dyn,
            needed = lib, env = Dict("BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE" => "1"))
        @test isfile(joinpath(ok, "baysol", "squashfuse"))
        # a second squashfuse (libfuse3.so.4) is shipped beside the first, checked the same
        fuse4 = joinpath(d, "squashfuse4")
        write(fuse4, "#!/bin/sh\n")
        two = (; mksquashfs = "/x/mksquashfs", squashfuse = fuse, squashfuse4 = fuse4)
        s2 = P.stage_squash_payload(bundle, joinpath(d, "two"); run, tools = two,
            needed = _ -> String[], env = Dict{String,String}())
        @test isfile(joinpath(s2, "baysol", "squashfuse-fuse4"))
        @test isfile(joinpath(s2, "baysol", "squashfuse"))
        # none given: none shipped
        @test !isfile(joinpath(ok, "baysol", "squashfuse-fuse4"))
        err4 = try
            P.stage_squash_payload(bundle, joinpath(d, "two-bad"); run, tools = two,
                needed = p -> p == fuse4 ? ["liblzo2.so.2"] : String[],
                env = Dict{String,String}())
            nothing
        catch e
            e
        end
        @test err4 isa Dev.Common.ToolError && occursin("liblzo2.so.2", err4.message)
        # the payload holds the notices and the sources
        for name in ("squashfuse.txt", "zstd.txt", "NOTICE.txt", "SOURCES.txt")
            @test isfile(joinpath(ok, "baysol", "licenses", name))
        end
        sources = read(joinpath(ok, "baysol", "licenses", "SOURCES.txt"), String)
        @test occursin("9ec44b8ee6309e09bdcdeba422edc745e876db1", sources)
        @test occursin("libfuse3.so.3", sources) && occursin("configure", sources)
    end
    mktempdir() do d
        empty = joinpath(d, "empty")
        find(env; which = _ -> nothing, built = empty) =
            P.find_squash_tools(; which, env, built)
        nothing3 = (; mksquashfs = nothing, squashfuse = nothing, squashfuse4 = nothing)
        @test find(Dict("BAYSOL_SQUASHFUSE" => "")) == nothing3
        f4 = joinpath(d, "fuse4")
        write(f4, "x")
        @test find(Dict("BAYSOL_SQUASHFUSE_FUSE4" => f4)).squashfuse4 == f4
        @test find(Dict("BAYSOL_SQUASHFUSE_FUSE4" => joinpath(d, "no"))).squashfuse4 ===
              nothing
        # the system's own squashfuse only when a developer allows a dynamic one
        system = n -> "/usr/bin/$n"
        @test find(Dict{String,String}(); which = system).squashfuse === nothing
        @test find(Dict("BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE" => "1");
            which = system).squashfuse == "/usr/bin/squashfuse"
        # what an earlier build made is used, and not built again
        for name in P.SQUASH_BUILDS
            write(joinpath(d, name), "x")
        end
        made = find(Dict{String,String}(); built = d)
        @test made.squashfuse == joinpath(d, "squashfuse")
        @test made.squashfuse4 == joinpath(d, "squashfuse-fuse4")
        @test P.ensure_squashfuse(joinpath(d, "w"); env = Dict(), folder = d)
        @test !ispath(joinpath(d, "w"))
    end
    script = P.squashfuse_guest_script()
    @test occursin("gcc -dumpmachine", script) && !occursin("x86_64", script)
    @test occursin("build squashfuse-fuse4", script)
    @test occursin("cp -a ", script) && !occursin("cp -r ", script)    # keep file times
    none = () -> (; mksquashfs = "/m", squashfuse = nothing)
    fine = _ -> String[]
    env = Dict{String,String}()
    rows = P.squash_checks(:linux; find = none, needed = fine, env)
    @test all(first, rows) && rows[2][3] == "built by this run"
    named = Dict("BAYSOL_SQUASHFUSE" => "/no/such/file")
    @test [
        r[1] for r in P.squash_checks(:linux; find = none, needed = fine,
            env = named)
    ] == [true, false, true]
    both = () -> (; mksquashfs = "/m", squashfuse = "/s", squashfuse4 = "/s4")
    @test all(r[1] for r in P.squash_checks(:linux; find = both, needed = fine, env))
    # a squashfuse that needs too much fails in the preflight, unless a developer allows it
    lzo = _ -> ["liblzo2.so.2"]
    rows = P.squash_checks(:linux; find = both, needed = lzo, env)
    @test [r[1] for r in rows] == [true, false, false]
    @test occursin("liblzo2.so.2", rows[2][3])
    allow = Dict("BAYSOL_ALLOW_DYNAMIC_SQUASHFUSE" => "1")
    @test all(r[1] for r in P.squash_checks(:linux; find = both, needed = lzo, env = allow))
    # the build recipe in SOURCES.txt names the processor's own rootfs and library folder
    for (arch, deb, triplet) in ((:x86_64, "amd64", "x86_64-linux-gnu"),
        (:aarch64, "arm64", "aarch64-linux-gnu"))
        text = Dict(P.squash_licenses(arch))["SOURCES.txt"]
        @test occursin("20.04.5 $deb base rootfs", text)
        @test occursin("/usr/lib/$triplet/libzstd.a", text)
        @test !occursin("@", text)
    end
    mktempdir() do d
        one, two = joinpath(d, "squashfuse"), joinpath(d, "squashfuse-fuse4")
        write(one, "x")
        @test P.squash_mounter(d; loads = _ -> false) == one    # nothing else is there
        write(two, "x")
        @test P.squash_mounter(d; loads = _ -> true) == one
        @test P.squash_mounter(d; loads = _ -> false) == two
    end
    @test isempty(P.squash_checks(:macos)) && isempty(P.squash_checks(:windows))
end

@testset "the dynamic libraries of a squashfuse (readelf output, fake runner)" begin
    fake(dyn, ver) = cmd -> occursin("--version-info", string(cmd)) ? ver : dyn
    static = fake("There is no dynamic section in this file.\n", "")
    @test P.dynamic_libraries_problems("x"; run = static) == String[]
    needed = """
    Dynamic section at offset 0x2d00 contains 3 entries:
     0x0000000000000001 (NEEDED)             Shared library: [libfuse3.so.3]
     0x0000000000000001 (NEEDED)             Shared library: [libpthread.so.0]
     0x0000000000000001 (NEEDED)             Shared library: [libc.so.6]
    """
    ver =
        "  0x0010:   Name: GLIBC_2.14  Flags: none  Version: 3\n" *
        "  0x0020:   Name: GLIBC_2.2.5  Flags: none  Version: 2\n"
    @test P.dynamic_libraries_problems("x"; run = fake(needed, ver)) == String[]
    bad =
        needed * "     0x0000000000000001 (NEEDED)   Shared library: [liblzo2.so.2]\n" *
        "     0x0000000000000001 (NEEDED)   Shared library: [libzstd.so.1]\n"
    lzo = P.dynamic_libraries_problems("x"; run = fake(bad, ver))
    @test lzo == ["liblzo2.so.2", "libzstd.so.1"]
    high = ver * "  0x0030:   Name: GLIBC_2.38  Flags: none  Version: 4\n"
    probs = P.dynamic_libraries_problems("x"; run = fake(needed, high))
    @test length(probs) == 1 && occursin("GLIBC_2.38", probs[1])
    @test P.dynamic_libraries_problems("x"; run = fake("", "")) ==
          ["not an ELF file that readelf can read"]
    @test P.squash_library_allowed("libfuse3.so.3") && P.squash_library_allowed("libm.so.6")
    @test P.squash_library_allowed("ld-linux-x86-64.so.2")
    @test !P.squash_library_allowed("liblzo2.so.2")
    @test !P.squash_library_allowed("libz.so.1")
end

@testset "the .run header stops on musl before anything is unpacked" begin
    header = P.linux_run_header()
    @test occursin("musl", header) && !occursin("@LIBC_CHECK@", header)
    mktempdir() do d
        file = joinpath(d, "header.sh")
        write(file, header)
        @test success(`$(need_tool("sh")) -n $file`)
    end
end

@testset "the minimum-version table and the floors that read it" begin
    sys, build = Platform.MIN_VERSIONS.system, Platform.MIN_VERSIONS.build
    @test keys(Platform.MIN_VERSIONS) == (:system, :build)
    @test sys.glibc isa VersionNumber && sys.fuse isa Integer && sys.fuse >= 3
    @test build.glibc isa VersionNumber && build.glibc <= sys.glibc
    # the build image (the Python tools and the squashfuse recipe) is no newer than the
    # minimum a user's system must provide
    @test P.PYTOOLS_ROOTFS.glibc == build.glibc && P.PYTOOLS_ROOTFS.glibc <= sys.glibc
    @test P.SQUASH_GLIBC_FLOOR <= sys.glibc && P.SQUASH_GLIBC_FLOOR == build.glibc
    @test P.BUNDLE_GLIBC_FLOOR == sys.glibc
end

@testset "the .run header refuses an older glibc before it unpacks anything" begin
    Sys.iswindows() && return
    header = P.linux_run_header()
    @test occursin("needs glibc 2.34 or newer", header) && !occursin("@MAJOR@", header)
    check = P.glibc_check(v"2.34")
    @test occursin("-lt 2 ]", check) && occursin("-lt 34 ]", check)
    sh = need_tool("sh")
    mktempdir() do d
        dev = joinpath(d, "fuse-device")
        write(dev, "")
        run_file = joinpath(d, "x.run")
        write(run_file, P.linux_run_header(; device = dev, loader = RUN_LOADER))
        # one run of the header with a fake getconf and a fake ldd (both print the given
        # text, empty by default, so the real ones on this machine never answer); the other
        # programs the run uses after the check are logging fakes
        function glibc_run(label; getconf = "", ldd = "")
            root = mkpath(joinpath(d, label))
            shims = Shims(joinpath(root, "shims"); log = joinpath(root, "shim.log"))
            bin = joinpath(root, "fakebin")
            fake!(shims, bin, "getconf", [rule(["print", getconf * "\n"])])
            fake!(shims, bin, "ldd", [rule(["print", ldd * "\n"])])
            for name in ("tar", "tail", "gzip", "fusermount3")
                fake!(shims, bin, name, [rule(["log"])])
            end
            fake!(
                shims,
                bin,
                "ldconfig",
                [
                    rule(["print",
                        "libfuse3.so.4 (libc6,x86-64) => /usr/lib64/libfuse3.so.4\n" *
                        "libatomic.so.1 (libc6,x86-64) => /usr/lib64/libatomic.so.1\n"]),
                ],
            )
            out = joinpath(root, "out")
            so, se = joinpath(root, "stdout.txt"), joinpath(root, "stderr.txt")
            args = [Platform.posix_path(run_file), "--keep", "--no-setup",
                Platform.posix_path(out)]
            cmd = addenv(`$sh $args`, "PATH" => tools_path(bin),
                "BAYSOL_IN_TERMINAL" => "1")
            code = run(pipeline(ignorestatus(cmd); stdin = devnull, stdout = so,
                stderr = se)).exitcode
            return (; code, out = read(so, String), err = read(se, String),
                logged = shim_log(shims), made = isdir(out))
        end
        # an older glibc stops the run first; the minor number counts too
        for (label, version) in (("old", "glibc 2.31"), ("minor", "glibc 2.33"))
            r = glibc_run(label; getconf = version)
            @test r.code == 1 && r.out == "" && !r.made && isempty(r.logged)
            @test occursin(
                "BAYSOL needs glibc 2.34 or newer; this system has glibc " *
                "$(version[7:end]). Nothing was unpacked.", r.err)
        end
        # without getconf the version comes from the first line of ldd --version
        r = glibc_run("ldd-only"; ldd = "ldd (GNU libc) 2.31")
        @test r.code == 1 && !r.made && occursin("this system has glibc 2.31", r.err)
        # no major.minor number anywhere goes on; a newer or the same version unpacks
        for (label, version) in (("unknown", "no version here"), ("newer", "glibc 3.0"),
            ("same", "glibc 2.34"))
            r = glibc_run(label; getconf = version)
            @test r.code == 0 && occursin("unpacked into", r.out)
            @test !occursin("glibc", r.err)
        end
    end
end

@testset "the squashfs launcher mounts for the run and unmounts at exit" begin
    Sys.iswindows() && return
    for tool in ("sh", "id", "kill", "ls", "mkdir", "rmdir", "cp", "rm")
        Sys.which(tool) === nothing && return
    end
    mktempdir() do d
        home = mkpath(joinpath(d, "install", "baysol"))
        runtime = mkpath(joinpath(d, "runtime"))
        # the image stand-in is a folder of the program; squashfuse copies it into the mount
        # point, fusermount empties it again; both log what they were asked
        prog = mkpath(joinpath(d, "prog"))
        write(joinpath(prog, "baysol"),
            "#!/bin/sh\necho \"ran \$* in \$BAYSOL_LAUNCHER_DIR\"\n" *
            "exit \${BAYSOL_TEST_EXIT:-0}\n",
        )
        chmod(joinpath(prog, "baysol"), 0o755)
        write(joinpath(home, "baysol.sqsh"), "image")
        write(joinpath(home, "squashfuse"),
            # the launcher asks for the usage first: answer as the real one does, or the
            # copy below goes to an empty name, which is the current folder
            "#!/bin/sh\n[ \"\$1\" = -h ] && exit 254\n" *
            "echo \"mount \$*\" >> \"$(joinpath(d, "log.txt"))\"\n" *
            "[ \"\$BAYSOL_TEST_NOMOUNT\" = 1 ] && exit 1\n" *
            "cp -R \"$prog\"/. \"\$4\"\n")
        chmod(joinpath(home, "squashfuse"), 0o755)
        fakebin = mkpath(joinpath(d, "bin"))
        write(joinpath(fakebin, "fusermount3"),
            "#!/bin/sh\necho \"umount \$*\" >> \"$(joinpath(d, "log.txt"))\"\n" *
            "for last; do :; done\n" *
            "case \$last in */runtime/*) rm -rf \"\$last\"/* ;; esac\nexit 0\n")
        chmod(joinpath(fakebin, "fusermount3"), 0o755)
        write(joinpath(home, "baysol"), P.LINUX_SQUASH_LAUNCHER)
        chmod(joinpath(home, "baysol"), 0o755)
        uid = strip(read(`id -u`, String))
        root = joinpath(runtime, "baysol-$uid")
        env(extra...) = addenv(
            `sh $(joinpath(home, "baysol")) hello world`,
            "XDG_RUNTIME_DIR" => runtime,
            "PATH" => fakebin * ":" * ENV["PATH"], extra...,
        )
        # a stale mount folder of a process that is gone, before the run
        mkpath(joinpath(root, "m.99999999"))
        out = read(env(), String)
        rhome = realpath(home)     # the launcher resolves links (/var is /private/var)
        @test strip(out) == "ran hello world in $rhome"
        @test !isdir(joinpath(root, "m.99999999"))                  # the stale one is gone
        @test isempty(filter(startswith("m."), readdir(root)))       # and this run's too
        log = read(joinpath(d, "log.txt"), String)
        @test occursin("mount -o ro $(joinpath(rhome, "baysol.sqsh")) $root/m.", log)
        @test count("umount", log) >= 2        # the stale mount and this run's own
        # the exit status of the program is the launcher's
        p = run(ignorestatus(addenv(env(), "BAYSOL_TEST_EXIT" => "7")); wait = true)
        @test p.exitcode == 7
        @test isempty(filter(startswith("m."), readdir(root)))
        # the mount fails: a clear message, status 1, nothing left behind
        err = IOBuffer()
        p = run(
            pipeline(ignorestatus(addenv(env(), "BAYSOL_TEST_NOMOUNT" => "1"));
                stderr = err, stdout = devnull),
        )
        @test p.exitcode == 1 && occursin("cannot mount", String(take!(err)))
        @test isempty(filter(startswith("m."), readdir(root)))
    end
end

@testset "the squashfs launcher uses the squashfuse whose libfuse3 loads" begin
    Sys.iswindows() && return
    for tool in ("sh", "id", "kill", "ls", "mkdir", "rmdir", "cp", "rm")
        Sys.which(tool) === nothing && return
    end
    mktempdir() do d
        home = mkpath(joinpath(d, "install", "baysol"))
        runtime = mkpath(joinpath(d, "runtime"))
        log = joinpath(d, "log.txt")
        prog = mkpath(joinpath(d, "prog"))
        write(joinpath(prog, "baysol"), "#!/bin/sh\necho ran\n")
        chmod(joinpath(prog, "baysol"), 0o755)
        write(joinpath(home, "baysol.sqsh"), "image")
        write(joinpath(home, "baysol"), P.LINUX_SQUASH_LAUNCHER)
        chmod(joinpath(home, "baysol"), 0o755)
        # a mounter: `-h` answers `help_rc` (127: its libfuse3 is not there), else it mounts
        mounter(name, help_rc) = begin
            f = joinpath(home, name)
            write(
                f,
                "#!/bin/sh\n[ \"\$1\" = -h ] && exit $help_rc\n" *
                "echo \"$name \$*\" >> \"$log\"\ncp -R \"$prog\"/. \"\$4\"\n",
            )
            chmod(f, 0o755)
        end
        fakebin = mkpath(joinpath(d, "bin"))
        write(joinpath(fakebin, "fusermount3"),
            "#!/bin/sh\nfor last; do :; done\n" *
            "case \$last in */runtime/*) rm -rf \"\$last\"/* ;; esac\nexit 0\n")
        chmod(joinpath(fakebin, "fusermount3"), 0o755)
        launch() = begin
            err = IOBuffer()
            out = IOBuffer()
            p = run(
                pipeline(
                    ignorestatus(
                        addenv(`sh $(joinpath(home, "baysol"))`,
                            "XDG_RUNTIME_DIR" => runtime,
                            "PATH" => fakebin * ":" * ENV["PATH"]),
                    ); stdout = out, stderr = err),
            )
            return p.exitcode, String(take!(out)), String(take!(err))
        end
        mounted() = isfile(log) ? read(log, String) : ""
        # libfuse3.so.3 is there: the first one mounts, the second is not asked
        # (the real one prints its usage and ends with 254 for `-h`)
        mounter("squashfuse", 254)
        mounter("squashfuse-fuse4", 254)
        code, out, _ = launch()
        @test code == 0 && strip(out) == "ran"
        @test occursin("squashfuse -o ro", mounted()) && !occursin("fuse4", mounted())
        # its library is missing (127): the one for libfuse3.so.4 mounts
        rm(log; force = true)
        mounter("squashfuse", 127)
        code, out, _ = launch()
        @test code == 0 && strip(out) == "ran" &&
              occursin("squashfuse-fuse4 -o ro", mounted())
        # neither loads: the message says so and nothing is mounted
        rm(log; force = true)
        mounter("squashfuse-fuse4", 126)
        code, _, err = launch()
        @test code == 1 && occursin("squashfuse cannot start", err) && mounted() == ""
        # only the first build is there (another processor): it is used, no fuse4 needed
        rm(joinpath(home, "squashfuse-fuse4"))
        mounter("squashfuse", 254)
        code, out, _ = launch()
        @test code == 0 && strip(out) == "ran"
    end
end

@testset "pkg: the clean-room rows of each host (injected probes)" begin
    rows(os, arch; kw...) = P.cleanroom_checks(os, arch; kw...)
    ok_all = (sandbox = true, exe = "/mnt/c/Windows/System32/wsl.exe", cache_ok = true)
    # a Windows x64 host: the Sandbox, wsl.exe, the cache and the processor, all passing
    win = rows(:windows, :x86_64; ok_all...)
    @test all(first, win) && length(win) == 4
    @test win[1][2] == "Windows Sandbox"
    # the Sandbox off: the row fails with the exact enabling command and the reboot
    off = rows(:windows, :x86_64; merge(ok_all, (sandbox = false,))...)
    @test !first(off[1])
    @test occursin(P.cleanroom_module().SANDBOX_ENABLE, off[1][3])
    @test occursin("then reboot", off[1][3]) || occursin("reboot", off[1][3])
    # no wsl.exe, a cache that cannot be written: each row fails with its own name
    bad = rows(:windows, :x86_64; sandbox = true, exe = nothing, cache_ok = false)
    @test [first(r) for r in bad] == [true, false, false, true]
    @test occursin("interop", bad[2][3])
    # a Windows arm64 host: the processor row fails
    arm = rows(:windows, :aarch64; ok_all...)
    @test !first(arm[end]) && occursin("needs an x86-64 host", arm[end][3])
    # a Linux host with a user namespace: the runner row and the cache row, both ok
    ns = rows(:linux, :x86_64; userns = true, cache_ok = true)
    @test length(ns) == 2 && all(first, ns)
    @test ns[1][2] == "clean-room runner" && ns[2][2] == "clean-room cache writable"
    @test !first(rows(:linux, :x86_64; userns = true, cache_ok = false)[2])
    # the processor does not matter on Linux now: arm64 runs in user namespaces too
    @test all(first, rows(:linux, :aarch64; userns = true, cache_ok = true))
    # a Linux host, WSL too (wsl.exe there or not), that cannot make a user namespace:
    # the row says why
    lin = rows(:linux, :x86_64; ok_all...)
    @test length(lin) == 1 && !first(lin[1])
    @test occursin(P.cleanroom_module().USERNS_SKIP, lin[1][3])
    mac = rows(:macos, :arm64; sandbox_exec = true)
    @test length(mac) == 1 && first(mac[1])
    @test !first(rows(:macos, :arm64; ok_all...)[1])
end

@testset "pkg: the failed clean-room step names the fix, the archive is kept" begin
    msg = P.cleanroom_message("/out/baysol-0.5.2-linux-x64.run", 1)
    @test occursin("baysol-0.5.2-linux-x64.run", msg)
    @test occursin("status 1", msg)
    @test occursin("rerun `bysl pkg --resume`", msg)
    @test occursin("the archive stays on disk", msg)
    # a resumed build writes the archive again: the row says so, and is only ok then
    cs = P.preflight(joinpath(mktempdir(), "x.run"); cleanroom = false)
    @test first(cs[1]) == true      # the archive is new
    here = joinpath(mktempdir(), "x.run")
    write(here, "old")
    @test !first(P.preflight(here; cleanroom = false)[1])
    @test first(P.preflight(here; resume = true, cleanroom = false)[1])
    # the rows of --stage (no clean-room step) and of a full build
    @test !any(r -> occursin("clean-room", r[2]), P.preflight(here; cleanroom = false))
    @test any(r -> occursin("clean-room", r[2]), P.preflight(here; cleanroom = true))
end

@testset "pkg: --defer-cleanroom drops the clean-room rows" begin
    @test P.CLEANROOM_DEFERRED ==
          "clean room: deferred (run bysl cleanroom --installer FILE on a fresh system)"
    out = mktempdir()
    dry = ["--dry-run", "--out", out]
    deferred = capture_stdout(() -> P.run([dry; "--defer-cleanroom"]))
    @test !occursin("clean-room", deferred)
    @test occursin("program 7-Zip", deferred)
    kept = capture_stdout(() -> P.run(dry))
    @test occursin("clean-room", kept)
    # the flag is an option of the full build only: an unknown option still fails
    @test_throws Dev.Common.ToolError P.run(["--defer", "--out", out])
end

@testset "the .run header: processor and loader" begin
    dir = mktempdir()
    check(text) = begin
        file = joinpath(dir, "check.sh")
        write(file, text * "echo went-on\n")
        out, err = IOBuffer(), IOBuffer()
        p = run(pipeline(ignorestatus(`sh $file`); stdout = out, stderr = err))
        (p.exitcode, String(take!(out)), String(take!(err)))
    end
    if !Sys.iswindows()
        here = P.arch_check(Sys.ARCH)
        @test check(here)[1:2] == (0, "went-on\n")
        other = Sys.ARCH === :x86_64 ? :aarch64 : :x86_64
        code, out, err = check(P.arch_check(other))
        @test code == 1 && out == "" && occursin("for $other processors", err)
        # a loader that is not there, and none to check
        code, out, err = check(P.loader_check(joinpath(dir, "no-loader")))
        @test code == 1 && out == "" && occursin("glibc loader", err)
        @test P.loader_check(nothing) == ""
    end
    @test Dev.Platform.glibc_loader(:x86_64) == "/lib64/ld-linux-x86-64.so.2"
    @test Dev.Platform.glibc_loader(:riscv64) === nothing
    header = P.linux_run_header(; arch = :x86_64)
    @test occursin("x86_64|amd64", header) && occursin("ld-linux-x86-64", header)
    @test occursin("programs cannot be run from", header)
end

@testset "the install hint: refresh first, and no sudo that is not there" begin
    if !Sys.iswindows()
        bin = mktempdir()
        fake(name, body) = (write(joinpath(bin, name), "#!/bin/sh\n$body\n");
            chmod(joinpath(bin, name), 0o755))
        fake("apt-get", "exit 0")
        fake("id", "echo 1000")
        script = joinpath(bin, "hint.sh")
        write(script, Dev.Platform.sh_missing_tools(["no-such-tool", "fuse3"]))
        said() = begin
            err = IOBuffer()
            run(
                pipeline(ignorestatus(setenv(`/bin/sh $script`, ["PATH=$bin"]));
                    stdout = devnull, stderr = err),
            )
            String(take!(err))
        end
        text = said()
        @test occursin("there is no sudo or doas here", text)
        @test occursin("    apt-get update && apt-get install -y", text)
        @test !occursin("sudo apt-get", text)
        fake("sudo", "exit 0")
        @test occursin(
            "install them with: sudo apt-get update && sudo apt-get install -y", said())
    end
end

@testset "the launcher names the install command of fuse3 and runs nothing" begin
    text = P.LINUX_SQUASH_LAUNCHER
    @test occursin("fuse3) command -v fusermount3", text) && !occursin("@FUSE_HINT@", text)
    @test occursin("baysol: FUSE is needed: install fuse3 (fusermount3)", text)
    if Platform.iswindows()
        skipped("the fuse3 hint of the launcher runs", "the launcher is for Linux")
    else
        sh = need_tool("sh")
        # the hint alone: a fake package manager, sudo and id on a PATH with no fusermount3
        function hint(programs...)
            dir = mktempdir()
            for name in ("id", "sudo", programs...)
                body = name == "id" ? "echo 1000" : "exit 0"
                write(joinpath(dir, name), "#!/bin/sh\n$body\n")
                chmod(joinpath(dir, name), 0o755)
            end
            script = joinpath(mktempdir(), "hint.sh")
            write(script, P.LAUNCHER_FUSE_HINT)
            err = IOBuffer()
            cmd = addenv(`$sh $script`, "PATH" => dir)
            p = run(pipeline(ignorestatus(cmd); stderr = err, stdout = devnull))
            return p.exitcode, String(take!(err))
        end
        for (program, expected) in (
            ("apt-get", "sudo apt-get update && sudo apt-get install -y fuse3"),
            ("dnf", "sudo dnf install -y fuse3"),
        )
            code, err = hint(program)
            @test code == 1 && occursin("missing: fuse3", err) && occursin(expected, err)
            @test !occursin("[Y/n]", err) && !occursin("Install them now", err)
        end
        # no package manager: the name of the package, no command, still status 1
        code, err = hint()
        @test code == 1 && occursin("install the packages that provide: fuse3", err)
    end
end
