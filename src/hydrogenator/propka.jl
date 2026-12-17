# SPDX-License-Identifier: GPL-3.0-or-later

# PROPKA: per-residue pKa prediction (propka3 run as a subprocess) and the terminus
# protonation rule the pKas feed ([`Propka`](@ref) titration).

"""
Raised when propka3 cannot be run or its output cannot be parsed
(bad input path, non-zero exit, malformed .pka file).
"""
struct PropkaError <: Exception
    msg::String
end
Base.showerror(io::IO, e::PropkaError) = print(io, "PropkaError: ", e.msg)


"""
Parse a propka3 .pka output file into one record per standard titratable group.
Non-standard rows (ligand groups, with a trailing ligand atom-type column) are skipped.

# Arguments
- `path`: path to a .pka file produced by propka3.
"""
function _parsePka(path::AbstractString)
    lines = readlines(path)
    i = findfirst(@closure(l -> occursin("SUMMARY OF THIS PREDICTION", l)), lines)
    i === nothing && throw(PropkaError("no 'SUMMARY OF THIS PREDICTION' section in $path"))
    # Line i+1 is the column header ("Group  pKa  model-pKa  ligand atom-type").
    # Rows follow until a blank line or EOF.
    out = NamedTuple{(:resname, :resnum, :chain, :pKa),Tuple{String,Int,String,Float64}}[]
    for line in @view lines[(i+2):end]
        stripped = strip(line)
        isempty(stripped) && break
        toks = split(stripped)
        length(toks) < 4 && continue
        resname = String(toks[1])
        resname in _STANDARD_GROUPS || continue
        resnum = tryparse(Int, toks[2])
        # trailing '*' flags a coupled residue
        pka = tryparse(Float64, rstrip(toks[4], '*'))
        (resnum === nothing || pka === nothing) && continue
        chain = String(toks[3])
        push!(out, (resname = resname, resnum = resnum, chain = chain, pKa = pka))
    end
    return out
end

"Where [`propkaPkas`](@ref) caches the .pka for `pdbPath` (present ⟺ a cache hit)."
_pkaPath(pdbPath::AbstractString) =
    joinpath(_storeDir(), splitext(basename(abspath(pdbPath)))[1] * ".pka")

"""
Whether [`propkaPkas`](@ref) finds the propka3 output of `path` cached (a `.cif`: of every
chunk), so no propka3 run is needed.
"""
_propkaCached(path::AbstractString)::Bool =
    isCifPath(path) ? _propkaCachedCif(abspath(path)) : isfile(_pkaPath(path))

"""
Run propka3 on `abspdb` in a private temporary directory inside `storedir` (no
change of the process's working directory) and move its `.pka` to `pkaPath`. The
move is a rename within one directory, so a reader sees the whole file or none.

# Exceptions
- `PropkaError`: propka3 is missing, fails, or writes no `.pka`.
"""
function _runPropka3(abspdb::String, storedir::String, pkaPath::String)::Nothing
    tools = force(_CONDA[])
    tools.propka3 === nothing &&
        throw(PropkaError("propka3 not found in CondaPkg environment"))
    tmp = mktempdir(storedir)
    try
        try
            tool =
                tools.pytools === nothing ? `$(tools.propka3)` :
                `$(tools.pytools) propka3`
            cmd = setenv(`$tool $abspdb`, tools.env; dir = tmp)
            errfile = joinpath(tmp, "stderr.txt")
            try
                run(pipeline(cmd; stdout = devnull, stderr = errfile))
            catch e
                throw(
                    PropkaError(
                        "propka3 failed on $abspdb: $(sprint(showerror, e))" *
                        _stderrTail(errfile),
                    ),
                )
            end
        catch e
            e isa PropkaError && rethrow()
            throw(PropkaError("propka3 failed on $abspdb: $(sprint(showerror, e))"))
        end
        made = joinpath(tmp, basename(pkaPath))
        isfile(made) ||
            throw(PropkaError("propka3 did not produce expected output $pkaPath"))
        mv(made, pkaPath; force = true)
    finally
        rm(tmp; recursive = true, force = true)
    end
    return nothing
end

"""
Run propka3 on a PDB structure and return one record per standard
titratable group: (resname::String, resnum::Int, chain::String, pKa::Float64).

# Arguments
- `pdbPath`: path to a `.pdb`, or to a `.cif`. A `.cif` is cut into chunks that fit a `.pdb`
    (see `cif-bridge.jl`), propka3 runs on each, and `chain` of a record is then the chain
    key of the `.cif` (`label_asym_id`).

# Returns
Records for ASP, GLU, CYS, TYR, HIS, LYS, ARG, N+, C-
groups only; ligand/hetero rows are skipped.

# Exceptions
- `PropkaError`: no such file, or propka3 cannot be run or its output cannot be read.
"""
function propkaPkas(pdbPath::AbstractString)
    isfile(pdbPath) || throw(PropkaError("no such file: $pdbPath"))
    isCifPath(pdbPath) && return _propkaPkasCif(abspath(pdbPath))

    abspdb = abspath(pdbPath)
    storedir = _storeDir()
    pkaPath = _pkaPath(abspdb)

    if !isfile(pkaPath)
        # one propka3 run per structure; others wait, then find the cached file
        @lock _pathLock(pkaPath) begin
            isfile(pkaPath) || _runPropka3(abspdb, storedir, pkaPath)
        end
    end

    return _parsePka(pkaPath)
end

# ---------------------------------------------------------------------------
#          Henderson-Hasselbalch protonation state of a titratable group
# ---------------------------------------------------------------------------

"""
Henderson-Hasselbalch fraction of a **base** group's titratable atoms that
are protonated (and therefore, for a base, charged) at solution pH:

    f = 1 / (1 + 10^(pH - pKa))

f -> 1 for pH ≪ pKa, f -> 0 for pH ≫ pKa, and f == 0.5 at pH == pKa.
"""
_fractionProtonated(pH::Real, pKa::Real)::Real = 1 / (1 + 10^(pH - pKa))

"""
Henderson-Hasselbalch fraction of an **acid** group's titratable atoms that
are deprotonated (and therefore, for an acid, charged) at solution pH:

    f = 1 / (1 + 10^(pKa - pH))

i.e. 1 - [`_fractionProtonated`](@ref)(pH, pKa).
"""
_fractionDeprotonated(pH::Real, pKa::Real)::Real = 1 / (1 + 10^(pKa - pH))

"""
Whether an ionizable group of type ("acid" or "base") is charged at solution pH.
For a base, protonated ⟺ charged. For an acid, protonated ⟺ neutral. Both reduce to
one rule on the charged fraction: charged ⟺ fraction > 0.5. A group exactly at its
pKa (fraction == 0.5) is uncharged for both types.
"""
function _groupProtonated(type::AbstractString, pH::Real, pKa::Real)::Bool
    if type == "base"
        return _fractionProtonated(pH, pKa) > 0.5
    elseif type == "acid"
        return !(_fractionDeprotonated(pH, pKa) > 0.5)
    else
        throw(
            ArgumentError(
                "unknown charge-group type $(repr(type)) (expected \"acid\" or \"base\")",
            ),
        )
    end
end

"""
Partition `chains` by the pdb2pqr --neutraln/--neutralc flags each one needs. Each chain
is decided from its own N+/C- record ([`_groupProtonated`](@ref)), not from one global
decision. A chain with no N+/C- record has no free terminus. It needs no override and
lands in the empty-flags group.

Almost always returns a single entry, since every chain needs the same flags. Several
entries mean that chains round to different protonation states at this pH.
[`resolveHydrogens`](@ref) then runs pdb2pqr once per group.

# Arguments
- `pKaRecords`: records from [`propkaPkas`](@ref); only the N+/C- records are used.
- `pH`: solution pH, the pH given to pdb2pqr.
- `chains`: every chain ID in the structure (from the text of the file), so a chain
    with no N+/C- record still appears in one group.
"""
function _terminusGroups(
    pKaRecords, pH::Real, chains::AbstractVector{<:AbstractString},
)::Dict{Vector{String},Vector{String}}
    nNeutral = Dict{String,Bool}()
    for r in pKaRecords
        r.resname == "N+" || continue
        nNeutral[r.chain] = !_groupProtonated("base", pH, r.pKa)
    end
    cNeutral = Dict{String,Bool}()
    for r in pKaRecords
        r.resname == "C-" || continue
        cNeutral[r.chain] = _groupProtonated("acid", pH, r.pKa)
    end

    groups = Dict{Vector{String},Vector{String}}()
    for chain in chains
        flags = String[]
        get(nNeutral, chain, false) && push!(flags, "--neutraln")
        get(cNeutral, chain, false) && push!(flags, "--neutralc")
        push!(get!(groups, flags, String[]), String(chain))
    end
    return groups
end

"""
Every chain with at least one N+/C- record in `pKaRecords`, derived from `pKaRecords`
alone, with no file I/O. A chain absent from this list has no free terminus to override.
It needs no --neutraln/--neutralc flags, whatever [`_terminusGroups`](@ref) decides for
the others. So [`resolveHydrogens`](@ref) can check for a termini conflict up front,
without parsing `pdbPath`, in the usual no-conflict case.
"""
_terminiChains(pKaRecords)::Vector{String} =
    unique(String(r.chain) for r in pKaRecords if r.resname == "N+" || r.resname == "C-")
