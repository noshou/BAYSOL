// SPDX-License-Identifier: GPL-3.0-or-later

// Tests of the reliable sixel figures: the pixel box against the area, the painter's clip
// and fill, the cell watcher (debounce, unsettled state, a changed cell size), and the
// cache decisions that follow a zoom of the terminal. Fake terminals and fake timers.

import assert from "node:assert/strict"
import { EventEmitter } from "node:events"
import { afterEach, beforeEach, mock, test } from "node:test"
import { forgetOnCellChange } from "../src/screens/viewer/graphics.js"
import { frameKey } from "../src/store/frame/frame.js"
import {
    type CellSize,
    CellWatcher,
    cacheMatches,
    getSixelSupport,
    REPLY_WAIT_MS,
    RESIZE_SETTLE_MS,
    SIXEL_ENCODER,
    setSixelSupport,
} from "../src/store/sixel/sixel.js"
import { pixelBox, sameBox } from "../src/store/view/view.js"
import {
    eraseSequence,
    fitsArea,
    type Placement,
    paintSequence,
    SixelPainter,
} from "../src/ui/sixel-view.js"

const ESC = "\u001b"

beforeEach(() => mock.timers.enable({ apis: ["setTimeout"] }))
afterEach(() => {
    mock.timers.reset()
    setSixelSupport({ supported: false, reason: "not asked" })
})

// ----------------------------------------------------------------------------------------
// Sizing
// ----------------------------------------------------------------------------------------

test("the pixel box never exceeds its area, whatever the cell size", () => {
    for (const cell of [
        { width: 7, height: 15 },
        { width: 9, height: 19 },
        { width: 13, height: 27 },
        { width: 1, height: 1 },
    ])
        for (const [columns, rows] of [
            [80, 24],
            [37, 11],
            [200, 61],
        ] as const) {
            const box = pixelBox(columns, rows, cell)
            assert.ok(box.widthPx <= columns * cell.width)
            assert.ok(box.heightPx <= Math.max(6, rows * cell.height))
            assert.ok(Math.ceil(box.heightPx / cell.height) <= rows || cell.height < 6)
            assert.equal(box.heightPx % 6, 0)
        }
})

test("a picture made for a larger box does not fit a smaller area", () => {
    const cell = { width: 9, height: 18 }
    const big = pixelBox(100, 30, cell)
    assert.ok(fitsArea({ width: big.widthPx, height: big.heightPx }, 100, 30, cell))
    assert.ok(!fitsArea({ width: big.widthPx, height: big.heightPx }, 80, 30, cell))
    assert.ok(!fitsArea({ width: big.widthPx, height: big.heightPx }, 100, 24, cell))
    // the same area with a larger cell (a zoom) is too small for the old picture
    const old = { width: big.widthPx, height: big.heightPx }
    assert.ok(!fitsArea(old, 100, 30, { width: 9, height: 17 }))
})

test("a frame stands in only for the same box and cell size", () => {
    const a = pixelBox(80, 20, { width: 9, height: 18 })
    assert.ok(sameBox(a, pixelBox(80, 20, { width: 9, height: 18 })))
    assert.ok(!sameBox(a, pixelBox(79, 20, { width: 9, height: 18 })))
    assert.ok(!sameBox(a, pixelBox(80, 20, { width: 10, height: 20 })))
})

// ----------------------------------------------------------------------------------------
// The painter
// ----------------------------------------------------------------------------------------

const place = (over: Partial<Placement> = {}): Placement => ({
    owner: "a",
    key: "k",
    row: 3,
    column: 2,
    rows: 4,
    columns: 6,
    sequence: "SIX",
    offsetColumns: 0,
    offsetRows: 0,
    blank: "#061113",
    ...over,
})

test("the area is filled with the theme colour before the picture", () => {
    const text = paintSequence(place())
    assert.ok(text.startsWith(`${ESC}7${ESC}[48;2;6;17;19m${ESC}[3;2H      `))
    assert.ok(text.indexOf("SIX") > text.indexOf(`${ESC}[6;2H`))
    assert.ok(text.endsWith(`${ESC}[49m${ESC}[3;2HSIX${ESC}8`))
})

test("nothing is written outside the terminal", () => {
    const bounds = { columns: 10, rows: 5 }
    assert.equal(paintSequence(place(), bounds), "") // rows 3..6 pass row 5
    assert.ok(paintSequence(place({ rows: 3 }), bounds).includes("SIX"))
    assert.equal(paintSequence(place({ rows: 3, columns: 20 }), bounds), "")
    const erase = eraseSequence(place(), bounds)
    assert.ok(!erase.includes(`${ESC}[6;`))
    assert.ok(erase.includes(`${ESC}[5;2H${" ".repeat(6)}`))
    const narrow = eraseSequence(place(), { columns: 5, rows: 9 })
    assert.ok(narrow.includes(`${ESC}[3;2H${" ".repeat(4)}${ESC}`))
})

class FakeTerminal extends EventEmitter {
    isTTY = true
    columns = 40
    rows = 12
    out: string[] = []
    write = (chunk: unknown, ..._rest: unknown[]): boolean => {
        this.out.push(String(chunk))
        return true
    }
}

test("a resize: the painter forgets its picture, the next frame wipes the screen", () => {
    const term = new FakeTerminal()
    const painter = new SixelPainter(term, 5, false)
    painter.show(place({ rows: 3 }))
    assert.ok(painter.shown !== undefined)
    const n = term.out.length
    term.emit("resize")
    assert.equal(painter.shown, undefined)
    assert.equal(term.out.length, n) // nothing is written at the resize itself
    // Ink's next frame: the screen is cleared in the same write, no old picture follows
    term.write("frame")
    assert.equal(term.out.at(-1), `${ESC}7${ESC}[2J${ESC}8frame`)
    assert.ok(!term.out.at(-1)?.includes("SIX"))
    // only that one frame
    term.write("frame2")
    assert.equal(term.out.at(-1), "frame2")
    painter.detach()
})

test("the wipe goes inside Ink's synchronized update, and not before a cursor move", () => {
    const term = new FakeTerminal()
    const painter = new SixelPainter(term, 5, false)
    painter.show(place({ rows: 3 }))
    term.emit("resize")
    term.write(`${ESC}[?25l`) // a cursor sequence is not the frame
    assert.equal(term.out.at(-1), `${ESC}[?25l`)
    term.write(`${ESC}[?2026h`)
    term.write("frame")
    term.write(`${ESC}[?2026l`)
    assert.deepEqual(term.out.slice(-3), [
        `${ESC}[?2026h`,
        `${ESC}7${ESC}[2J${ESC}8frame`,
        `${ESC}[?2026l`,
    ])
    painter.detach()
})

test("a picture shown after a resize without a frame needs no wipe", () => {
    const term = new FakeTerminal()
    const painter = new SixelPainter(term, 5, false)
    painter.show(place({ rows: 3 }))
    term.emit("resize")
    painter.show(place({ rows: 3, key: "k2" }))
    term.write("frame")
    assert.ok(!term.out.at(-1)?.includes("[2J"))
    painter.detach()
})

// ----------------------------------------------------------------------------------------
// The cell watcher
// ----------------------------------------------------------------------------------------

class FakeInput {
    queue: string[] = []
    read = (): string | null => this.queue.shift() ?? null
}

const START = { width: 9, height: 18 }

function watched() {
    const term = new FakeTerminal()
    const input = new FakeInput()
    const watcher = new CellWatcher(term, input, START)
    watcher.install()
    return { term, input, watcher }
}

test("a drag of resizes is one question, asked after the quiet time", () => {
    const { term, watcher } = watched()
    let changes = 0
    watcher.subscribe(() => changes++)
    for (let i = 0; i < 5; i++) {
        term.emit("resize")
        mock.timers.tick(RESIZE_SETTLE_MS - 10)
        assert.equal(watcher.snapshot.settled, false)
        assert.equal(term.out.length, 0)
    }
    assert.equal(changes, 1) // unsettled once
    mock.timers.tick(10)
    assert.deepEqual(term.out, [`${ESC}[16t${ESC}[14t`])
    watcher.uninstall()
})

test("a zoom: the reply gives a new cell size, stored and counted", () => {
    const { term, input, watcher } = watched()
    setSixelSupport({ supported: true, cell: START, reason: "" })
    term.emit("resize")
    mock.timers.tick(RESIZE_SETTLE_MS)
    input.queue.push(`${ESC}[6;24;12t`)
    input.read() // Ink reads: the watcher looks at it
    assert.equal(watcher.snapshot.settled, true)
    assert.deepEqual(watcher.snapshot.cell, { width: 12, height: 24 })
    assert.equal(watcher.snapshot.generation, 1)
    assert.equal(watcher.snapshot.magnify, 24 / START.height)
    assert.deepEqual(getSixelSupport().cell, { width: 12, height: 24 })
    watcher.uninstall()
})

test("the text area over the columns and rows gives the cell when no cell reply", () => {
    const { term, input, watcher } = watched()
    term.emit("resize")
    mock.timers.tick(RESIZE_SETTLE_MS)
    input.queue.push(`${ESC}[4;240;480t`) // 40 x 12 cells
    input.read()
    assert.deepEqual(watcher.snapshot.cell, { width: 12, height: 20 })
    watcher.uninstall()
})

test("the same cell size or silence settles with no new generation", () => {
    const { term, input, watcher } = watched()
    term.emit("resize")
    mock.timers.tick(RESIZE_SETTLE_MS)
    input.queue.push(`${ESC}[6;18;9t`)
    input.read()
    assert.equal(watcher.snapshot.settled, true)
    assert.equal(watcher.snapshot.generation, 0)
    term.emit("resize")
    mock.timers.tick(RESIZE_SETTLE_MS)
    assert.equal(watcher.snapshot.settled, false)
    mock.timers.tick(REPLY_WAIT_MS)
    assert.equal(watcher.snapshot.settled, true)
    assert.deepEqual(watcher.snapshot.cell, START)
    watcher.uninstall()
})

test("a reply that nobody asked for is ignored", () => {
    const { input, watcher } = watched()
    input.queue.push(`${ESC}[6;30;15t`)
    input.read()
    assert.deepEqual(watcher.snapshot.cell, START)
    assert.equal(watcher.snapshot.generation, 0)
    watcher.uninstall()
})

// ----------------------------------------------------------------------------------------
// The caches after a zoom
// ----------------------------------------------------------------------------------------

test("a sixel cache for another cell size is a miss; frames are forgotten once", () => {
    const box = pixelBox(80, 20, START)
    const header = { box, image: { width: 10, height: 10 }, encoder: SIXEL_ENCODER }
    assert.ok(cacheMatches(header, box))
    assert.ok(!cacheMatches(header, pixelBox(80, 20, { width: 10, height: 20 })))
    assert.equal(forgetOnCellChange("9x18"), false) // first: nothing to forget
    assert.equal(forgetOnCellChange("9x18"), false)
    assert.equal(forgetOnCellChange("12x24"), true)
    assert.equal(forgetOnCellChange("12x24"), false)
})

// ----------------------------------------------------------------------------------------
// A resize and a font zoom, end to end on fake terminals
// ----------------------------------------------------------------------------------------

const CELL_QUERY_TEXT = `${ESC}[16t${ESC}[14t`

/** The key of a picture of the plot at 40 x 12 cells for a cell size. */
function keyFor(cell: CellSize): string {
    const box = pixelBox(40, 12, cell)
    return frameKey({
        figure: "run\0plot",
        stamp: 1,
        widthPx: box.widthPx,
        heightPx: box.heightPx,
        cell: `${cell.width}x${cell.height}`,
        zoom: 1,
        left: 0,
        top: 0,
    })
}

test("a resize: one question, then one picture key for the final cell size", () => {
    const { term, input, watcher } = watched()
    setSixelSupport({ supported: true, cell: START, reason: "" })
    const before = keyFor(START)
    for (let i = 0; i < 4; i++) {
        term.emit("resize")
        mock.timers.tick(RESIZE_SETTLE_MS - 10)
    }
    mock.timers.tick(RESIZE_SETTLE_MS)
    assert.equal(term.out.filter((s) => s === CELL_QUERY_TEXT).length, 1)
    input.queue.push(`${ESC}[6;24;12t`)
    input.read()
    assert.equal(watcher.snapshot.settled, true)
    assert.equal(watcher.snapshot.generation, 1)
    const final = watcher.snapshot.cell
    assert.deepEqual(final, { width: 12, height: 24 })
    assert.notEqual(keyFor(final as CellSize), before)
    assert.equal(term.out.filter((s) => s === CELL_QUERY_TEXT).length, 1)
    watcher.uninstall()
})

test("after a resize the painter draws the next picture again", () => {
    const term = new FakeTerminal()
    const painter = new SixelPainter(term, 5, false)
    painter.show(place({ rows: 3 }))
    term.emit("resize")
    term.out.length = 0
    painter.show(place({ rows: 3 }))
    assert.ok(term.out.join("").includes("SIX"))
    painter.detach()
})

test("the painter writes no cursor move outside the terminal's size", () => {
    const term = new FakeTerminal()
    const painter = new SixelPainter(term, 5, false)
    const moves = (): [number, number][] =>
        [...term.out.join("").matchAll(new RegExp(`${ESC}\\[(\\d+);(\\d+)H`, "g"))].map(
            (m) => [Number(m[1]), Number(m[2])],
        )
    painter.show(place({ row: 10, rows: 4 })) // rows 10 to 13 pass row 12
    assert.ok(!term.out.join("").includes("SIX"))
    painter.show(place({ row: 2, rows: 4, column: 35, columns: 6 })) // ends at column 40
    assert.ok(term.out.join("").includes("SIX"))
    term.rows = 8
    term.emit("resize")
    term.out.length = 0
    painter.show(place({ row: 5, rows: 4 })) // rows 5 to 8 fit
    assert.ok(term.out.join("").includes("SIX"))
    term.out.length = 0
    painter.show(place({ row: 5, rows: 5 })) // rows 5 to 9 do not
    assert.ok(!term.out.join("").includes("SIX"))
    for (const [row, column] of moves()) {
        assert.ok(row <= term.rows && column <= term.columns, `${row};${column}`)
    }
    painter.detach()
})

test("a font zoom with the same cell count makes a new picture at the same place", () => {
    const term = new FakeTerminal()
    const painter = new SixelPainter(term, 5, false)
    painter.show(place({ key: "9x18" }))
    term.out.length = 0
    painter.show({ ...place({ key: "12x24" }), sequence: "NEW" })
    assert.ok(term.out.join("").includes("NEW"))
    assert.equal(painter.shown?.key, "12x24")
    const small = pixelBox(40, 12, START)
    const large = pixelBox(40, 12, { width: 12, height: 24 })
    assert.ok(large.widthPx > small.widthPx && large.heightPx > small.heightPx)
    painter.detach()
})
