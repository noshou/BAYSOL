// SPDX-License-Identifier: GPL-3.0-or-later

// The warranty and the conditions of the license, cut from the LICENSE file, and the
// third-party licenses from `assets/data/licenses.json`: the texts the main menu opens.

import { readFileSync } from "node:fs"
import { join } from "node:path"
import { readAssetJson, readAssetText, repoRoot } from "./environment.js"

/** Where each text of the license starts, and where what follows it starts. */
const SECTIONS = {
    warranty:   [/^ {2}15\. /m, /^ +END OF TERMS/m],
    conditions: [/^ {2}0\. /m, /^ {2}15\. /m],
} as const

/** A text of the license that the main menu opens. */
export type LicenseTopic = keyof typeof SECTIONS

/** One program of `licenses.json`: its copyright lines and the ids of its license texts. */
export type Component = {
    name: string
    version: string
    group: string | null
    license: string
    copyright: string[]
    texts: string[]
}

/** What `assets/data/licenses.json` holds: the full texts by id, and the programs. */
type Licenses = { texts: Record<string, string>; components: Component[] }

const LICENSES = readAssetJson<Licenses>("data", "licenses.json")

/** The programs named in the warranty text: each group once, then each other program. */
export const THIRD_PARTY_PROGRAMS: string[] = [
    ...new Set(LICENSES.components.map((c) => c.group ?? c.name)),
]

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
    "The full license texts are in the list that the main menu opens with",
    "shift+show+l.",
].join("\n")

/** A row of the license list: a program (`component`), or a group of programs (`group`). */
export type LicenseRow = { label: string; group?: string; component?: Component }

/** The name of a program with its version, when it has one. */
const programLabel = (c: Component): string =>
    c.version ? `${c.name} ${c.version}` : c.name

/**
 * The rows of the license list: the programs without a group, and one row per group. With
 * `group`, the rows are the programs of that group.
 *
 * @param group - the group to list; the top list when left out.
 * @returns the rows, in the order of the file.
 */
export function licenseRows(group?: string): LicenseRow[] {
    const { components } = LICENSES
    if (group !== undefined)
        return components
            .filter((c) => c.group === group)
            .map((c) => ({ label: programLabel(c), component: c }))
    const groups = new Set<string>()
    return components.flatMap<LicenseRow>((c) => {
        if (c.group === null) return [{ label: programLabel(c), component: c }]
        if (groups.has(c.group)) return []
        groups.add(c.group)
        return [{ label: c.group, group: c.group }]
    })
}

/**
 * The text of one program: its name and license, its copyright lines, then each full
 * license text, in the order of the file.
 *
 * @param component - the program.
 * @returns the text.
 */
export function programText(component: Component): string {
    const head = `${programLabel(component)}\nLicense: ${component.license}`
    const texts = component.texts.map((id) => LICENSES.texts[id] ?? `(no text ${id})`)
    return [head, component.copyright.join("\n"), ...texts]
        .filter((block) => block !== "")
        .map((block) => block.trimEnd())
        .join("\n\n")
}

/**
 * @param topic - `warranty` (sections 15 to 17, then the programs of other authors) or
 *     `conditions` (sections 0 to 14).
 * @returns those sections of `LICENSE`: of the checkout, or of the asset of a packaged app.
 * @throws if the file lacks a heading that starts or ends the text.
 */
export function licenseText(topic: LicenseTopic): string {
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
