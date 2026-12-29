// SPDX-License-Identifier: GPL-3.0-or-later

// Tests of the damaged-file notices: a run's run.json, model-references.json and
// theme.json. A damaged file is named, never replaced silently by a default.
//
// Contents:
//   1. Run files
//   2. Model references
//   3. Theme file

import assert from "node:assert/strict"
import { writeFileSync } from "node:fs"
import { join } from "node:path"
import { test } from "node:test"
import { readThemeName, themeFileNotice } from "../src/store/colour/colour.js"
import { runFileProblem, runJsonProblem } from "../src/store/projects/projects.js"
import {
    EMPTY_MODEL_REFERENCE,
    modelReferencesNotice,
    modelReferencesProblem,
    projectReference,
} from "../src/store/references/references.js"
import { damagedRunNotice, listOpenRuns, listRuns } from "../src/store/run/run.js"
import { plainRun, runOn, tempDir } from "./support/fixtures.js"

const known = ["holograph", "graphite"]

// ========================================================================================
// 1. Run files
// ========================================================================================

test("a good run.json has no problem", () => {
    const project = tempDir()
    const run = plainRun(project, runOn("2026-11-01"), {
        status: "done",
        models: [{ name: "m1.xlsx" }],
    })
    assert.equal(runFileProblem(run), undefined)
})

test("a run with no run.json has no problem", () => {
    const project = tempDir()
    const run = plainRun(project, runOn("2026-11-01"))
    assert.equal(runFileProblem(run), undefined)
})

test("a run.json that is not JSON is named by its run", () => {
    const project = tempDir()
    const id = runOn("2026-11-01")
    plainRun(project, id, "{ not json")
    const rows = listRuns(project)
    assert.equal(rows.length, 1)
    assert.equal(rows[0]?.state, "unknown")
    assert.equal(
        damagedRunNotice(rows),
        `run.json unusable in ${id}: not valid JSON`,
    )
})

test("a run.json that is not an object is refused", () => {
    assert.equal(runJsonProblem([1, 2]), "not an object")
    assert.equal(runJsonProblem(null), "not an object")
    assert.equal(runJsonProblem("done"), "not an object")
})

test("a run.json with an unknown status is refused", () => {
    const project = tempDir()
    const run = plainRun(project, runOn("2026-11-01"), { status: "bogus" })
    assert.match(runFileProblem(run) ?? "", /^status must be one of /)
})

test("a run.json whose models are not a list is refused", () => {
    const project = tempDir()
    const run = plainRun(project, runOn("2026-11-01"), {
        status: "done",
        models: "m1",
    })
    assert.equal(runFileProblem(run), "models must be a list")
})

test("the open runs list names a damaged run.json too", () => {
    const project = tempDir()
    const id = runOn("2026-11-02")
    plainRun(project, id, "[")
    const runs = listOpenRuns(project)
    assert.equal(
        damagedRunNotice(runs),
        `run.json unusable in ${id}: not valid JSON`,
    )
})

test("the run list has no notice when every run.json is fine", () => {
    const project = tempDir()
    plainRun(project, runOn("2026-11-01"), { status: "done" })
    assert.equal(damagedRunNotice(listRuns(project)), undefined)
})

// ========================================================================================
// 2. Model references
// ========================================================================================

test("a good model-references.json has no problem", () => {
    const good = { "*": { tag: "fit3_model1", fit: "fit3.tsv", rescale: true } }
    assert.equal(modelReferencesProblem(good), undefined)
})

test("a model-references.json that is not an object is refused", () => {
    assert.equal(modelReferencesProblem([]), "not an object")
})

test("a reference entry that is not an object is refused", () => {
    assert.equal(modelReferencesProblem({ "*": 3 }), '"*" must be an object')
})

test("a reference text of the wrong type is refused", () => {
    assert.equal(
        modelReferencesProblem({ "*": { tag: true } }),
        "tag must be text",
    )
})

test("a rescale that is not true or false is refused", () => {
    assert.equal(
        modelReferencesProblem({ "*": { rescale: "yes" } }),
        "rescale must be true or false",
    )
})

test("a damaged model-references.json gives a notice and no reference", () => {
    const project = tempDir()
    writeFileSync(join(project, "model-references.json"), "{ bad")
    assert.equal(
        modelReferencesNotice(project),
        "model-references.json unusable: not valid JSON",
    )
    assert.deepEqual(projectReference(project), EMPTY_MODEL_REFERENCE)
})

test("a good model-references.json gives no notice and its reference", () => {
    const project = tempDir()
    writeFileSync(
        join(project, "model-references.json"),
        '{"*": {"tag": "fit3_model1", "fit": "fit3.tsv", "rescale": true}}',
    )
    assert.equal(modelReferencesNotice(project), undefined)
    assert.equal(projectReference(project).tag, "fit3_model1")
})

test("a project with no model-references.json has no notice", () => {
    assert.equal(modelReferencesNotice(tempDir()), undefined)
})

// ========================================================================================
// 3. Theme file
// ========================================================================================

test("a good theme.json has no notice", () => {
    const dir = tempDir()
    writeFileSync(join(dir, "theme.json"), '{"theme": "graphite"}')
    assert.equal(themeFileNotice(dir, known), undefined)
    assert.equal(readThemeName(dir, known, "holograph"), "graphite")
})

test("a theme.json that is not JSON gives a notice and the default", () => {
    const dir = tempDir()
    writeFileSync(join(dir, "theme.json"), "{ bad")
    assert.equal(themeFileNotice(dir, known), "theme.json unusable: not valid JSON")
    assert.equal(readThemeName(dir, known, "holograph"), "holograph")
})

test("a theme.json that is not an object is refused", () => {
    const dir = tempDir()
    writeFileSync(join(dir, "theme.json"), "[]")
    assert.equal(themeFileNotice(dir, known), "theme.json unusable: not an object")
})

test("a theme.json that names no known theme is refused", () => {
    const dir = tempDir()
    writeFileSync(join(dir, "theme.json"), '{"theme": "gone"}')
    assert.equal(
        themeFileNotice(dir, known),
        "theme.json unusable: theme must name a known theme",
    )
})

test("a missing theme.json has no notice", () => {
    assert.equal(themeFileNotice(tempDir(), known), undefined)
})
