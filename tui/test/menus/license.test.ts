// SPDX-License-Identifier: GPL-3.0-or-later

// Tests of the license texts (`core/license.ts`) and of the key sequences that open them.

import assert from "node:assert/strict"
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { test } from "node:test"
import {
    licenseText,
    THIRD_PARTY_PROGRAMS,
    thirdPartyText,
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

test("the third-party licenses are the notice, then every file under its name", () => {
    const bundle = mkdtempSync(join(tmpdir(), "baysol-licenses-"))
    try {
        const folder = join(bundle, "lib", "pytools", "licenses")
        mkdirSync(join(folder, "numpy-2.5.5"), { recursive: true })
        writeFileSync(join(folder, "NOTICE.txt"), "the notice\r\n")
        writeFileSync(join(folder, "oxDNA.txt"), "GNU GENERAL PUBLIC LICENSE\n")
        writeFileSync(join(folder, "numpy-2.5.5", "LICENSE.txt"), "BSD\n")
        const text = thirdPartyText({ BAYSOL_BUNDLE: bundle })
        assert.ok(text.startsWith("======== NOTICE.txt ========\n\nthe notice"))
        assert.ok(text.indexOf("numpy-2.5.5/LICENSE.txt") > text.indexOf("NOTICE.txt"))
        assert.match(text, /======== oxDNA\.txt ========\n\nGNU GENERAL PUBLIC LICENSE/)
        assert.ok(!text.includes("\r"))
    } finally {
        rmSync(bundle, { recursive: true, force: true })
    }
})

test("without a package there are no third-party files, and the text says so", () => {
    assert.match(thirdPartyText({}), /not a package/)
    assert.match(thirdPartyText({ BAYSOL_BUNDLE: join(tmpdir(), "no-such-baysol") }),
        /not a package/)
})

test("shift+show+l opens the third-party licenses", () => {
    assert.equal(keys.showLicenses.label, "shift+show+l")
    assert.equal(type("Showl").hit, keys.showLicenses)
})

test("the warranty text tells the user the key of the licenses", () => {
    assert.ok(licenseText("warranty").endsWith("shift+show+l."))
    assert.doesNotMatch(licenseText("warranty"), /show licenses/)
})
