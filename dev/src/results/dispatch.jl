# SPDX-License-Identifier: LGPL-3.0-or-later

# the subcommand table SUBS of `bysl results` and its dispatch

const SUBS = [
    "table" => (Table, "the Results table of the fitting-test README"),
    "compare" =>
        (Compare, "compare results between git revisions and the working tree"),
]

const SUMMARY =
    "Reads the run logs of the fitting tests.\n\n" *
    "    bysl results SUBCOMMAND [options]"

"`bysl results`: the subcommand `table` or `compare` and its options."
run(argv::Vector{String})::Int = dispatch("bysl results", SUMMARY, SUBS, argv)
