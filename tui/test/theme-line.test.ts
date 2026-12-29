// SPDX-License-Identifier: GPL-3.0-or-later

// Keep the update check off: a test must not ask the network or write the cache.
process.env.BAYSOL_NO_UPDATE_CHECK = "1"

// The last row of the frame ends one column short: the bottom-right cell of the terminal
// is a plain space, never a glyph, and the logo (two cells) sits right before it.

import assert from "node:assert/strict"
import { test } from "node:test"
import { stripVTControlCharacters } from "node:util"
import { Box, renderToString } from "ink"
import { createElement } from "react"
import { ThemeLine } from "../src/app.js"
import { displayWidth } from "../src/core/terminal.js"
import { keys } from "../src/ui/interaction.js"
import { logoText, themes } from "../src/ui/theme.js"

for (const [columns, rows] of [
    [80, 24],
    [100, 30],
]) {
    test(`the theme line leaves the last cell empty at ${columns}x${rows}`, () => {
        for (const theme of themes) {
            const frame = createElement(
                Box,
                {
                    width: columns,
                    height: rows,
                    flexDirection: "column",
                    backgroundColor: theme.bg,
                },
                createElement(Box, { flexGrow: 1 }),
                createElement(ThemeLine, { theme }),
            )
            const lines = renderToString(frame, { columns }).replace(/\n+$/, "").split("\n")
            const last = lines[lines.length - 1] as string
            const plain = stripVTControlCharacters(last)
            // the emoji ends at column `columns - 1`: the last cell holds no glyph
            // (without colours Ink trims the painted space, with colours it is a space)
            const logo = logoText(theme.lg)
            const body = plain.trimEnd()
            assert.equal(body.endsWith(logo.trimEnd()), true, `${theme.nm} logo`)
            assert.equal(displayWidth(body), columns - 1, theme.nm)
            assert.equal(plain === body || plain.endsWith(" "), true, theme.nm)
            assert.equal(displayWidth(logo), 2)
        }
    })
}

test("the clock shows when it fits, is dropped when not, the last cell stays empty", () => {
    const theme = themes[0] as (typeof themes)[number]
    // the three items of the left need about 50 columns; the clock needs 59 more
    for (const [columns, clock] of [
        [140, true],
        [120, true],
        [100, false],
        [80, false],
    ] as const) {
        const frame = createElement(
            Box,
            {
                width: columns,
                height: 3,
                flexDirection: "column",
                backgroundColor: theme.bg,
            },
            createElement(Box, { flexGrow: 1 }),
            createElement(ThemeLine, { theme, columns }),
        )
        const lines = renderToString(frame, { columns }).replace(/\n+$/, "").split("\n")
        const plain = stripVTControlCharacters(lines[lines.length - 1] as string)
        assert.equal(/\d\d:\d\d:\d\d/.test(plain), clock, `${columns}`)
        assert.equal(plain.includes("theme ("), true)
        assert.equal(displayWidth(plain.trimEnd()) <= columns - 1, true)
        if (clock) assert.equal(displayWidth(plain.trimEnd()), columns - 1)
    }
})

for (const columns of [80, 120]) {
    test(`the last row lists navigate, theme, setup in order at ${columns}`, () => {
        const theme = themes[0] as (typeof themes)[number]
        const frame = createElement(
            Box,
            {
                width: columns,
                height: 3,
                flexDirection: "column",
                backgroundColor: theme.bg,
            },
            createElement(Box, { flexGrow: 1 }),
            createElement(ThemeLine, { theme, columns }),
        )
        const lines = renderToString(frame, { columns }).replace(/\n+$/, "").split("\n")
        const plain = stripVTControlCharacters(lines[lines.length - 1] as string)
        const find = `navigate (${keys.navigate.label}) 🧭`
        const mark = logoText(theme.lg)
        const themeItem = `theme (${keys.theme.label}) ${mark} ${theme.nm}`
        const setup = `setup (${keys.setup.label}) ⚙️`
        const findAt = plain.indexOf(find)
        const themeAt = plain.indexOf(themeItem)
        const setupAt = plain.indexOf(setup)
        assert.ok(setupAt >= 0, `setup in: ${plain}`)
        assert.ok(findAt > setupAt, `navigate after setup in: ${plain}`)
        assert.ok(themeAt > findAt, `theme after navigate in: ${plain}`)
        // a bar, with one space each side, between two items; none before or after
        const gapOne = plain.slice(setupAt + setup.length, findAt)
        const gapTwo = plain.slice(findAt + find.length, themeAt)
        assert.equal(gapOne, " ▏ ")
        assert.equal(gapTwo, " ▏ ")
        assert.equal(plain.trimStart().startsWith(setup), true)
        assert.equal(plain.slice(themeAt + themeItem.length).includes("▏"), false)
    })
}
