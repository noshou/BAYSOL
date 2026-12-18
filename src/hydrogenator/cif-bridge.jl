# SPDX-License-Identifier: GPL-3.0-or-later

# The bridge between the canonical mmCIF structure and pdb2pqr/propka3, which read only
# legacy PDB. A `.cif` is cut into chunks that fit the limits of a `.pdb` (99,999 atoms,
# one-character chain ids, four-digit residue numbers). Each chunk is written as a `.pdb`
# in a temporary folder and run through the PDB code of this module. The hydrogens (and
# the heavy atoms pdb2pqr adds) of the outputs go back into the `.cif`. A heavy atom of the
# `.cif` takes the coordinates pdb2pqr wrote (so the scattering model is as before) and
# keeps its name, id and metadata.
# A `.pdb` exists only inside this file's functions and is deleted afterwards.

using BioStructures: BioStructures, collectatoms, collectmodels, serial
using NearestNeighbors: KDTree, inrange
using Printf: @sprintf
using SHA: SHA
using ..MolecularStructure: fileTag, readCif, writeCif, modelRows, chainKeys,
    authChainIds, residueLabels, atomLabels, elementLabels, altLocations,
    dropDuplicateRows, loaderView, selectRows, nRows, _canonicalSelector, CHAIN_LETTERS,
    MMCIFDict

"""
The most heavy atoms one chunk holds: the 99,999 atoms that the serial columns of the `.pdb`
input hold. The output of pdb2pqr may hold more atoms (it adds hydrogens and numbers them in
hybrid-36); `_pdbAtoms` reads it by column and never reads the serials. SASDUX3 has a
contact group of 50,269 heavy atoms and needs this. A guardrail of the PDB format, not a
setting.
"""
const CHUNK_MAX_HEAVY_ATOMS = 99_999

"""
Chains with atoms closer than this (Å) belong to one contact group, and a group is never cut
into chunks: salt bridges, hydrogen bonds and the termini of an interface change the
protonation of both chains.
"""
const CHUNK_CONTACT_DISTANCE = 5.0

"""
How many atoms a contact search handles at once (bounds the memory of the neighbour lists).
"""
const CHUNK_CONTACT_BATCH = 10_000

"The smallest and the largest residue number a `.pdb` chunk keeps as it is."
const CHUNK_RESIDUE_RANGE = (-999, 9999)

"Distance (Å) within which a heavy atom of the output and one of the input are one atom."
const CHUNK_SAME_SPOT = 0.01

"""
The `_atom_site` columns a new atom (a hydrogen, or a heavy atom pdb2pqr adds) copies from
the first atom of its residue. The other columns take `?`.
"""
const CHUNK_PARENT_COLUMNS = (
    "group_PDB", "label_comp_id", "label_asym_id", "label_entity_id", "label_seq_id",
    "pdbx_PDB_ins_code", "auth_seq_id", "auth_comp_id", "auth_asym_id",
    "pdbx_PDB_model_num",
)

"""
An atom of the output of pdb2pqr that the `.cif` does not have: `atom` (see
[`_pdbAtoms`](@ref)), `parent` (the first row of its residue), and its place: after the row
`anchor`, or before it when `before` is true.
"""
const NewAtom = NamedTuple{(:atom, :parent, :anchor, :before),Tuple{Any,Int,Int,Bool}}

"""
One piece of a structure that runs through pdb2pqr as one `.pdb`.

- `keys`: the chain keys it holds, in file order;
- `rows`: its `_atom_site` rows, in the order of the `.pdb`;
- `letter`: chain key to the one-character PDB chain id;
- `residues`: `(chain id, residue number, insertion code)` of the `.pdb` to the rows of that
    residue;
- `text`: the `.pdb`.
"""
struct Chunk
    keys::Vector{String}
    rows::Vector{Int}
    letter::Dict{String,Char}
    residues::Dict{Tuple{Char,Int,Char},Vector{Int}}
    text::String
end

"Whether an atom name and element stand for a hydrogen (`H` or deuterium)."
_isHydrogenAtom(name::AbstractString, element::AbstractString)::Bool =
    element in ("H", "D") ||
    (isempty(element) && !isempty(name) && first(lstrip(isdigit, name)) in "HD")

# The rows of the last model asked for: planning needs them for the pKa run, the
# hydrogenation and the cache check of one run, and the selection builds a BioStructures
# model of the whole structure.
const _ROWS_MEMO = Ref{Union{Nothing,Tuple{MMCIFDict,Vector{Int}}}}(nothing)
const _ROWS_MEMO_LOCK = ReentrantLock()

"""
The rows of the model to hydrogenate: the first model of `d`, without the later copies of
duplicate atoms, and only the atoms the hydrogenation takes ([`_canonicalSelector`](@ref
BAYSOL.MolecularStructure._canonicalSelector): heavy atoms of the polymer and of the ligands
the model keeps; no waters, no hydrogens, no atom of an unknown element).

# Returns
`Vector{Int}`, row indices of `d`, in file order.
"""
function _hydrogenationRows(d::MMCIFDict)::Vector{Int}
    @lock _ROWS_MEMO_LOCK begin
        memo = _ROWS_MEMO[]
        memo !== nothing && memo[1] === d && return memo[2]
    end
    rows = _selectHydrogenationRows(d)
    @lock _ROWS_MEMO_LOCK _ROWS_MEMO[] = (d, rows)
    return rows
end

"The selection of [`_hydrogenationRows`](@ref), without the memo."
function _selectHydrogenationRows(d::MMCIFDict)::Vector{Int}
    rows = dropDuplicateRows(d, modelRows(d, 1))
    struc = BioStructures.MolecularStructure(loaderView(d, rows))
    model = first(collectmodels(struc))
    taken = Set(serial(at) for at in collectatoms(model, _canonicalSelector(model)))
    ids = d["_atom_site.id"]
    return [i for i in rows if parse(Int, ids[i]) in taken]
end

"The coordinates of the rows `rows` of `d` as a `3 x n` matrix."
function _coordinates(d::MMCIFDict, rows::AbstractVector{<:Integer})::Matrix{Float64}
    cols = (d["_atom_site.Cartn_x"], d["_atom_site.Cartn_y"], d["_atom_site.Cartn_z"])
    xyz = Matrix{Float64}(undef, 3, length(rows))
    for (j, i) in enumerate(rows), k in 1:3
        xyz[k, j] = parse(Float64, cols[k][i])
    end
    return xyz
end

"""
The groups of chain keys that run together. When the model fits in one chunk it is one
group. Otherwise chains whose atoms come within [`CHUNK_CONTACT_DISTANCE`](@ref) of each
other form a contact group, and the groups are packed, largest first, into chunks of at most
[`CHUNK_MAX_HEAVY_ATOMS`](@ref) heavy atoms.

# Returns
`Vector{Vector{String}}`: the chain keys of each chunk, in file order of first appearance.

# Exceptions
- [`Pdb2pqrError`](@ref): a contact group (or one chain) holds more than
    [`CHUNK_MAX_HEAVY_ATOMS`](@ref) heavy atoms. It cannot be cut without changing the
    protonation at the cut, and a halo of neighbouring chains is not built yet.
"""
function _planChunks(d::MMCIFDict, rows::AbstractVector{<:Integer})::Vector{Vector{String}}
    keysOf = chainKeys(d)
    order = String[]
    count = Dict{String,Int}()
    for i in rows
        k = keysOf[i]
        haskey(count, k) || push!(order, k)
        count[k] = get(count, k, 0) + 1
    end
    length(rows) <= CHUNK_MAX_HEAVY_ATOMS && return [order]

    parent = Dict(k => k for k in order)
    find(k) = parent[k] == k ? k : (parent[k] = find(parent[k]))
    xyz = _coordinates(d, rows)
    tree = KDTree(xyz)
    owner = [keysOf[i] for i in rows]
    for lo in 1:CHUNK_CONTACT_BATCH:length(rows)
        hi = min(lo + CHUNK_CONTACT_BATCH - 1, length(rows))
        near = inrange(tree, xyz[:, lo:hi], CHUNK_CONTACT_DISTANCE)
        for (j, hits) in enumerate(near)
            a = find(owner[lo+j-1])
            for h in hits
                b = find(owner[h])
                a == b || (parent[b] = a)
            end
        end
    end
    groups = Dict{String,Vector{String}}()
    for k in order
        push!(get!(groups, find(k), String[]), k)
    end
    sizeOf(g) = sum(count[k] for k in g)
    firstSeen = Dict(k => i for (i, k) in enumerate(order))
    ordered = sort!(collect(values(groups)); by = g -> (-sizeOf(g), firstSeen[first(g)]))
    big = [g for g in ordered if sizeOf(g) > CHUNK_MAX_HEAVY_ATOMS]
    isempty(big) || throw(
        Pdb2pqrError(
            "a group of chains in contact holds $(sizeOf(first(big))) heavy atoms " *
            "(chains $(join(first(first(big), 8), ", "))), above the " *
            "$CHUNK_MAX_HEAVY_ATOMS " *
            "a chunk takes. pdb2pqr reads at most 99,999 atoms, and a cut inside the " *
            "group would change the protonation. Hydrogenation with a halo is not " *
            "built yet",
        ),
    )
    chunks = Vector{Vector{String}}()
    loads = Int[]
    for g in ordered
        n = sizeOf(g)
        j = findfirst(l -> l + n <= CHUNK_MAX_HEAVY_ATOMS, loads)
        if j === nothing
            push!(chunks, copy(g))
            push!(loads, n)
        else
            append!(chunks[j], g)
            loads[j] += n
        end
    end
    for c in chunks
        sort!(c; by = k -> firstSeen[k])
    end
    return sort!(chunks; by = c -> firstSeen[first(c)])
end

"""
The `.pdb` atom name field (columns 13-16) of `name` for `element`: a one-letter element
starts in column 14 when the name is short, a two-letter element in column 13.
"""
function _pdbAtomName(name::AbstractString, element::AbstractString)::String
    length(name) >= 4 && return first(name, 4)
    return length(element) >= 2 ? rpad(name, 4) : " " * rpad(name, 3)
end

"""
The residue number of every residue of the unit `rows` as the `.pdb` chunk numbers it. Real
numbers stay when all of them are integers in [`CHUNK_RESIDUE_RANGE`](@ref) with at most a
one-character insertion code. Else the residues are numbered 1, 2, 3, ... in file order.

# Returns
`(; number, code)`: for each row of `rows` the residue number and the insertion code of the
`.pdb`.
"""
function _unitNumbers(d::MMCIFDict, rows::AbstractVector{<:Integer})
    seqCol = get(d, "_atom_site.auth_seq_id", get(d, "_atom_site.label_seq_id", nothing))
    insCol = get(d, "_atom_site.pdbx_PDB_ins_code", nothing)
    seq = [seqCol === nothing ? nothing : tryparse(Int, seqCol[i]) for i in rows]
    ins = [
        insCol === nothing || insCol[i] in ("?", ".") ? ' ' : first(insCol[i]) for
        i in rows
    ]
    longCode =
        insCol !== nothing && any(i -> length(insCol[i]) > 1 &&
                 !(insCol[i] in ("?", ".")), rows)
    plain =
        !longCode && all(
            s -> s !== nothing && CHUNK_RESIDUE_RANGE[1] <= s <= CHUNK_RESIDUE_RANGE[2],
            seq,
        )
    number = Vector{Int}(undef, length(rows))
    code = Vector{Char}(undef, length(rows))
    if plain
        number .= something.(seq)
        code .= ins
    else
        ids = Dict{Tuple{Any,Char},Int}()
        for j in eachindex(rows)
            number[j] = get!(ids, (seq[j], ins[j]), length(ids) + 1)
            code[j] = ' '
        end
    end
    return (; number, code)
end

"""
Cut the rows `rows` of `d` that belong to the chain keys `keys` into one `.pdb`. Each chain
key gets a one-character chain id: its author id when that is free, or shared with a
chain of the same author id whose residue numbers do not overlap (a ligand under the
protein's id, as in a `.pdb`). Else the next unused character of
[`CHAIN_LETTERS`](@ref BAYSOL.MolecularStructure.CHAIN_LETTERS). Atoms are numbered 1, 2, 3,
... and a `TER` follows each chain of polymer atoms.

# Returns
The [`Chunk`](@ref).

# Exceptions
- [`Pdb2pqrError`](@ref): more chain ids are needed than [`CHAIN_LETTERS`](@ref
    BAYSOL.MolecularStructure.CHAIN_LETTERS) has, or a residue name has more than three
    characters.
"""
function _buildChunk(
    d::MMCIFDict, rows::AbstractVector{<:Integer}, keys::AbstractVector{<:AbstractString},
)::Chunk
    keyOf = chainKeys(d)
    author = authChainIds(d)
    comp = residueLabels(d)
    atom = atomLabels(d)
    elem = elementLabels(d)
    alt = altLocations(d)
    group = get(d, "_atom_site.group_PDB", nothing)
    occ = get(d, "_atom_site.occupancy", nothing)
    bfac = get(d, "_atom_site.B_iso_or_equiv", nothing)
    xyz = _coordinates(d, rows)
    where_ = Dict(i => j for (j, i) in enumerate(rows))

    unitRows = Dict(k => Int[] for k in keys)
    for i in rows
        push!(unitRows[keyOf[i]], i)
    end
    numbers = Dict(k => _unitNumbers(d, unitRows[k]) for k in keys)
    prefOf(k) = author[first(unitRows[k])]
    reserved =
        Set(only(prefOf(k)) for k in keys if length(prefOf(k)) == 1 && prefOf(k) != ".")
    taken = Dict{Char,Set{Tuple{Int,Char}}}()
    letter = Dict{String,Char}()
    spare = (c for c in CHAIN_LETTERS if !(c in reserved))
    state = iterate(spare)
    for k in keys
        nr = numbers[k]
        mine = Set(zip(nr.number, nr.code))
        pref = prefOf(k)
        chosen = nothing
        if length(pref) == 1 && pref != "."
            c = only(pref)
            used = get(taken, c, nothing)
            (used === nothing || isdisjoint(used, mine)) && (chosen = c)
        end
        if chosen === nothing
            state === nothing && throw(
                Pdb2pqrError(
                    "a chunk needs more than the $(length(CHAIN_LETTERS)) one-character " *
                    "chain ids a .pdb has",
                ),
            )
            chosen = state[1]
            state = iterate(spare, state[2])
        end
        letter[k] = chosen
        union!(get!(taken, chosen, Set{Tuple{Int,Char}}()), mine)
    end

    io = IOBuffer()
    chunkRows = Int[]
    residues = Dict{Tuple{Char,Int,Char},Vector{Int}}()
    serialNo = 0
    for k in keys
        nr = numbers[k]
        c = letter[k]
        for (j, i) in enumerate(unitRows[k])
            length(comp[i]) > 3 && throw(
                Pdb2pqrError(
                    "residue name \"$(comp[i])\" has more than three characters: " *
                    "a .pdb cannot hold it",
                ),
            )
            serialNo += 1
            push!(chunkRows, i)
            num, code = nr.number[j], nr.code[j]
            push!(get!(residues, (c, num, code), Int[]), i)
            record = group !== nothing && group[i] == "HETATM" ? "HETATM" : "ATOM  "
            a = where_[i]
            print(
                io,
                @sprintf(
                    "%-6s%5d %s%c%3s %c%4d%c   %8.3f%8.3f%8.3f%6.2f%6.2f          %2s\n",
                    record, serialNo, _pdbAtomName(atom[i], elem[i]),
                    alt[i], comp[i], c, num, code, xyz[1, a], xyz[2, a], xyz[3, a],
                    something(occ === nothing ? nothing : tryparse(Float64, occ[i]), 1.0),
                    something(bfac === nothing ? nothing : tryparse(Float64, bfac[i]), 0.0),
                    lpad(elem[i], 2),
                ),
            )
        end
        first_ = first(unitRows[k])
        group !== nothing && group[first_] == "ATOM" && println(io, "TER")
    end
    println(io, "END")
    return Chunk(collect(String, keys), chunkRows, letter, residues, String(take!(io)))
end

"""
Cut the hydrogenation rows of `d` into chunks.

# Returns
`Vector{Chunk}`; see [`_planChunks`](@ref) and [`_buildChunk`](@ref).

# Exceptions
- [`Pdb2pqrError`](@ref): see [`_planChunks`](@ref) and [`_buildChunk`](@ref).
"""
function chunksOf(d::MMCIFDict, rows::AbstractVector{<:Integer})::Vector{Chunk}
    keyOf = chainKeys(d)
    return [
        begin
            inGroup = Set(g)
            _buildChunk(d, [i for i in rows if keyOf[i] in inGroup], g)
        end for g in _planChunks(d, rows)
    ]
end

"""
Write the `.pdb` of `chunk` to `dir` as `<stem>_<tag>_c<k>_<hash>.pdb`, where
`<tag>` is the tag of the `.cif` and `<hash>` that of the text, so the name
fixes the content (the caches of propka3 and pdb2pqr are keyed by the name).

# Returns
The path of the file.
"""
function _writeChunk(
    chunk::Chunk, dir::AbstractString, stem::AbstractString, tag::AbstractString,
    k::Integer,
)::String
    path = joinpath(dir, _chunkName(chunk, stem, tag, k))
    write(path, chunk.text)
    return path
end

"The file name of the `.pdb` of `chunk` (see [`_writeChunk`](@ref))."
_chunkName(
    chunk::Chunk,
    stem::AbstractString,
    tag::AbstractString,
    k::Integer,
) = "$(stem)_$(tag)_c$(k)_$(first(bytes2hex(SHA.sha256(chunk.text)), 8)).pdb"

"""
The atoms of the `.pdb` at `path`, first model, as `(; name, resname, chain, number, code,
xyz, occ, bfac, element)`. Text scan by column. `number` is an `Int`: the chunk keeps its
numbers in four digits.
"""
function _pdbAtoms(path::AbstractString)
    out = NamedTuple{
        (:name, :resname, :chain, :number, :code, :xyz, :occ, :bfac, :element),
        Tuple{String,String,Char,Int,Char,NTuple{3,Float64},Float64,Float64,String},
    }[]
    num(l, a, b, default) =
        something(tryparse(Float64, strip(SubString(l, a, b))), default)
    for l in eachline(path)
        startswith(l, "ENDMDL") && break
        (startswith(l, "ATOM") || startswith(l, "HETATM")) && length(l) >= 54 || continue
        number = tryparse(Int, strip(SubString(l, 23, 26)))
        number === nothing && continue
        push!(
            out,
            (;
                name = String(strip(SubString(l, 13, 16))),
                resname = String(strip(SubString(l, 18, 20))),
                chain = l[22], number, code = length(l) >= 27 ? l[27] : ' ',
                xyz = (num(l, 31, 38, NaN), num(l, 39, 46, NaN), num(l, 47, 54, NaN)),
                occ = length(l) >= 60 ? num(l, 55, 60, 1.0) : 1.0,
                bfac = length(l) >= 66 ? num(l, 61, 66, 0.0) : 0.0,
                element = length(l) >= 78 ? String(strip(SubString(l, 77, 78))) : "",
            ),
        )
    end
    return out
end

"""
The atoms of the output `.pdb` that the `.cif` does not have: every hydrogen, and each
heavy atom pdb2pqr added (`OXT`, a rebuilt side-chain atom). A heavy atom counts as present
when the residue has an atom of that name or one within [`CHUNK_SAME_SPOT`](@ref) Å.

# Returns
A vector of `(; atom, parent)`: the atom of the output and the first row of its residue in
the `.cif`.

# Exceptions
- [`Pdb2pqrError`](@ref): an output atom belongs to a residue the chunk does not have.
"""
function _newAtoms(d::MMCIFDict, chunk::Chunk, outPath::AbstractString)
    names = atomLabels(d)
    xyzCol = (d["_atom_site.Cartn_x"], d["_atom_site.Cartn_y"], d["_atom_site.Cartn_z"])
    found = NewAtom[]
    # The row of the last output atom that the `.cif` has: a new atom goes right after it,
    # as in the output of pdb2pqr. Before the first such atom, a new atom goes before the
    # first row of the chunk.
    previous = 0
    for a in _pdbAtoms(outPath)
        rows = get(chunk.residues, (a.chain, a.number, a.code), nothing)
        rows === nothing && throw(
            Pdb2pqrError(
                "pdb2pqr wrote atom $(a.name) of residue $(a.chain)$(a.number)$(a.code) " *
                "that the input does not have",
            ),
        )
        anchor = previous == 0 ? first(chunk.rows) : previous
        if _isHydrogenAtom(a.name, a.element)
            push!(found, (; atom = a, parent = first(rows), anchor, before = previous == 0))
            continue
        end
        hit = findfirst(rows) do i
            names[i] == a.name || all(
                k -> abs(parse(Float64, xyzCol[k][i]) - a.xyz[k]) < CHUNK_SAME_SPOT,
                1:3,
            )
        end
        if hit === nothing
            push!(found, (; atom = a, parent = first(rows), anchor, before = previous == 0))
        else
            previous = rows[hit]
        end
    end
    return found
end

"""
The heavy atoms of the output `.pdb` that the `.cif` has under the same name, with the
coordinates pdb2pqr wrote (the debump shifts, and the atoms the retry steps restored). The
scattering model uses these coordinates, as it did before the `.cif` became the canonical
format.

# Returns
A `Dict` from the row of the `.cif` to the new `(x, y, z)`. A row whose coordinates differ
by less than [`CHUNK_SAME_SPOT`](@ref) Å is not in it.

# Exceptions
- none.
"""
function _movedAtoms(
    d::MMCIFDict, chunk::Chunk, outPath::AbstractString,
)::Dict{Int,NTuple{3,Float64}}
    names = atomLabels(d)
    cols = (d["_atom_site.Cartn_x"], d["_atom_site.Cartn_y"], d["_atom_site.Cartn_z"])
    moved = Dict{Int,NTuple{3,Float64}}()
    for a in _pdbAtoms(outPath)
        _isHydrogenAtom(a.name, a.element) && continue
        rows = get(chunk.residues, (a.chain, a.number, a.code), nothing)
        rows === nothing && continue
        i = findfirst(r -> names[r] == a.name, rows)
        i === nothing && continue
        row = rows[i]
        old = ntuple(k -> parse(Float64, cols[k][row]), 3)
        any(k -> abs(old[k] - a.xyz[k]) >= CHUNK_SAME_SPOT, 1:3) || continue
        moved[row] = (a.xyz[1], a.xyz[2], a.xyz[3])
    end
    return moved
end

"""
The dictionary `d` with the rows `keep` and the new atoms `added` (from [`_newAtoms`](@ref),
all chunks) in its `_atom_site` loop. Each new atom stands where pdb2pqr wrote it: right
after its `anchor` row (before it when `before`), so the atoms are in the order of the
output of pdb2pqr. The atoms are numbered 1, 2, 3, ... in that order: the loader orders the
atoms of a residue by id, the order fixes the order of the sums of the scattering model, and
a fit at the edge of its gates reads a change of the last digits as a new run. The ids in
`_atom_site_anisotrop` follow the renumbering, so that category still matches. A new atom
copies the identity of its residue ([`CHUNK_PARENT_COLUMNS`](@ref)) from the first atom of
the residue. `moved` (from [`_movedAtoms`](@ref)) gives new coordinates to old rows.

# Returns
A new `MMCIFDict`.
"""
function _withNewAtoms(
    d::MMCIFDict, keep::AbstractVector{<:Integer}, added,
    moved::AbstractDict{Int,NTuple{3,Float64}} = Dict{Int,NTuple{3,Float64}}(),
)::MMCIFDict
    out = selectRows(d, keep)
    for (n, row) in enumerate(keep)
        xyz = get(moved, row, nothing)
        xyz === nothing && continue
        out["_atom_site.Cartn_x"][n] = @sprintf("%.3f", xyz[1])
        out["_atom_site.Cartn_y"][n] = @sprintf("%.3f", xyz[2])
        out["_atom_site.Cartn_z"][n] = @sprintf("%.3f", xyz[3])
    end
    ids = d["_atom_site.id"]
    next = maximum(parse(Int, ids[i]) for i in 1:nRows(d); init = 0)
    columns = [k for k in keys(d) if startswith(k, "_atom_site.")]
    elementOf(a) = isempty(a.element) ? uppercase(_inferElement(a.name, false)) : a.element
    for (n, new) in enumerate(added)
        a, p = new.atom, new.parent
        values = Dict(
            "id" => string(next + n), "type_symbol" => elementOf(a),
            "label_atom_id" => a.name, "auth_atom_id" => a.name, "label_alt_id" => ".",
            "Cartn_x" => @sprintf("%.3f", a.xyz[1]),
            "Cartn_y" => @sprintf("%.3f", a.xyz[2]),
            "Cartn_z" => @sprintf("%.3f", a.xyz[3]),
            "occupancy" => @sprintf("%.2f", a.occ),
            "B_iso_or_equiv" => @sprintf("%.2f", a.bfac),
        )
        for col in columns
            field = col[(length("_atom_site.")+1):end]
            v =
                haskey(values, field) ? values[field] :
                field in CHUNK_PARENT_COLUMNS ? d[col][p] : "?"
            push!(out[col], v)
        end
    end
    # the order of the output of pdb2pqr: a new atom after (or before) its anchor row
    index = Dict(row => n for (n, row) in enumerate(keep))
    nOld = length(keep)
    before = Dict{Int,Vector{Int}}()
    after = Dict{Int,Vector{Int}}()
    for (n, new) in enumerate(added)
        place = new.before ? before : after
        push!(get!(place, get(index, new.anchor, 0), Int[]), nOld + n)
    end
    order = Int[]
    for n in 1:nOld
        append!(order, get(before, n, Int[]))
        push!(order, n)
        append!(order, get(after, n, Int[]))
    end
    append!(order, get(before, 0, Int[]), get(after, 0, Int[]))  # an anchor not kept
    merged = selectRows(out, order)
    # The loader orders the atoms of a residue by id: number them 1, 2, 3, ... in file
    # order, as pdb2pqr does, so that the model lists the atoms as it did from the `.pdb`.
    oldIds = merged["_atom_site.id"]
    ids = string.(1:length(oldIds))
    if haskey(merged, "_atom_site_anisotrop.id")
        renumbered = Dict(zip(oldIds, ids))
        merged["_atom_site_anisotrop.id"] =
            [get(renumbered, v, v) for v in merged["_atom_site_anisotrop.id"]]
    end
    merged["_atom_site.id"] = ids
    return merged
end

"""
The version of the hydrogenated `.cif` that this code writes. It is in the name of the
file, and the cache lives on in the folder of the user across versions of BAYSOL. Raise it
whenever a change of the code changes the file for the same input (the order or the ids of
the atoms, the chunking, the coordinates), so that no cached file of an older version is
read. The test `test-cif-chunks.jl` pins the output of the merge to this number.
"""
const HYDROGENATION_VERSION = 1

"""
The hydrogenated name of the `.cif` at `cifPath` for `(pH, ff, titration)`:
`<stem>_<tag>_pH<pH>_<ff>_<method>_v<version>.cif` in [`_storeDir`](@ref). `<tag>` is that
of the `.cif`'s content ([`fileTag`](@ref)), so an edited file never reuses the cache of the
old one; `<version>` is [`HYDROGENATION_VERSION`](@ref), so a change of the code does not
either. A stem that already ends with the tag (a file the store made) takes it only once.
"""
function _hydrogensPathCif(
    cifPath::AbstractString, pH::Real, ff::Symbol, titration::TitrationMethod,
)::String
    stem = splitext(basename(abspath(cifPath)))[1]
    tag = fileTag(cifPath)
    endswith(stem, "_" * tag) || (stem *= "_" * tag)
    return joinpath(
        _storeDir(),
        "$(stem)_pH$(Float64(pH))_$(lowercase(String(ff)))_$(_methodTag(titration))" *
        "_v$(HYDROGENATION_VERSION).cif",
    )
end

"""
The pKa `records` of the structure `cifPath` for the chunk `chunk`, with the chain
ids of the chunk's `.pdb`. Records of `propkaPkas(cifPath)` carry chain keys.
"""
function _chunkRecords(records, chunk::Chunk)
    letterOfKey = chunk.letter
    return [
        (; resname = r.resname, resnum = r.resnum, chain = string(letterOfKey[r.chain]),
            pKa = r.pKa) for r in records if haskey(letterOfKey, r.chain)
    ]
end

"""
Run propka3 on each chunk of `cifPath`.

# Returns
The records of [`propkaPkas`](@ref), `chain` being the chain key of the `.cif` (the key of
the first chain that carries the chunk's chain id).

# Exceptions
- [`PropkaError`](@ref): propka3 fails.
- [`Pdb2pqrError`](@ref): the structure cannot be cut into chunks.
"""
function _propkaPkasCif(cifPath::AbstractString)
    d = readCif(cifPath)
    chunks = chunksOf(d, _hydrogenationRows(d))
    stem = splitext(basename(cifPath))[1]
    tag = fileTag(cifPath)
    out = NamedTuple{(:resname, :resnum, :chain, :pKa),Tuple{String,Int,String,Float64}}[]
    tmp = mktempdir(_storeDir())
    try
        for (k, chunk) in enumerate(chunks)
            path = _writeChunk(chunk, tmp, stem, tag, k)
            keyOfLetter = Dict{Char,String}()
            for key in chunk.keys
                get!(keyOfLetter, chunk.letter[key], key)
            end
            for r in propkaPkas(path)
                push!(
                    out,
                    (; r.resname, r.resnum,
                        chain = get(keyOfLetter, only(r.chain), r.chain),
                        r.pKa),
                )
            end
        end
    finally
        rm(tmp; recursive = true, force = true)
    end
    return out
end

"""
Whether the propka3 output of every chunk of the `.cif` at `cifPath` is cached.

# Returns
`true` for a cache hit (no propka3 run is needed).
"""
function _propkaCachedCif(cifPath::AbstractString)::Bool
    d = readCif(cifPath)
    chunks = chunksOf(d, _hydrogenationRows(d))
    stem = splitext(basename(cifPath))[1]
    tag = fileTag(cifPath)
    return all(
        isfile(_pkaPath(_chunkName(chunk, stem, tag, k))) for
        (k, chunk) in enumerate(chunks)
    )
end

"""
The body of [`resolveHydrogens`](@ref) for a `.cif`, run under the lock of its output path.

# Returns
The path of the hydrogenated `.cif`.

# Exceptions
- [`Pdb2pqrError`](@ref): see [`resolveHydrogens`](@ref).
"""
function _resolveHydrogensCif(
    cifPath::AbstractString, pH::Real, ff::Symbol, titration::TitrationMethod,
)::String
    outPath = _hydrogensPathCif(cifPath, pH, ff, titration)
    _cached(outPath) && return outPath
    d = readCif(cifPath)
    rows = _hydrogenationRows(d)
    isempty(rows) && throw(Pdb2pqrError("\"$cifPath\" has no atom to hydrogenate"))
    chunks = chunksOf(d, rows)
    stem = splitext(basename(cifPath))[1]
    tag = fileTag(cifPath)
    records = titration isa Propka ? titration.pKas : nothing
    added = NewAtom[]
    moved = Dict{Int,NTuple{3,Float64}}()
    total = (; restored = 0, added = 0, h5tDropped = 0, ligands = 0)
    tmp = mktempdir(_storeDir())
    try
        for (k, chunk) in enumerate(chunks)
            path = _writeChunk(chunk, tmp, stem, tag, k)
            method = records === nothing ? titration : Propka(_chunkRecords(records, chunk))
            hydrogenated = _resolveHydrogens(path, pH, ff, method)
            append!(added, _newAtoms(d, chunk, hydrogenated))
            merge!(moved, _movedAtoms(d, chunk, hydrogenated))
            b = hydrogenationBalance(hydrogenated)
            b === nothing || (total = map(+, total, b))
            rm(hydrogenated; force = true)
            rm(hydrogenated * ".balance"; force = true)
        end
        elem = elementLabels(d)
        atom = atomLabels(d)
        keep = [i for i in modelRows(d, 1) if !_isHydrogenAtom(atom[i], elem[i])]
        merged = _withNewAtoms(d, keep, added, moved)
        writeCif(joinpath(tmp, "hydrogenated.cif"), merged)
        mv(joinpath(tmp, "hydrogenated.cif"), outPath; force = true)
        _writeBalance(outPath, total)
    catch e
        e isa Pdb2pqrError && rethrow()
        throw(
            Pdb2pqrError(
                "hydrogenation of \"$cifPath\" at pH=$pH failed: $(sprint(showerror, e))",
            ),
        )
    finally
        rm(tmp; recursive = true, force = true)
    end
    return outPath
end
