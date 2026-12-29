// SPDX-License-Identifier: GPL-3.0-or-later

import assert from "node:assert/strict"
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { after, before, describe, it } from "node:test"
import { projectsDir } from "../../src/core/environment.js"
import { jumpEntries } from "../../src/screens/menus/menus.js"
import { unsavedChanges } from "../../src/ui/input.js"
import { initMatcher, rankMatches } from "../../src/ui/match.js"

describe("the places of the jump list", () => {
    let home: string
    const before_ = process.env.BAYSOL_HOME
    before(async () => {
        await initMatcher()
        home = mkdtempSync(join(tmpdir(), "baysol-jump-"))
        process.env.BAYSOL_HOME = home
    })
    after(() => {
        if (before_ === undefined) delete process.env.BAYSOL_HOME
        else process.env.BAYSOL_HOME = before_
        rmSync(home, { recursive: true, force: true })
    })

    it("lists the main screens with no project", () => {
        const labels = jumpEntries().map((e) => e.label)
        assert.deepEqual(labels.slice(0, 3), ["main menu", "help", "settings"])
        assert.equal(jumpEntries().every((e) => !e.path.startsWith("projects/")), true)
    })

    it("lists every setting, which opens the menu and then its sheet", () => {
    const entries = jumpEntries()
    const drawn = rankMatches(entries, "n_draws", (e) => e.label)
    assert.equal(drawn[0]?.label, "N_DRAWS")
    assert.equal(drawn[0]?.kind, "setting")
    assert.equal(drawn[0]?.screens().length, 2)
    // a typo of a name still finds it
    const typo = rankMatches(entries, "N_DRAWZ", (e) => e.label)
    assert.equal(typo.some((e) => e.label === "N_DRAWS"), true)
})

it("lists the screens under each project, and finds them by a typo", () => {
        const dir = join(projectsDir(), "lysozyme")
        mkdirSync(dir, { recursive: true })
        const info = { id: "lysozyme", created: new Date().toISOString() }
        writeFileSync(join(dir, "project.json"), JSON.stringify(info))
        const entries = jumpEntries()
        const paths = entries.map((e) => e.path)
        assert.equal(paths.includes("projects/lysozyme"), true)
        assert.equal(paths.includes("projects/lysozyme/settings"), true)
        const text = (e: { label: string; path: string }) => `${e.label} ${e.path}`
        const found = rankMatches(entries, "lysozyme setings", text)
        assert.equal(found[0]?.path, "projects/lysozyme/settings")
        // a place under a project opens the project menu first, then its own screen
        assert.equal(found[0]?.screens().length, 2)
        assert.equal(entries[0]?.screens().length, 0)
    })
})

describe("unsaved changes", () => {
    it("count as zero when no screen holds a guard", () => {
        assert.equal(unsavedChanges(), 0)
    })
})
