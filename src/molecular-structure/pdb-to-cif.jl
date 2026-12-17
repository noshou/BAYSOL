# SPDX-License-Identifier: GPL-3.0-or-later

# Converts a legacy .pdb file to mmCIF. The reader is a small fixed-column parser. It reads
# the file in one pass. BioStructures writes the mmCIF text.

using BioStructures: MMCIFDict, writemmcif

"Width of a PDB line in columns. A shorter line is padded to this width."
const _PDB_LINE_WIDTH = 80

"Column ranges (1-based, inclusive) of the ATOM and HETATM fields, PDB v3.3."
const _ATOM_COL = (
    serial = 7:11, name = 13:16, altLoc = 17:17, resName = 18:20, chain = 22:22,
    resSeq = 23:26, iCode = 27:27, x = 31:38, y = 39:46, z = 47:54, occupancy = 55:60,
    tempFactor = 61:66, element = 77:78, charge = 79:80,
)

"Column range of the model number of a MODEL record."
const _MODEL_COL = 11:14

"Column range of the title text of a TITLE record."
const _TITLE_COL = 11:80

"Column ranges of the CRYST1 fields (cell lengths, angles and space group)."
const _CRYST1_COL = (
    a = 7:15, b = 16:24, c = 25:33, alpha = 34:40, beta = 41:47, gamma = 48:54,
    spaceGroup = 56:66,
)

"Base of the hybrid-36 number system: the digits `0-9`, then `A-Z` or `a-z`."
const _HYBRID36_BASE = 36

"Digit value of the leading letter (`A` or `a`) of a hybrid-36 field."
const _HYBRID36_LEAD = 10

"Shift of the lower-case hybrid-36 range: `26 - _HYBRID36_LEAD`, after the upper case."
const _HYBRID36_LOWER_SHIFT = 16

"The `_atom_site` columns that the output writes, in output order."
const _ATOM_SITE_COLUMNS = (
    "group_PDB", "id", "type_symbol", "label_atom_id", "label_alt_id", "label_comp_id",
    "label_asym_id", "label_entity_id", "label_seq_id", "pdbx_PDB_ins_code", "Cartn_x",
    "Cartn_y", "Cartn_z", "occupancy", "B_iso_or_equiv", "pdbx_formal_charge",
    "auth_seq_id", "auth_comp_id", "auth_asym_id", "auth_atom_id", "pdbx_PDB_model_num",
)

"One ATOM or HETATM record. Numbers are integers, the other fields are text."
struct _PdbAtom
    group::String
    serial::Int
    name::String
    altLoc::String
    resName::String
    chain::String
    resSeq::Int
    iCode::String
    x::String
    y::String
    z::String
    occupancy::String
    tempFactor::String
    element::String
    charge::String
    model::Int
end

"""
One model of a file: its atoms in file order, and for each atom the number of the block it
is in. A `TER` record ends a block.
"""
struct _PdbModel
    number::Int
    atoms::Vector{_PdbAtom}
    blocks::Vector{Int}
end

"""
The integer of a PDB number field: plain decimal, or hybrid-36 of the field width.

A field that starts with a digit or a minus sign is plain decimal. Any other field is
hybrid-36. An upper-case first letter selects the digits `0-9A-Z`. A lower-case first
letter selects the digits `0-9a-z`.

# Returns
- `Int`: the decoded number.

# Exceptions
- [`StructureSourceError`](@ref): the field is empty or is not a valid number.
"""
function _pdbInteger(field::AbstractString)::Int
    width = length(field)
    s = strip(field)
    isempty(s) && throw(StructureSourceError("empty number field in a PDB record"))
    lead = s[1]
    if isdigit(lead) || lead == '-'
        value = tryparse(Int, s)
    elseif isletter(lead)
        value = tryparse(Int, s; base = _HYBRID36_BASE)
        isnothing(value) || (value = _hybrid36Value(value, width, isuppercase(lead)))
    else
        value = nothing
    end
    isnothing(value) && throw(StructureSourceError("invalid number field \"$field\""))
    return value
end

"""
The decimal value of a hybrid-36 field with the base-36 value `digits`, of width `width`.

# Returns
- `Int`: the decimal value. Upper case adds `10^width` and removes the leading block.

# Exceptions
- none.
"""
function _hybrid36Value(digits::Int, width::Int, upper::Bool)::Int
    block = _HYBRID36_BASE^(width - 1)
    if upper
        return digits - _HYBRID36_LEAD * block + 10^width
    end
    return digits + _HYBRID36_LOWER_SHIFT * block + 10^width
end

"""
The text of a blank field, a question mark (`?`), for the mmCIF unknown value.

# Returns
- `String`: `?` when `text` is empty, else `text`.

# Exceptions
- none.
"""
_question(text::AbstractString)::String = isempty(text) ? "?" : String(text)

"""
The text of a blank chain or alternate location, a dot (`.`), for the mmCIF null value.

# Returns
- `String`: `.` when `text` is empty, else `text`.

# Exceptions
- none.
"""
_dot(text::AbstractString)::String = isempty(text) ? "." : String(text)

"""
The record name of a line: columns 1 to 6, without the blanks after it.

# Returns
- `String`: the record name, for example `ATOM`.

# Exceptions
- none.
"""
_recordName(padded::AbstractString)::String = rstrip(padded[1:6])

"""
Parses one ATOM or HETATM line. A blank element comes from the atom name.

# Returns
- `_PdbAtom`: the fields of the record, with the model number `model`.

# Exceptions
- [`StructureSourceError`](@ref): a number field is not a valid number.
"""
function _parseAtom(padded::AbstractString, group::AbstractString, model::Int)::_PdbAtom
    c = _ATOM_COL
    name = strip(padded[c.name])
    element = strip(padded[c.element])
    if isempty(element)
        # an ion written as an ATOM record (`MG` of residue `IUM`) is read like a HETATM one
        resName = strip(padded[c.resName])
        hetero = group == "HETATM" || _isKnownLigand(resName)
        element = _inferElement(name, hetero)
    end
    return _PdbAtom(
        String(group),
        _pdbInteger(padded[c.serial]),
        String(name),
        String(strip(padded[c.altLoc])),
        String(strip(padded[c.resName])),
        String(strip(padded[c.chain])),
        _pdbInteger(padded[c.resSeq]),
        String(strip(padded[c.iCode])),
        String(strip(padded[c.x])),
        String(strip(padded[c.y])),
        String(strip(padded[c.z])),
        String(strip(padded[c.occupancy])),
        String(strip(padded[c.tempFactor])),
        String(element),
        String(strip(padded[c.charge])),
        model,
    )
end

"""
Reads the models and the other records of a .pdb file in one pass.

Records that are not ATOM, HETATM, TER, MODEL or ENDMDL are kept as text, in file order.
Empty lines are skipped. A model without a MODEL record has the number 1.

# Returns
- `Tuple{Vector{_PdbModel},Vector{String}}`: the models that have atoms, and the other
  records (right-trimmed).

# Exceptions
- [`StructureSourceError`](@ref): a number field is not a valid number.
"""
function _readPdb(pdbPath::AbstractString)::Tuple{Vector{_PdbModel},Vector{String}}
    models = _PdbModel[]
    headers = String[]
    atoms = _PdbAtom[]
    blocks = Int[]
    block = 1
    number = 1
    for raw in eachline(pdbPath)
        line = rstrip(raw)
        isempty(line) && continue
        padded = rpad(line, _PDB_LINE_WIDTH)
        record = _recordName(padded)
        if record == "ATOM" || record == "HETATM"
            push!(atoms, _parseAtom(padded, record, number))
            push!(blocks, block)
        elseif record == "TER"
            block += 1
        elseif record == "MODEL" || record == "ENDMDL"
            isempty(atoms) || push!(models, _PdbModel(number, atoms, blocks))
            atoms = _PdbAtom[]
            blocks = Int[]
            block = 1
            number = record == "MODEL" ? _modelNumber(padded) : 1
        else
            push!(headers, String(line))
        end
    end
    isempty(atoms) || push!(models, _PdbModel(number, atoms, blocks))
    return models, headers
end

"""
The model number of a MODEL record. A blank number field gives 1.

# Returns
- `Int`: the model number.

# Exceptions
- [`StructureSourceError`](@ref): the number field is not a valid number.
"""
function _modelNumber(padded::AbstractString)::Int
    s = strip(padded[_MODEL_COL])
    return isempty(s) ? 1 : _pdbInteger(s)
end

"""
The `label_asym_id` and `label_seq_id` of every atom of one model.

The atoms are cut into blocks at the `TER` records. A block that has an `ATOM`
record is a polymer block. The first polymer block of a chain id takes the chain id
as its label. A later polymer block that reuses the id takes `<chain>_p<n>` (`n` =
2, 3, ...), so two molecules that both carry the id `A` stay apart. The sequence
index counts the distinct residues of a label. A block of `HETATM` records only
(ligands, waters) is a non-polymer block. All its atoms take one label
`<chain>_<k>`, where `k` counts the non-polymer blocks of that chain, as the
residues of such a block share one chain id in the file. Its sequence index is `.`.

# Returns
- `Tuple{Vector{String},Vector{String}}`: the labels `label_asym_id` and the indices
  `label_seq_id` of the atoms, in file order.

# Exceptions
- none.
"""
function _labelModel(model::_PdbModel)::Tuple{Vector{String},Vector{String}}
    n = length(model.atoms)
    asym = Vector{String}(undef, n)
    seq = Vector{String}(undef, n)
    polymerBlocks = Set{Tuple{Int,String}}(
        (model.blocks[i], _dot(at.chain)) for (i, at) in enumerate(model.atoms) if
        at.group == "ATOM"
    )
    polymerLabel = Dict{Tuple{Int,String},String}()
    polymerCount = Dict{String,Int}()
    plainCount = Dict{String,Int}()
    plainLabel = Dict{Tuple{Int,String},String}()
    seqIndex = Dict{Tuple{String,Tuple{Int,String,String}},Int}()
    seqCount = Dict{String,Int}()
    for (i, at) in enumerate(model.atoms)
        base = _dot(at.chain)
        key = (model.blocks[i], base)
        if key in polymerBlocks
            label = get!(polymerLabel, key) do
                polymerCount[base] = get(polymerCount, base, 0) + 1
                polymerCount[base] == 1 ? base : "$(base)_p$(polymerCount[base])"
            end
            asym[i] = label
            pair = (label, (at.resSeq, at.iCode, at.resName))
            if !haskey(seqIndex, pair)
                seqCount[label] = get(seqCount, label, 0) + 1
                seqIndex[pair] = seqCount[label]
            end
            seq[i] = string(seqIndex[pair])
        else
            asym[i] = get!(plainLabel, key) do
                plainCount[base] = get(plainCount, base, 0) + 1
                "$(base)_$(plainCount[base])"
            end
            seq[i] = "."
        end
    end
    return asym, seq
end

"""
The `_atom_site` values of one atom, in the order of `_ATOM_SITE_COLUMNS`.

# Returns
- `Vector{String}`: one value per column.

# Exceptions
- none.
"""
function _atomRow(
    at::_PdbAtom, asym::AbstractString, seq::AbstractString, entity::Int, model::Int,
)::Vector{String}
    return [
        at.group,
        string(at.serial),
        _question(at.element),
        _question(at.name),
        _dot(at.altLoc),
        _question(at.resName),
        String(asym),
        string(entity),
        String(seq),
        _question(at.iCode),
        _question(at.x),
        _question(at.y),
        _question(at.z),
        _question(at.occupancy),
        _question(at.tempFactor),
        _question(at.charge),
        string(at.resSeq),
        _question(at.resName),
        _dot(at.chain),
        _question(at.name),
        string(model),
    ]
end

"""
The header fields of the output: the title, the cell and the space group of the
records TITLE and CRYST1. A field is written only when its record exists.

# Returns
- `Vector{Pair{String,String}}`: the mmCIF keys and their values.

# Exceptions
- none.
"""
function _headerFields(headers::Vector{String})::Vector{Pair{String,String}}
    titles = String[]
    cryst = nothing
    for line in headers
        padded = rpad(line, _PDB_LINE_WIDTH)
        record = _recordName(padded)
        if record == "TITLE"
            push!(titles, strip(padded[_TITLE_COL]))
        elseif record == "CRYST1" && isnothing(cryst)
            cryst = padded
        end
    end
    fields = Pair{String,String}[]
    title = join(filter(!isempty, titles), " ")
    isempty(title) || push!(fields, "_struct.title" => title)
    if !isnothing(cryst)
        c = _CRYST1_COL
        push!(fields, "_cell.length_a" => _question(strip(cryst[c.a])))
        push!(fields, "_cell.length_b" => _question(strip(cryst[c.b])))
        push!(fields, "_cell.length_c" => _question(strip(cryst[c.c])))
        push!(fields, "_cell.angle_alpha" => _question(strip(cryst[c.alpha])))
        push!(fields, "_cell.angle_beta" => _question(strip(cryst[c.beta])))
        push!(fields, "_cell.angle_gamma" => _question(strip(cryst[c.gamma])))
        push!(
            fields,
            "_symmetry.space_group_name_H-M" =>
                _question(strip(cryst[c.spaceGroup])),
        )
    end
    return fields
end

"""
The mmCIF dictionary of a parsed file: the atom loop, the header records and the fields.

# Returns
- `MMCIFDict`: the dictionary that `writemmcif` writes.

# Exceptions
- none.
"""
function _cifDictionary(
    pdbPath::AbstractString, models::Vector{_PdbModel}, headers::Vector{String},
)::MMCIFDict
    columns = [String[] for _ in _ATOM_SITE_COLUMNS]
    entities = Dict{String,Int}()
    for model in models
        asym, seq = _labelModel(model)
        for (i, at) in enumerate(model.atoms)
            entity = get!(entities, asym[i], length(entities) + 1)
            row = _atomRow(at, asym[i], seq[i], entity, model.number)
            for j in eachindex(row)
                push!(columns[j], row[j])
            end
        end
    end
    dict = Dict{String,Vector{String}}()
    dict["data_"] = [splitext(basename(pdbPath))[1]]
    for (j, column) in enumerate(_ATOM_SITE_COLUMNS)
        dict["_atom_site.$column"] = columns[j]
    end
    if !isempty(headers)
        dict["_baysol_pdb_record.index"] = string.(1:length(headers))
        dict["_baysol_pdb_record.line"] = headers
    end
    for (key, value) in _headerFields(headers)
        dict[key] = [value]
    end
    return MMCIFDict(dict)
end

"""
Converts a legacy .pdb file to an mmCIF file, and returns the path of the mmCIF file.

The reader parses the ATOM and HETATM records by their fixed columns. It
decodes hybrid-36 serial and residue numbers. The mmCIF file gets the
`_atom_site` loop, the records that are not atoms (as `_baysol_pdb_record`),
the title, the cell and the space group. A `TER` record ends a block of atoms
(see `_labelModel`). This function does not use BioStructures for reading.

# Arguments
- `pdbPath`: the legacy .pdb file to read.
- `cifPath`: the mmCIF file to write. An existing file is replaced.

# Returns
- `String`: `cifPath`.

# Exceptions
- [`StructureSourceError`](@ref): `pdbPath` is not a file, has no ATOM or HETATM
  record, or has a number field that is not valid.
"""
function pdbToCif(pdbPath::AbstractString, cifPath::AbstractString)::String
    isfile(pdbPath) || throw(StructureSourceError("no such file: \"$pdbPath\""))
    models, headers = _readPdb(pdbPath)
    isempty(models) &&
        throw(StructureSourceError("no ATOM or HETATM record in \"$pdbPath\""))
    writemmcif(cifPath, _cifDictionary(pdbPath, models, headers))
    return String(cifPath)
end
