# SPDX-License-Identifier: LGPL-3.0-or-later

# paths and the AmberTools environment (module Config)

# --- paths and the AmberTools environment

module Config

using ...Common

export POLYMERS, NONBIOLOGICAL, TABLES, NONBIO_LOOKUP, out_dir, ensure_out,
    results_path, work_dir, amber_home, amber_env, OUT, AMBER, NICE
using Base.ScopedValues: ScopedValue

# The setting the global option `--out` sets for one call, and
# the AmberTools prefix a test can point elsewhere; `nothing` is "the environment, then
# the default".
const OUT = ScopedValue{Union{Nothing,String}}(nothing)
const AMBER = ScopedValue{Union{Nothing,String}}(nothing)
# The niceness (0 to 19) the AmberTools programs of a `batch` run get; 0 leaves them alone.
const NICE = ScopedValue{Int}(0)

# Everything is read at call time, so the root of a test or an option applies at once.
POLYMERS() = in_root("src", "bulk-electron-density", "polymers")
NONBIOLOGICAL() = in_root("src", "bulk-electron-density", "non-biological")
TABLES() = [
    "polymers" => joinpath(POLYMERS(), "polymers.tsv"),
    "nonbiological" => joinpath(NONBIOLOGICAL(), "nonbiological.tsv"),
]
NONBIO_LOOKUP() = joinpath(NONBIOLOGICAL(), "nonbio_lookup.json")

"""
    out_dir() -> String

The output folder, `--out DIR`. There is no default inside the repository, so a command
that writes (fit, diagnostics, run, batch) without it is a usage error. Not created here.

# Returns
The folder as given (made absolute by the command line).

# Exceptions
`ToolError` (status 2) when `--out` was not given.
"""
function out_dir()
    d = OUT[]
    d === nothing && throw(
        ToolError("bysl extract pmv: --out DIR is required (before the subcommand)", 2),
    )
    return d
end

"`out_dir()`, created if it does not exist."
function ensure_out()
    d = out_dir()
    mkpath(d)
    return d
end

"""
    results_path() -> String

Where `run` and `batch` append their finished runs: `results.tsv` in the output folder.
The runs of the bundled `RESULTS` are the base every report reads; this file only adds to
them (the last line of a name wins), and `batch` resumes from it.

# Returns
The file path (not created here).

# Exceptions
`ToolError` (status 2) when `--out` was not given.
"""
results_path() = joinpath(out_dir(), "results.tsv")

"Scratch folder of the runs: `work` under the output folder (`--out`)."
work_dir() = joinpath(out_dir(), "work")

"AmberTools prefix: env AMBERHOME, default ~/.conda/envs/amber26."
amber_home() =
    something(AMBER[], get(ENV, "AMBERHOME", nothing),
        joinpath(homedir(), ".conda", "envs", "amber26"))

"Process environment with the AmberTools `bin` first on PATH, as pairs for `addenv`."
function amber_env()
    a = amber_home()
    return ["PATH" => string(a, "/bin:", get(ENV, "PATH", "")), "AMBERHOME" => string(a)]
end

end

using .Config
