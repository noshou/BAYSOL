// SPDX-License-Identifier: GPL-3.0-or-later

// Tests of the license texts (`core/license.ts`) and of the key sequences that open them.

import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { test } from "node:test"
import { repoRoot } from "../../src/core/environment.js"
import {
    licenseRows,
    licenseText,
    programText,
    THIRD_PARTY_PROGRAMS,
} from "../../src/core/license.js"
import { advanceSequence, KeyInput, keys } from "../../src/ui/interaction.js"

test("warranty is sections 15 to 17, conditions are sections 0 to 14", () => {
    const warranty = licenseText("warranty")
    assert.match(warranty, /^ {2}15\. Disclaimer of Warranty\./)
    assert.match(warranty, /17\. Interpretation of Sections 15 and 16\./)
    assert.doesNotMatch(warranty, /END OF TERMS/)
    // the programs of other authors are named, in a checkout and in a package
    for (const name of THIRD_PARTY_PROGRAMS) assert.ok(warranty.includes(name), name)
    const conditions = licenseText("conditions")
    assert.match(conditions, /^ {2}0\. Definitions\./)
    assert.match(conditions, /14\. Revised Versions of this License\./)
    assert.doesNotMatch(conditions, /15\. Disclaimer of Warranty/)
})

/** Types the letters (a capital is Shift); returns what was taken and what was hit. */
function type(text: string) {
    let typed = ""
    const taken: boolean[] = []
    let hit: typeof keys.showWarranty | undefined
    for (const letter of text) {
        const press = new KeyInput(
            letter.toLowerCase(), false, letter, letter !== letter.toLowerCase())
        const step = advanceSequence(
            [keys.showWarranty, keys.showConditions, keys.showLicenses], typed, press)
        typed = step.typed
        taken.push(step.taken)
        hit ??= step.hit
    }
    return { taken, hit }
}

test("shift+show+w and shift+show+c are typed one letter after the other", () => {
    assert.equal(keys.showWarranty.label, "shift+show+w")
    assert.equal(keys.showConditions.label, "shift+show+c")
    assert.equal(type("Show").hit, undefined)
    assert.equal(type("Showw").hit, keys.showWarranty)
    assert.equal(type("Showc").hit, keys.showConditions)
    assert.equal(type("SHOWC").hit, keys.showConditions, "with Caps Lock")
})

test("a press outside a sequence is left to the menu", () => {
    assert.deepEqual(type("how").taken, [false, false, false], "no Shift, no start")
    assert.deepEqual(type("Shq").taken, [true, true, false])
    assert.equal(type("ShShoww").hit, keys.showWarranty, "a new start")
})

test("the list has the main programs, and one row per group of libraries", () => {
    const top = licenseRows()
    for (const name of ["oxDNA and oxpy", "tacoxDNA", "numpy", "Julia", "Node.js"])
        assert.ok(top.some((row) => row.component?.name === name), name)
    const groups = top.flatMap((row) => row.group ?? [])
    for (const name of ["Julia packages", "npm packages", "Python packages"])
        assert.ok(groups.includes(name), name)
    for (const group of groups) assert.ok(licenseRows(group).length > 0, group)
})

/** Every program of the list, the grouped ones too. */
const programs = licenseRows()
    .flatMap((row) => (row.group === undefined ? [row] : licenseRows(row.group)))
    .flatMap((row) => row.component ?? [])

test("every program has a full license text", () => {
    for (const program of programs) {
        const text = programText(program)
        assert.ok(!text.includes("(no text "), program.name)
        assert.ok(text.length > 200, program.name)
        assert.ok(THIRD_PARTY_PROGRAMS.includes(program.group ?? program.name))
    }
})

test("the list covers the packages of the interface and of the Julia program", () => {
    const names = new Set(programs.map((program) => program.name))
    const read = (path: string) => readFileSync(join(repoRoot() ?? "", path), "utf8")
    const npm = Object.keys(JSON.parse(read("tui/package.json")).dependencies)
    const own = ["BAYSOL", "BAYSOLRun", "SetupWizard"]
    const project = read("tui/julia/Project.toml").split("[deps]")[1].split("\n[")[0]
    const julia = [...project.matchAll(/^(\w+) = "/gm)].map((found) => found[1])
        .filter((name) => !own.includes(name))
    const standard = ["Dates", "Printf", "Random", "Statistics", "LinearAlgebra", "TOML",
        "Sockets", "Logging", "Test", "Pkg", "UUIDs", "SHA", "Downloads", "REPL"]
    for (const name of [...npm, ...julia])
        assert.ok(names.has(name) || standard.includes(name), name)
})

test("shift+show+l opens the third-party licenses", () => {
    assert.equal(keys.showLicenses.label, "shift+show+l")
    assert.equal(type("Showl").hit, keys.showLicenses)
})

test("the warranty text tells the user the key of the licenses", () => {
    assert.ok(licenseText("warranty").endsWith("shift+show+l."))
    assert.doesNotMatch(licenseText("warranty"), /show licenses/)
})
