# SPDX-License-Identifier: GPL-3.0-or-later

"""
Resolve a protein structure from a local file, a bare RCSB PDB ID, or a URL into one
canonical mmCIF (`.cif`) file. Every other module reads that `.cif`. A `.pdb` is converted
to mmCIF here, and nowhere else ([`pdbToCif`](@ref)). Callers who need the parsed Molecule
pass the resulting path to [`loadMolecule`](@ref).
"""

using BioStructures: BioStructures, MMCIFFormat, hydrogenselector, collectatoms
using Downloads: Downloads
using SHA: SHA

"""
Raised for any failure resolving/converting a structure source:
a bad or nonexistent local path, an unrecognized extension, a failed fetch/download,
or a file that cannot be parsed or written.
"""
struct StructureSourceError <: Exception
    msg::String
end
Base.showerror(io::IO, e::StructureSourceError) = print(io, "StructureSourceError: ", e.msg)

"""
Where to obtain a protein structure from. One concrete subtype per input
shape; [`resolveStruct`](@ref) dispatches on it to produce a canonical,
cached local .cif path.
"""
abstract type StructureSource end

"""
A structure already on local disk, at path. A .cif/.mmcif path is used in place,
with no copy and no change. A .pdb path is converted to mmCIF ([`pdbToCif`](@ref))
in [`_storeDir`](@ref), as `<stem>_<tag>.cif`, the tag being that of the content
([`fileTag`](@ref)): the same text gives the same file, an edited file a new one.
"""
struct LocalPathSource <: StructureSource
    path::String
end

"""
A structure identified by its 4-character RCSB PDB ID, e.g. "1CRN". The mmCIF file is
fetched from the RCSB and stored in [`_storeDir`](@ref) under the uppercased ID, as it
is. A repeat request trusts an existing file and skips fetching, with no re-verification.
That is safe only because a real RCSB ID always refers to the same content.
"""
struct PDBIDSource <: StructureSource
    id::String
end

"""
A structure at an arbitrary URL, in legacy .pdb or mmCIF format. The format is sniffed
from the downloaded content, not the URL. It is stored in [`_storeDir`](@ref) as
`<id>.cif` under the caller-supplied id (an mmCIF as it is, a .pdb converted). The id is
never derived from the URL, since there is no safe, unique way to do that. Every call
re-downloads, and compares the result byte for byte with any existing file under the id.
Identical content reuses it. Different content under the same id is a collision and raises
[`StructureSourceError`](@ref).
"""
struct URLSource <: StructureSource
    url::String
    id::String

    function URLSource(url::AbstractString, id::AbstractString)
        isempty(id) && throw(StructureSourceError("URLSource id must not be empty"))
        return new(url, id)
    end
end

"""
The frames that the scaffold chain built, as `.cif` files that
hold their hydrogens, so a fit adds none. More than one path
is an ensemble: the fit takes the mean of their intensities.
"""
struct _FrameSource <: StructureSource
    paths::Vector{String}
end

"Whether the file of `source` holds the hydrogens that a fit takes."
_carriesHydrogens(source::StructureSource)::Bool = source isa _FrameSource

"""
The selector of the atoms the hydrogenation takes for `model`:
[`_modelSelector`](@ref) without hydrogens. It keeps heavy atoms of standard
residues and of nucleotides, including modified ones that are HETATM records
(BioStructures' `heavyatomselector` would drop those). It also keeps every other
non-water HETATM group ([`KEEP_LIGANDS`](@ref)). Waters and hydrogens are dropped.
"""
function _canonicalSelector(model)
    keep = _modelSelector(model)
    return at -> keep(at) && !hydrogenselector(at)
end

"""
Whether a fit without added hydrogens keeps the hydrogens that the file of `source` holds
for `model`. It does for the first model of a local `.pdb` or `.ent`, as it always did. A
`.cif`, a PDB ID, a URL and a later model lose them. This keeps every scattering model as it
was before the `.cif` became the canonical format ([`resolveStruct`](@ref)).

# Returns
- `Bool`.

# Exceptions
- none.
"""
_keepsFileHydrogens(source::StructureSource, model::Integer)::Bool =
    _carriesHydrogens(source) || (
        source isa LocalPathSource && model == 1 &&
        lowercase(splitext(source.path)[2]) in (".pdb", ".ent")
    )

"""
    resolveStruct(source::StructureSource; model = 1) -> String

Resolve `source` to an absolute path of a canonical mmCIF file. The file holds the
model `model`: a `.cif` with one model, or the first, is used as it is. A `.pdb` is
converted ([`pdbToCif`](@ref)) to `<stem>_<tag>.cif` in [`_storeDir`](@ref). Nothing is
taken out: the file keeps its waters, hydrogens, ligands, alternate locations and all
its metadata. What the model loads ([`loadMolecule`](@ref)) and what the hydrogenation
takes ([`resolveHydrogens`](@ref BAYSOL.Hydrogenator.resolveHydrogens)) is chosen
later. See [`StructureSource`](@ref) and its subtypes for per-variant behaviour.

`model` picks the model of a multi-model structure (an NMR ensemble), counted from 1 in
order of appearance, whatever its number. A later model is written to its own file in the
store, `<stem>_model<k>_<tag>.cif`, with the rows of that model only and every other field
of the file as it is.

# Returns
- The path of the .cif.

# Exceptions
- [`StructureSourceError`](@ref): a missing file, an unrecognised extension, a failed fetch,
    parse or write, or a `model` that is below 1 or above the number of models.
"""
function resolveStruct end

"""
The `.cif` at `path` for the model `model`: `path` itself for the first model, else the
file `<stem>_model<k>_<tag>.cif` of that model's rows in [`_storeDir`](@ref).

# Exceptions
- [`StructureSourceError`](@ref): `model` is below 1 or above the number of models of the
    file, or the file cannot be read.
"""
function _cifModel(path::AbstractString, model::Integer)::String
    model >= 1 || throw(StructureSourceError("model must be at least 1, got $model"))
    d = readCif(path)
    model == 1 && return String(path)
    rows = modelRows(d, model)
    isempty(rows) && throw(
        StructureSourceError(
            "model $model was asked for but \"$(basename(path))\" has " *
            "$(modelCount(d)) model(s)"),
    )
    tmp = mktempdir()
    try
        tmpFile = joinpath(tmp, "model.cif")
        writeCif(tmpFile, selectRows(d, rows))
        stem = splitext(basename(path))[1]
        dest = joinpath(_storeDir(), "$(stem)_model$(model)_$(fileTag(tmpFile)).cif")
        isfile(dest) || mv(tmpFile, dest)
        return dest
    finally
        rm(tmp; recursive = true, force = true)
    end
end

"""
Convert the `.pdb` at `pdbPath` to mmCIF in [`_storeDir`](@ref), as `<stem>_<tag>.cif` (the
tag of the converted content). An existing file of that name is reused.

# Returns
The path of the stored `.cif`.

# Exceptions
- [`StructureSourceError`](@ref): the `.pdb` cannot be read or has no atom record.
"""
function _storePdbAsCif(pdbPath::AbstractString)::String
    tmp = mktempdir()
    try
        tmpFile = joinpath(tmp, "converted.cif")
        pdbToCif(pdbPath, tmpFile)
        stem = splitext(basename(pdbPath))[1]
        dest = joinpath(_storeDir(), "$(stem)_$(fileTag(tmpFile)).cif")
        isfile(dest) || mv(tmpFile, dest)
        return dest
    finally
        rm(tmp; recursive = true, force = true)
    end
end

function resolveStruct(source::LocalPathSource; model::Integer = 1)::String
    path = source.path
    isfile(path) || throw(StructureSourceError("no such file: $path"))
    model >= 1 || throw(StructureSourceError("model must be at least 1, got $model"))
    ext = lowercase(splitext(path)[2])
    if ext == ".pdb" || ext == ".ent"
        return _cifModel(_storePdbAsCif(abspath(path)), model)
    elseif isCifPath(path)
        return _cifModel(abspath(path), model)
    else
        throw(
            StructureSourceError(
                "unrecognized structure file extension \"$ext\" for \"$path\"; " *
                "expected .pdb, .cif, or .mmcif",
            ),
        )
    end
end

function resolveStruct(source::PDBIDSource; model::Integer = 1)::String
    id = uppercase(source.id)
    model >= 1 || throw(StructureSourceError("model must be at least 1, got $model"))
    existing = joinpath(_storeDir(), id * ".cif")
    if !isfile(existing)   # presence trusted outright, no re-fetch
        tmpdir = mktempdir()
        try
            local raw
            try
                raw = BioStructures.downloadpdb(id; dir = tmpdir, format = MMCIFFormat)
            catch e
                throw(
                    StructureSourceError(
                        "failed fetching PDB ID \"$id\": $(sprint(showerror, e))"),
                )
            end
            readCif(raw)   # a file that does not parse is never stored
            mv(raw, existing; force = true)
        finally
            rm(tmpdir; recursive = true, force = true)
        end
    end
    return _cifModel(existing, model)
end

resolveStruct(source::_FrameSource; model::Integer = 1)::String =
    resolveStruct(LocalPathSource(first(source.paths)); model)

"""
Heuristic mmCIF/legacy-PDB sniff on downloaded content, per PDBTools.jl's
documented approach: the literal `loop_` keyword appears in mmCIF but not
legacy PDB. Not a guarantee; an unusual server response could defeat it.

# Returns
`true` for mmCIF, `false` for legacy PDB.
"""
function _isCifContent(path::AbstractString)::Bool
    for line in eachline(path)
        occursin("loop_", line) && return true
    end
    return false
end

function resolveStruct(source::URLSource; model::Integer = 1)::String
    url = source.url
    model >= 1 || throw(StructureSourceError("model must be at least 1, got $model"))
    dest = joinpath(_storeDir(), source.id * ".cif")

    tmpdir = mktempdir()
    try
        raw = joinpath(tmpdir, "download")
        candidate = joinpath(tmpdir, source.id * ".cif")
        try
            Downloads.download(url, raw)
            if _isCifContent(raw)
                readCif(raw)   # a file that does not parse is never stored
                mv(raw, candidate)
            else
                pdbToCif(raw, candidate)
            end
        catch e
            e isa StructureSourceError && rethrow()
            throw(
                StructureSourceError(
                    "failed fetching/parsing URL \"$url\": $(sprint(showerror, e))",
                ),
            )
        end
        if !isfile(dest)
            mv(candidate, dest)
        elseif read(candidate) != read(dest)
            throw(
                StructureSourceError(
                    "name \"$(source.id)\" already refers to different stored content " *
                    "at \"$dest\"; remove the stale file or use a different name/id"),
            )
        end
    finally
        rm(tmpdir; recursive = true, force = true)
    end
    return _cifModel(dest, model)
end
