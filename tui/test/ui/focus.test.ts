// SPDX-License-Identifier: GPL-3.0-or-later

// Tests of the cursor hand-over from navigate (`ui/focus.ts`): a screen reads its
// own row once, another list reads nothing, and a new `setFocus` replaces the old one.

import assert from "node:assert/strict"
import { test } from "node:test"
import { renderToString, Text } from "ink"
import { createElement } from "react"
import { type Focus, setFocus, useFocus } from "../../src/ui/focus.js"

/** The list that [[Reader]] reads, and the row it read. */
let reading = ""
const seen: { rendered: boolean; name: string | undefined } = {
    rendered: false,
    name: undefined,
}

/** A small component that reads one list with `useFocus`. */
function Reader() {
    seen.rendered = true
    seen.name = useFocus(reading)
    return createElement(Text, null, "reader")
}

/**
 * Renders [[Reader]] on one list.
 *
 * @param kind - the list that the component reads.
 * @returns the row that the component read, `undefined` when it read none.
 */
function readFocus(kind: string): string | undefined {
    reading = kind
    seen.rendered = false
    renderToString(createElement(Reader))
    assert.ok(seen.rendered, "the component did not render")
    return seen.name
}

test("a screen reads the row that was set, and only once", () => {
    setFocus([{ kind: "setting", name: "N_DRAWS" }])
    assert.equal(readFocus("setting"), "N_DRAWS")
    assert.equal(readFocus("setting"), undefined)
})

test("a list that is not set reads undefined and keeps the row for its own list", () => {
    setFocus([{ kind: "run", name: "run-one" }])
    assert.equal(readFocus("setting"), undefined)
    assert.equal(readFocus("run"), "run-one")
})

test("without a setFocus no list reads a row", () => {
    setFocus()
    assert.equal(readFocus("run"), undefined)
    assert.equal(readFocus("setting"), undefined)
})

test("a second setFocus replaces the first, for every list", () => {
    setFocus([{ kind: "run", name: "old" }])
    setFocus([{ kind: "setting", name: "new" }])
    assert.equal(readFocus("run"), undefined)
    assert.equal(readFocus("setting"), "new")
})

test("one setFocus sets a row for each list of the place", () => {
    const focus: Focus[] = [
        { kind: "menu:settings", name: "plots" },
        { kind: "setting", name: "PLOT_DPI" },
    ]
    setFocus(focus)
    assert.equal(readFocus("menu:settings"), "plots")
    assert.equal(readFocus("setting"), "PLOT_DPI")
})
