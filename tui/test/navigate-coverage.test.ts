// SPDX-License-Identifier: GPL-3.0-or-later

// Every screen that a menu pushes can be reached by navigate, or is listed here with
// the reason why not. A new screen that is in neither fails this test: add it to
// `navigateEntries` (`screens/menus/menu-screens.tsx`), or to `notReachable` with its
// reason.

import assert from "node:assert/strict"
import { readdirSync, readFileSync } from "node:fs"
import { join } from "node:path"
import { test } from "node:test"
import { fileURLToPath } from "node:url"

/** The screens that navigate does not open, and why. */
const notReachable: [name: string, reason: string][] = [
    ["DataImportScreen", "it opens on a file that the user chose"],
    ["LicenseScreen", "a page of the license text: the main menu keys open it"],
    ["LicenseList", "the third-party licenses: the main menu keys open it"],
    ["ModelsScreen", "it is the load flow of a model file; the model screen is reachable"],
    ["NotesEditor", "it edits one note that the notes list chose"],
    ["NotesList", "it is a panel of the project menu with its own state"],
    ["RunLogScreen", "it needs a run; the run options of the logs list reach it"],
    ["RunScreen", "it is the screen of a run that is going; navigate is off then"],
    ["SequenceAdd", "it is a step inside the form of a table"],
    ["SheetViewerScreen", "it opens on one result file of a run; the rows reach it"],
    ["SolutesTable", "it opens from the buffer screen; its option is reachable"],
    ["TextPager", "it shows one text that another screen chose"],
]
const reasons = new Map(notReachable)

const src = fileURLToPath(new URL("../src", import.meta.url))

/** The names of the components that a `.tsx` file under `dir` pushes as a screen. */
function pushed(dir: string, names = new Set<string>()): Set<string> {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
        const path = join(dir, entry.name)
        if (entry.isDirectory()) pushed(path, names)
        else if (entry.name.endsWith(".tsx"))
            for (const m of readFileSync(path, "utf8").matchAll(/\bpush\(\s*<([A-Z]\w+)/g))
                names.add(m[1] as string)
    }
    return names
}

test("every screen that a menu pushes is in navigate or has a reason", () => {
    const menus = readFileSync(join(src, "screens/menus/menu-screens.tsx"), "utf8")
    const from = menus.indexOf("export function navigateEntries")
    const entries = menus.slice(from)
    for (const name of pushed(src)) {
        if (reasons.has(name)) continue
        assert.ok(
            new RegExp(`<${name}\\b`).test(entries),
            `${name} is pushed but is not in navigateEntries: add it, or give a reason`,
        )
    }
    for (const name of reasons.keys()) {
        assert.ok(pushed(src).has(name), `${name} is listed but no menu pushes it`)
        assert.ok(
            !new RegExp(`<${name}\\b`).test(entries),
            `${name} is in navigateEntries: remove it from notReachable`,
        )
    }
})
