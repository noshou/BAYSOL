// SPDX-License-Identifier: GPL-3.0-or-later

import assert from "node:assert/strict"
import { EventEmitter } from "node:events"
import { PassThrough } from "node:stream"
import { test } from "node:test"
import { stripVTControlCharacters } from "node:util"
import { render } from "ink"
import { createElement } from "react"
import { App } from "../../src/app.js"

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms))

test("at 80 x 24 a notice has its own row, the grid keeps its rows", async () => {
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
    })
    const frame = () => stripVTControlCharacters(last).split("\n")
    await sleep(600)
    const before = frame()
    for (let i = 0; i < 3; i++) {
        input.write("A")
        await sleep(120)
    }
    const after = frame()
    app.unmount()
    assert.equal(before.length, 24)
    assert.equal(after.length, 24)
    const rowOf = (lines: string[], text: string) =>
        lines.findIndex((line) => line.includes(text))
    // the corner row and the footer line stay at the bottom, the grid does not move
    assert.equal(rowOf(after, "warranty:"), 22)
    assert.equal(rowOf(after, "setup ("), 23)
    assert.equal(after[15], before[15], "the last grid row is not overwritten")
    assert.ok(after[16]?.includes("the setup wizard"), "the notice has its own row")
})
