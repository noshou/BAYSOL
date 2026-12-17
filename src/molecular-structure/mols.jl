# SPDX-License-Identifier: GPL-3.0-or-later

"""
A molecule.
"""

using ..Runtime: Lazy, force
using BioStructures:
    BioStructures,
    collectatoms, collectmodels, atomname, element, coords, ishetero, resname
using NearestNeighbors: KDTree
using FastClosures: @closure

"Raised for malformed molecule input (empty or mismatched coords, missing radii)."
struct MoleculeError <: Exception
    msg::String
end
Base.showerror(io::IO, e::MoleculeError) = print(io, "MoleculeError: ", e.msg)


"""
Fallback element guess from an atom name, for legacy PDB files whose element column
(columns 77-78) is blank. Some of them predate that column. Digits and whitespace are
stripped first ("1HB2" -> "HB"). For an ATOM record (standard protein and nucleic-acid
naming), only the first letter is trusted: "CA" is the alpha carbon (carbon), never
calcium. For a HETATM record, a name that spells out a full two-letter element symbol (an
ion literally named "FE", "ZN" or "NA") is trusted in full. Anything else falls back to
one letter.
"""
function _inferElement(name::AbstractString, isHetatm::Bool)::String
    stripped = filter(isletter, name)
    isempty(stripped) && return ""
    if isHetatm && length(stripped) ≥ 2
        two = uppercase(stripped[1:2])
        two in _TWO_LETTER_ELEMENTS && return two
    end
    return string(stripped[1])
end


"""
Stack coordinates into a (3, n) matrix translated to the centroid.

# Arguments
- `cs`: per-atom (x, y, z) tuples; must be non-empty.
"""
function _center(cs::Vector{NTuple{3,Float64}})::Matrix{Float64}
    n = length(cs)
    n == 0 && throw(MoleculeError("the molecule has no coordinates"))
    sx = 0.0
    sy = 0.0
    sz = 0.0
    @inbounds @simd for c in cs
        sx += c[1]
        sy += c[2]
        sz += c[3]
    end
    nf = Float64(n)
    mx = sx / nf
    my = sy / nf
    mz = sz / nf
    out = Matrix{Float64}(undef, 3, n)
    @inbounds @simd for j in 1:n
        c = cs[j]
        out[1, j] = c[1] - mx
        out[2, j] = c[2] - my
        out[3, j] = c[3] - mz
    end
    return out
end

"""
Spherical (r, theta, phi) per column of the (3, n) cartesian matrix c,
returned as a (3, n) matrix sharing c's column index (the atom/point).
theta = acos(z/r) lies in [0, π] and phi = atan(y, x) in (-π, π].

r = 0 would make theta a 0/0; it is handled without one. The angle is arbitrary there
and unobservable downstream, since `j_l(0)` = 0 for every l > 0.

# Arguments
- `c`: (3, n) cartesian coordinates; rows are x, y, z.
"""
function toSpherical(c::AbstractMatrix{<:Real})::Matrix{Float64}
    size(c, 1) == 3 || throw(
        MoleculeError(
            "toSpherical: expected a (3, n) matrix with rows (x, y, z); " *
            "got $(size(c, 1)) rows",
        ),
    )
    n = size(c, 2)
    out = Matrix{Float64}(undef, 3, n)
    @inbounds for j in 1:n
        x = Float64(c[1, j])
        y = Float64(c[2, j])
        z = Float64(c[3, j])
        rj = sqrt(x * x + y * y + z * z)
        rsafe = rj > 0.0 ? rj : 1.0   # see the r = 0 note above
        out[1, j] = rj
        out[2, j] = acos(clamp(z / rsafe, -1.0, 1.0))
        out[3, j] = atan(y, x)
    end
    return out
end

"""
Resolve per-element radii through
[`lookupRadii`](@ref BAYSOL.MolecularStructure.lookupRadii); throws
MoleculeError on an empty list or any element with no radius data.

A negative radius is clamped to 0.0. Shannon's tables carry a handful of
these (h1+, c4+, n5+) as extrapolation artifacts of fitting to
coordination-number trends, not as physical sizes.

# Arguments
- `es`: element/ion strings, one per atom.
"""
function _computeRadii(es::Vector{String})::Vector{Float64}
    isempty(es) && throw(MoleculeError("the molecule has no elements"))
    pairs = lookupRadii(es)
    out = Vector{Float64}(undef, length(pairs))
    @inbounds for i in eachindex(pairs)
        el, rad = pairs[i]
        rad === nothing && throw(MoleculeError("no radius data for element \"$el\""))
        out[i] = max(0.0, rad)   # negative table entries are artifacts; see above
    end
    return out
end

"""
    _toTuples(cs) -> Vector{NTuple{3,Float64}}

Normalize any iterable of 3-component coordinates to Float64 tuples (identity
when already Vector{NTuple{3,Float64}}). Throws MoleculeError if an entry
lacks 3 components.

# Arguments
- `cs`: iterable of per-atom coordinates.
"""
_toTuples(cs::Vector{NTuple{3,Float64}}) = cs
function _toTuples(cs)
    out = Vector{NTuple{3,Float64}}(undef, length(cs))
    @inbounds for (i, c) in enumerate(cs)
        length(c) == 3 || throw(MoleculeError("each coordinate needs 3 components"))
        out[i] = (Float64(c[1]), Float64(c[2]), Float64(c[3]))
    end
    return out
end

"""
Build a Molecule: coords are centred at the centroid, both coordinate
frames computed now, `radii/vols/rMax` on first access.

# Arguments
- `name`: molecule label.
- `elms`: element/ion string per atom, e.g. "c", "Fe", "o2-". Case is
        normalized to lowercase (the radii and form-factor tables are lowercase-keyed),
        so elms(m) returns the lowercased strings.
- `coords`: per-atom (x, y, z) in any frame; length must match elms.
"""
function create(name::AbstractString, elms::AbstractVector{<:AbstractString}, coords)
    es = String[lowercase(e) for e in elms]   # radii/form-factor tables are lowercase-keyed
    return _build(name, es, coords, @closure(() -> _computeRadii(es)))
end

"""
[`create`](@ref)'s body: `es` are the already-lowercased element strings and
`radii` the zero-argument thunk that supplies the per-atom radii on first access.
Unexported; [`create`](@ref) is the only production caller, and the unit tests and
`test/visualize` scripts call it directly to build molecules with hand-picked radii.
"""
function _build(name::AbstractString, es::Vector{String}, coords, radii)
    cs = _toTuples(coords)
    n  = length(cs)
    n == length(es) || throw(
        MoleculeError("$n coordinates but $(length(es)) elements: they must match"),
    )
    cart = _center(cs)
    sph  = toSpherical(cart)
    rad  = Lazy{Vector{Float64}}(radii)
    rmax = Lazy{Float64}(@closure(() -> maximum(force(rad))))
    tree = Lazy{KDTree}(@closure(() -> KDTree(cart)))

    # Per-atom displaced-solvent volume (see `excludedVolume`). The max radius is
    # recomputed here, not taken from force(rmax), so forcing vols does not also
    # mark rMax as forced.
    vol = Lazy{Vector{Float64}}(
        @closure(() -> begin
            rv = force(rad)
            excludedVolume(cart, rv, force(tree), maximum(rv))
        end)
    )
    return Molecule(String(name), es, n, cart, sph, rad, vol, rmax, tree)
end

"(3, n) centroid-centred cartesian coordinates; rows are x, y, z."
coordsCartesian(m::Molecule)::Matrix{Float64} = m._cart

"(3, n) spherical coordinates about the centroid; rows are r, theta, phi."
coordsSpherical(m::Molecule)::Matrix{Float64} = m._sph

"Number of atoms."
nAtoms(m::Molecule)::Int = m._n

"Per-atom radius; resolved and cached on first call."
radii(m::Molecule)::Vector{Float64} = force(m._radii)

"""
Per-atom excluded (displaced-solvent) volume. This is not the isolated van der Waals
volume; use [`BAYSOL.Geometry.sphereVolume`](@ref) on the radii.
"""
vols(m::Molecule)::Vector{Float64} = force(m._vols)

"""
Largest per-atom radius in the molecule; forces (and caches) radii.

[`sasa`](@ref BAYSOL.Geometry.sasa)'s coarse neighbour filter needs this to bound how
far away an atom can still occlude another, before any individual radius is known.
"""
rMax(m::Molecule)::Float64 = force(m._rMax)

"""
A KDTree over `coordsCartesian(m)`.
"""
neighbourTree(m::Molecule)::KDTree = force(m._tree)

"Element/ion string per atom."
elms(m::Molecule)::Vector{String} = m._elms

"Molecule label."
name(m::Molecule)::String = m._name

"""
Log (`@info`, once per structure) the modified amino acids that the loader kept from the
HETATM records of `atoms`, with the residue count per name. `MSE`, `SEP`, ... are part of
the polymer and stay in the molecule ([`polymerSelector`](@ref)).
"""
function _logModifiedAminoAcids(path::AbstractString, atoms)::Nothing
    kept = Dict{String,Set{Tuple{String,String}}}()
    for at in atoms
        ishetero(at) || continue
        name = uppercase(resname(at))
        name in STANDARD_AMINO_ACIDS && continue
        isAminoAcid(name) || continue
        push!(get!(kept, name, Set{Tuple{String,String}}()), _residueKey(at))
    end
    isempty(kept) && return nothing
    stem = replace(splitext(basename(path))[1], r"_pH[0-9.]+_.*$" => "")
    _warnOnce("aminos", joinpath(dirname(path), stem); level = :info) do
        counts = join(
            ("$k: $(length(v)) residue(s)" for (k, v) in sort!(collect(kept); by = first)),
            ", ",
        )
        "\"$stem\": kept modified amino acids from the HETATM records ($counts); " *
        "they are hydrogenated through their standard parent where they have one"
    end
    return nothing
end

"Whether `name` is a ligand of a known composition ([`isLigand`](@ref)); `false` offline."
function _isKnownLigand(name::AbstractString)::Bool
    try
        return isLigand(name)
    catch e
        e isa ComponentError || rethrow()
        return false
    end
end

"""
Log, once per structure, what the loader did with the HETATM groups that are neither
polymer residues nor waters, with the number of residues per residue name: an `@info` for
the ligands kept; a `@warn` for the residues kept although their component has no known
composition (`UNK`, `UNL`, a name the dictionary does not know, or offline), whose atoms
scatter with the elements of the file and whatever hydrogens it has; and a `@warn` for the
atoms dropped because their element is unknown (never silently). `kept` are the atoms
selected, `all` every atom of the model.
"""
function _logLigands(path::AbstractString, kept, all)::Nothing
    byName(ats) = begin
        d = Dict{String,Set{Tuple{String,String}}}()
        for at in ats
            ishetero(at) || continue
            name = uppercase(resname(at))
            (name in WATER_NAMES || _isPolymerAtom(at)) && continue
            push!(get!(d, name, Set{Tuple{String,String}}()), _residueKey(at))
        end
        d
    end
    counts(d) = join(
        ("$k: $(length(v)) residue(s)" for (k, v) in sort!(collect(d); by = first)),
        ", ",
    )
    stem = replace(splitext(basename(path))[1], r"_pH[0-9.]+_.*$" => "")
    base = joinpath(dirname(path), stem)
    keptD = byName(kept)
    if !isempty(keptD)
        _warnOnce("ligands", base; level = :info) do
            "\"$stem\": kept ligands from the HETATM records ($(counts(keptD))); they " *
            "scatter with the hydrogens the file gives, none are added"
        end
        unknown = filter(p -> !_isKnownLigand(p.first), keptD)
        isempty(unknown) || _warnOnce("ligands-unknown", base) do
            "\"$stem\": kept HETATM residues without component data " *
            "($(counts(unknown))); their atoms scatter with the elements of the file"
        end
    end
    keptIds = Set(objectid(at) for at in kept)
    lost = byName(at for at in all if !(objectid(at) in keptIds))
    isempty(lost) || _warnOnce("ligands-dropped", base) do
        "\"$stem\": dropped HETATM atoms of an unknown element ($(counts(lost)))"
    end
    return nothing
end

"""
Parse whatever structure is at `path` into a Molecule: a `.cif` (the canonical format), or a
`.pdb`, which is converted to mmCIF first ([`pdbToCif`](@ref)). It works the same whether
the file is heavy-atom-only or hydrogenated. Atoms are collected by
[`_modelSelector`](@ref) (no heavyatomselector), so a heavy-only file yields just its heavy
atoms, and a hydrogenated file keeps its hydrogens too. Ligands ([`isLigand`](@ref)) are
kept. Waters never are. The first model is read. Chains are told apart by their unique id
(`label_asym_id`), so two chains that share an author id and residue numbers both stay in
the model. True duplicate atoms ([`dropDuplicateRows`](@ref)) are counted once. Chain ids
never reach the model.

# Arguments
- `path`: path to any parseable `.cif` or `.pdb`, e.g. from [`resolveStruct`](@ref) or
    [`resolveHydrogens`](@ref BAYSOL.Hydrogenator.resolveHydrogens).
- `ligands`: keep the ligands too (waters stay out; default [`KEEP_LIGANDS`](@ref));
    `false` is the polymer alone ([`polymerSelector`](@ref)).
- `hydrogens`: keep the hydrogens of the file (default `true`); `false` drops them, as the
    source of a model does that is not a local `.pdb` ([`_keepsFileHydrogens`](@ref)).

# Returns
- `Molecule` built from each atom's element and coordinates.

# Exceptions
- [`MoleculeError`](@ref): no such file, a file that cannot be parsed, or no atom record.
"""
function loadMolecule(
    path::AbstractString; ligands::Bool = KEEP_LIGANDS, hydrogens::Bool = true,
)::Molecule
    isfile(path) || throw(MoleculeError("no such file: $path"))
    key = splitext(basename(path))[1]
    local struc
    try
        cifPath = isCifPath(path) ? String(path) : _storePdbAsCif(path)
        d = readCif(cifPath)
        rows = dropDuplicateRows(d, modelRows(d, 1))
        isempty(rows) && throw(MoleculeError("no atom records in \"$path\""))
        struc = BioStructures.MolecularStructure(loaderView(d, rows); structure_name = key)
    catch e
        e isa MoleculeError && rethrow()
        throw(MoleculeError("failed parsing \"$path\": $(sprint(showerror, e))"))
    end
    # first model whatever its number (an ensemble member
    # extracted to its own file keeps e.g. MODEL 63)
    models = collectmodels(struc)
    isempty(models) && throw(MoleculeError("no atom records in \"$path\""))
    model = first(models)
    selector = _modelSelector(model; ligands)
    keep = hydrogens ? selector : at -> selector(at) && !hydrogenselector(at)
    atoms = collectatoms(model, keep)

    _logModifiedAminoAcids(path, atoms)
    ligands && _logLigands(path, atoms, collectatoms(model))

    n       = length(atoms)
    elmsV   = Vector{String}(undef, n)
    coordsV = Vector{NTuple{3,Float64}}(undef, n)

    @inbounds for (i, at) in enumerate(atoms)
        el = element(at)
        # an ion written as an ATOM record (`MG` of residue `IUM`) is read like a HETATM one
        hetero     = ishetero(at) || _isKnownLigand(resname(at))
        elmsV[i]   = isempty(el) ? _inferElement(atomname(at), hetero) : el
        c          = coords(at)
        coordsV[i] = (Float64(c[1]), Float64(c[2]), Float64(c[3]))
    end

    return create(key, elmsV, coordsV)
end
