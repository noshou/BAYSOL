# SPDX-License-Identifier: LGPL-3.0-or-later

# the subcommand table SUBS of `bysl fits` and its dispatch

const SUBS = [
    "run" => (Fit, "run the fitting tests and the steps that follow them"),
    "list" => (List, "the fitting tests and their tags"),
    "diagnose" => (Diagnose, "sampler diagnostics on fits, without rerunning them"),
    "profile" => (Profile, "profile the static build of fitting tests"),
    "export" => (Export, "fitting tests as TUI projects, each with one finished run"),
    "units" => (Units, "check each script's q-unit conversion against its data"),
    "radius" => (
        Radius,
        "the excluded-volume radius r0 of each fit against the reference tool's",
    ),
    "bench" => (Bench, "the cold / steady-state benchmark (needs --approved)"),
]

const SUMMARY = "The SASBDB fitting tests.\n\n    bysl fits SUBCOMMAND [options]"

"`bysl fits`: a subcommand and its options."
run(argv::Vector{String})::Int = dispatch("bysl fits", SUMMARY, SUBS, argv)
