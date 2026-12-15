// SPDX-License-Identifier: GPL-3.0-or-later

// Tests of the license texts (`core/license.ts`) and of the key sequences that open them.

import assert from "node:assert/strict"
import { test } from "node:test"
import { licenseText } from "../../src/core/license.js"
import { advanceSequence, KeyInput, keys } from "../../src/ui/interaction.js"

test("warranty is sections 15 to 17, conditions are sections 0 to 14", () => {
    const warranty = licenseText("warranty")
    assert.match(warranty, /^ {2}15\. Disclaimer of Warranty\./)
    assert.match(warranty, /17\. Interpretation of Sections 15 and 16\./)
    assert.doesNotMatch(warranty, /END OF TERMS/)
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
            [keys.showWarranty, keys.showConditions], typed, press)
        typed = step.typed
        taken.push(step.taken)
        hit ??= step.hit
    }
    return { taken, hit }
}

test("shift+s+h+o+w+w and +c are typed one letter after the other", () => {
    assert.equal(keys.showWarranty.label, "shift+s+h+o+w+w")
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
