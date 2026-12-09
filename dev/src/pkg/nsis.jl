# SPDX-License-Identifier: LGPL-3.0-or-later

# The NSIS compiler of the Windows installer: the one found, else the pinned version
# downloaded once and checked against its SHA-256 before anything in it runs.

using Downloads
using SHA: sha256

"The NSIS version the Windows installer is built with (pinned, see `NSIS_SHA256`)."
const NSIS_VERSION = "3.13"

"The SourceForge download host of the NSIS project."
const NSIS_HOST = "https://downloads.sourceforge.net/project/nsis"

"The official portable archive of `NSIS_VERSION` (the SourceForge download link)."
const NSIS_URL = "$NSIS_HOST/NSIS%203/$NSIS_VERSION/nsis-$NSIS_VERSION.zip"

"The SHA-256 of `nsis-3.13.zip` as SourceForge serves it (checked before it is unpacked)."
const NSIS_SHA256 = "ba63dffc4410ee89193e1cb5a41989991bd77c61068da17e3156d136b7b0b3d8"

"The archive's file name, and the compiler in it (the zip has one top folder)."
const NSIS_ARCHIVE = "nsis-$NSIS_VERSION.zip"
const NSIS_PROGRAM = joinpath("nsis-$NSIS_VERSION", "makensis.exe")

"""
    nsis_store() -> String

The folder that keeps the downloaded NSIS: `tools/nsis-<version>` in the tool cache
(`Platform.cache_dir`). It is kept between builds, and it is not in the manifest that
`bysl cache clear` removes.
"""
nsis_store()::String = joinpath(Platform.cache_dir(), "tools", "nsis-" * NSIS_VERSION)

"The SHA-256 of the file `path` as hex."
nsis_file_sha256(path::AbstractString)::String =
    open(io -> bytes2hex(sha256(io)), path, "r")

"Downloads `url` to the file `dest` (redirects followed)."
nsis_fetch(url::AbstractString, dest::AbstractString) = Downloads.download(url, dest)

"Unpacks the archive `zip` into the new folder `dest` with 7-Zip (`find_7z`)."
function nsis_unpack(zip::AbstractString, dest::AbstractString)
    seven = find_7z()
    seven === nothing && fail(WHO, "no 7-Zip to unpack $(basename(zip)) (bysl deps)")
    mkpath(dest)
    success(`$seven x -y -o$dest $zip`) ||
        fail(WHO, "7-Zip did not unpack $(basename(zip))")
    return dest
end

"""
    ensure_makensis(system = Platform.os(); find = find_makensis, store = nsis_store(),
        fetch = nsis_fetch, unpack = nsis_unpack, url = NSIS_URL,
        expected = NSIS_SHA256) -> Union{String,Nothing}

The `makensis` the Windows installer is built with. A `makensis` that `find()` finds wins,
and nothing is downloaded. Otherwise, on Windows only (`nothing` on every other system),
the pinned archive is fetched into `store` (`fetch(url, file)`, into a partial file
first). Its SHA-256 is checked against `expected`: a failed download or a wrong sum removes
what was written and fails, so nothing of the archive is unpacked or run before the sum
matches. The archive is unpacked into a folder of its own (`unpack(zip, folder)`) and the
compiler there is returned. An archive and an unpacked folder that are already there are
reused; the archive's sum is checked again each time.

# Exceptions
`ToolError` when the archive cannot be fetched, its sum differs, or it does not unpack.
"""
function ensure_makensis(
    system::Symbol = Platform.os();
    find = find_makensis,
    store::AbstractString = nsis_store(),
    fetch = nsis_fetch,
    unpack = nsis_unpack,
    url::AbstractString = NSIS_URL,
    expected::AbstractString = NSIS_SHA256,
)::Union{String,Nothing}
    found = find()
    found === nothing || return String(found)
    system === :windows || return nothing
    mkpath(store)
    zip = joinpath(store, NSIS_ARCHIVE)
    downloaded = false
    if !(isfile(zip) && nsis_file_sha256(zip) == expected)
        rm(zip; force = true)
        part = zip * ".part"
        rm(part; force = true)
        try
            fetch(url, part)
        catch e
            rm(part; force = true)
            fail(
                WHO,
                "cannot download NSIS $NSIS_VERSION from $url " *
                "($(sprint(showerror, e))): install NSIS (winget install NSIS.NSIS) " *
                "or set BAYSOL_MAKENSIS to a makensis.exe",
            )
        end
        got = isfile(part) ? nsis_file_sha256(part) : "nothing"
        if got != expected
            rm(part; force = true)
            fail(
                WHO,
                "the NSIS download has SHA-256 $got, not the pinned $expected: " *
                "removed, nothing was unpacked",
            )
        end
        mv(part, zip; force = true)
        downloaded = true
    end
    folder = joinpath(store, "unpacked")
    program = joinpath(folder, NSIS_PROGRAM)
    if downloaded || !isfile(program)
        tmp = joinpath(store, "unpacking")
        rm(tmp; recursive = true, force = true)
        rm(folder; recursive = true, force = true)
        unpack(zip, tmp)
        isfile(joinpath(tmp, NSIS_PROGRAM)) ||
            fail(WHO, "$NSIS_ARCHIVE holds no $NSIS_PROGRAM")
        mv(tmp, folder)
    end
    return program
end
