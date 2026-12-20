# SPDX-License-Identifier: GPL-3.0-or-later

# The precommit step `manifests` (dev/src/manifests.jl) and the precompile of the
# CI step `packages`. A manifest that does not follow the Project.toml of a package it
# lists must be found, and a failed precompile must end the step with a status above 0.

using Test

module TManifests
using Test
using Dev
using Dev: Common
using Dev.Common: in_root
using Dev.Manifests: Manifests
using Dev.CiRun: CiRun

# A package `PkgA` (it needs SHA) and a project that uses it by path. `listed` is the
# dependency list of the manifest entry of PkgA, `version` its version there.
function fixture(dir; listed = String[], version = "0.1.0")
    mkpath(joinpath(dir, "pkgA", "src"))
    mkpath(joinpath(dir, "proj"))
    write(
        joinpath(dir, "pkgA", "Project.toml"),
        """
name = "PkgA"
uuid = "0a1b2c3d-1111-4222-8333-444455556666"
version = "0.1.0"

[deps]
SHA = "ea8e919c-243c-51af-8825-aaa63cd721ce"
""",
    )
    write(joinpath(dir, "pkgA", "src", "PkgA.jl"),
        "module PkgA\nusing SHA\nf() = bytes2hex(sha256(\"a\"))\nend\n")
    write(
        joinpath(dir, "proj", "Project.toml"),
        """
[deps]
PkgA = "0a1b2c3d-1111-4222-8333-444455556666"

[sources]
PkgA = {path = "../pkgA"}
""",
    )
    deps = isempty(listed) ? "" : "deps = [" * join(repr.(listed), ", ") * "]\n"
    write(
        joinpath(dir, "proj", "Manifest.toml"),
        """
julia_version = "1.12.7"
manifest_format = "2.0"
project_hash = "0000000000000000000000000000000000000000"

[[deps.PkgA]]
$(deps)path = "../pkgA"
uuid = "0a1b2c3d-1111-4222-8333-444455556666"
version = "$version"
""",
    )
    return joinpath(dir, "proj")
end

@testset "a manifest that follows the Project.toml of a path package is current" begin
    mktempdir() do dir
        proj = fixture(dir; listed = ["SHA"])
        @test isempty(Manifests.problems(joinpath(proj, "Manifest.toml")))
    end
end

@testset "a missing dependency and an old version are named" begin
    mktempdir() do dir
        proj = fixture(dir; listed = String[], version = "0.0.9")
        found = Manifests.problems(joinpath(proj, "Manifest.toml"))
        @test length(found) == 2
        @test any(
            occursin("PkgA lists the dependencies []", f) &&
                occursin("has [SHA]", f) for f in found
        )
        @test any(occursin("version 0.0.9", f) && occursin("has 0.1.0", f) for f in found)
    end
end

@testset "a path that has no Project.toml is named" begin
    mktempdir() do dir
        proj = fixture(dir; listed = ["SHA"])
        rm(joinpath(dir, "pkgA", "Project.toml"))
        found = Manifests.problems(joinpath(proj, "Manifest.toml"))
        @test length(found) == 1 && occursin("no Project.toml", only(found))
    end
end

@testset "every tracked manifest of this repository is current" begin
    @test Manifests.check()
end

@testset "the precommit runs the step manifests" begin
    @test first(Dev.Checks.Precommit.run_one(:manifests)) == "ok"
end

@testset "the CI step packages fails when a package cannot precompile" begin
    julia = Base.julia_cmd().exec[1]
    mktempdir() do dir
        # stale: PkgA needs SHA, the entry lists none
        proj = fixture(dir; listed = String[])
        cmd = CiRun.instantiate_command(julia, "x")
        # the same command, on this project instead of a folder of the repository
        cmd[3] = "--project=" * proj
        out = IOBuffer()
        failing = run(pipeline(ignorestatus(Cmd(cmd)); stdout = out, stderr = out))
        @test failing.exitcode != 0
        # the repair: resolve, then the same command passes
        run(
            pipeline(
                `$julia --startup-file=no --project=$proj -e "using Pkg; Pkg.resolve()"`;
                stdout = devnull, stderr = devnull),
        )
        fixed = run(pipeline(ignorestatus(Cmd(cmd)); stdout = out, stderr = out))
        @test fixed.exitcode == 0
    end
end

end
