// SPDX-License-Identifier: GPL-3.0-or-later

// The warranty and the conditions of the license, cut from the LICENSE file: the texts
// the key sequences of the main menu open (the notice the GPL asks of a program).

import { readFileSync } from "node:fs"
import { join } from "node:path"
import { readAssetText, repoRoot } from "./environment.js"

/** Where each text of the license starts, and where what follows it starts. */
const SECTIONS = {
    warranty:   [/^ {2}15\. /m, /^ +END OF TERMS/m],
    conditions: [/^ {2}0\. /m, /^ {2}15\. /m],
} as const

/** A text of the license that the main menu opens. */
export type LicenseTopic = keyof typeof SECTIONS

/**
 * @param topic - `warranty` (sections 15 to 17) or `conditions` (sections 0 to 14).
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
    return text.slice(from, to).trimEnd()
}
