# SPDX-License-Identifier: GPL-3.0-or-later

# Modified nucleotides through their base. pdb2pqr only knows the standard residues, so a
# modified one (PSU, 5MC, 2MG, ...) is relabelled to the standard residue of its base for
# the run, and given its own name back afterwards.

"""
The name of the standard residue pdb2pqr hydrogenates a modified nucleotide of class
`class` (`:dna` or `:rna`) and natural base `base` (`"A" "C" "G" "U" "T"`) as, or `nothing`.

RNA is `A C G U`, DNA `DA DC DG DT`. Two cases were measured with pdb2pqr (PARSE). An RNA
component whose base is `T` (ribothymidine) is `U`: RNA has no T residue, and the 5-methyl
is only an extra heavy atom (kept, its hydrogens not placed, like any hydrogen that exists
only in a modification). A DNA component whose base is `U` is `DT`. pdb2pqr accepts the
name `DU` but places no hydrogen on it (1BNA with its thymines renamed: 0 of 48), while
as `DT` the ring hydrogens are placed. The one it cannot place is the 5-position hydrogen,
which a methyl-less residue has.
"""
function _standardName(class::Symbol, base::AbstractString)::Union{Nothing,String}
    if class === :rna
        b = base == "T" ? "U" : base
        return b in ("A", "C", "G", "U") ? b : nothing
    elseif class === :dna
        base == "U" && return "DT"
        return base in ("A", "C", "G", "T") ? "D" * base : nothing
    end
    return nothing
end

"""
The residues of the structure at `path` (a `.cif` or a `.pdb`) that are DNA written with
RNA letters: a residue named `A`, `C`, `G` or `U` (RNA in the dictionary) with no `O2'`
(or `O2*`) atom, and every residue named `T` (there is no RNA T). pdb2pqr takes the plain
letters as RNA. It would add an `O2'` oxygen to each, and place no hydrogen on a `T`.

The decision is per residue, on that residue's atoms alone. A chain that mixes both (a DNA
residue in an RNA, as in 246D) is relabelled residue by residue, which is right for a true
chimera. The price: an RNA residue whose `O2'` is missing from the model is taken for DNA,
while its chain-mates keep their RNA names. `A C G` become `DA DC DG`, and `U` and `T`
become `DT` (a uracil without `O2'` is the DNA-class U of [`_standardName`]).

# Returns
`Dict` residue key `(chain, number)` (of a `.pdb`: columns 22 and 23-27, stripped) `=>
standard DNA name`.
"""
function plainLetterDna(path::AbstractString)
    dna = Dict("A" => "DA", "C" => "DC", "G" => "DG", "U" => "DT", "T" => "DT")
    out = Dict{Tuple{String,String},String}()
    for r in _scanResidues(path)
        haskey(dna, r.name) || continue
        (r.name == "T" || !("O2'" in r.atoms)) && (out[r.key] = dna[r.name])
    end
    return out
end

"The original atom-name field (columns 13-16) and element (77-78) of an aliased atom."
const AliasBack = @NamedTuple{field::String, element::String}

"""
Atoms of a modified amino acid that the parent has under another name: `(parent, atom)
=> name run as`. `MSE` (parent `MET`) has `SE` where `MET` has `SD`. `SEC` (parent `CYS`)
has `SE` for `SG`. pdb2pqr drops an atom it does not know and builds the missing one at
its own position, 2.4 A from the selenium on SASDH39. So the atom runs under the parent's
name, and gets its name and element back afterwards.
"""
const AMINO_ATOM_ALIASES = Dict(("MET", "SE") => "SD", ("CYS", "SE") => "SG")

"""
Whether `i`, a [`component`](@ref BAYSOL.MolecularStructure.component) record, is a
**modified amino acid**: a peptide-linking or peptide-terminus component
([`isAminoAcid`](@ref BAYSOL.MolecularStructure.isAminoAcid)) that is neither one
of the twenty standard names
([`STANDARD_AMINO_ACIDS`](@ref BAYSOL.MolecularStructure.STANDARD_AMINO_ACIDS)) nor `UNK`.
"""
_isModifiedAmino(i) =
    _isAminoType(i.type) && !(i.id in STANDARD_AMINO_ACIDS) && i.id != "UNK"

"""
The heavy atoms of the twenty standard amino acids by their PDB names (`OXT` left out), the
atoms a modified amino acid must have to be run as its parent: pdb2pqr invents the heavy
atoms a residue lacks (homoserine `HSE` run as `SER` would get an `OG` of its own), so a
residue that does not have all of its parent's atoms is not run as it.
"""
const STANDARD_AMINO_ATOMS = Dict(
    "ALA" => ("N", "CA", "C", "O", "CB"),
    "ARG" => ("N", "CA", "C", "O", "CB", "CG", "CD", "NE", "CZ", "NH1", "NH2"),
    "ASN" => ("N", "CA", "C", "O", "CB", "CG", "OD1", "ND2"),
    "ASP" => ("N", "CA", "C", "O", "CB", "CG", "OD1", "OD2"),
    "CYS" => ("N", "CA", "C", "O", "CB", "SG"),
    "GLN" => ("N", "CA", "C", "O", "CB", "CG", "CD", "OE1", "NE2"),
    "GLU" => ("N", "CA", "C", "O", "CB", "CG", "CD", "OE1", "OE2"),
    "GLY" => ("N", "CA", "C", "O"),
    "HIS" => ("N", "CA", "C", "O", "CB", "CG", "ND1", "CD2", "CE1", "NE2"),
    "ILE" => ("N", "CA", "C", "O", "CB", "CG1", "CG2", "CD1"),
    "LEU" => ("N", "CA", "C", "O", "CB", "CG", "CD1", "CD2"),
    "LYS" => ("N", "CA", "C", "O", "CB", "CG", "CD", "CE", "NZ"),
    "MET" => ("N", "CA", "C", "O", "CB", "CG", "SD", "CE"),
    "PHE" => ("N", "CA", "C", "O", "CB", "CG", "CD1", "CD2", "CE1", "CE2", "CZ"),
    "PRO" => ("N", "CA", "C", "O", "CB", "CG", "CD"),
    "SER" => ("N", "CA", "C", "O", "CB", "OG"),
    "THR" => ("N", "CA", "C", "O", "CB", "OG1", "CG2"),
    "TRP" => (
        "N", "CA", "C", "O", "CB", "CG", "CD1", "CD2", "NE1", "CE2", "CE3", "CZ2",
        "CZ3",
        "CH2",
    ),
    "TYR" => ("N", "CA", "C", "O", "CB", "CG", "CD1", "CD2", "CE1", "CE2", "CZ", "OH"),
    "VAL" => ("N", "CA", "C", "O", "CB", "CG1", "CG2"),
)

# the names a force field or an MD package gives to a protonation state of an amino
# acid (`HIE`, `CYX`, ...): not standard residue names, but amino acids all the same
const PROTONATION_STATE_NAMES = Set([
    "HID", "HIE", "HIP", "HSD", "HSE", "HSP", "HIN", "CYX", "CYM", "CYS2", "ASH", "GLH",
    "LYN", "LYP", "ARN", "TYM", "ASPH", "GLUH",
])

"""
The standard amino acid a modified amino acid `i` runs as in pdb2pqr, or `nothing`. That is
its parent ([`aminoParent`](@ref BAYSOL.MolecularStructure.aminoParent)), unless it is a
**D** amino acid (the dictionary type starts with `d-`). pdb2pqr places hydrogens from the
internal coordinates of the L form. Run as its L parent, a mirrored alanine got its `HA`
0.58 A from its `CB` (2.05 A in the L residue). So a D residue keeps its heavy atoms, gets
no hydrogens, and counts as having no parent.
"""
_aminoRunAs(i) = startswith(i.type, "d-") ? nothing : aminoParent(i.id)

"""
The standard amino acid a residue of component `i` with the heavy atom names `atoms` is run
as ([`_aminoRunAs`](@ref)), or `nothing` if it lacks one of that parent's heavy atoms
([`STANDARD_AMINO_ATOMS`](@ref); the atoms of [`AMINO_ATOM_ALIASES`](@ref) count under the
parent's name).
"""
function _runsAsParent(i, atoms)
    parent = _aminoRunAs(i)
    parent === nothing && return nothing
    have = Set(get(AMINO_ATOM_ALIASES, (parent, a), a) for a in atoms)
    return all(in(have), STANDARD_AMINO_ATOMS[parent]) ? parent : nothing
end

"""
    relabelModified(inPath, outPath) -> NamedTuple

Write to `outPath` a copy of the .pdb at `inPath` in which each residue is given the name
of a standard residue, with record type `ATOM`, so that pdb2pqr hydrogenates it. The
residues are: a modified nucleotide ([`_isModified`](@ref)) with a known base, a
legacy-named nucleotide (`legacyNucleotidesInFile`: `ADE`, `GUA`, ...), or a modified
amino acid with a known standard parent (`aminoParent`: `MSE` is `MET`). The name is
that of the standard residue of the base ([`_standardName`](@ref)), or of the parent. The
other lines are copied unchanged.

# Returns
`(; plan, aliases, noBase, noParentAmino, renumbered, stripped)`: `aliases` maps
`(residue key, atom name as run)` to the original atom-name field and element of the
atoms run under a parent's name ([`AMINO_ATOM_ALIASES`](@ref)), for
[`restoreModified!`](@ref); `noParentAmino` is the number of modified amino acid
residues left as they were for want of a standard parent; `renumbered` says the atom
serials were not all integers (hybrid-36) and the copy numbers its atoms afresh; `plan`
maps the residue key `(chain, number with insertion code)` to `(; name, record)`, the
original residue name and record type columns, for [`restoreModified!`](@ref); `noBase`
is the number of modified residues left as they were for want of a base; `stripped` is
the number of atoms left out of the copy: hydrogens of amino acid `ATOM` records
(pdb2pqr rebuilds them and stops on names it does not know, such as `H01`) and the
extra heavy atoms of a residue, see `_isExtraAminoAtom`.

# Exceptions
- `SystemError`: a path cannot be read or written.
"""
function relabelModified(inPath::AbstractString, outPath::AbstractString)
    plan = Dict{Tuple{String,String},NamedTuple{(:name, :record),Tuple{String,String}}}()
    skipped = Set{Tuple{String,String}}()
    skippedAmino = Set{Tuple{String,String}}()
    aliases =
        Dict{Tuple{Tuple{String,String},String},AliasBack}()
    legacy = legacyNucleotidesInFile(inPath)
    plain = plainLetterDna(inPath)
    # residue name => (kind, standard name it is run as): kind is `:nucleotide` or
    # `:amino` for a modified residue, `:none` otherwise
    seen = Dict{String,Tuple{Symbol,Union{Nothing,String},Any}}()
    atomsOf = Dict(r.key => r.atoms for r in _scanResidues(inPath))
    # hybrid-36 atom serials (`B0205`, in files of more than 99999 atoms) are not read by
    # pdb2pqr, which does not need them. The copy numbers its atoms afresh.
    renumber = any(
        l ->
            (startswith(l, "ATOM") || startswith(l, "HETATM")) && length(l) >= 11 &&
            tryparse(Int, strip(SubString(l, 7, 11))) === nothing,
        eachline(inPath),
    )
    serial = 0
    stripped = 0
    open(outPath, "w") do io
        for line in eachline(inPath)
            if renumber && (startswith(line, "ANISOU") || startswith(line, "CONECT"))
                continue   # they refer to the serials
            end
            isAtom = startswith(line, "ATOM") || startswith(line, "HETATM")
            if isAtom && length(line) >= 27
                name = uppercase(strip(SubString(line, 18, 20)))
                kind, new, info = get!(seen, name) do
                    info = try
                        component(name)
                    catch e
                        e isa ComponentError || rethrow()
                        nothing
                    end
                    info === nothing && return (:none, nothing, nothing)
                    if _isModifiedAmino(info)
                        return (:amino, _aminoRunAs(info), info)
                    end
                    _isModified(info) || return (:none, nothing, nothing)
                    info.base === nothing && return (:nucleotide, nothing, info)
                    (:nucleotide, _standardName(info.class, info.base), info)
                end
                # pdb2pqr rebuilds the hydrogens of an amino acid, and reads any it does
                # not know by name (`H01` of an MD frame) as a gap in the chain. So those
                # are dropped. Nucleotide hydrogens stay (pdb2pqr keeps the ones it knows).
                if startswith(line, "ATOM") && _isHydrogenRecord(line) &&
                   (
                       kind === :amino || haskey(STANDARD_AMINO_ATOMS, name) ||
                       name in PROTONATION_STATE_NAMES
                   )
                    stripped += 1
                    continue
                end
                key = _residueKey(line)
                if kind === :amino && new !== nothing
                    new = _runsAsParent(info, atomsOf[key])
                end
                lg =
                    isempty(legacy) ? nothing :
                    get(legacy, key, nothing)
                lg === nothing || (new = _standardName(lg.class, lg.base))
                haskey(plain, key) && (new = plain[key])
                # The same for a standard residue that carries one (`CBS` of a serine
                # that is part cysteine in the crystal).
                if new === nothing && kind === :none && startswith(line, "ATOM") &&
                   _isExtraAminoAtom(line, name, get(atomsOf, key, ()))
                    stripped += 1
                    continue
                end
                if new !== nothing
                    plan[key] = (; name = String(SubString(line, 18, 20)),
                        record = String(SubString(line, 1, 6)))
                    # A heavy atom the parent does not have (the methyl `CZ` of a
                    # methylhistidine) is held back. See `_isExtraAminoAtom`.
                    if kind === :amino && _isExtraAminoAtom(line, new, atomsOf[key])
                        stripped += 1
                        continue
                    end
                    line =
                        "ATOM  " * SubString(line, 7, 17) * lpad(new, 3) *
                        SubString(line, 21)
                    # An atom the parent has under another name (Se for S) runs under it.
                    atom = String(strip(SubString(line, 13, 16)))
                    alias =
                        kind === :amino ? get(AMINO_ATOM_ALIASES, (new, atom), nothing) :
                        nothing
                    if alias !== nothing
                        l = rpad(line, 78)
                        aliases[(key, alias)] = (;
                            field = String(SubString(l, 13, 16)),
                            element = String(SubString(l, 77, 78)),
                        )
                        line =
                            SubString(l, 1, 12) * rpad(" " * alias, 4) *
                            SubString(l, 17, 76) * lpad(first(alias, 1), 2) *
                            SubString(l, 79)
                    end
                elseif kind === :nucleotide
                    push!(skipped, key)
                elseif kind === :amino
                    push!(skippedAmino, key)
                end
            end
            if renumber && isAtom && length(line) >= 11
                serial += 1
                line =
                    SubString(line, 1, 6) * lpad(mod1(serial, 99999), 5) *
                    SubString(line, 12)
            end
            println(io, line)
        end
    end
    return (;
        plan, aliases, noBase = length(skipped), noParentAmino = length(skippedAmino),
        renumbered = renumber, stripped,
    )
end

"""
    restoreModified!(path, plan)

Rewrite the pdb2pqr output at `path` so that each residue in `plan` (from
[`relabelModified`](@ref)) has its original residue name and record type again, with its
hydrogens. Residues are matched on chain, number and insertion code, which pdb2pqr keeps.
The exception is a blank chain id in the input. pdb2pqr names that chain itself, so the
match is on number and insertion code alone.

# Exceptions
- `SystemError`: `path` cannot be read or written.
"""
function restoreModified!(path::AbstractString, plan, aliases = nothing)::Nothing
    isempty(plan) && return nothing
    lines = readlines(path)
    for (i, line) in enumerate(lines)
        (startswith(line, "ATOM") || startswith(line, "HETATM")) || continue
        length(line) >= 27 || continue
        key = _residueKey(line)
        # A blank chain id in the input comes back as the segment id that pdb2pqr assigns.
        orig = get(plan, key, get(plan, ("", key[2]), nothing))
        orig === nothing && continue
        lines[i] = orig.record * SubString(line, 7, 17) * orig.name * SubString(line, 21)
        # An atom that ran under its parent's name (`SE` as `SD`) gets its own back.
        aliases === nothing && continue
        back = get(aliases, (key, String(strip(SubString(line, 13, 16)))), nothing)
        if back !== nothing
            l = rpad(lines[i], 78)
            lines[i] =
                SubString(l, 1, 12) * back.field * SubString(l, 17, 76) * back.element *
                SubString(l, 79)
        end
    end
    write(path, join(lines, "\n") * "\n")
    return nothing
end

"Whether the `ATOM` line is a hydrogen or deuterium (element columns, else the atom name)."
function _isHydrogenRecord(line::AbstractString)::Bool
    length(line) >= 16 || return false
    element = length(line) >= 78 ? strip(SubString(line, 77, 78)) : ""
    isempty(element) || return element in ("H", "D")
    return startswith(lstrip(isdigit, strip(SubString(line, 13, 16))), r"[HD]")
end

# Terminal oxygen names that are not in `STANDARD_AMINO_ATOMS` and that pdb2pqr knows.
const _TERMINAL_ATOMS = ("OXT", "OT1", "OT2", "OC1", "OC2", "O1", "O2", "O'", "O''")

"""
    _isExtraAminoAtom(line, residue, atoms) -> Bool

Whether the heavy atom of the `ATOM`/`HETATM` `line` is one that the standard amino acid
`residue` does not have (the methyl `CZ` of a methylhistidine run as `HIS`, the `CBS` and
`SG` of a serine that is part cysteine in the crystal) in a residue that has all the heavy
atoms of it (`atoms` are the residue's atom names). pdb2pqr reads such an atom as a gap in
the chain and stops, so [`relabelModified`](@ref) leaves it out of the copy it runs, and
[`restoreDroppedAtoms!`](@ref) puts it back: no deposited heavy atom is lost. Hydrogens and
the terminal oxygens pdb2pqr knows are not extra.
"""
function _isExtraAminoAtom(line::AbstractString, residue::AbstractString, atoms)::Bool
    template = get(STANDARD_AMINO_ATOMS, residue, nothing)
    template === nothing && return false
    atom = String(strip(SubString(line, 13, 16)))
    get(AMINO_ATOM_ALIASES, (residue, atom), atom) in template && return false
    startswith(lstrip(isdigit, atom), 'H') && return false
    atom in _TERMINAL_ATOMS && return false
    have = Set(get(AMINO_ATOM_ALIASES, (residue, a), a) for a in atoms)
    return all(in(have), template)
end
