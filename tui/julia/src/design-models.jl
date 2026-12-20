# SPDX-License-Identifier: GPL-3.0-or-later

# The models of a run that go through the design chain: a design file or an oxDNA
# configuration becomes all-atom `.cif` files, one for each configuration.

using BAYSOL.Hydrogenator: buildDesign, designFrames, designTools, designTopology,
    isDesignInput, OXDNA_CONF_EXTENSIONS
using BAYSOL.MolecularStructure: MolecularStructure

"""
The names and the frames of the fits of the model `name` whose input is `path`: one for
each frame with `ensemble` `"individual"` (a name `<name>_frameNNNN`), else one for all.
A frame of `nothing` means all frames.

# Returns
A vector of `(name, frame)`.

# Exceptions
None: an input that cannot be read stays one fit, which then says why it fails.
"""
function _designFits(name::AbstractString, path::AbstractString, ensemble::AbstractString)
    one = [(String(name), nothing)]
    ensemble == "individual" || return one
    n = try
        designFrames(path)
    catch e
        e isa InterruptException && rethrow()
        return one
    end
    n == 1 && return one
    return [(string(name, "_frame", lpad(i, 4, '0')), i) for i in 1:n]
end

"""
The structure source of the model `rec`: its file, or for a design input the frames that
the design chain builds into the structure cache (a frame that is there is reused).

# Returns
The source.

# Exceptions
- `DesignError`: a program is missing or a step fails.
"""
function _moleculeSource(rec, cfg)
    design = get(cfg, :design, nothing)
    design === nothing && return MolecularStructure.LocalPathSource(rec.path)
    oxdna = lowercase(splitext(rec.path)[2]) in OXDNA_CONF_EXTENSIONS
    cifs = buildDesign(
        designTools(), rec.path, MolecularStructure._storeDir();
        topology = oxdna ? designTopology(rec.path) : nothing,
        lattice = design.lattice, platform = design.platform,
        temperature = cfg.temperature,
        report = line -> println("design: ", line),
    )
    frames = design.frame === nothing ? cifs : cifs[design.frame:design.frame]
    return MolecularStructure._FrameSource(frames)
end

"""
Replaces the record of each design input in `st` with the records of its fits, and gives
their plans the design input. A model that is no design input is left as it is.

# Returns
Nothing.

# Exceptions
None.
"""
function _expandDesign!(st, plans::Dict{String,NamedTuple})::Nothing
    records = empty(st.models)
    taken = Set(rec.name for rec in st.models)
    for rec in st.models
        ext = lowercase(splitext(rec.path)[2])
        if ext in (".cif", ".pdb") || !isDesignInput(rec.path)
            push!(records, rec)
            continue
        end
        plan = plans[rec.name]
        for (name, frame) in _designFits(rec.name, rec.path, plan.ensemble)
            name != rec.name && name in taken && (name *= "-design")
            fit = _ModelRec(name, rec.path, rec.size, rec.sha256, "pending", nothing,
                nothing)
            fit.overrides = rec.overrides
            push!(records, fit)
            design = (; frame, lattice = plan.lattice, platform = plan.platform)
            plans[name] = merge(plan, (; cfg = merge(plan.cfg, (; design))))
        end
    end
    empty!(st.models)
    append!(st.models, records)
    return nothing
end
