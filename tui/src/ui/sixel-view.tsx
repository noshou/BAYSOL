// SPDX-License-Identifier: GPL-3.0-or-later

// Drawing a sixel graphic in the terminal beside Ink. This is the ONE module that does it.
//
// The problem: Ink lays out text cells and writes a whole frame, and it cannot print a raw
// escape sequence inside its layout. In its normal mode (no incremental rendering) every
// frame that differs from the last one is written as "erase all my lines, write the lines
// again", which also wipes a sixel image; a frame equal to the last one is not written at
// all. The way out:
//
//   1. The screen reserves the area as an empty box ([[SixelArea]]): Ink leaves its cells
//      blank and the layout knows where they are (`measureElement`, in cells from the
//      top-left of the frame, which in the alternate screen is the terminal's).
//   2. [[SixelPainter]] writes the sequence straight to stdout at that place, between
//      `ESC 7` and `ESC 8` (save and restore the cursor) with a `CSI row;col H` to get
//      there, so Ink's idea of where the cursor is stays true.
//   3. The painter watches stdout: whenever Ink writes a frame (not the painter itself)
//      the image is gone, so the picture is drawn again IN THE SAME WRITE: Ink brackets a
//      frame with synchronized-output markers (`CSI ? 2026 h` ... `l`) and the painter puts
//      the picture just before the closing marker, so the terminal shows the new text and
//      the picture together, never a blank area between them. Without the markers the
//      picture is appended to the frame's own write. A write that is not a frame (a cursor
//      sequence) or comes in pieces schedules a redraw a few milliseconds later instead.
//      An unchanged frame is not written by Ink, and then nothing is redrawn.
//   4. Taking the image away ([[SixelPainter.hide]]) writes spaces over the area; it is
//      done when the area unmounts (another screen, the sheets mode, the Unicode view, an
//      overlay that replaces the screen) or the screen stops being the one on top.
//
// Terminal resizes make Ink rewrite the frame (a write, so a redraw) and the area is
// measured again after every commit, so a moved area is drawn where it is now. On a resize
// the painter forgets its picture (the screen shows the text view until the size and the
// cell size have settled, `ui/cell-size.ts`, and then makes a picture for the final size).
// Some terminals keep sixel pixels in cells that Ink does not write again (Ink erases only
// the lines it knows), so the next frame after a resize is preceded, in the same write, by
// a clear of the whole alternate screen ([[WIPE]]); Ink writes its whole frame after it.
// Nothing is written outside the terminal's size, a picture larger than its area is never
// drawn, and the whole area is filled with the theme's colour before the picture, so no
// strip of the terminal's own background shows beside or under it.

import { Box, type DOMElement, measureElement } from "ink"
import { type ReactNode, useId, useLayoutEffect, useRef } from "react"
import type { CellSize } from "../store/sixel/sixel.js"
import { centreCells } from "../store/view/view.js"
import { useScreenActive } from "./interaction.js"
import type { RefreshStream } from "./screen-refresh.js"
import { useTheme } from "./theme.js"

const ESC = "\u001b"

/** Begin and end of a synchronized update (the terminal shows the whole write at once). */
const BSU = `${ESC}[?2026h`
const ESU = `${ESC}[?2026l`

/** A write made only of escape sequences (a cursor move or show/hide): not a frame. */
const ONLY_ESCAPES = new RegExp(`^(?:${ESC}\\[[?0-9;]*[A-Za-z])+$`)

/**
 * Clears the whole screen and puts the cursor back where it was (Ink's line count stays
 * true). Used in the alternate screen only, which Ink owns completely.
 */
const WIPE = `${ESC}7${ESC}[2J${ESC}8`

/** The milliseconds after Ink's last write before the image is drawn again. */
const REPAINT_DELAY_MS = 30

/**
 * Where and what to draw.
 *
 * @property owner - who asked (so a screen under another cannot take the image away).
 * @property key - tells one picture from another: the same key at the same place is not
 *     drawn again.
 * @property row - the first row of the area, 1-based.
 * @property column - the first column of the area, 1-based.
 * @property rows - the area's height in cells (erased with it).
 * @property columns - the area's width in cells.
 * @property sequence - the sixel sequence (`ESC P q ... ESC \`).
 * @property offsetColumns - cells to leave before the image (centring).
 * @property offsetRows - cells to leave above the image.
 * @property blank - `#rrggbb` the area is blanked with (the theme's background), so the
 *     erased cells are painted, not left to the terminal's default colour; none blanks
 *     with plain spaces.
 */
export type Placement = {
    owner: string
    key: string
    row: number
    column: number
    rows: number
    columns: number
    sequence: string
    offsetColumns: number
    offsetRows: number
    blank?: string
}

/** The size of the terminal in cells: nothing is written outside it. */
export type Bounds = { columns: number; rows: number }

/** The cells of a placement that lie on the screen (all of them without bounds). */
function visible(p: Placement, bounds?: Bounds): Bounds {
    if (bounds === undefined) return { columns: p.columns, rows: p.rows }
    return {
        columns: Math.max(0, Math.min(p.columns, bounds.columns - p.column + 1)),
        rows: Math.max(0, Math.min(p.rows, bounds.rows - p.row + 1)),
    }
}

/** Does the whole area lie on the screen? A picture on a smaller screen is not drawn. */
function onScreen(p: Placement, bounds?: Bounds): boolean {
    const v = visible(p, bounds)
    return v.columns === p.columns && v.rows === p.rows
}

/** The text that fills the cells of a placement with the theme's colour (no save). */
function blankCells(p: Placement, bounds?: Bounds): string {
    const v = visible(p, bounds)
    const blank = " ".repeat(v.columns)
    const rgb = /^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$/i.exec(p.blank ?? "")
    // the cells are painted with the colour (SGR 48;2), the default background put back
    // after; the cursor restore brings back the attributes Ink had
    const channels = rgb?.slice(1).map((h) => Number.parseInt(h, 16)).join(";")
    const paint = rgb === null ? "" : `${ESC}[48;2;${channels}m`
    const reset = rgb === null ? "" : `${ESC}[49m`
    let out = paint
    for (let r = 0; r < v.rows; r++) out += `${ESC}[${p.row + r};${p.column}H${blank}`
    return `${out}${reset}`
}

/**
 * The text that draws a placement: save the cursor, fill the whole area with the theme's
 * colour (the strip a picture does not cover, such as the pixels left when the area is not
 * a whole number of sixel bands high, then shows the theme, never the terminal's own
 * background), go to the image's first cell, the sequence, restore the cursor.
 *
 * @param p - the placement.
 * @param bounds - the terminal's size; an area that is not wholly on the screen draws
 *     nothing (a sixel at the last row scrolls the screen).
 */
export function paintSequence(p: Placement, bounds?: Bounds): string {
    if (!onScreen(p, bounds)) return ""
    const fill = p.blank === undefined ? "" : blankCells(p, bounds)
    return (
        `${ESC}7${fill}${ESC}[${p.row + p.offsetRows};${p.column + p.offsetColumns}H` +
        `${p.sequence}${ESC}8`
    )
}

/**
 * The text that blanks the area of a placement (cursor saved and restored); what lies
 * outside the screen (the terminal shrank) is left out, so it cannot wrap or scroll.
 */
export function eraseSequence(p: Placement, bounds?: Bounds): string {
    return `${ESC}7${blankCells(p, bounds)}${ESC}8`
}

/**
 * Whether a picture of `width` x `height` pixels lies inside an area of cells.
 *
 * @param frame - the picture's size in pixels.
 * @param columns - the area's width in cells.
 * @param rows - the area's height in cells.
 * @param cell - the cell size in pixels.
 */
export function fitsArea(
    frame: { width: number; height: number },
    columns: number,
    rows: number,
    cell: CellSize,
): boolean {
    return frame.width <= columns * cell.width && frame.height <= rows * cell.height
}

/** The write function of a stream, to wrap. */
type WriteFn = NodeJS.WriteStream["write"]

/**
 * Draws a placement on a stream and keeps it there against Ink's own writes.
 *
 * @param stream - the terminal (`process.stdout`).
 * @param delayMs - the repaint delay.
 */
export class SixelPainter {
    private current: Placement | undefined
    private timer: NodeJS.Timeout | undefined
    private writing = false
    private original: WriteFn | undefined
    /** Inside one of Ink's synchronized updates, and a frame was written in it. */
    private inUpdate = false
    private frameInUpdate = false
    /** A resize came while a picture was shown: the next frame follows a wipe. */
    private wipeNext = false

    /**
     * @param stream - the terminal.
     * @param delayMs - the delay of the fallback redraw.
     * @param sync - wrap the painter's own writes in synchronized-update markers
     *     (default: when the stream is a terminal).
     */
    constructor(
        private readonly stream: RefreshStream,
        private readonly delayMs: number = REPAINT_DELAY_MS,
        private readonly sync: boolean = stream.isTTY === true,
    ) {}

    /** The placement now drawn, if any (for tests). */
    get shown(): Placement | undefined {
        return this.current
    }

    /** The terminal's size now (none when the stream does not say). */
    private bounds(): Bounds | undefined {
        const { columns, rows } = this.stream
        return columns > 0 && rows > 0 ? { columns, rows } : undefined
    }

    /**
     * A resize: Ink writes its frame again at the new size, and the area the picture was
     * drawn for no longer is where or what it was. The picture is forgotten (not erased
     * now: that would blank cells that now hold text); the screen draws a new one. A
     * terminal may keep pixels in cells that Ink does not write again, so the next frame is
     * written after a wipe of the screen ([[WIPE]]), in the same write.
     */
    private readonly onResize = (): void => {
        this.cancel()
        if (this.current !== undefined) this.wipeNext = true
        this.current = undefined
    }

    /** Wraps the stream's `write` once, to notice Ink's writes. */
    private attach(): void {
        if (this.original !== undefined) return
        this.stream.on?.("resize", this.onResize)
        const original = this.stream.write
        this.original = original
        const self = this
        this.stream.write = function (this: unknown, ...args: unknown[]): boolean {
            const passed = self.writing ? args : self.beside(args)
            return (original as (...a: unknown[]) => boolean).apply(self.stream, passed)
        } as WriteFn
    }

    /**
     * What goes to the terminal in place of one of Ink's writes: the picture drawn again
     * in the same write (before the end of a synchronized update, else after the frame).
     */
    private beside(args: unknown[]): unknown[] {
        const chunk = args[0]
        if (typeof chunk !== "string") {
            if (this.current !== undefined) this.schedule()
            return args
        }
        if (chunk === BSU) {
            this.inUpdate = true
            this.frameInUpdate = false
            return args
        }
        if (this.wipeNext && chunk !== BSU && chunk !== ESU && !ONLY_ESCAPES.test(chunk)) {
            // the first frame after a resize: the whole screen is cleared before it
            this.wipeNext = false
            if (this.inUpdate) this.frameInUpdate = true
            return [WIPE + chunk, ...args.slice(1)]
        }
        const now = this.current
        if (chunk === ESU) {
            const wrote = this.frameInUpdate
            this.inUpdate = false
            this.frameInUpdate = false
            if (!wrote || now === undefined) return args
            return [paintSequence(now, this.bounds()) + chunk, ...args.slice(1)]
        }
        if (now === undefined || ONLY_ESCAPES.test(chunk)) return args
        if (this.inUpdate) {
            this.frameInUpdate = true
            return args
        }
        return [chunk + paintSequence(now, this.bounds()), ...args.slice(1)]
    }

    /** Puts the stream's own `write` back. */
    detach(): void {
        this.cancel()
        this.stream.off?.("resize", this.onResize)
        this.wipeNext = false
        if (this.original !== undefined) this.stream.write = this.original
        this.original = undefined
        this.current = undefined
    }

    private cancel(): void {
        if (this.timer !== undefined) clearTimeout(this.timer)
        this.timer = undefined
    }

    /** Writes text without it counting as one of Ink's writes. */
    private put(text: string): void {
        this.writing = true
        try {
            this.stream.write(this.sync ? `${BSU}${text}${ESU}` : text)
        } finally {
            this.writing = false
        }
    }

    private schedule(): void {
        this.cancel()
        this.timer = setTimeout(() => {
            this.timer = undefined
            if (this.current !== undefined)
                this.put(paintSequence(this.current, this.bounds()))
        }, this.delayMs)
        this.timer.unref()
    }

    /**
     * Shows a picture. The same placement as the one shown is left alone (Ink's writes
     * redraw it); another one at the same place replaces it; one that moved blanks the old
     * area first.
     */
    show(p: Placement): void {
        this.attach()
        this.wipeNext = false // no frame came after the resize: nothing was rewritten
        const now = this.current
        if (
            now !== undefined &&
            now.owner === p.owner &&
            now.key === p.key &&
            now.row === p.row &&
            now.column === p.column &&
            now.rows === p.rows &&
            now.columns === p.columns &&
            now.offsetRows === p.offsetRows &&
            now.offsetColumns === p.offsetColumns
        )
            return
        const moved =
            now !== undefined &&
            (now.row !== p.row ||
                now.column !== p.column ||
                now.rows !== p.rows ||
                now.columns !== p.columns ||
                now.offsetRows !== p.offsetRows ||
                now.offsetColumns !== p.offsetColumns)
        this.current = p
        this.cancel()
        const erase = moved && now !== undefined ? eraseSequence(now, this.bounds()) : ""
        this.put(erase + paintSequence(p, this.bounds()))
    }

    /**
     * Takes the picture away (blanks its area) when `owner` is the one that drew it.
     *
     * @param owner - the asker; any when left out.
     */
    hide(owner?: string): void {
        const now = this.current
        if (now === undefined || (owner !== undefined && now.owner !== owner)) return
        this.cancel()
        this.current = undefined
        this.put(eraseSequence(now, this.bounds()))
    }
}

/** The painter of the program's terminal, made on first use. */
let shared: SixelPainter | undefined

/** @returns the painter of `process.stdout`. */
function terminalPainter(): SixelPainter {
    shared ??= new SixelPainter(process.stdout)
    return shared
}

/** @returns whether a sixel picture is shown now (the screen refresh keeps off then). */
export function sixelShown(): boolean {
    return shared?.shown !== undefined
}

/**
 * Blanks the picture now, before the state change that replaces it with text: erasing in
 * the unmount effect comes after Ink has written the new lines and would wipe them.
 */
export function hideSixelNow(): void {
    terminalPainter().hide()
}

/**
 * What the area shows.
 *
 * @property sequence - the sixel sequence.
 * @property key - changes with the picture (plot, zoom, pan, size).
 * @property width - the image's width in pixels.
 * @property height - the image's height in pixels.
 */
export type SixelFrame = { sequence: string; key: string; width: number; height: number }

/**
 * An area of the screen kept empty for a sixel picture, and the picture drawn on it after
 * each commit. Nothing is drawn while the screen is not the one on top or there is no
 * frame; the picture goes away when the component unmounts.
 *
 * @param props.columns - the area's width in cells.
 * @param props.rows - the area's height in cells.
 * @param props.cell - the cell size in pixels (to centre a picture smaller than the area).
 * @param props.frame - the picture; none leaves the area blank.
 * @returns the empty box.
 */
export function SixelArea(props: {
    columns: number
    rows: number
    cell: CellSize
    frame: SixelFrame | undefined
}): ReactNode {
    const { columns, rows, cell, frame } = props
    const ref = useRef<DOMElement>(null)
    const owner = useId()
    const onTop = useScreenActive()
    const theme = useTheme()
    // a picture made for another box (a size or a font changed under it) must never be
    // drawn: it would stick out of the area
    const drawn = frame !== undefined && fitsArea(frame, columns, rows, cell)
    // a screen that is no longer on top lets go of the picture while it renders, before
    // Ink writes the screen that covers it (an erase after that write would blank it)
    if (!onTop) terminalPainter().hide(owner)
    // after every commit Ink has laid the frame out, so the area's place is known. A
    // layout effect: it runs right after Ink's write of the commit, in the same tick, so
    // the new picture follows the new text with no gap
    useLayoutEffect(() => {
        const painter = terminalPainter()
        const node = ref.current
        if (!onTop || frame === undefined || !drawn || node === null) {
            painter.hide(owner)
            return
        }
        const { x, y } = measureElement(node)
        painter.show({
            owner,
            key: frame.key,
            row: y + 1,
            column: x + 1,
            rows,
            columns,
            sequence: frame.sequence,
            offsetColumns: centreCells(columns * cell.width, frame.width, cell.width),
            offsetRows: centreCells(rows * cell.height, frame.height, cell.height),
            blank: theme.bg,
        })
    })
    // the cleanup of a layout effect runs while React removes the area, BEFORE Ink writes
    // the text that replaces it: the picture is blanked first and the text lands on top
    useLayoutEffect(() => () => terminalPainter().hide(owner), [owner])
    // while no picture is shown (loading, a size being rendered) the cells are painted
    // in the theme's background; with a picture the box stays unpainted, so Ink never
    // writes cells over the sixel
    return (
        <Box
            ref={ref}
            width={columns}
            height={rows}
            flexShrink={0}
            backgroundColor={drawn ? undefined : theme.bg}
        />
    )
}
