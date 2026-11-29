// SPDX-License-Identifier: LGPL-3.0-or-later

// The command line of the program: `--help` and what it prints. The program is an
// interface, so the only options are the viewer and this text.

/** The words that ask for the help text. */
const HELP_FLAGS = ["--help", "-h"]

/**
 * Whether the arguments ask for the help text.
 *
 * @param argv - the program's `process.argv`; only what follows the executable and the
 *     script is read.
 * @returns `true` for `--help` or `-h`.
 */
export function helpRequested(argv: string[]): boolean {
    return argv.slice(2).some((a) => HELP_FLAGS.includes(a))
}

/**
 * The text `--help` prints.
 *
 * @param version - the version line of the program (`v0.5.1 name`).
 * @returns the usage text, ending in a line feed.
 */
export function helpText(version: string): string {
    return [
        `BAYSOL ${version}: Bayesian CRYSOL, terminal interface`,
        "",
        "Usage:",
        "    baysol-tui              open the interface (needs a terminal; with none, one",
        "                            is opened for it)",
        "    baysol-tui --view FILE  open a workbook or table in the viewer",
        "    baysol-tui --help       print this text",
        "",
        "The command-line fit is `baysol run PROJECT --temperature T`; `baysol --help`",
        "lists its options.",
        "",
    ].join("\n")
}
