// SPDX-License-Identifier: GPL-3.0-or-later

import assert from "node:assert/strict"
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { after, before, describe, it } from "node:test"
import { projectsDir } from "../../src/core/environment.js"
import { dataOptions } from "../../src/screens/data/data.js"
import { navigateEntries } from "../../src/screens/menus/menus.js"
import { modelOptions } from "../../src/screens/models/screen.js"
import { unsavedChanges } from "../../src/ui/input.js"
import { initMatcher, rankMatches } from "../../src/ui/match.js"

describe("the places of navigate", () => {
    let home: string
    const before_ = process.env.BAYSOL_HOME
    before(async () => {
        await initMatcher()
        home = mkdtempSync(join(tmpdir(), "baysol-find-"))
        process.env.BAYSOL_HOME = home
    })
    after(() => {
        if (before_ === undefined) delete process.env.BAYSOL_HOME
        else process.env.BAYSOL_HOME = before_
        rmSync(home, { recursive: true, force: true })
    })

    it("lists the main screens with no project", () => {
        const labels = navigateEntries().map((e) => e.label)
        assert.deepEqual(labels.slice(0, 3), ["main menu", "help", "settings"])
        assert.equal(navigateEntries().every((e) => !e.path.startsWith("projects/")), true)
    })

    it("lists every setting, which opens the menu and then its sheet", () => {
    const entries = navigateEntries()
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
        const entries = navigateEntries()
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

describe("the focus and the labels of a project's places", () => {
    const id = "demo-find"
    let home: string
    const before_ = process.env.BAYSOL_HOME
    before(async () => {
        await initMatcher()
        home = mkdtempSync(join(tmpdir(), "baysol-find-focus-"))
        process.env.BAYSOL_HOME = home
        const dir = join(projectsDir(), id)
        mkdirSync(join(dir, "models"), { recursive: true })
        mkdirSync(join(dir, "runs", "run-one"), { recursive: true })
        const info = { id, created: new Date().toISOString() }
        writeFileSync(join(dir, "project.json"), JSON.stringify(info))
        writeFileSync(join(dir, "models", "one.pdb"), "")
        const run = { status: "done", models: [{ name: "one.pdb" }] }
        writeFileSync(join(dir, "runs", "run-one", "run.json"), JSON.stringify(run))
    })
    after(() => {
        if (before_ === undefined) delete process.env.BAYSOL_HOME
        else process.env.BAYSOL_HOME = before_
        rmSync(home, { recursive: true, force: true })
    })

    it("a setting focuses its menu and its own row", () => {
        const setting = navigateEntries().find((e) => e.kind === "setting")
        assert.ok(setting !== undefined)
        const kinds = setting.focus?.map((f) => f.kind) ?? []
        assert.deepEqual(kinds.sort(), ["menu:settings", "setting"])
    })

    it("every place of the project starts with the project name", () => {
        const own = navigateEntries().filter((e) => e.path.startsWith(`projects/${id}`))
        assert.ok(own.length > 10, `only ${own.length} places`)
        for (const e of own) {
            // the project's own entry reads `project <id>`
            const named = e.label.startsWith(`${id} `) || e.label === `project ${id}`
            assert.equal(named, true, e.label)
        }
    })

    it("the options of data, models and buffer focus their own list", () => {
        const entries = navigateEntries()
        const cases: [string, string, string[]][] = [
            ["data", "data option", dataOptions.map((o) => o.id)],
            ["models", "model option", modelOptions.map((o) => o.id)],
            ["buffer", "buffer option", ["buffer", "custom", "load", "new", "save"]],
        ]
        for (const [folder, kind, ids] of cases) {
            for (const option of ids) {
                const path = `projects/${id}/${folder}/${option}`
                const entry = entries.find((e) => e.path === path)
                assert.ok(entry !== undefined, `no place ${path}`)
                const chosen = entry?.focus?.filter((f) => f.kind === kind)
                assert.deepEqual(chosen, [{ kind, name: option }], path)
            }
        }
    })

    it("a run focuses the logs list on that run", () => {
        const path = `projects/${id}/logs/run-one`
        const entry = navigateEntries().find((e) => e.path === path)
        assert.ok(entry !== undefined, `no place ${path}`)
        const chosen = entry?.focus?.filter((f) => f.kind === "run")
        assert.deepEqual(chosen, [{ kind: "run", name: "run-one" }])
    })
})

describe("unsaved changes", () => {
    it("count as zero when no screen holds a guard", () => {
        assert.equal(unsavedChanges(), 0)
    })
})
