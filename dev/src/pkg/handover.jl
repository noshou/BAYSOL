# SPDX-License-Identifier: GPL-3.0-or-later

# The handover of a CI build: a hosted runner ends a job after 6 h. The workflow gives the
# end time of the job (`DEADLINE_ENV`). Before each stage and each trace fit, the build
# compares it with the expected time of that part. When the part does not fit, the build
# stops, keeps its work folder and writes `HANDOVER_FILE` next to the archive. A second job
# continues it (`bysl ci-run --continue`). A part that stops is never marked as done.

"The variable with the end time of the CI job (Unix seconds). Unset: never hand over."
const DEADLINE_ENV = "BAYSOL_CI_DEADLINE"

"A test of the handover: the part (a stage, or `fit <ID>`) before which the build stops."
const HANDOVER_AT_ENV = "BAYSOL_CI_HANDOVER_AT"

"The marker of a build that stopped for a second job, in the `--out` folder."
const HANDOVER_FILE = "handover.txt"

"""
The seconds that a part needs, with margin, from the slowest runner (macos-x64: pytools
755 s, tui 82 s, trace 10408 s, julia 4857 s; the slowest trace fit 2097 s). On GitHub
runners (2026-12-22) `julia` took 10425 s on linux-x64 and more than 11400 s on
windows-x64, where a job ended at its 6 h limit with 7800 s expected: it is 16000 s now.
`julia` also holds the bundle, the archive and its tests, which follow it. On windows-x64
a job ended at its 6 h limit in the last trace steps (2026-12-24). In the run before,
`cli run SASDVA2` took 5436 s with 3000 s expected, and in the job that ended, the
precompile of three projects took 1419 s with 1200 s expected for a step. They are
6600 s and 3000 s now.
"""
const EXPECTED_SECONDS = Dict(
    "pytools" => 3000,
    "tui" => 600,
    "trace" => 2700,
    "fit" => 2700,
    "trace-step" => 3000,
    "trace-run" => 6600,
    "julia" => 16000,
    "bundle" => 2400,
)

"The part before which this run stopped, else an empty text."
const HANDED_OVER = Ref("")

"""
    time_for(kind, name = kind; env = ENV, now = time()) -> Bool

True when the part `name` of the kind `kind` (a key of `EXPECTED_SECONDS`) can start. False
sets `HANDED_OVER` to `name`: the deadline is too near, or `name` is the part of the test
variable. Without the two variables the answer is always true.
"""
function time_for(kind::AbstractString, name::AbstractString = kind;
    env::AbstractDict = ENV, now::Real = time())::Bool
    isempty(HANDED_OVER[]) || return false
    deadline = tryparse(Float64, get(env, DEADLINE_ENV, ""))
    late = deadline !== nothing && now + EXPECTED_SECONDS[kind] > deadline
    (late || get(env, HANDOVER_AT_ENV, "") == name) || return true
    HANDED_OVER[] = name
    return false
end
