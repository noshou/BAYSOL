// SPDX-License-Identifier: GPL-3.0-or-later

// Keep the update check off: a test must not ask the network or write the cache.
process.env.BAYSOL_NO_UPDATE_CHECK = "1"

import assert from "node:assert/strict"
import { EventEmitter } from "node:events"
import { PassThrough } from "node:stream"
import { test } from "node:test"
import { stripVTControlCharacters } from "node:util"
import { render } from "ink"
import { createElement } from "react"
import { App } from "../../src/app.js"

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms))

/** Waits until the condition holds (the first draw is slow on a loaded runner). */
async function until(condition: () => boolean, what: string): Promise<void> {
    for (let waited = 0; !condition(); waited += 50) {
        assert.ok(waited < 20000, `timed out: ${what}`)
        await sleep(50)
    }
}

/**
 * Starts the program at 80 x 24.
 *
 * @returns the app, its input (type with `write`) and the last full frame as lines.
 */
function startApp() {
    let last = ""
    const out = Object.assign(new EventEmitter(), {
        columns: 80,
        rows: 24,
        isTTY: true,
        write: (text: string) => {
            if (text.length > 300) last = text
            return true
        },
    })
    const input = Object.assign(new PassThrough(), {
        isTTY: true,
        setRawMode: () => {},
        ref: () => {},
        unref: () => {},
    })
    const app = render(createElement(App, {}), {
        stdout: out as never,
        stdin: input as never,
        patchConsole: false,
        exitOnCtrlC: false,
        alternateScreen: true,
        interactive: true,
    })
    const frame = () => stripVTControlCharacters(last).split("\n")
    return { app, input, frame }
}

test("at 80 x 24 a setup problem is a notice on one row, the footer stays", async () => {
    const { app, input, frame } = startApp()
    await until(() => frame().some((line) => line.includes("setup (")), "the menu")
    const before = frame()
    input.write("\x1d")
    await sleep(120)
    const noticed = () => frame().some((line) => line.includes("setup is only available"))
    await until(noticed, "the notice")
    const after = frame()
    app.unmount()
    assert.equal(before.length, 24)
    assert.equal(after.length, 24)
    const rowOf = (lines: string[], text: string) =>
        lines.findIndex((line) => line.includes(text))
    // the notice takes the row above the footer; the footer and the grid do not move
    assert.equal(rowOf(after, "setup ("), 23)
    assert.equal(rowOf(after, "move:"), rowOf(before, "move:"))
    assert.equal(rowOf(after, "setup is only available"), 22)
})

test("the corner line names the three license keys, licenses in the middle", async () => {
    const { app, frame } = startApp()
    try {
        await until(() => frame().some((line) => line.includes("setup (")), "the menu")
        const row = frame().find((line) => line.includes("warranty:")) ?? ""
        assert.ok(row.includes("warranty: shift+show+w"), row)
        assert.ok(row.includes("licenses: shift+show+l"), row)
        assert.ok(row.includes("conditions: shift+show+c"), row)
        // the middle text is centred on column 40 of 80 (a span of 22 columns)
        const middle = row.indexOf("licenses:") + "licenses: shift+show+l".length / 2
        assert.ok(Math.abs(middle - 40) <= 2, `middle text at column ${middle}`)
    } finally {
        app.unmount()
    }
})

test("the warranty pager is titled warranty, with no subtitle", async () => {
    const { app, input, frame } = startApp()
    try {
        await until(() => frame().some((line) => line.includes("setup (")), "the menu")
        // shift+s, h, o, w, w: the warranty sequence of the main menu
        for (const letter of "Showw") {
            input.write(letter)
            await sleep(120)
        }
        await until(() => frame().some((line) => line.includes("15. Disclaimer")),
            "the warranty text")
        const top = frame().slice(0, 3)
        const title = top.find((line) => line.includes("warranty")) ?? ""
        assert.ok(title !== "", top.join("\n"))
        assert.ok(!title.includes("license"), title)
    } finally {
        app.unmount()
    }
})

test("the licenses of a checkout are an error, not a screen", async () => {
    const saved = process.env.BAYSOL_BUNDLE
    delete process.env.BAYSOL_BUNDLE
    const { app, input, frame } = startApp()
    try {
        await until(() => frame().some((line) => line.includes("setup (")), "the menu")
        for (const letter of "Show".split("").concat(["l"])) {
            input.write(letter)
            await sleep(60)
        }
        await until(
            () => frame().some((line) => line.includes("licenses are only available")),
            "the error",
        )
        assert.ok(!frame().some((line) => line.includes("third party")))
    } finally {
        app.unmount()
        if (saved !== undefined) process.env.BAYSOL_BUNDLE = saved
    }
})
