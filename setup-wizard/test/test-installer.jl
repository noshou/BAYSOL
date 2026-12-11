# SPDX-License-Identifier: LGPL-3.0-or-later

# Included by runtests.jl inside its test set: the exit statuses of `baysol setup
# --installer`, the ownership rule of the uninstall and the Dock pin of macOS.

mutable struct FakeDock
    apps::Vector{NamedTuple{(:id, :url, :type),Tuple{String,String,String}}}
    ran::Vector{Cmd}
end

@testset "baysol setup --installer: one exit status for each outcome" begin
    S = SetupWizard
    @test S.SETUP_CANCELLED == 23 && S.UNINSTALLED == 22
    @test length(
        unique((0, S.LAUNCH_TUI, S.LAUNCH_CLI, S.UNINSTALLED,
            S.SETUP_CANCELLED, 130, 1)),
    ) == 7
    function status(; picks = Int[], flow, installer = true, firstRun = true,
        tty = true, lines = String[], preset = false)
        d = mktempdir()
        e = placeEnv(d)
        preset && writeInstall(installFile(; env = e, home = d),
            defaultInstall(; env = e, home = d))
        queue = copy(picks)
        ls = copy(lines)
        b = mkpath(joinpath(d, "bundle"))
        write(joinpath(b, "baysol"), "")
        code = S.runWizard(b; io = IOBuffer(), env = e, home = d, firstRun,
            installer, clock = false, tty = () -> tty,
            menu = (prompt, m) -> isempty(queue) ? -1 : popfirst!(queue),
            flow = (io, cur, bundle; kw...) -> flow(cur, e, d),
            readLine = io -> popfirst!(ls))
        return code, e, d
    end
    accept(cur, e, d) = (writeInstall(installFile(; env = e, home = d), cur); cur)
    decline(cur, e, d) = nothing
    @test status(; flow = accept)[1] == 0                      # saved
    @test status(; flow = decline)[1] == S.SETUP_CANCELLED     # Apply? No
    @test status(; flow = accept, firstRun = false, picks = [1, 4])[1] == 0
    @test status(; flow = decline, firstRun = false, picks = [4])[1] ==
          S.SETUP_CANCELLED                                    # Quit at once
    @test status(; flow = accept, firstRun = false, picks = [4])[1] ==
          S.SETUP_CANCELLED                                    # Quit, nothing set up
    @test status(; flow = accept, firstRun = false, picks = Int[])[1] ==
          S.SETUP_CANCELLED                                    # menu aborted
    @test status(; flow = decline, firstRun = false, picks = [1, 4])[1] ==
          S.SETUP_CANCELLED                                    # cancelled, then Quit
    # an install.json of an earlier run is not this run's
    @test status(; flow = decline, preset = true)[1] == S.SETUP_CANCELLED
    @test status(; flow = decline, preset = true, firstRun = false,
        picks = [4])[1] == S.SETUP_CANCELLED
    # a write that is gone again does not count
    @test status(;
        flow = (cur, e, d) -> (accept(cur, e, d);
            rm(installFile(; env = e, home = d)); cur),
    )[1] == S.SETUP_CANCELLED
    @test status(; flow = (c, e, d) -> throw(InterruptException()))[1] == 130
    @test status(; flow = (c, e, d) -> error("boom"))[1] == 1
    @test status(; flow = accept, tty = false)[1] == 1
    # uninstall (everything): 22
    code, e, d = status(; flow = accept, firstRun = false, picks = [3, 2],
        lines = ["delete"], preset = true)
    @test code == S.UNINSTALLED
    @test !isfile(installFile(; env = e, home = d))
    code, = status(; flow = accept, firstRun = false, picks = [1, 3, 2],
        lines = ["delete"])
    @test code == S.UNINSTALLED
    # a refused uninstall confirmation is a cancel
    @test status(; flow = decline, firstRun = false, picks = [3, 2, 4],
        lines = ["no"])[1] == S.SETUP_CANCELLED
    # without --installer the statuses are the old ones
    @test status(; flow = decline, installer = false)[1] == 0
    @test status(; flow = decline, installer = false, firstRun = false,
        picks = [4])[1] == 0
    @test status(; flow = (c, e, d) -> throw(InterruptException()),
        installer = false)[1] == 130
end

@testset "uninstall removes an entry only if it leads into the folder" begin
    S = SetupWizard
    d = mktempdir()
    A, B = joinpath(d, "A"), joinpath(d, "B")
    mkpath.([A, B])
    rm_(entries; kw...) = S._removeManifest(entries, A; kw...)
    function desktop(name, exec)
        f = joinpath(d, name)
        write(
            f,
            "[Desktop Entry]\nName=BAYSOL\n" *
            (exec === nothing ? "" : "Exec=\"$exec\"\n"),
        )
        return f
    end
    @testset ".desktop: the Exec line" begin
        a, b = desktop("a.desktop", joinpath(A, "baysol")),
        desktop("b.desktop", joinpath(B, "baysol"))
        none = desktop("none.desktop", nothing)
        near = desktop("near.desktop", joinpath(d, "A2", "baysol"))  # prefix only
        log, kept = rm_(["file" => a, "file" => b, "file" => none, "file" => near];
            os = :linux)
        @test !isfile(a) && isfile(b) && isfile(none) && isfile(near)
        @test Set(last.(kept)) == Set([b, none, near])
        @test any(l -> occursin("kept $b (it belongs to another install", l), log)
        @test any(l -> occursin("kept $none (cannot tell", l), log)
        @test any(l -> occursin("removed $a", l), log)
    end
    @testset "links: PATH link and the Desktop link of macOS" begin
        if Platform.isunix()
            ours, other = joinpath(d, "ln-a"), joinpath(d, "ln-b")
            symlink(joinpath(A, "baysol"), ours)
            symlink(joinpath(B, "baysol"), other)
            rel = joinpath(A, "rel")
            symlink("baysol", rel)  # relative: resolved against the folder of the link
            write(joinpath(A, "baysol"), "")
            log, kept = rm_(["file" => ours, "file" => other, "file" => rel])
            @test !islink(ours) && !islink(rel) && islink(other)
            @test last.(kept) == [other]
            for (name, bundle) in (("appA", A), ("appB", B))
                app = joinpath(d, name, "BAYSOL.app")
                mkpath(joinpath(app, "Contents", "MacOS"))
                write(joinpath(app, "Contents", "MacOS", "BAYSOL"),
                    S._macAppScript(bundle))
                symlink(app, joinpath(d, "desk-$name"))
            end
            symlink(joinpath(d, "gone", "BAYSOL.app"), joinpath(d, "desk-gone"))
            entries = ["file" => joinpath(d, "desk-$n") for n in ("appA", "appB", "gone")]
            log, kept = rm_(entries)
            @test !islink(joinpath(d, "desk-appA"))
            @test islink(joinpath(d, "desk-appB")) && islink(joinpath(d, "desk-gone"))
            @test any(l -> occursin("cannot tell", l) && occursin("desk-gone", l), log)
        end
    end
    @testset "app bundle: the script names the folder; the rest follows it" begin
        for (bundle, gone) in ((A, true), (B, false))
            app = joinpath(d, "apps-$(basename(bundle))", "BAYSOL.app")
            made = String[]
            S._installMacApp!(Function[], made, bundle, app, joinpath(d, "none.icns"))
            entries = [first(split(l, '\t')) => last(split(l, '\t')) for l in made]
            log, kept = rm_(entries)
            @test isdir(app) == !gone
            @test isempty(kept) == gone
            @test gone || isfile(joinpath(app, "Contents", "Info.plist"))
        end
    end
    @testset "Windows shortcut: the target it names" begin
        lnks = [joinpath(d, "x$k.lnk") for k in 1:3]
        foreach(l -> write(l, "lnk"), lnks)
        target = Dict(lnks[1] => joinpath(A, "baysol.exe"),
            lnks[2] => joinpath(B, "baysol.exe"))
        reader(l) = get(target, l, nothing)
        log, kept = rm_(["file" => l for l in lnks]; os = :windows,
            shortcutTarget = reader)
        @test !isfile(lnks[1]) && isfile(lnks[2]) && isfile(lnks[3])
        @test Set(last.(kept)) == Set(lnks[2:3])
        @test any(l -> occursin("cannot tell", l) && occursin(lnks[3], l), log)
        write(lnks[1], "lnk")  # on another system the target is not read: kept
        log, kept = rm_(["file" => lnks[1]]; os = :linux,
            shortcutTarget = l -> error("must not be read"))
        @test isfile(lnks[1]) && last.(kept) == [lnks[1]]
    end
    @testset "icons: kept while an entry of another install is kept" begin
        icon = joinpath(d, "baysol.png")
        write(icon, "png")
        mine = desktop("mine.desktop", joinpath(A, "baysol"))
        theirs = desktop("theirs.desktop", joinpath(B, "baysol"))
        log, kept = rm_(["file" => mine, "file" => icon]; os = :linux)
        @test !isfile(mine) && !isfile(icon) && isempty(kept)
        write(icon, "png")
        mine = desktop("mine.desktop", joinpath(A, "baysol"))
        log, kept = rm_(["file" => mine, "file" => theirs, "file" => icon]; os = :linux)
        @test !isfile(mine) && isfile(theirs) && isfile(icon)
        @test Set(last.(kept)) == Set([theirs, icon])
    end
    @testset "uninstall keeps the entries of the other install in the manifest" begin
        begin
            h = mktempdir()
            e = placeEnv(h)
            bundleA = mkpath(joinpath(h, "bundleA"))
            bundleB = mkpath(joinpath(h, "bundleB"))
            write(joinpath(bundleA, "baysol"), "")
            write(joinpath(bundleB, "baysol"), "")
            entry = joinpath(h, "baysol.desktop")
            write(
                entry,
                "[Desktop Entry]\nName=BAYSOL\nExec=\"" *
                joinpath(bundleB, "baysol") * "\"\n",
            )
            mf = manifestFile(; env = e, home = h)
            mkpath(dirname(mf))
            write(mf, "file\t$entry\n")
            install = Install(; home = joinpath(h, "p"), structureCache = joinpath(h, "s"))
            log = uninstall(bundleA; i = install, env = e, home = h)
            @test isfile(entry)
            @test any(l -> occursin("kept $entry", l), log)
            @test [p for (k, p) in readManifest(mf)] == [entry]
            @test !isdir(bundleA)
        end
    end
end

@testset "the Dock pin of macOS (fake plist, recorded commands)" begin
    S = SetupWizard
    app = "/Users/u/Applications/BAYSOL.app"
    plist = joinpath(mktempdir(), "com.apple.dock.plist")
    write(plist, "x")
    safari = (id = "com.apple.Safari", url = "file:///Applications/Safari.app/",
        type = "15")
    chrome = (id = "com.google.Chrome",
        url = "file:///Applications/Google%20Chrome.app/", type = "15")
    function render(dock)
        io = IOBuffer()
        println(io, "Array {")
        for (k, a) in enumerate(dock.apps)
            println(io, "    Dict {\n        GUID = $k\n        tile-data = Dict {")
            println(io, "            bundle-identifier = ", a.id)
            println(io, "            file-data = Dict {")
            println(io, "                _CFURLString = ", a.url)
            println(io, "                _CFURLStringType = ", a.type)
            println(io, "            }\n        }\n    }")
        end
        println(io, "}")
        return String(take!(io))
    end
    function exec!(dock, c)
        push!(dock.ran, c)
        a = c.exec
        if a[1] == S.PLIST_BUDDY
            n = parse(Int, match(r"persistent-apps:(\d+)$", a[3])[1])
            deleteat!(dock.apps, n + 1)
        elseif endswith(a[1], "defaults")
            @test a[2:5] == ["write", "com.apple.dock", "persistent-apps", "-array-add"]
            x = a[6]
            push!(
                dock.apps,
                (id = match(r"bundle-identifier</key><string>(.*?)<", x)[1],
                    url = match(r"_CFURLString</key><string>(.*?)<", x)[1],
                    type = match(r"_CFURLStringType</key><integer>(\d+)<", x)[1]),
            )
        else
            @test a == ["/usr/bin/killall", "Dock"]
        end
        return nothing
    end
    function pin(dock, journal = Function[]; os = :macos)
        empty!(dock.ran)
        return S._pin!(journal, Dict{String,String}(); os, app, plist,
            capture = c -> render(dock), exec = c -> exec!(dock, c))
    end
    ours = (id = S.MAC_BUNDLE_ID, url = app, type = "0")
    # first run: one entry, the other apps untouched, one restart
    dock = FakeDock([safari, chrome], Cmd[])
    j = Function[]
    @test pin(dock, j) == "added BAYSOL to the Dock"
    @test dock.apps == [safari, chrome, ours]
    @test length(dock.ran) == 2 && dock.ran[2] == Cmd(["/usr/bin/killall", "Dock"])
    @test occursin("<string>$app</string>", dock.ran[1].exec[6])
    @test occursin("<integer>0</integer>", dock.ran[1].exec[6])
    # second run: nothing is added, nothing is run
    @test pin(dock) == "BAYSOL is already in the Dock"
    @test dock.apps == [safari, chrome, ours] && isempty(dock.ran)
    # an entry the Dock rewrote as a file URL is the same entry
    dock.apps[3] = (id = S.MAC_BUNDLE_ID, url = "file://$app/", type = "15")
    pin(dock)
    @test length(dock.apps) == 3 && isempty(dock.ran)
    dock.apps[3] = ours
    rollback!(j)  # the journal removes exactly what was added
    @test dock.apps == [safari, chrome]
    # a stale path is replaced; the other apps keep their place
    old = (id = S.MAC_BUNDLE_ID, url = "file:///Users/u/Old/BAYSOL.app/", type = "15")
    dock = FakeDock([safari, old, chrome], Cmd[])
    j = Function[]
    line = pin(dock, j)
    @test occursin("replaced the Dock entry", line) && occursin("/Users/u/Old", line)
    @test dock.apps == [safari, chrome, ours]
    @test count(c -> c.exec[1] == "/usr/bin/killall", dock.ran) == 1
    rollback!(j)  # the stale entry is back, ours is gone, the others stay
    @test dock.apps == [safari, chrome, old]
    # two entries of the same path: one stays, none is added
    dock = FakeDock([ours, safari, ours], Cmd[])
    @test occursin("extra", pin(dock))
    @test dock.apps == [ours, safari]
    @test !any(c -> endswith(c.exec[1], "defaults"), dock.ran)
    # an uninstall removes what was pinned and only that
    dock = FakeDock([safari, chrome], Cmd[])
    pin(dock)
    @test S._unpinDock(; plist, capture = c -> render(dock),
        exec = c -> exec!(dock, c)) == "removed BAYSOL from the Dock"
    @test dock.apps == [safari, chrome]
    # an unreadable list: nothing is written
    dock = FakeDock([safari], Cmd[])
    @test occursin(
        "skipped",
        S._pin!(Function[], Dict{String,String}();
            os = :macos, app, plist, capture = c -> error("no"), exec = c -> exec!(dock, c),
        ),
    )
    @test isempty(dock.ran)
    dock = FakeDock([], Cmd[])
    @test pin(dock) == "added BAYSOL to the Dock" && dock.apps == [ours]
    @test occursin("a&amp;b&lt;", S._dockTile("/a&b<"))
    # Windows: no pin, the line says so, no command is run
    dock = FakeDock([], Cmd[])
    @test pin(dock; os = :windows) == S.WINDOWS_PIN_NOTE && isempty(dock.ran)
    @test occursin("no interface", S.WINDOWS_PIN_NOTE)
    @test last(only(filter(c -> first(c) == :taskbarPin,
        S.shortcutChoices(:macos)))) == "Add to the Dock"
    buf = IOBuffer()
    describeInstall(buf, Install(; home = "/h", structureCache = "/c", taskbarPin = true);
        os = :macos, found = String[])
    @test occursin("Dock", String(take!(buf)))
end

@testset "the installed folder's sizes: logical and on disk (Windows only)" begin
    S = SetupWizard
    mktempdir() do d
        mkpath(joinpath(d, "sub"))
        write(joinpath(d, "a"), "xxxx")
        write(joinpath(d, "sub", "b"), "yy")
        @test S.folderSizes(d; os = :linux) === nothing
        @test S.folderSizes(d; os = :windows, size = _ -> 4096) == (6, 8192)
        @test S.folderSizes(d; os = :windows, size = _ -> -1) === nothing
        io = IOBuffer()
        S._sizeLine(io, d; os = :linux)
        @test isempty(take!(io))
        S._sizeLine(io, d; os = :windows, size = _ -> 2^20)
        text = String(take!(io))
        @test occursin("2 MB on disk", text) && occursin("0.0 GB by Explorer's Size", text)
    end
end

@testset "the uninstall entry goes only when it leads to the app's folder" begin
    S = SetupWizard
    own = joinpath("C:", "Programs", "baysol")
    fake(loc; deleted = Ref(String[])) = (
        value = (key, name) -> begin
            @test name == "InstallLocation"
            loc
        end,
        delete = key -> (push!(deleted[], key); true),
        deleted,
    )
    # the entry of this install: removed
    f = fake(own)
    line = S._removeUninstallEntry(own; name = "BAYSOL-x", value = f.value,
        delete = f.delete)
    @test occursin("removed the uninstall entry", line) &&
          f.deleted[] == [
        S.Platform.uninstall_key("BAYSOL-x")]
    # the entry of a folder inside the install: removed too
    g = fake(joinpath(own, "sub"))
    @test S._removeUninstallEntry(own; name = "BAYSOL-x", value = g.value,
        delete = g.delete) !== nothing && length(g.deleted[]) == 1
    # another install: kept, nothing deleted
    h = fake(joinpath("D:", "Other", "baysol"))
    line = S._removeUninstallEntry(own; name = "BAYSOL-x", value = h.value,
        delete = h.delete)
    @test occursin("kept", line) && isempty(h.deleted[])
    # no entry: nothing to do
    k = fake(nothing)
    @test S._removeUninstallEntry(own; value = k.value, delete = k.delete) === nothing
    @test isempty(k.deleted[])
    # the real registry on Windows: a test entry is written and removed
    if S.Platform.iswindows()
        name = "BAYSOL-test-$(rand(UInt32))"
        key = S.Platform.uninstall_key(name)
        try
            run(`reg add $key /v InstallLocation /d $own /f`)
            @test S.Platform.registry_value(key, "InstallLocation") == own
            @test S._removeUninstallEntry(own; name) !== nothing
            @test S.Platform.registry_value(key, "InstallLocation") === nothing
        finally
            S.Platform.registry_delete(key)
        end
    else
        println("skipped: the registry entry on a real Windows machine (Windows only)")
    end
end
