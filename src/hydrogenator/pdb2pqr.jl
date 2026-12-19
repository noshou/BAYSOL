# SPDX-License-Identifier: GPL-3.0-or-later

# pdb2pqr: explicit-hydrogen structure generation, for a chosen force field and
# titration method.

"""
Raised when pdb2pqr cannot be run or produces no usable output (bad input
path, non-zero exit, missing expected output file), or is asked for a force field
it does not have.
"""
struct Pdb2pqrError <: Exception
    msg::String
end
Base.showerror(io::IO, e::Pdb2pqrError) = print(io, "Pdb2pqrError: ", e.msg)

"""
The `--ff` argument of a force field in [`FORCE_FIELDS`](@ref), as pdb2pqr spells it
(upper case).

# Exceptions
- `Pdb2pqrError`: `ff` is not in [`FORCE_FIELDS`](@ref).
"""
function _ffArgument(ff::Symbol)::String
    ff in FORCE_FIELDS || throw(
        Pdb2pqrError(
            "unknown force field :$ff (expected one of $(join(FORCE_FIELDS, ", ")))",
        ),
    )
    return uppercase(String(ff))
end

"The pKa records `method` needs for the structure at `pdbPath` (`nothing`: none)."
_pKaRecords(m::Propka, pdbPath::AbstractString) =
    m.pKas === nothing ? propkaPkas(pdbPath) : m.pKas
_pKaRecords(::NoTitration, ::AbstractString) = nothing

"The pdb2pqr arguments that select `method`'s protonation model at `pH`."
_titrationArguments(::Propka, pH::Real) =
    ["--titration-state-method", "propka", "--with-ph", string(pH)]
_titrationArguments(::NoTitration, ::Real) = String[]

"Short name of `method` in the cache file name."
_methodTag(::Propka) = "propka"
_methodTag(::NoTitration) = "notitration"

"""
The terminus flag groups ([`_terminusGroups`](@ref)) of the chains that have a free
terminus to override, from the pKa `records` alone. A single group (or none) means every
chain agrees. [`NoTitration`](@ref) overrides nothing, so it has no groups.
"""
_cheapTerminusGroups(::Propka, records, pH::Real) =
    _terminusGroups(records, pH, _terminiChains(records))
_cheapTerminusGroups(::NoTitration, _, ::Real) = Dict{Vector{String},Vector{String}}()

"""
Python snippet that starts pdb2pqr with its repair limit lifted. pdb2pqr rebuilds the heavy
atoms a residue lacks only while at most 10 % (`REPAIR_LIMIT`) of the structure's heavy
atoms are missing. Above that it logs an error, goes on without repairing, and stops on
the hydrogens it put on the incomplete residues (`Found gap in biomolecule structure`;
models with truncated side chains, SASDN75). The limit is a constant of `pdb2pqr.main`
with no command-line option, so the module attribute is set before `main()`.
"""
const PDB2PQR_NO_REPAIR_LIMIT = join(
    [
        "import sys",
        "import pdb2pqr.main as m",
        "m.REPAIR_LIMIT = float('inf')",
        "sys.argv = ['pdb2pqr'] + sys.argv[1:]",
        "m.main()",
    ],
    "; ",
)

"""
The command that runs pdb2pqr (`pdb2pqr`, the path of its entry script) with the repair
limit lifted ([`PDB2PQR_NO_REPAIR_LIMIT`](@ref)): the Python of the same environment run
on the snippet. Without a Python next to the entry script, or for a frozen copy
(`BAYSOL_PDB2PQR`), the entry script itself.
"""
function _pdb2pqrCommand(pdb2pqr::AbstractString)::Cmd
    # A frozen pdb2pqr (`BAYSOL_PDB2PQR`) already
    # carries the lifted limit in its entry script.
    _toolOverride("BAYSOL_PDB2PQR") == pdb2pqr && return `$pdb2pqr`
    for dir in (dirname(pdb2pqr), dirname(dirname(pdb2pqr)))
        for name in ("python", "python.exe")
            py = joinpath(dir, name)
            isfile(py) && return `$py -c $PDB2PQR_NO_REPAIR_LIMIT`
        end
    end
    return `$pdb2pqr`
end

# ---------------------------------------------------------------------------
#                    pdb2pqr: explicit-hydrogen structure generation
# ---------------------------------------------------------------------------

"""
    dropBlankLines(inPath, outPath) -> Bool

Write to `outPath` a copy of the .pdb at `inPath` without its blank (or whitespace-only)
lines. pdb2pqr's reader stops at the first blank line and goes on with what it has read
so far, so a deposited file with a blank line in its header (the PHENIX statistics of
SASDFZ3) reaches it as a few `REMARK` records and no atoms (`No biomolecule heavy atoms
found`). Nothing is written when there is no such line.

# Returns
`true` when `outPath` was written (the file had a blank line), `false` otherwise.

# Exceptions
- `SystemError`: a path cannot be read or written.
"""
function dropBlankLines(inPath::AbstractString, outPath::AbstractString)::Bool
    lines = readlines(inPath)
    keep = filter(l -> !isempty(strip(l)), lines)
    length(keep) == length(lines) && return false
    write(outPath, join(keep, "\n") * "\n")
    return true
end

"""
Run pdb2pqr on `inPath` with the force field `ff` (a [`FORCE_FIELDS`](@ref) entry), the
titration arguments `titrationArgs` and the global --neutraln/--neutralc `flags`. The
hydrogenated output goes to `outPath`. Modified nucleotides run as the standard residue of
their base and get their own names back ([`relabelModified`](@ref)). The non-nucleotide
ends of a nucleic chain run under chain ids of their own ([`isolateChainEnds`](@ref)).
Throws [`Pdb2pqrError`](@ref) if pdb2pqr is not found, exits non-zero, does not produce
`outPath`, or leaves a nucleotide residue of the input out of it (see
[`_checkNucleotidesKept`](@ref)). Heavy atoms pdb2pqr dropped are put back
([`restoreDroppedAtoms!`](@ref)).

# Returns
The counts `(; restored, added, h5tDropped, ligands)` of that step.
"""
function _runPdb2pqr(
    inPath::AbstractString, ff::Symbol, titrationArgs::Vector{String},
    flags::Vector{String}, outPath::AbstractString,
)
    ffArg = _ffArgument(ff)
    tmpPqr = outPath * ".pqr"
    tools = force(_CONDA[])
    pdb2pqr = tools.pdb2pqr
    pdb2pqr === nothing && throw(Pdb2pqrError("pdb2pqr not found in CondaPkg environment"))
    # Chains that reuse an id and residue numbers get their own ids. The output keeps
    # them, since chain ids never reach the scattering model. True duplicate atoms are
    # dropped. Waters never scatter, and pdb2pqr's water optimisation fails on an oxygen
    # not named O/OW (`O1` in old crystal files), so they are removed from the copy.
    sanitized = outPath * ".sanitized.pdb"
    inPath =
        sanitizedCopy(inPath, sanitized; waters = true) === nothing ? inPath : sanitized
    # Residues without a backbone (C-alpha-only stretches, a split-off phosphate) cannot
    # be built on. They stay out of the run and are put back as deposited.
    heldPath = outPath * ".held.pdb"
    held = holdBackIncomplete(inPath, heldPath)
    base = held.held == 0 ? inPath : heldPath
    relabeled = outPath * ".relabeled.pdb"
    rel = relabelModified(base, relabeled)
    plan = rel.plan
    runIn = (isempty(plan) && !rel.renumbered && rel.stripped == 0) ? base : relabeled
    # a nucleic chain that starts or ends with a non-nucleotide: those ends run apart
    isolated = outPath * ".isolated.pdb"
    iso = isolateChainEnds(runIn, isolated)
    iso.changed && (runIn = isolated)
    # pdb2pqr reads a file only up to its first blank line
    unblanked = outPath * ".unblanked.pdb"
    dropBlankLines(runIn, unblanked) && (runIn = unblanked)
    errfile = outPath * ".stderr"   # in the caller's temporary directory
    tool =
        tools.pytools === nothing ? _pdb2pqrCommand(pdb2pqr) :
        `$(tools.pytools) pdb2pqr`
    cmd = `$tool --ff $ffArg $titrationArgs $flags`
    cmd = `$cmd --pdb-output $outPath $runIn $tmpPqr`
    try
        run(pipeline(setenv(cmd, tools.env); stdout = devnull, stderr = errfile))
    catch e
        e isa ProcessFailedException || rethrow()
        throw(
            Pdb2pqrError(
                "pdb2pqr failed on \"$inPath\" (--ff $ffArg)" * _stderrTail(errfile),
            ),
        )
    end
    isfile(outPath) || throw(
        Pdb2pqrError("pdb2pqr did not produce expected output for \"$inPath\""),
    )
    restoreChainEnds!(outPath, iso, inPath)
    restoreModified!(outPath, plan, rel.aliases)
    restoreHeldBack!(outPath, held)
    rm(relabeled; force = true)
    rm(heldPath; force = true)
    rm(isolated; force = true)
    rm(unblanked; force = true)
    balance = restoreDroppedAtoms!(inPath, outPath)
    _checkNucleotidesKept(inPath, outPath, ff)
    rm(sanitized; force = true)
    return balance
end

"""
Where [`resolveHydrogens`](@ref) caches the hydrogenated structure for
`(pdbPath, pH, ff, titration)` (present ⟺ a cache hit): a `.cif` for a `.cif` input
([`_hydrogensPathCif`](@ref)), else a `.pdb`.
"""
function _hydrogensPath(
    pdbPath::AbstractString, pH::Real, ff::Symbol, titration::TitrationMethod,
)::String
    isCifPath(pdbPath) && return _hydrogensPathCif(pdbPath, pH, ff, titration)
    return joinpath(
        _storeDir(),
        "$(splitext(basename(abspath(pdbPath)))[1])_pH$(Float64(pH))" *
        "_$(lowercase(String(ff)))_$(_methodTag(titration)).pdb",
    )
end

"""
Add explicit hydrogens: runs pdb2pqr on the structure at `pdbPath` and returns the path to
a hydrogen-included structure stored in the `MolecularStructure` store.

A `.cif` (the canonical format, from `resolveStruct`) is cut into chunks that fit a
`.pdb` (see `cif-bridge.jl`: at most 99,999 atoms, one-character chain ids). Each
chunk runs through pdb2pqr. The hydrogens, and the heavy atoms pdb2pqr adds, go into
a copy of the `.cif`, named `<stem>_<tag>_pH<pH>_<ff>_<method>_v<version>.cif`. The
heavy atoms of the `.cif` keep their names and ids and take the coordinates of
pdb2pqr. The copy holds the first model, without the input hydrogens. A `.pdb` runs
as one piece, as before, and gives a `.pdb`.

# Arguments
- `pdbPath`: path to a heavy-atom `.cif` (e.g. from `resolveStruct`), or `.pdb`.
- `pH`: solution pH, passed to pdb2pqr and used to resolve the termini flags when
    `titration` is pH-driven.

# Keywords
- `ff::Symbol=DEFAULT_FORCE_FIELD`: the force field, one of [`FORCE_FIELDS`](@ref).
- `titration::TitrationMethod=NoTitration()`: how titratable groups are protonated,
    [`Propka`](@ref) or [`NoTitration`](@ref). PROPKA is never implied.

# Returns
Absolute path to the hydrogen-included file, named after the structure, the pH, the force
field and the titration method (a repeat call with the same four is a cache hit).

# Exceptions
- `Pdb2pqrError`: no such file, unknown force field, a group of chains in contact
    that is too large for one `.pdb`, or pdb2pqr cannot be run or produces no output.
"""
function resolveHydrogens(
    pdbPath::AbstractString, pH::Real;
    ff::Symbol = DEFAULT_FORCE_FIELD, titration::TitrationMethod = NoTitration(),
)::String
    isfile(pdbPath) || throw(Pdb2pqrError("no such file: $pdbPath"))
    _ffArgument(ff)  # reject an unknown force field before anything is looked up
    if isCifPath(pdbPath)
        outCif = _hydrogensPathCif(abspath(pdbPath), pH, ff, titration)
        _cached(outCif) && return outCif
        return @lock _pathLock(outCif) begin
            _resolveHydrogensCif(abspath(pdbPath), pH, ff, titration)
        end
    end
    outPath = _hydrogensPath(abspath(pdbPath), pH, ff, titration)
    _cached(outPath) && return outPath
    # One pdb2pqr run per (structure, pH, ff, method). Concurrent callers wait, then
    # find the cached file.
    return @lock _pathLock(outPath) _resolveHydrogens(pdbPath, pH, ff, titration)
end

"""
Whether `outPath` is a usable cache hit: the file and its `.balance` side file. A file
without the side file, or with the three-field one that older versions wrote (no ligands
put back), is recomputed. It lacks the ligands pdb2pqr dropped.
"""
_cached(outPath::AbstractString)::Bool =
    isfile(outPath) && hydrogenationBalance(outPath) !== nothing

"""
Record the heavy-atom `balance` ([`restoreDroppedAtoms!`](@ref)) of the run that wrote
`outPath` beside it, so a later cache hit can report it ([`hydrogenationBalance`](@ref)).
"""
function _writeBalance(outPath::AbstractString, balance)::Nothing
    write(
        outPath * ".balance",
        "$(balance.restored)\t$(balance.added)\t$(balance.h5tDropped)\t" *
        "$(balance.ligands)\n",
    )
    return nothing
end

"""
    hydrogenationBalance(hydrogenated_path) -> Union{Nothing,NamedTuple}

The heavy-atom balance of the pdb2pqr run that wrote `hydrogenated_path`: `(; restored,
added, h5tDropped, ligands)`, the number of heavy atoms pdb2pqr dropped and that were put
back, the number it added, the `H5T` removed with a restored phosphorus and the atoms of the
ligand residues put back; `nothing` when none was recorded.
"""
function hydrogenationBalance(path::AbstractString)
    f = path * ".balance"
    isfile(f) || return nothing
    v = tryparse.(Int, split(strip(read(f, String)), '\t'))
    (length(v) == 4 && all(!isnothing, v)) || return nothing
    return (; restored = v[1], added = v[2], h5tDropped = v[3], ligands = v[4])
end

"""
The chain ids (column 22, stripped; a blank id is `""`) of the first model of the .pdb at
`path`, in order of first appearance, by text scan: no strict parse, so hybrid-36 serials
and other oddities pdb2pqr accepts do not matter.
"""
function _textChainIds(path::AbstractString)::Vector{String}
    ids = String[]
    for line in eachline(path)
        startswith(line, "ENDMDL") && break
        (startswith(line, "ATOM") || startswith(line, "HETATM")) || continue
        length(line) >= 22 || continue
        c = String(strip(SubString(line, 22, 22)))
        c in ids || push!(ids, c)
    end
    return ids
end

"""
Write to `dest` the lines of each run's output `(path, chains)` that belong to its
`chains` (ATOM, HETATM, ANISOU and TER records, by the chain-id column, verbatim, first
model only), run after run, then `END`.
"""
function _mergeChainsByText(runs, dest::AbstractString)::Nothing
    open(dest, "w") do io
        for (path, chains) in runs
            for line in eachline(path)
                startswith(line, "ENDMDL") && break
                (
                    startswith(line, "ATOM") || startswith(line, "HETATM") ||
                    startswith(line, "ANISOU") || startswith(line, "TER")
                ) || continue
                length(line) >= 22 || continue
                String(strip(SubString(line, 22, 22))) in chains && println(io, line)
            end
        end
        println(io, "END")
    end
    return nothing
end

"The body of [`resolveHydrogens`](@ref), run under the lock of its output path."
function _resolveHydrogens(
    pdbPath::AbstractString, pH::Real, ff::Symbol, titration::TitrationMethod,
)::String
    abspdb = abspath(pdbPath)
    storedir = _storeDir()
    outPath = _hydrogensPath(abspdb, pH, ff, titration)

    if !_cached(outPath)
        records = _pKaRecords(titration, abspdb)
        targs = _titrationArguments(titration, pH)
        # Cheap pre-check from the pKa records alone, no file I/O: is there a real termini
        # conflict? A chain with no free terminus cannot disagree, so the chain list is not
        # needed. This matters because some legacy .pdb fixtures (for example non-standard
        # MODEL-record spacing from a DCD-to-PDB converter) fail BioStructures' strict
        # parser, though pdb2pqr reads them. The no-conflict case must never need that.
        cheapGroups = _cheapTerminusGroups(titration, records, pH)

        # Inside the store, so the final move is a rename within one directory
        # (a reader sees the whole file or none).
        tmpdir = mktempdir(storedir)
        try
            if length(cheapGroups) ≤ 1
                # Common case: every chain (if any has a free terminus) rounds to the
                # same termini decision. One pdb2pqr run on the whole structure, with
                # no BioStructures parse.
                flags = isempty(cheapGroups) ? String[] : only(keys(cheapGroups))
                tmpOut = joinpath(tmpdir, "hydrogenated.pdb")
                balance = _runPdb2pqr(abspdb, ff, targs, flags, tmpOut)
                # The caller holds this key's lock, and the key fixes the output,
                # so replacing an existing file is harmless.
                mv(tmpOut, outPath; force = true)
                _writeBalance(outPath, balance)
            else
                # Genuine conflict: the full chain list is needed, so a chain with no
                # free terminus is still kept in exactly one group. It is read by text,
                # from the chain-id column, since BioStructures' strict parser refuses
                # files pdb2pqr handles (hybrid-36 atom serials). These are the ids
                # pdb2pqr sees, after `sanitizedCopy`, which gives a reused id (SASDBZ2:
                # ten blank-chain linkers) its own. The run outputs carry those ids.
                # `_mergeChainsByText` keeps only the listed chains, so the ids of the
                # original file alone would drop the relabelled chains from the merge.
                chainsPdb = joinpath(tmpdir, "chains.pdb")
                chainsSrc =
                    if sanitizedCopy(abspdb, chainsPdb; waters = true) === nothing
                        abspdb
                    else
                        chainsPdb
                    end
                groups = _terminusGroups(records, pH, _textChainIds(chainsSrc))
                # Chains need different --neutraln/--neutralc settings, which pdb2pqr
                # cannot apply per chain in one run. So run pdb2pqr once per flag
                # combination, always on the FULL original structure, never a chain
                # subset. PROPKA and pdb2pqr then see the intact complex. Interface
                # termini are the most sensitive to neighbouring chains, so isolating
                # a chain would change the context, not just the flag. From each run,
                # keep only the chains that needed its flags, and merge those slices
                # into one structure by text, lines verbatim.
                runs = Tuple{String,Vector{String}}[]
                total = (; restored = 0, added = 0, h5tDropped = 0, ligands = 0)
                for (i, (flags, groupChains)) in enumerate(groups)
                    tmpOut = joinpath(tmpdir, "run$(i).pdb")
                    b = _runPdb2pqr(abspdb, ff, targs, flags, tmpOut)
                    total = map(+, total, b)
                    push!(runs, (tmpOut, groupChains))
                end
                merged = joinpath(tmpdir, "merged.pdb")
                _mergeChainsByText(runs, merged)
                mv(merged, outPath; force = true)
                _writeBalance(outPath, total)
            end
        catch e
            e isa Pdb2pqrError && rethrow()
            throw(
                Pdb2pqrError(
                    "pdb2pqr failed on \"$pdbPath\" at pH=$pH: $(sprint(showerror, e))",
                ),
            )
        finally
            rm(tmpdir; recursive = true, force = true)
        end
    end

    return outPath
end
