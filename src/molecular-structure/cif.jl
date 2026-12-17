# SPDX-License-Identifier: GPL-3.0-or-later

# The canonical structure format: mmCIF. This file reads a `.cif` into a dictionary, picks
# its rows (a model, some chains), and gives the scans of the checks and the loader the
# same view of a `.cif` as they have of a `.pdb`. A `.pdb` never goes further than
# [`resolveStruct`](@ref): it is converted to a `.cif` there ([`pdbToCif`](@ref)).

using BioStructures: MMCIFDict, writemmcif
using SHA: SHA

"The file extensions of an mmCIF file, in lower case."
const CIF_EXTENSIONS = (".cif", ".mmcif")

"""
The values of an mmCIF dictionary that stand for "no value" (`?` unknown, `.` not
applicable).
"""
const CIF_MISSING = ("?", ".")

"""
How many hexadecimal digits of the SHA-256 of a file's bytes make the tag in the names of
stored and cached files.
"""
const CIF_TAG_DIGITS = 8

"""
Whether `path` names an mmCIF file, by its extension ([`CIF_EXTENSIONS`](@ref)).

# Returns
`true` for `.cif` and `.mmcif`, in any letter case.
"""
isCifPath(path::AbstractString)::Bool = lowercase(splitext(path)[2]) in CIF_EXTENSIONS

"""
The tag of the file at `path` for the names of stored and cached files: the first
[`CIF_TAG_DIGITS`](@ref) hexadecimal digits of the SHA-256 of its bytes. A file that
changes gets another tag, so a cache never serves the old content.

# Returns
The tag, a `String`.

# Exceptions
- `SystemError`: `path` cannot be read.
"""
fileTag(path::AbstractString)::String =
    first(bytes2hex(open(SHA.sha256, path)), CIF_TAG_DIGITS)

# The last dictionary read, with the file's identity: the checks of one run read the same
# `.cif` several times, and a parse of a large file takes seconds.
const _CIF_MEMO = Ref{Union{Nothing,Tuple{String,Int,Float64,MMCIFDict}}}(nothing)
const _CIF_MEMO_LOCK = ReentrantLock()

"""
Read the mmCIF file at `path` into a dictionary. The result is shared between calls (the
last file read is kept, as long as its size and modification time do not change): **do not
change it**. Build a new dictionary with [`selectRows`](@ref) instead.

# Returns
`BioStructures.MMCIFDict`, field name to the vector of its values.

# Exceptions
- [`StructureSourceError`](@ref): the file cannot be read or parsed, or it has no
    `_atom_site` loop.
"""
function readCif(path::AbstractString)::MMCIFDict
    abs = abspath(path)
    isfile(abs) || throw(StructureSourceError("no such file: $abs"))
    st = stat(abs)
    @lock _CIF_MEMO_LOCK begin
        memo = _CIF_MEMO[]
        memo !== nothing && memo[1] == abs && memo[2] == st.size && memo[3] == st.mtime &&
            return memo[4]
    end
    local d
    try
        d = MMCIFDict(abs)
    catch e
        throw(
            StructureSourceError("failed parsing mmCIF \"$abs\": $(sprint(showerror, e))"),
        )
    end
    haskey(d, "_atom_site.id") ||
        throw(StructureSourceError("\"$abs\" has no _atom_site loop (no atom records)"))
    @lock _CIF_MEMO_LOCK _CIF_MEMO[] = (abs, Int(st.size), st.mtime, d)
    return d
end

"""
Write the dictionary `d` to `path` as mmCIF, through a temporary file in the same folder, so
a reader sees the whole file or none.

# Returns
`path`.

# Exceptions
- [`StructureSourceError`](@ref): the file cannot be written.
"""
function writeCif(path::AbstractString, d::MMCIFDict)::String
    tmp = path * ".tmp." * string(getpid())
    try
        writemmcif(tmp, d)
        mv(tmp, path; force = true)
    catch e
        rm(tmp; force = true)
        throw(
            StructureSourceError("failed writing mmCIF \"$path\": $(sprint(showerror, e))"),
        )
    end
    return path
end

"The column `name` of the `_atom_site` loop of `d`, or `nothing` when `d` has none."
_site(d::MMCIFDict, name::AbstractString) = get(d, "_atom_site." * name, nothing)

"Whether the value `v` of a field stands for \"no value\" ([`CIF_MISSING`](@ref))."
_missing(v::AbstractString)::Bool = v in CIF_MISSING

"""
The value of row `i` of the column `col`, or
`default` when the column or the value is absent.
"""
function _value(col, i::Integer, default::AbstractString = "")::String
    col === nothing && return String(default)
    v = col[i]
    return _missing(v) ? String(default) : String(v)
end

"""
The first column of `names` that `d` has, in the `_atom_site` loop (`auth_*` before
`label_*`, as BioStructures reads them), or `nothing`.
"""
function _firstSite(d::MMCIFDict, names::AbstractString...)
    for n in names
        c = _site(d, n)
        c === nothing || return c
    end
    return nothing
end

"""
The row indices of the `k`-th model of `d`'s `_atom_site` loop, counted from 1 in order of
first appearance (whatever the model's number), in file order.

# Returns
`Vector{Int}`, empty when there is no `k`-th model.
"""
function modelRows(d::MMCIFDict, k::Integer = 1)::Vector{Int}
    n = length(d["_atom_site.id"])
    num = _site(d, "pdbx_PDB_model_num")
    num === nothing && return k == 1 ? collect(1:n) : Int[]
    order = String[]
    for v in num
        v in order || push!(order, v)
    end
    1 <= k <= length(order) || return Int[]
    return [i for i in 1:n if num[i] == order[k]]
end

"The number of models in the `_atom_site` loop of `d`."
function modelCount(d::MMCIFDict)::Int
    num = _site(d, "pdbx_PDB_model_num")
    return num === nothing ? 1 : length(unique(num))
end

"""
The chain key of every row of `d`: the unique id of its chain, `label_asym_id`. It tells
apart the polymer, the ligands and the waters that share one author chain id. When a file
has no `label_asym_id` the author chain id stands in for it. The key is for internal use.
Users and settings name chains by the author id ([`authChainIds`](@ref)).

# Returns
`Vector{String}`, one key per row of the loop.
"""
function chainKeys(d::MMCIFDict)::Vector{String}
    label = _site(d, "label_asym_id")
    auth = _site(d, "auth_asym_id")
    n = length(d["_atom_site.id"])
    return [
        begin
            k = _value(label, i)
            isempty(k) ? _value(auth, i, "A") : k
        end for i in 1:n
    ]
end

"""
The author chain id of every row of `d`, `auth_asym_id` (`label_asym_id` when the file has
no author id). This is the id a person knows from the `.pdb` of the structure.
"""
function authChainIds(d::MMCIFDict)::Vector{String}
    auth = _site(d, "auth_asym_id")
    label = _site(d, "label_asym_id")
    n = length(d["_atom_site.id"])
    return [
        begin
            k = _value(auth, i)
            isempty(k) ? _value(label, i, "A") : k
        end for i in 1:n
    ]
end

"""
The residue number of every row of `d` as text, with its insertion code: `auth_seq_id`
(`label_seq_id` when the file has none), then the code when there is one (`10A`).
"""
function residueNumbers(d::MMCIFDict)::Vector{String}
    seq = _firstSite(d, "auth_seq_id", "label_seq_id")
    ins = _site(d, "pdbx_PDB_ins_code")
    n = length(d["_atom_site.id"])
    return [_value(seq, i) * _value(ins, i) for i in 1:n]
end

"The residue name of every row of `d`, upper case: `auth_comp_id`, else `label_comp_id`."
function residueLabels(d::MMCIFDict)::Vector{String}
    comp = _firstSite(d, "auth_comp_id", "label_comp_id")
    n = length(d["_atom_site.id"])
    return [uppercase(_value(comp, i)) for i in 1:n]
end

"The atom name of every row of `d`: `auth_atom_id`, else `label_atom_id`."
function atomLabels(d::MMCIFDict)::Vector{String}
    nm = _firstSite(d, "auth_atom_id", "label_atom_id")
    n = length(d["_atom_site.id"])
    return [_value(nm, i) for i in 1:n]
end

"The element column (`type_symbol`) of every row of `d`, upper case; empty when absent."
function elementLabels(d::MMCIFDict)::Vector{String}
    el = _site(d, "type_symbol")
    n = length(d["_atom_site.id"])
    return [uppercase(_value(el, i)) for i in 1:n]
end

"""
The alternate-location id of every row of `d` as a `Char`, a blank for none. The key of a
duplicate-atom test.
"""
function altLocations(d::MMCIFDict)::Vector{Char}
    alt = _site(d, "label_alt_id")
    n = length(d["_atom_site.id"])
    return [(v = _value(alt, i); isempty(v) ? ' ' : first(v)) for i in 1:n]
end

"The number of `_atom_site` rows of `d`."
nRows(d::MMCIFDict)::Int = length(d["_atom_site.id"])

"""
A dictionary like `d` whose `_atom_site` loop holds only the rows `rows`, in that order.
Every other field is kept as it is (the metadata does not change). The dictionary `d` is
not changed.

# Returns
A new `MMCIFDict`.
"""
function selectRows(d::MMCIFDict, rows::AbstractVector{<:Integer})::MMCIFDict
    out = MMCIFDict()
    for (key, col) in d
        out[key] = startswith(key, "_atom_site.") ? col[rows] : col
    end
    return out
end

"""
The rows of `rows` (row indices of `d`) without the later copies of true duplicate atoms. A
duplicate has the same chain key, residue number with insertion code, atom name and
alternate location as an earlier row of the same model.

# Returns
`Vector{Int}`, a subset of `rows` in the same order.
"""
function dropDuplicateRows(d::MMCIFDict, rows::AbstractVector{<:Integer})::Vector{Int}
    chain = chainKeys(d)
    num = residueNumbers(d)
    name = atomLabels(d)
    alt = altLocations(d)
    seen = Set{Tuple{String,String,String,Char}}()
    keep = Int[]
    for i in rows
        key = (chain[i], num[i], name[i], alt[i])
        key in seen && continue
        push!(seen, key)
        push!(keep, i)
    end
    return keep
end

"""
A dictionary for BioStructures from the rows `rows` of `d`: the `_atom_site`
loop alone, with the chain key as the chain id (`auth_asym_id`), so chains that
share an author id and residue numbers stay apart, and a residue number that
always parses. A residue whose number is not an integer takes `label_seq_id`.

# Returns
A new `MMCIFDict` that `BioStructures.MolecularStructure` accepts.

# Exceptions
- [`StructureSourceError`](@ref): a row has no integer residue number or atom id.
"""
function loaderView(d::MMCIFDict, rows::AbstractVector{<:Integer})::MMCIFDict
    keys_ = chainKeys(d)
    auth = _site(d, "auth_seq_id")
    label = _site(d, "label_seq_id")
    out = MMCIFDict()
    for (key, col) in d
        startswith(key, "_atom_site.") && (out[key] = col[rows])
    end
    out["_atom_site.auth_asym_id"] = keys_[rows]
    seq = String[]
    for i in rows
        v = _value(auth, i)
        tryparse(Int, v) === nothing && (v = _value(label, i))
        tryparse(Int, v) === nothing && throw(
            StructureSourceError(
                "atom row $i of the mmCIF has no integer residue number " *
                "(auth_seq_id and label_seq_id)",
            ),
        )
        push!(seq, v)
    end
    out["_atom_site.auth_seq_id"] = seq
    all(v -> tryparse(Int, v) !== nothing, out["_atom_site.id"]) || throw(
        StructureSourceError(
            "the _atom_site.id column of the mmCIF has a non-integer value",
        ),
    )
    haskey(out, "_atom_site.pdbx_PDB_model_num") ||
        (out["_atom_site.pdbx_PDB_model_num"] = fill("1", length(rows)))
    return out
end

"""
The `_atom_site` rows of `path` in the shape of [`_scanAtoms`](@ref): the first model only,
every atom with its record type, atom name, alternate location, residue name, chain key,
residue number with insertion code, occupancy, B-factor and element. `lines` and `ters` are
empty: there are no text lines, and the chain keys already tell the chains apart (`block` is
always 1). `i` is the row index in the dictionary.
"""
function _scanAtomsCif(path::AbstractString)
    d = readCif(path)
    rows = modelRows(d, 1)
    chain = chainKeys(d)
    num = residueNumbers(d)
    comp = residueLabels(d)
    name = atomLabels(d)
    alt = altLocations(d)
    el = elementLabels(d)
    group = _site(d, "group_PDB")
    occ = _site(d, "occupancy")
    bfac = _site(d, "B_iso_or_equiv")
    asNum(col, i) = something(tryparse(Float64, _value(col, i)), NaN)
    Atom = @NamedTuple{
        i::Int, block::Int, record::String, name::String, alt::Char, resname::String,
        chain::String, num::String, occ::Float64, bfac::Float64, element::String,
    }
    atoms = Atom[]
    sizehint!(atoms, length(rows))
    for i in rows
        push!(
            atoms,
            (;
                i, block = 1,
                record = _value(group, i, "ATOM") == "HETATM" ? "HETATM" : "ATOM",
                name = name[i], alt = alt[i], resname = comp[i], chain = chain[i],
                num = num[i], occ = asNum(occ, i), bfac = asNum(bfac, i),
                element = el[i],
            ),
        )
    end
    return (; lines = String[], atoms, ters = Tuple{Int,Int}[])
end

"""
    keepChains(path, chains) -> String

The structure at the `.cif` `path` reduced to the chains `chains` (author ids, case counts,
of any length), for the `chains` of [`seedModel`](@ref BAYSOL.Pipeline.seedModel). With no
chains (the default) it returns `path` itself and writes nothing, so a run without the
option is the same run as before. Otherwise the rows of the first model whose author chain
id is one of `chains` (the polymer, and the ligands and waters that carry that id) are
written, with every other field of the file as it is, to `<stem>_chains<ids>_<tag>.cif` in
[`_storeDir`](@ref). The tag is that of the content, so the copy follows the file and the
hydrogen caches keyed by the path stay right. The path of that copy is returned.

# Returns
- `path` for no chains, else the path of the reduced copy.

# Exceptions
- [`StructureSourceError`](@ref): a chain that has no atom row in the file (the message
    lists the chains the file has).
"""
function keepChains(path::AbstractString, chains)::String
    ids = String[String(c) for c in chains]
    isempty(ids) && return String(path)
    d = readCif(path)
    rows = modelRows(d, 1)
    auth = authChainIds(d)
    present = unique(auth[rows])
    missingIds = sort!([c for c in ids if !(c in present)])
    isempty(missingIds) || throw(
        StructureSourceError(
            "chain(s) $(join(missingIds, ", ")) not found in \"$(basename(path))\", " *
            "which has $(join(sort!(present), ", "))"),
    )
    keep = Set(ids)
    sub = selectRows(d, [i for i in rows if auth[i] in keep])
    stem = splitext(basename(path))[1]
    tmp = mktempdir()
    try
        tmpFile = joinpath(tmp, "chains.cif")
        writeCif(tmpFile, sub)
        name = "$(stem)_chains$(join(sort(ids)))_$(fileTag(tmpFile)).cif"
        dest = joinpath(_storeDir(), name)
        isfile(dest) || mv(tmpFile, dest)
        return dest
    finally
        rm(tmp; recursive = true, force = true)
    end
end
