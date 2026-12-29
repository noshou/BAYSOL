# SPDX-License-Identifier: GPL-3.0-or-later

# Build stages: the license files of the bundle (Julia, npm, natives, Python tools).

@testset "the licenses of the interface and of Julia are both in lib/licenses" begin
    mktempdir() do d
        julia = joinpath(d, "LICENSE.md")
        write(julia, "julia terms")
        tui = joinpath(d, "tui-licenses")
        mkpath(joinpath(tui, "node"))
        write(joinpath(tui, "node", "LICENSE"), "node terms")
        mkpath(joinpath(tui, "npm", "react"))
        write(joinpath(tui, "npm", "react", "LICENSE"), "react terms")
        uuid = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
        sha = "1234567890abcdef1234567890abcdef12345678"
        depot = joinpath(d, "depot")
        slug = Base.version_slug(Base.UUID(uuid), Base.SHA1(sha))
        write(
            joinpath(mkpath(joinpath(depot, "packages", "Fake", slug)), "LICENSE"),
            "fake terms",
        )
        manifest = joinpath(d, "Manifest.toml")
        write(
            manifest,
            """
            manifest_format = "2.0"

            [[deps.Fake]]
            uuid = "$uuid"
            version = "1.0.0"
            git-tree-sha1 = "$sha"
            """,
        )
        out = joinpath(d, "out")
        P.install_bundle_licenses(out, tui, String[]; julia_license = julia,
            manifests = [manifest], depots = [depot])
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

@testset "the guest script copies the licenses of the wheels and survives set -e" begin
    script = P.pytools_guest_script(P.py_packages(:linux))
    line = only(filter(l -> occursin(".dist-info; do", l), split(script, "\n")))
    guest_site = match(r"for d in (\S+)/\*\.dist-info", line)[1]
    guest_dist = match(r"mkdir -p (\S+)/licenses/", line)[1]
    mktempdir() do d
        site, dist = joinpath(d, "site"), joinpath(d, "dist")
        mkpath(joinpath(dist, "licenses"))
        bare = mkpath(joinpath(site, "bare-1.dist-info"))
        write(joinpath(bare, "METADATA"), "Name: bare\n")
        named = mkpath(joinpath(site, "named-1.dist-info"))
        write(joinpath(named, "METADATA"), "Name: named\nLicense-Expression: MIT\n")
        full = mkpath(joinpath(site, "full-1.dist-info", "licenses"))
        write(joinpath(full, "LICENSE"), "full text")
        posix(p) = Platform.posix_path(p)
        code = replace(line, guest_site => posix(site), guest_dist => posix(dist))
        file = joinpath(d, "fragment.sh")
        write(file, "set -e\n" * code * "\necho end\n")
        bash = Platform.posix_tool("bash")
        path = join(vcat(Platform.posix_tool_dirs(), [ENV["PATH"]]), Platform.PATH_SEP)
        out = read(addenv(`$bash $(posix(file))`, "PATH" => path), String)
        @test endswith(strip(out), "end")
        lic = joinpath(dist, "licenses")
        @test read(joinpath(lic, "full-1", "licenses", "LICENSE"), String) == "full text"
        @test read(joinpath(lic, "named-1", "LICENSE"), String) ==
              "License-Expression: MIT\n"
        @test filesize(joinpath(lic, "bare-1", "LICENSE")) == 0
    end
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
        none = Pair{String,String}[]
        @test_throws Dev.Common.ToolError P.write_tui_licenses(d, node, meta, modules;
            natives = none)
        write(joinpath(node, "LICENSE"), "node terms")
        folder = P.write_tui_licenses(d, node, meta, modules; natives = none)
        @test read(joinpath(folder, "node", "LICENSE"), String) == "node terms"
        @test read(joinpath(folder, "npm", "react", "LICENSE"), String) == "text of react"
        @test isfile(joinpath(folder, "npm", "@scope", "pkg", "COPYING.txt"))
        @test occursin(
            "license MIT",
            read(joinpath(folder, "npm", "bare", "LICENSE"), String),
        )
    end
end

@testset "license subfolders are kept; a native without a license fails the build" begin
    mktempdir() do d
        modules = joinpath(d, "node_modules")
        pkg = mkpath(joinpath(modules, "reuse"))
        write(joinpath(pkg, "package.json"), """{"name": "reuse", "license": "MIT"}""")
        write(joinpath(pkg, "index.js"), "code")
        mkpath(joinpath(pkg, "LICENSES"))
        write(joinpath(pkg, "LICENSES", "MIT.txt"), "mit text")
        @test P.license_files(pkg) == [joinpath("LICENSES", "MIT.txt")]
        natives = P.native_packages(modules; os = "win", arch = "x64")
        @test natives[3][2] == joinpath(modules, "pdf-raster-win32-x64-msvc")
        for (_, folder) in natives
            mkpath(folder)
        end
        for (_, folder) in natives[1:2]    # PDFium holds none: the repository text
            write(joinpath(folder, "LICENSE"), "text")
        end
        write(joinpath(natives[4][2], "LICENSE.txt"), "lgpl text")
        meta = joinpath(d, "meta.json")
        write(meta, """{"inputs": {"node_modules/reuse/index.js": {}}}""")
        node = mkpath(joinpath(d, "node"))
        write(joinpath(node, "LICENSE"), "node terms")
        folder = P.write_tui_licenses(d, node, meta, modules; natives)
        mit = joinpath(folder, "npm", "reuse", "LICENSES", "MIT.txt")
        @test read(mit, String) == "mit text"
        @test !isfile(joinpath(folder, "npm", "reuse", "index.js"))
        @test read(joinpath(folder, "native", "7zip-bin", "LICENSE.txt"), String) ==
              "lgpl text"
        @test isfile(joinpath(folder, "native", "pdfium", "LICENSE"))
        pdfium = joinpath(Dev.Common.root(), "tui", "third-party", "pdfium-LICENSE.txt")
        @test read(joinpath(folder, "native", "pdfium", "LICENSE"), String) ==
              read(pdfium, String)
        rm(joinpath(natives[4][2], "LICENSE.txt"))
        write(joinpath(natives[4][2], "package.json"),
            """{"name": "7zip-bin", "license": "LGPL", "repository": "r"}""")
        folder = P.write_tui_licenses(d, node, meta, modules; natives)
        note = read(joinpath(folder, "native", "7zip-bin", "LICENSE"), String)
        @test occursin("license LGPL", note) && occursin("source: r", note)
        rm(natives[4][2]; recursive = true)
        err = try
            P.write_tui_licenses(d, node, meta, modules; natives)
        catch e
            e
        end
        @test err isa Dev.Common.ToolError && occursin("7zip-bin", err.message)
    end
end

@testset "the Julia packages have their license files in lib/licenses/julia" begin
    mktempdir() do d
        uuid, sha = "6e4b80f9-dd63-53aa-95a3-0cdb28fa8baf",
        "0123456789abcdef0123456789abcdef01234567"
        depot = joinpath(d, "depot")
        slug = Base.version_slug(Base.UUID(uuid), Base.SHA1(sha))
        fake = mkpath(joinpath(depot, "packages", "Fake", slug))
        write(joinpath(fake, "LICENSE.md"), "fake terms")
        write(joinpath(fake, "README.md"), "x")
        local_pkg = mkpath(joinpath(d, "dev", "Local"))
        write(joinpath(local_pkg, "LICENSE"), "local terms")
        manifest = joinpath(d, "Manifest.toml")
        write(
            manifest,
            """
            julia_version = "1.12.7"
            manifest_format = "2.0"

            [[deps.Artifacts]]
            uuid = "56f22d72-fd6d-98f1-02f0-08ddc0907c33"

            [[deps.Fake]]
            uuid = "$uuid"
            version = "1.0.0"
            git-tree-sha1 = "$sha"

            [[deps.Local]]
            path = "dev/Local"
            uuid = "9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d"
            version = "0.1.0"
            """,
        )
        out = joinpath(d, "out")
        @test P.install_julia_licenses(out, [manifest]; depots = [depot]) ==
              ["Fake", "Local"]
        julia = joinpath(out, "lib", "licenses", "julia")
        @test read(joinpath(julia, "Fake", "LICENSE.md"), String) == "fake terms"
        @test !isfile(joinpath(julia, "Fake", "README.md"))
        @test read(joinpath(julia, "Local", "LICENSE"), String) == "local terms"
        # a package that no depot holds fails the build: nothing is skipped
        ghost = joinpath(d, "ghost.toml")
        write(
            ghost,
            """
            [[deps.Ghost]]
            uuid = "$uuid"
            version = "2.0.0"
            git-tree-sha1 = "$sha"
            """,
        )
        err = try
            P.install_julia_licenses(joinpath(d, "out2"), [ghost]; depots = [depot])
        catch e
            e
        end
        @test err isa P.ToolError && occursin("Ghost", err.message)
        @test !isdir(joinpath(d, "out2", "lib", "licenses", "julia"))
        # an installed package with no license file fails the build; LICENCE is a license
        mkpath(joinpath(depot, "packages", "Bare", slug))
        write(joinpath(depot, "packages", "Bare", slug, "README.md"), "x")
        write(
            joinpath(mkpath(joinpath(depot, "packages", "Brit", slug)), "LICENCE.md"),
            "b",
        )
        bare = joinpath(d, "bare.toml")
        write(
            bare,
            """
            [[deps.Bare]]
            uuid = "$uuid"
            version = "1.0.0"
            git-tree-sha1 = "$sha"

            [[deps.Brit]]
            uuid = "$uuid"
            version = "1.0.0"
            git-tree-sha1 = "$sha"
            """,
        )
        err = try
            P.install_julia_licenses(joinpath(d, "out3"), [bare]; depots = [depot])
        catch e
            e
        end
        @test err isa P.ToolError && occursin("Bare", err.message)
        @test !occursin("Brit", err.message)
        @test !isdir(joinpath(d, "out3", "lib", "licenses", "julia"))
    end
end

@testset "a package with only a METADATA file yields its license, or fails the check" begin
    mktempdir() do d
        info = mkpath(joinpath(d, "scadnano-0.1.dist-info"))
        write(joinpath(info, "METADATA"), "Name: scadnano\nLicense-Expression: MIT\n")
        @test P.metadata_license(info) == "License-Expression: MIT\n"
        write(joinpath(info, "METADATA"), "Name: x\nLicense: UNKNOWN\n")
        @test P.metadata_license(info) == ""
        dist = joinpath(d, "dist")
        licenses = mkpath(joinpath(dist, "licenses"))
        for f in ("NOTICE.txt", "oxDNA.txt", "tacoxDNA.txt")
            write(joinpath(licenses, f), "x")
        end
        libraries = mkpath(joinpath(licenses, "oxDNA-libraries"))
        for n in 1:5
            write(joinpath(libraries, "$n.txt"), "x")
        end
        for p in P.PYTOOLS_LICENSED
            write(joinpath(mkpath(joinpath(licenses, "$p-1.0")), "LICENSE"), "x")
        end
        empty = mkpath(joinpath(licenses, "bare-1.0"))
        write(joinpath(empty, "LICENSE"), "")
        err = try
            P.check_licenses(dist)
        catch e
            e
        end
        @test err isa P.ToolError && occursin("bare-1.0 (no text)", err.message)
        write(joinpath(empty, "LICENSE"), "MIT text")
        @test P.check_licenses(dist) === nothing
        # a package of the oxDNA repository gets the license of oxDNA, never none
        tools = mkpath(joinpath(licenses, "oxdna_analysis_tools-2.6.6"))
        write(joinpath(licenses, "oxDNA.txt"), "oxDNA terms")
        err = try
            P.check_licenses(dist)
        catch e
            e
        end
        @test err isa P.ToolError &&
              occursin("oxdna_analysis_tools-2.6.6 (no text)", err.message)
        @test P.oxdna_package_licenses(licenses) == [tools]
        @test read(joinpath(tools, "LICENSE"), String) == "oxDNA terms"
        @test P.check_licenses(dist) === nothing
    end
end
