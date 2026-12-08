# SPDX-License-Identifier: LGPL-3.0-or-later

# The choice of the archiver (7-Zip on the PATH, probed) and the machine log rows.

# --- the archiver

"The 7-Zip programs looked for on the PATH, in this order."
const SEVEN_ZIP_NAMES = ("7zz", "7z", "7za")

"""
    seven_zip_works(path) -> Bool

Whether the program `path` starts and says it is 7-Zip when run without arguments (it
prints its usage; the exit status does not matter). A program that cannot be spawned (no
execute bit, a x86_64 program that the machine cannot run, a missing library) is false.
"""
function seven_zip_works(path::AbstractString)::Bool
    try
        text = read(pipeline(ignorestatus(`$path`); stderr = devnull), String)
        return occursin(r"7-Zip|p7zip|7zz|7za", text)
    catch
        return false
    end
end

"""
    archiver_candidates(; bundled, which = Platform.which, os = Platform.os())
        -> Vector{String}

The 7-Zip programs to try, in order: [`SEVEN_ZIP_NAMES`](@ref) on the PATH, then `bundled`
(the `7za` of the npm package `7zip-bin`, `nothing` when there is none).
"""
function archiver_candidates(;
    bundled::Union{AbstractString,Nothing},
    which = Platform.which,
    os::Symbol = Platform.os(),
)::Vector{String}
    found = String[]
    for n in SEVEN_ZIP_NAMES
        p = which(n)
        p === nothing || push!(found, String(p))
    end
    bundled === nothing || push!(found, String(bundled))
    return unique(found)
end

"""
    pick_archiver(candidates; probe = seven_zip_works) -> Union{String,Nothing}

The first of `candidates` for which `probe(path)` is true; `nothing` when none is.
"""
function pick_archiver(candidates; probe = seven_zip_works)::Union{String,Nothing}
    for c in candidates
        probe(c) && return String(c)
    end
    return nothing
end

"The 7-Zip [`find_7z`](@ref) chose and kept for the run."
const ARCHIVER_PATH = Ref{Union{String,Nothing}}(nothing)

"""
What the build uses to pack and unpack (`archiver` LOG row), `nothing` before it is chosen.
"""
const ARCHIVER = Ref{Union{String,Nothing}}(nothing)

# --- the log rows of this file

"""
    machine_log_rows() -> Vector{Pair{String,String}}

The rows of this file for the build log: `archiver`, `buildPathStrings`, `minFreeDisk`
(macOS and Windows), `timeouts` (the steps the watchdog ended) and `juliacDebugInfo`. A row
without a value is left out, except `buildPathStrings`, which says `not scanned`.
"""
function machine_log_rows()::Vector{Pair{String,String}}
    rows = Pair{String,String}[]
    ARCHIVER[] === nothing || push!(rows, "archiver" => ARCHIVER[])
    push!(
        rows,
        "buildPathStrings" =>
            (PATH_SCAN_TOTAL[] === nothing ? "not scanned" : string(PATH_SCAN_TOTAL[])),
    )
    MIN_FREE_DISK_SEEN[] === nothing ||
        push!(rows, "minFreeDisk" => "$(MIN_FREE_DISK_SEEN[]) MiB")
    isempty(WATCHDOG_KILLS) ||
        push!(rows, "timeouts" => join(("$n ($r)" for (n, r) in WATCHDOG_KILLS), "; "))
    push!(rows, "juliacDebugInfo" => something(
        let a = juliac_debug_args()
            isempty(a) ? nothing : a[1]
        end, "stock"))
    return rows
end
