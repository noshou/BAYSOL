// SPDX-License-Identifier: GPL-3.0-or-later

// The warranty and the conditions of the license, cut from the LICENSE file: the texts
// the key sequences of the main menu open (the notice the GPL asks of a program).

import { existsSync, readdirSync, readFileSync, statSync } from "node:fs"
import { join, relative } from "node:path"
import { readAssetText, repoRoot } from "./environment.js"

/** Where each text of the license starts, and where what follows it starts. */
const SECTIONS = {
    warranty:   [/^ {2}15\. /m, /^ +END OF TERMS/m],
    conditions: [/^ {2}0\. /m, /^ {2}15\. /m],
} as const

/** A text of the license that the main menu opens: `licenses` is the third-party ones. */
export type LicenseTopic = keyof typeof SECTIONS | "licenses"

/**
 * Where the package keeps the license files of the programs it holds: the Python tools
 * (stage `pytools`), then Julia and its libraries (stage `bundle`).
 */
const THIRD_PARTY_FOLDERS = [["lib", "pytools", "licenses"], ["lib", "licenses"]]

/** The folders of the third-party licenses of the package; none in a checkout. */
function thirdPartyFolders(env: NodeJS.ProcessEnv): string[] {
    const bundle = env.BAYSOL_BUNDLE
    return bundle
        ? THIRD_PARTY_FOLDERS.map((parts) => join(bundle, ...parts)).filter(existsSync)
        : []
}

/**
 * Whether the third-party licenses can be shown: only the packaged app has them. The
 * screen of them is not opened without them; the main menu says so as an error.
 *
 * @param env - the environment; `BAYSOL_BUNDLE` (set by the launcher) names the package.
 * @returns true when the package holds the license files.
 */
export function hasThirdPartyLicenses(env: NodeJS.ProcessEnv = process.env): boolean {
    return thirdPartyFolders(env).length > 0
}

/**
 * The license files of the third-party programs in the package: `NOTICE.txt` first, then
 * every file of the folder under a line with its name. The build writes the folder
 * (`bysl pkg`, stage `pytools`) and refuses a build without the files of a part.
 *
 * @param env - the environment; `BAYSOL_BUNDLE` (set by the launcher) names the package.
 * @returns the text, or a line that says why there is none (a checkout has no package).
 */
export function thirdPartyText(env: NodeJS.ProcessEnv = process.env): string {
    const folders = thirdPartyFolders(env)
    if (folders.length === 0) {
        return "The licenses of the third-party programs are in the package of BAYSOL,\n" +
            "in lib/pytools/licenses and lib/licenses. This is not a package.\n"
    }
    const files: [string, string][] = []
    const walk = (root: string, dir: string): void => {
        for (const name of readdirSync(dir).sort()) {
            const path = join(dir, name)
            try {
                if (statSync(path).isDirectory()) walk(root, path)
                else files.push([root, path])
            } catch {
                // a broken link: its name still shows, with the reason
                files.push([root, path])
            }
        }
    }
    for (const folder of folders) walk(folder, folder)
    const notice = ([, path]: [string, string]): number =>
        Number(!path.endsWith("NOTICE.txt"))
    files.sort((a, b) => notice(a) - notice(b))
    return files
        .map(([folder, path]) => {
            const name = relative(folder, path).replace(/\\/g, "/")
            let text: string
            try {
                text = readFileSync(path, "utf8").replace(/\r\n/g, "\n").trimEnd()
            } catch (error) {
                text = `(this file cannot be read: ${(error as Error).message})`
            }
            return `${"=".repeat(8)} ${name} ${"=".repeat(8)}\n\n${text}`
        })
        .join("\n\n")
}

/**
 * The programs of other authors that BAYSOL ships or starts, named in the warranty text.
 * The program `baysol-pytools` holds the Python ones (`pytools_notice` in
 * `dev/src/pkg/stages/pytools.jl` is the build's own list: keep the two the same).
 */
export const THIRD_PARTY_PROGRAMS = [
    "oxDNA and oxpy",
    "oxDNA_analysis_tools (OAT)",
    "tacoxDNA",
    "OpenMM",
    "Nuitka",
    "propka",
    "pdb2pqr",
    "numpy",
    "zstandard",
    "scadnano",
    "Julia and its libraries",
] as const

/** The part of the warranty text for the programs of other authors. */
const THIRD_PARTY_WARRANTY = [
    "Programs of other authors",
    "",
    "The package of BAYSOL holds programs that other authors wrote:",
    "",
    ...THIRD_PARTY_PROGRAMS.map((name) => `  - ${name}`),
    "",
    "Each of these programs has its own license and its own disclaimer of warranty.",
    "The authors of BAYSOL give no warranty for them. Sections 15 to 17 above apply to",
    "them, to the extent that the law permits, and the terms of each license also apply.",
    "The license texts are in the package. To read them, open the main menu and press",
    "shift+show+l.",
].join("\n")

/**
 * @param topic - `warranty` (sections 15 to 17, then the programs of other authors),
 *     `conditions` (sections 0 to 14) or `licenses` (the third-party ones,
 *     [[thirdPartyText]]).
 * @returns those sections of `LICENSE`: of the checkout, or of the asset of a packaged app.
 * @throws if the file lacks a heading that starts or ends the text.
 */
export function licenseText(topic: LicenseTopic): string {
    if (topic === "licenses") return thirdPartyText()
    const root = repoRoot()
    const text = (root === undefined
        ? readAssetText("LICENSE")
        : readFileSync(join(root, "LICENSE"), "utf8")
    ).replace(/\r\n/g, "\n")
    const [from, to] = SECTIONS[topic].map((heading) => {
        const found = text.search(heading)
        if (found < 0) throw new Error(`LICENSE has no heading ${heading.source}`)
        return found
    })
    const sections = text.slice(from, to).trimEnd()
    return topic === "warranty" ? `${sections}\n\n${THIRD_PARTY_WARRANTY}` : sections
}
