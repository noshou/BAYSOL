// SPDX-License-Identifier: GPL-3.0-or-later

// The two designs of a screen (`tui/README.md`, "Moving around"). Every `<Frame>` says its
// design, and only the table-style screens listed here are blocky; every other screen is
// smooth. A screen that changes design changes this list and the README together.

import assert from "node:assert/strict"
import { readdirSync, readFileSync } from "node:fs"
import { join, relative } from "node:path"
import { test } from "node:test"
import { fileURLToPath } from "node:url"

/** The files whose screens are blocky (a `<Frame>` or a `<TextPager>` with the design). */
const blockyFiles = [
    "screens/menus/license-screen.tsx",
    "screens/menus/logs-menu.tsx",
    "screens/notes/editor.tsx",
    "screens/notes/list.tsx",
    "screens/runs/pager.tsx",
    "screens/settings/sheet.tsx",
    "screens/solutes/custom.tsx",
    "screens/solutes/polymers.tsx",
    "screens/solutes/table.tsx",
]

const src = fileURLToPath(new URL("../src", import.meta.url))

/** The text of every `<Frame ...>` opening tag in a source text (braces are skipped). */
function frameTags(text: string): string[] {
    const tags: string[] = []
    for (const start of text.matchAll(/<Frame(?=[\s/>])/g)) {
        let depth = 0
        let at = start.index
        for (; at < text.length; at++) {
            const c = text[at]
            if (c === "{") depth++
            else if (c === "}") depth--
            else if (c === ">" && depth === 0 && text[at - 1] !== "=") break
        }
        tags.push(text.slice(start.index, at + 1))
    }
    return tags
}

/** Each `.tsx` file under `dir`: its path from `src` and its text. */
function screenFiles(dir: string, found: [string, string][] = []): [string, string][] {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
        const path = join(dir, entry.name)
        if (entry.isDirectory()) screenFiles(path, found)
        else if (entry.name.endsWith(".tsx")) {
            const name = relative(src, path).replaceAll("\\", "/")
            found.push([name, readFileSync(path, "utf8")])
        }
    }
    return found
}

test("every Frame says its design, and only the listed files are blocky", () => {
    const blocky: string[] = []
    for (const [file, text] of screenFiles(src)) {
        for (const tag of frameTags(text)) {
            const design = /\bdesign=(?:"(\w+)"|\{)/.exec(tag)
            assert.ok(design, `${file}: a <Frame> has no design: set "blocky" or "smooth"`)
        }
        // a blocky screen sets it on its Frame or on its pager
        if (/design="blocky"/.test(text)) blocky.push(file)
    }
    assert.deepEqual(blocky.sort(), [...blockyFiles].sort())
})
