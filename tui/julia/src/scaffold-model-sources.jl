# SPDX-License-Identifier: GPL-3.0-or-later

# The models of a run that go through the scaffold chain: a scaffold file or an oxDNA
# configuration becomes atomistic `.cif` files, one for each configuration.

using BAYSOL.Hydrogenator: buildScaffold, scaffoldFrames, scaffoldTools, scaffoldTopology,
    isScaffoldInput, OXDNA_CONF_EXTENSIONS
using BAYSOL.MolecularStructure: MolecularStructure

"""
The names and the frames of the fits of the model `name` whose input is
`path`: one for each frame with `scaffoldFrames` `"individual"` (a name
`<name>_frameNNNN`), else one for all. A frame of `nothing` means all frames.

# Returns
A vector of `(name, frame)`.

# Exceptions
None: an input that cannot be read stays one fit, which then says why it fails.
"""
function _scaffoldFits(
    name::AbstractString,
    path::AbstractString,
    scaffoldFrames::AbstractString,
)
    one = [(String(name), nothing)]
    scaffoldFrames == "individual" || return one
    n = try
        scaffoldFrames(path)
    catch e
        e isa InterruptException && rethrow()
        return one
    end
    n == 1 && return one
    return [(string(name, "_frame", lpad(i, 4, '0')), i) for i in 1:n]
end

"""
The structure source of the model `rec`: its file, or for a scaffold input the frames that
the scaffold chain builds into the structure cache (a frame that is there is reused).

# Returns
The source.

# Exceptions
- `ScaffoldError`: a program is missing or a step fails.
"""
function _moleculeSource(rec, cfg)
    scaffold = get(cfg, :scaffold, nothing)
    scaffold === nothing && return MolecularStructure.LocalPathSource(rec.path)
    oxdna = lowercase(splitext(rec.path)[2]) in OXDNA_CONF_EXTENSIONS
    cifs = buildScaffold(
        scaffoldTools(), rec.path, MolecularStructure._storeDir();
        topology = oxdna ? scaffoldTopology(rec.path) : nothing,
        lattice = scaffold.lattice, platform = scaffold.platform,
        threads = scaffold.threads,
        temperature = cfg.temperature,
        report = line -> println("scaffold: ", line),
    )
    frames = scaffold.frame === nothing ? cifs : cifs[scaffold.frame:scaffold.frame]
    return MolecularStructure._FrameSource(frames)
end

"""
Replaces the record of each scaffold input in `st` with the records of its fits, and gives
their plans the scaffold input. A model that is no scaffold input is left as it is.

# Returns
Nothing.

# Exceptions
None.
"""
function _expandScaffold!(st, plans::Dict{String,NamedTuple})::Nothing
    records = empty(st.models)
    taken = Set(rec.name for rec in st.models)
    for rec in st.models
        ext = lowercase(splitext(rec.path)[2])
        if ext in (".cif", ".pdb") || !isScaffoldInput(rec.path)
            push!(records, rec)
            continue
        end
        plan = plans[rec.name]
        for (name, frame) in _scaffoldFits(rec.name, rec.path, plan.scaffoldFrames)
            name != rec.name && name in taken && (name *= "-scaffold")
            fit = _ModelRec(name, rec.path, rec.size, rec.sha256, "pending", nothing,
                nothing)
            fit.overrides = rec.overrides
            push!(records, fit)
            scaffold = (; frame, lattice = plan.lattice, platform = plan.platform,
                threads = plan.threads)
            plans[name] = merge(plan, (; cfg = merge(plan.cfg, (; scaffold))))
        end
    end
    empty!(st.models)
    append!(st.models, records)
    return nothing
end
