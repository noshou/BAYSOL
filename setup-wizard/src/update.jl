# SPDX-License-Identifier: GPL-3.0-or-later

# The logic of the update step of the setup wizard: the newest release, its installer for
# this system, the checksum file and the verified download. It reads no file of the
# installed bundle and removes nothing. Every network and file access is a keyword
# argument, so the tests run offline. It uses only the standard library (`Downloads`,
# `SHA`).

import Downloads
using SHA: sha256

# the repository that publishes the releases, and its newest release (not a draft)
const RELEASE_REPO = "noshou/BAYSOL"
const RELEASE_API = "https://api.github.com/repos/$RELEASE_REPO/releases/latest"
# the name that the requests send, and the media type that the API answers
const USER_AGENT = "BAYSOL-setup-wizard"
const API_ACCEPT = "application/vnd.github+json"
# the seconds a release request may take; a download has no limit of its own
const API_TIMEOUT = 30
# the tags of the build jobs (draft releases of the CI): never an update
const BUILD_TAG_PREFIX = "build-"
# the checksum file that every release holds next to its installers
const CHECKSUM_FILE = "SHA256SUMS"
# the start of the installer file names, and the folder name and extension of each system
const PACKAGE_NAME = "baysol"
const PACKAGE_FILES = Dict(
    :linux => ("linux", "run"),
    :macos => ("macos", "dmg"),
    :windows => ("windows", "exe"),
)
# the processor names of the installer file names (`Platform.arch()` symbols as keys)
const ARCH_NAMES = Dict(:aarch64 => "arm64", :x86_64 => "x64")
# a version: three numbers, the first with a `v` or not
const VERSION_PATTERN = r"^v?(\d+)\.(\d+)\.(\d+)$"
# one line of `sha256sum` output: the hash, a space, a space or `*`, then the name
const CHECKSUM_LINE = r"^([0-9a-fA-F]{64}) [ *](.+)$"
# the bytes of JSON white space, the escape characters and the literal words
const JSON_WHITESPACE = (0x20, 0x09, 0x0a, 0x0d)
const JSON_ESCAPES = Dict{UInt8,UInt8}(
    UInt8('"') => UInt8('"'),
    UInt8('\\') => UInt8('\\'),
    UInt8('/') => UInt8('/'),
    UInt8('b') => 0x08,
    UInt8('f') => 0x0c,
    UInt8('n') => 0x0a,
    UInt8('r') => 0x0d,
    UInt8('t') => 0x09,
)
const JSON_LITERALS = ("true" => true, "false" => false, "null" => nothing)
const JSON_NUMBER_BYTES = Set(codeunits("-+.0123456789eE"))

"One file of a release: its `name`, its download `url` and its `size` in bytes."
struct Asset
    name::String
    url::String
    size::Int
end

"A published release: its `tag`, its `version` and its `assets`."
struct Release
    tag::String
    version::NTuple{3,Int}
    assets::Vector{Asset}
end

"""
An update step that failed: a download, a checksum that does not match or a missing file.
"""
struct UpdateError <: Exception
    message::String
end

Base.showerror(io::IO, err::UpdateError) = print(io, "update: ", err.message)

"""
    parseVersion(text) -> NTuple{3,Int}

Reads a version such as `v0.7.0` or `0.7.0`. The `v` is optional.

# Returns
The major, minor and patch numbers.

# Exceptions
An `ArgumentError` when `text` is not three numbers separated by dots.
"""
function parseVersion(text::AbstractString)::NTuple{3,Int}
    m = match(VERSION_PATTERN, strip(text))
    m === nothing && throw(ArgumentError("Not a version: $(repr(text)). Use v0.7.0."))
    return (parse(Int, m[1]), parse(Int, m[2]), parse(Int, m[3]))
end

# a version as numbers: a tuple as it is, a text read by `parseVersion`
_version(v::NTuple{3,Int}) = v
_version(v::AbstractString) = parseVersion(v)

"""
    isNewer(latest, current) -> Bool

Whether the version `latest` is newer than `current`. Each argument is a text or a tuple.

# Returns
`true` when `latest` is a higher version, else `false`. A same or older version gives
`false`.

# Exceptions
An `ArgumentError` when an argument is not a version.
"""
isNewer(latest, current)::Bool = _version(latest) > _version(current)

"""
    parseChecksums(text) -> Dict{String,String}

Reads the lines of a `sha256sum` file. The lines are `<hex>  <name>` or `<hex> *<name>`.

# Returns
A dictionary from each file name to its lowercase SHA-256 hex text. Other lines are
skipped.

# Exceptions
None.
"""
function parseChecksums(text::AbstractString)::Dict{String,String}
    sums = Dict{String,String}()
    for line in split(text, '\n')
        m = match(CHECKSUM_LINE, rstrip(line, ['\r']))
        m === nothing && continue
        sums[String(m[2])] = lowercase(m[1])
    end
    return sums
end

# the body of a web address, as text (the API answer; a time limit applies)
function _httpText(url::AbstractString)::String
    buf = IOBuffer()
    Downloads.download(url, buf;
        headers = ["User-Agent" => USER_AGENT,
            "Accept" => API_ACCEPT], timeout = API_TIMEOUT)
    return String(take!(buf))
end

# the file at a web address, written to `path` (a download has no time limit)
function _downloadFile(url::AbstractString, path::AbstractString)::Nothing
    Downloads.download(url, path; headers = ["User-Agent" => USER_AGENT])
    return nothing
end

"""
    latestRelease(; fetch = _httpText) -> Union{Release,Nothing}

Reads the newest release of BAYSOL from the GitHub API. A draft or a `build-` tag is never
returned.

# Returns
The `Release`, or `nothing` when the request fails, the answer is not a release or the
tag is a build tag.

# Exceptions
None. A network error gives `nothing`.
"""
function latestRelease(; fetch = _httpText)::Union{Release,Nothing}
    try
        return _release(fetch(RELEASE_API))
    catch err
        err isa InterruptException && rethrow()
        return nothing
    end
end

# the `Release` of the text of one API answer, or `nothing`
function _release(text::AbstractString)::Union{Release,Nothing}
    try
        data = _parseJson(text)
        data isa AbstractDict || return nothing
        get(data, "draft", false) === true && return nothing
        tag = get(data, "tag_name", nothing)
        (tag isa AbstractString && !startswith(tag, BUILD_TAG_PREFIX)) || return nothing
        version = parseVersion(tag)
        listed = get(data, "assets", Any[])
        listed isa AbstractVector || (listed = Any[])
        assets = Asset[]
        for item in listed
            item isa AbstractDict || continue
            name = get(item, "name", nothing)
            url = get(item, "browser_download_url", nothing)
            size = get(item, "size", 0)
            (name isa AbstractString && url isa AbstractString) || continue
            bytes = size isa Integer ? Int(size) : 0
            push!(assets, Asset(String(name), String(url), bytes))
        end
        return Release(String(tag), version, assets)
    catch err
        err isa InterruptException && rethrow()
        return nothing
    end
end

"""
    installerAsset(release; os = Platform.os(), arch = Platform.arch())

Finds the installer of `release` for the system `os` and `arch`, and the checksum file.
The name is `baysol-<version>-<os>-<arch>.<ext>`, as `bysl pkg` and the CI write it. The
extension is `run` on Linux, `exe` on Windows and `dmg` on macOS. The processor is `arm64`
or `x64`.

# Returns
A `NamedTuple` with the fields `installer` and `checksums`, both an `Asset`.

# Exceptions
An `ArgumentError` when the system or the processor has no installer name. An
`UpdateError` when the release has no installer for the system or no `SHA256SUMS`.
"""
function installerAsset(release::Release; os::Symbol = Platform.os(),
    arch::Symbol = Platform.arch())
    name = _installerName(release.version, os, arch)
    installer = _findAsset(release, name)
    installer === nothing &&
        throw(UpdateError("no installer $name in release $(release.tag)"))
    sums = _findAsset(release, CHECKSUM_FILE)
    sums === nothing &&
        throw(UpdateError("no $CHECKSUM_FILE in release $(release.tag)"))
    return (; installer, checksums = sums)
end

# the file name of the installer of a version, a system and a processor
function _installerName(version::NTuple{3,Int}, os::Symbol, arch::Symbol)::String
    haskey(PACKAGE_FILES, os) || throw(ArgumentError("No installer for system $os."))
    haskey(ARCH_NAMES, arch) || throw(ArgumentError("No installer for processor $arch."))
    osName, ext = PACKAGE_FILES[os]
    return "$PACKAGE_NAME-$(join(version, '.'))-$osName-$(ARCH_NAMES[arch]).$ext"
end

# the asset of `release` with the name `name`, or `nothing`
function _findAsset(release::Release, name::AbstractString)::Union{Asset,Nothing}
    i = findfirst(a -> a.name == name, release.assets)
    return i === nothing ? nothing : release.assets[i]
end

# the SHA-256 hex text of the file `path`
_sha256File(path::AbstractString)::String = open(io -> bytes2hex(sha256(io)), path, "r")

# the files of `files` that exist now are removed; the others are skipped
function _removeFiles(files::Vector{String})::Nothing
    for f in files
        isfile(f) && rm(f; force = true)
    end
    return nothing
end

"""
    downloadVerified(release, dir; download = _downloadFile, os = Platform.os(),
        arch = Platform.arch()) -> String

Downloads the installer and `SHA256SUMS` of `release` into `dir`. Then checks the SHA-256
of the installer against the checksum file. The installed bundle is not read or changed.

# Returns
The path of the verified installer file in `dir`.

# Exceptions
An `UpdateError` when a download fails or the checksum does not match. Then the two files
that this function wrote in `dir` are removed. The errors of [`installerAsset`](@ref)
pass on when the release has no installer for the system.
"""
function downloadVerified(release::Release, dir::AbstractString;
    download = _downloadFile, os::Symbol = Platform.os(),
    arch::Symbol = Platform.arch())::String
    found = installerAsset(release; os, arch)
    name = found.installer.name
    mkpath(dir)
    installer = joinpath(dir, name)
    sums = joinpath(dir, CHECKSUM_FILE)
    made = String[]
    try
        for (asset, file) in ((found.checksums, sums), (found.installer, installer))
            push!(made, file)
            download(asset.url, file)
        end
    catch err
        _removeFiles(made)
        err isa InterruptException && rethrow()
        throw(UpdateError("download of $name failed: $(sprint(showerror, err))"))
    end
    problem = _checkProblem(installer, sums, name)
    if problem !== nothing
        _removeFiles(made)
        throw(UpdateError(problem))
    end
    return installer
end

# the reason the installer `file` fails its checksum, or `nothing` when it passes
function _checkProblem(file::AbstractString, sums::AbstractString,
    name::AbstractString)::Union{String,Nothing}
    expected = get(parseChecksums(read(sums, String)), name, nothing)
    expected === nothing && return "$CHECKSUM_FILE has no line for $name."
    actual = _sha256File(file)
    actual == expected && return nothing
    return "checksum of $name does not match: expected $expected, got $actual."
end

"""
    updateAvailable(current; fetch = _httpText, os = Platform.os(),
        arch = Platform.arch()) -> Union{Release,Nothing}

Asks for the newest release and returns it only when an update can be installed. The
release must be newer than `current`, and it must hold the installer of the system and
`SHA256SUMS`. The check is silent: it never throws and never prints. A same or older
release, a missing installer and an offline check all give `nothing`. A downgrade is not
offered.

# Returns
The newer `Release`, or `nothing` for every other case.

# Exceptions
None. Every error gives `nothing`. An `InterruptException` still passes on.
"""
function updateAvailable(current; fetch = _httpText, os::Symbol = Platform.os(),
    arch::Symbol = Platform.arch())::Union{Release,Nothing}
    try
        release = latestRelease(; fetch)
        release === nothing && return nothing
        isNewer(release.version, current) || return nothing
        installerAsset(release; os, arch)
        return release
    catch err
        err isa InterruptException && rethrow()
        return nothing
    end
end

# ---------------------------------------------------------------------------------------
# A small JSON reader for the answers of the GitHub API (the standard library has none).
# It reads objects, arrays, strings, numbers and the words true, false and null.
# ---------------------------------------------------------------------------------------

"""
    _parseJson(text) -> Any

Reads one JSON value of `text`. Objects are `Dict{String,Any}`, arrays are `Vector{Any}`.
Surrogate pairs of `\\u` escapes are not joined.

# Returns
The value that the text holds.

# Exceptions
An `ArgumentError` when the text is not valid JSON.
"""
function _parseJson(text::AbstractString)
    b = Vector{UInt8}(codeunits(text))
    value, j = _jsonValue(b, _skipWs(b, 1))
    _skipWs(b, j) > length(b) || throw(ArgumentError("Text after the JSON value."))
    return value
end

# the byte at `j`, or a zero byte past the end (it matches no token)
_at(b::Vector{UInt8}, j::Int)::UInt8 = j <= length(b) ? b[j] : 0x00

# the position after the white space that starts at `i`
function _skipWs(b::Vector{UInt8}, i::Int)::Int
    while i <= length(b) && b[i] in JSON_WHITESPACE
        i += 1
    end
    return i
end

# the value that starts at `i`, and the position after it
function _jsonValue(b::Vector{UInt8}, i::Int)
    c = _at(b, i)
    c == UInt8('{') && return _jsonObject(b, i)
    c == UInt8('[') && return _jsonArray(b, i)
    c == UInt8('"') && return _jsonString(b, i)
    for (word, value) in JSON_LITERALS
        n = ncodeunits(word)
        i + n - 1 <= length(b) && String(b[i:(i+n-1)]) == word && return (value, i + n)
    end
    return _jsonNumber(b, i)
end

# the number that starts at `i`, and the position after it
function _jsonNumber(b::Vector{UInt8}, i::Int)
    j = i
    while j <= length(b) && b[j] in JSON_NUMBER_BYTES
        j += 1
    end
    text = String(b[i:(j-1)])
    isempty(text) && throw(ArgumentError("JSON value expected at byte $i."))
    value = occursin(r"[.eE]", text) ? parse(Float64, text) : parse(Int, text)
    return (value, j)
end

# the string that starts at the quote `i`, and the position after its closing quote
function _jsonString(b::Vector{UInt8}, i::Int)
    out = IOBuffer()
    j = i + 1
    while true
        j > length(b) && throw(ArgumentError("JSON string not closed at byte $i."))
        c = b[j]
        if c == UInt8('"')
            return (String(take!(out)), j + 1)
        elseif c == UInt8('\\')
            e = _at(b, j + 1)
            if e == UInt8('u')
                j + 5 > length(b) && throw(ArgumentError("Bad escape at byte $j."))
                code = parse(UInt32, String(b[(j+2):(j+5)]); base = 16)
                write(out, string(Char(code)))
                j += 6
            else
                haskey(JSON_ESCAPES, e) || throw(ArgumentError("Bad escape at byte $j."))
                write(out, JSON_ESCAPES[e])
                j += 2
            end
        else
            write(out, c)
            j += 1
        end
    end
end

# the object that starts at `i`, and the position after its closing brace
function _jsonObject(b::Vector{UInt8}, i::Int)
    obj = Dict{String,Any}()
    j = _skipWs(b, i + 1)
    _at(b, j) == UInt8('}') && return (obj, j + 1)
    while true
        _at(b, j) == UInt8('"') || throw(ArgumentError("JSON key expected at byte $j."))
        key, j = _jsonString(b, j)
        j = _skipWs(b, j)
        _at(b, j) == UInt8(':') || throw(ArgumentError("':' expected at byte $j."))
        value, j = _jsonValue(b, _skipWs(b, j + 1))
        obj[key] = value
        j = _skipWs(b, j)
        c = _at(b, j)
        c == UInt8('}') && return (obj, j + 1)
        c == UInt8(',') || throw(ArgumentError("',' or '}' expected at byte $j."))
        j = _skipWs(b, j + 1)
    end
end

# the array that starts at `i`, and the position after its closing bracket
function _jsonArray(b::Vector{UInt8}, i::Int)
    items = Any[]
    j = _skipWs(b, i + 1)
    _at(b, j) == UInt8(']') && return (items, j + 1)
    while true
        value, j = _jsonValue(b, _skipWs(b, j))
        push!(items, value)
        j = _skipWs(b, j)
        c = _at(b, j)
        c == UInt8(']') && return (items, j + 1)
        c == UInt8(',') || throw(ArgumentError("',' or ']' expected at byte $j."))
        j += 1
    end
end
