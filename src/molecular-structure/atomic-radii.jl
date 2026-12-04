# SPDX-License-Identifier: LGPL-3.0-or-later

# Atomic and ionic radii: parse an ion string, then resolve its radius through a fallback
# chain over the bundled `atomic_radii.sqlite3` (read once, on first use, into a `Lazy`
# table). Included into MolecularStructure. Independent of Molecule.

# ---- ion string -> (element, signed charge) -------------------------------

"A parsed ion, e.g. \"fe3+\" -> Ion(\"fe\", 3)."
struct Ion
    element::String
    charge::Int
end


"""
Parse an ion string like "fe3+" or "fe+3"; nothing for a bare element
like "fe" or an unparseable string.

# Arguments
- `s`: element then optional magnitude/sign, in either order.
"""
function tryparseIon(s::AbstractString)::Union{Ion,Nothing}
    m = match(_ION_RE, s)
    m === nothing && return nothing
    elem = String(m.captures[1]::AbstractString)
    sign = m.captures[3] === nothing ? m.captures[4] : m.captures[3]
    sign === nothing && return nothing
    magcap = m.captures[2] === nothing ? m.captures[5] : m.captures[2]
    mag = magcap === nothing ? 1 : parse(Int, magcap)
    return Ion(elem, sign == "-" ? -mag : mag)
end

"""
Ion -> `ionic_radii` table key, digits-then-sign (Ion("fe", 3) -> "fe3+").
Throws ArgumentError for charge 0.

# Arguments
- `ion`: parsed ion; ion.charge must be non-zero.
"""
function ionKey(ion::Ion)::String
    ion.charge == 0 && throw(ArgumentError("charge 0 has no ion-string form"))
    string(ion.element, abs(ion.charge), ion.charge > 0 ? '+' : '-')
end

# ---- static tables -------------------------------------------------------

"""
The radius tables, immutable once built: `ionic` ("fe3+" => radius Å), `atomic`
("fe" => (radius Å, type)) and `charges` ("fe" => sorted charges).
"""
struct _RadiiTables
    ionic   :: Dict{String,Float64}
    atomic  :: Dict{String,Tuple{Float64,String}}
    charges :: Dict{String,Vector{Int}}
end

"""
The bundled `atomic_radii.sqlite3`, next to this file. It is read into the package when
it is built.
"""
const _DB_FILE = joinpath(@__DIR__, "atomic_radii.sqlite3")
include_dependency(_DB_FILE)   # editing the table rebuilds the package
const _DB_BYTES = read(_DB_FILE)

"""
Read the SQLite file into a [`_RadiiTables`](@ref), sorting each element's charge list.

# Arguments
- `path`: SQLite database file; the default is the bundled one (`_DB_BYTES`).
"""
function _readTables(path::Union{Nothing,String} = nothing)::_RadiiTables
    path === nothing || isfile(path) || error("AtomicRadii: missing data file $path")
    ionic   = Dict{String,Float64}()
    atomic  = Dict{String,Tuple{Float64,String}}()
    charges = Dict{String,Vector{Int}}()
    db      = path === nothing ? memoryDb(_DB_BYTES) : SQLite.DB(path)
    try
        DBInterface.execute(db, "PRAGMA query_only = ON;")
        for row in DBInterface.execute(db, "SELECT ion, radius FROM ionic_radii")
            ionic[String(row.ion)] = Float64(row.radius) / PM_PER_ANGSTROM
        end
        for row in
            DBInterface.execute(db, "SELECT element, radius, radius_type FROM atomic_radii")
            atomic[String(row.element)] = (Float64(row.radius), String(row.radius_type))
        end
        for row in DBInterface.execute(db, "SELECT element, charge FROM element_charges")
            push!(
                get!(@closure(() -> Int[]), charges, String(row.element)),
                Int(row.charge),
            )
        end
        for v in values(charges)
            sort!(v)
        end
    finally
        DBInterface.close!(db)
    end
    return _RadiiTables(ionic, atomic, charges)
end


"Ionic radius (Å) for an `ionic_radii` key, or nothing."
ionRadius(key::AbstractString)::Union{
    Float64,
    Nothing,
} = get(force(_TABLES).ionic, key, nothing)

"Bare-element (radius Å, `radius_type`) for el, or nothing."
elementRadius(el::AbstractString)::Union{
    Tuple{Float64,String},
    Nothing,
} = get(force(_TABLES).atomic, el, nothing)

"""
Ion key for the on-file charge state of element closest to charge;
nothing if the element has no charge states on file.

# Arguments
- `element`: bare element symbol, lowercase.
- `charge`: desired signed charge.
"""
function nearestIon(element::AbstractString, charge::Int)::Union{String,Nothing}
    cs = get(force(_TABLES).charges, element, nothing)
    cs === nothing && return nothing
    best = cs[1]
    for c in cs
        abs(c - charge) < abs(best - charge) && (best = c)
    end
    return string(element, abs(best), best > 0 ? '+' : '-')
end

"""
Resolve one ion or element to a radius (Å): an exact charge match, else the nearest charge
state, else the bare element, else nothing. A string that does not parse goes straight to
the bare-element table.

# Arguments
- `ion`: ion or bare-element string.
"""
function resolveOne(ion::AbstractString)::Union{Float64,Nothing}
    parsed = tryparseIon(ion)
    if parsed === nothing
        er = elementRadius(ion)
        return er === nothing ? nothing : er[1]
    end
    exact = ionRadius(ionKey(parsed))
    exact === nothing || return exact
    near = nearestIon(parsed.element, parsed.charge)
    if near !== nothing
        nr = ionRadius(near)
        nr === nothing || return nr
    end
    er = elementRadius(parsed.element)
    return er === nothing ? nothing : er[1]
end

struct _Miss end

"""
Batch [`resolveOne`](@ref): resolve each ion or element string to a radius in Å, or nothing
if unknown. Input order and count are kept. A repeated string is resolved once per call.
Each entry pairs the input string with its radius or nothing.

# Arguments
    - `ions`: ion/element strings to resolve, e.g. ["fe3+", "o2-", "fe"].

# Returns
- `Vector{Tuple{String,Union{Float64,Nothing}}}`, one entry per input.
"""
function lookupRadii(ions::AbstractVector{<:AbstractString})
    cache = Dict{String,Union{Float64,Nothing}}()
    out = Vector{Tuple{String,Union{Float64,Nothing}}}(undef, length(ions))
    @inbounds for i in eachindex(ions)
        s = String(ions[i])
        hit = get(cache, s, _MISS)
        r::Union{Float64,Nothing} = hit isa _Miss ? resolveOne(s) : hit
        hit isa _Miss && (cache[s] = r)
        out[i] = (s, r)
    end
    return out
end
