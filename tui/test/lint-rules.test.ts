// SPDX-License-Identifier: GPL-3.0-or-later

// The suppressions of the lint rules (`biome-ignore`) are a ratchet. A new one fails this
// test: fix the cause of the warning instead. When the cause of an old one is fixed, the
// test fails until its line leaves `allowed`, so the list can only shrink.

import assert from "node:assert/strict"
import { readdirSync, readFileSync } from "node:fs"
import { join, relative } from "node:path"
import { test } from "node:test"
import { fileURLToPath } from "node:url"

/** The suppressions that exist: the file and the rule, and how many there are. */
const allowed: Record<string, number> = {
    "src/core/archive.ts lint/style/useNamingConvention": 3,
    "src/core/archive.ts lint/suspicious/noControlCharactersInRegex": 1,
    "src/core/update-check.ts lint/style/useNamingConvention": 2,
    "src/screens/data/screen.tsx lint/correctness/useExhaustiveDependencies": 4,
    "src/screens/menus/menu-screens.tsx lint/correctness/useExhaustiveDependencies": 6,
    "src/screens/models/list.tsx lint/correctness/useExhaustiveDependencies": 2,
    "src/screens/models/screen.tsx lint/correctness/useExhaustiveDependencies": 2,
    "src/screens/runs/open-runs.tsx lint/correctness/useExhaustiveDependencies": 2,
    "src/screens/runs/pager.tsx lint/correctness/useExhaustiveDependencies": 1,
    "src/screens/runs/run-screens.tsx lint/suspicious/noArrayIndexKey": 1,
    "src/screens/settings/menu.tsx lint/correctness/useExhaustiveDependencies": 1,
    "src/screens/solutes/table.tsx lint/correctness/useExhaustiveDependencies": 1,
    "src/screens/viewer/graphics.ts lint/correctness/useExhaustiveDependencies": 2,
    "src/screens/viewer/sheet-screen.tsx lint/suspicious/noArrayIndexKey": 1,
    "src/store/run/claim-and-output.ts lint/suspicious/noControlCharactersInRegex": 1,
    "src/store/template/buffers.ts lint/style/useNamingConvention": 2,
    "src/store/view/sheets.ts lint/suspicious/noControlCharactersInRegex": 3,
    "src/ui/frame.tsx lint/suspicious/noArrayIndexKey": 2,
    "src/ui/input.tsx lint/correctness/useExhaustiveDependencies": 1,
    "src/ui/interaction.tsx lint/correctness/noUnusedPrivateClassMembers": 1,
    "src/ui/match.ts lint/style/useNamingConvention": 1,
    "src/ui/theme.tsx lint/suspicious/noArrayIndexKey": 2,
    "test/add/flow.test.ts lint/style/useNamingConvention": 1,
    "test/solutes/rows.test.ts lint/style/useNamingConvention": 6,
    "test/update-check.test.ts lint/style/useNamingConvention": 3,
    "test/view/sheets.test.ts lint/style/useNamingConvention": 1,
}

const root = fileURLToPath(new URL("..", import.meta.url))

/** Counts the `biome-ignore` comments of the `.ts` and `.tsx` files under a folder. */
function suppressions(dir: string, found: Record<string, number> = {}) {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
        const path = join(dir, entry.name)
        if (entry.isDirectory()) {
            if (entry.name !== "node_modules") suppressions(path, found)
        } else if (/\.tsx?$/.test(entry.name)) {
            for (const line of readFileSync(path, "utf8").split("\n")) {
                const rule = /biome-ignore\s+([\w/]+)/.exec(line)?.[1]
                if (rule === undefined || path.endsWith("lint-rules.test.ts")) continue
                const key = `${relative(root, path).replace(/\\/g, "/")} ${rule}`
                found[key] = (found[key] ?? 0) + 1
            }
        }
    }
    return found
}

test("no new biome-ignore: the list of the old ones can only shrink", () => {
    const both = [suppressions(join(root, "src")), suppressions(join(root, "test"))]
    const found = Object.assign({}, ...both) as Record<string, number>
    for (const [key, count] of Object.entries(found))
        assert.ok(
            count <= (allowed[key] ?? 0),
            `${key}: ${count} biome-ignore, ${allowed[key] ?? 0} allowed; fix the cause`,
        )
    for (const [key, count] of Object.entries(allowed))
        assert.equal(
            found[key] ?? 0,
            count,
            `${key}: fewer biome-ignore than listed; lower the number in this test`,
        )
})

test("every grit rule is registered in biome.json and has the level error", () => {
    const here = fileURLToPath(new URL(".", import.meta.url))
    const lint = join(here, "..", "lint")
    const config = readFileSync(join(here, "..", "..", "biome.json"), "utf-8")
    const files = readdirSync(lint).filter((name) => name.endsWith(".grit"))
    assert.ok(files.length > 0)
    for (const name of files) {
        assert.ok(config.includes(`tui/lint/${name}`), `${name} is not in biome.json`)
        const text = readFileSync(join(lint, name), "utf-8")
        assert.ok(/severity = "error"/.test(text), `${name} must have severity error`)
        assert.equal(/severity = "(warn|info|hint)"/.test(text), false, `${name} level`)
    }
})
