# SPDX-License-Identifier: GPL-3.0-or-later

# Included by runtests.jl inside its test set: the update logic. Every network access is a
# fake (a fetch or a download function), so the tests run offline on any system.

# the SHA-256 of the bytes `abc` (a published test vector)
const UPDATE_HASH_ABC = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
# the file names of one release, for each system and for the checksum file
const UPDATE_NAMES = ["baysol-0.7.0-linux-x64.run", "baysol-0.7.0-linux-arm64.run",
    "baysol-0.7.0-windows-x64.exe", "baysol-0.7.0-macos-arm64.dmg", "SHA256SUMS"]

# the text of one API answer: a tag, its assets (each with a size of 12 bytes)
function updateJson(tag, names; draft = false)
    assets = join(
        (
            "{\"name\": \"$n\", \"browser_download_url\": " *
            "\"https://example.invalid/$n\", \"size\": 12}" for n in names
        ), ", ")
    return "{\"tag_name\": \"$tag\", \"draft\": $draft, \"assets\": [$assets]}"
end

# a fake download: writes the bytes of `files[url]` to the path, or fails when none
function updateGet(files)
    return function (url, path)
        haskey(files, url) || error("offline: $url")
        write(path, files[url])
        return nothing
    end
end

@testset "update: versions and checksum lines" begin
    S = SetupWizard
    @test S.parseVersion("v0.7.0") == (0, 7, 0)
    @test S.parseVersion("0.7.0") == (0, 7, 0)
    @test S.parseVersion(" v10.2.3 ") == (10, 2, 3)
    for bad in ("", "0.7", "v0.7.0-rc1", "release", "0.7.0.1")
        @test_throws ArgumentError S.parseVersion(bad)
    end
    @test S.isNewer("v0.7.0", "0.6.1")
    @test S.isNewer("0.10.0", "0.9.0")
    @test S.isNewer((0, 7, 0), "0.6.1")
    @test !S.isNewer("0.6.1", "0.6.1")  # the same version: no update
    @test !S.isNewer("0.5.0", "0.6.1")  # an older version: no downgrade offer
    @test_throws ArgumentError S.isNewer("x", "0.6.1")
    upper = repeat("CD", 32)
    text =
        "$(repeat("ab", 32))  baysol-0.7.0-linux-x64.run\r\n" *
        "$upper *baysol-0.7.0-macos-arm64.dmg\nnot a checksum line\n\n"
    sums = S.parseChecksums(text)
    @test sums == Dict("baysol-0.7.0-linux-x64.run" => repeat("ab", 32),
        "baysol-0.7.0-macos-arm64.dmg" => lowercase(upper))
end

@testset "update: the JSON reader of the API answers" begin
    S = SetupWizard
    v = S._parseJson("{\"a\": [1, -2.5e1, true, false, null, \"x\\u00e9\\n\"], \"b\": {}}")
    @test v["a"][1] === 1
    @test v["a"][2] === -25.0
    @test v["a"][3] === true && v["a"][4] === false && v["a"][5] === nothing
    @test v["a"][6] == "xé\n"
    @test v["b"] == Dict{String,Any}()
    for bad in ("{\"a\" 1}", "[1,]", "1 2", "\"open", "", "{\"a\": \\x}")
        @test_throws ArgumentError S._parseJson(bad)
    end
end

@testset "update: latestRelease reads the newest release, offline safe" begin
    S = SetupWizard
    names = UPDATE_NAMES
    rel = S.latestRelease(; fetch = _ -> updateJson("v0.7.0", names))
    @test rel.tag == "v0.7.0" && rel.version == (0, 7, 0)
    @test [a.name for a in rel.assets] == names
    @test rel.assets[1].size == 12
    @test startswith(rel.assets[1].url, "https://")
    # a build tag, a draft, a bad tag, a failed request and a bad answer give nothing
    @test S.latestRelease(; fetch = _ -> updateJson("build-42", names)) === nothing
    @test S.latestRelease(; fetch = _ -> updateJson("v0.7.0", names; draft = true)) ===
          nothing
    @test S.latestRelease(; fetch = _ -> updateJson("v0.7", names)) === nothing
    @test S.latestRelease(; fetch = _ -> error("offline")) === nothing
    @test S.latestRelease(; fetch = _ -> "<html>") === nothing
    @test S.latestRelease(; fetch = _ -> "[]") === nothing
end

@testset "update: installerAsset names the file of each system" begin
    S = SetupWizard
    assets = [S.Asset(n, "https://example.invalid/$n", 1) for n in UPDATE_NAMES]
    rel = S.Release("v0.7.0", (0, 7, 0), assets)
    pick(os, arch) = S.installerAsset(rel; os, arch)
    @test pick(:linux, :x86_64).installer.name == "baysol-0.7.0-linux-x64.run"
    @test pick(:linux, :aarch64).installer.name == "baysol-0.7.0-linux-arm64.run"
    @test pick(:windows, :x86_64).installer.name == "baysol-0.7.0-windows-x64.exe"
    @test pick(:macos, :aarch64).installer.name == "baysol-0.7.0-macos-arm64.dmg"
    @test pick(:linux, :x86_64).checksums.name == "SHA256SUMS"
    @test_throws S.UpdateError pick(:macos, :x86_64)  # no Intel Mac installer here
    @test_throws ArgumentError pick(:other, :x86_64)
    nosums = S.Release("v0.7.0", (0, 7, 0), assets[1:4])
    @test_throws S.UpdateError S.installerAsset(nosums; os = :linux, arch = :x86_64)
end

@testset "update: updateAvailable is silent and offers only newer installs" begin
    S = SetupWizard
    ok = _ -> updateJson("v0.7.0", UPDATE_NAMES)
    up(fetch; current = "0.6.1", os = :linux, arch = :x86_64) =
        S.updateAvailable(current; fetch, os, arch)
    @test up(ok).tag == "v0.7.0"
    @test up(ok; current = "v0.7.0") === nothing  # the same version
    @test up(ok; current = "0.8.0") === nothing  # an older release: no downgrade
    @test up(_ -> error("offline")) === nothing  # no network: no error, no item
    @test up(_ -> "garbage") === nothing
    @test up(ok; os = :macos, arch = :x86_64) === nothing  # no installer for the system
    @test up(_ -> updateJson("v0.7.0", UPDATE_NAMES[1:4])) === nothing  # no SHA256SUMS
    @test up(ok; current = "not a version") === nothing
end

@testset "update: downloadVerified checks the SHA-256 before it returns" begin
    S = SetupWizard
    run = "baysol-0.7.0-linux-x64.run"
    rel = S.Release(
        "v0.7.0",
        (0, 7, 0),
        [S.Asset(run, "https://e/run", 3),
            S.Asset("SHA256SUMS", "https://e/sums", 0)],
    )
    good = Dict("https://e/run" => codeunits("abc"),
        "https://e/sums" => codeunits("$UPDATE_HASH_ABC  $run\n"))
    fakeGet(files) = updateGet(files)
    pick(; kw...) = (; os = :linux, arch = :x86_64, kw...)
    mktempdir() do dir
        path = S.downloadVerified(rel, dir; download = fakeGet(good), pick()...)
        @test path == joinpath(dir, run)
        @test read(path) == codeunits("abc")
    end
    mktempdir() do dir
        bad = Dict(good..., "https://e/sums" => codeunits("$(repeat("0", 64))  $run\n"))
        write(joinpath(dir, "keep.txt"), "mine")
        @test_throws S.UpdateError S.downloadVerified(rel, dir; download = fakeGet(bad),
            pick()...)
        @test !isfile(joinpath(dir, run)) && !isfile(joinpath(dir, "SHA256SUMS"))
        @test read(joinpath(dir, "keep.txt"), String) == "mine"  # other files stay
    end
    mktempdir() do dir  # a download that fails after the first bytes of the installer
        cut(url, path) =
            url == "https://e/run" ?
            (write(path, "par"); error("cut")) : fakeGet(good)(url, path)
        @test_throws S.UpdateError S.downloadVerified(rel, dir; download = cut, pick()...)
        @test !isfile(joinpath(dir, run)) && !isfile(joinpath(dir, "SHA256SUMS"))
    end
    mktempdir() do dir  # the checksum file has no line for this installer
        none = Dict(good..., "https://e/sums" => codeunits("$UPDATE_HASH_ABC  other\n"))
        @test_throws S.UpdateError S.downloadVerified(rel, dir; download = fakeGet(none),
            pick()...)
        @test !isfile(joinpath(dir, run))
    end
end
