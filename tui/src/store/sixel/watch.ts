// SPDX-License-Identifier: GPL-3.0-or-later

// Keeping the cell size true. The cell size is asked for at start-up (`detectSixel`), but
// it changes when the terminal is zoomed or its font changes. A picture sized with the old
// cell size is wrong. The watcher asks again, ONCE, after a resize has settled:
//
//   1. A `resize` makes the state "unsettled" (screens show the text view, make no picture)
//      and restarts a quiet period; a drag of the window is a stream of resizes, and only
//      its end is worked on.
//   2. After `settleMs` without another resize the terminal is asked for the cell size
//      (`CSI 16 t`, and `CSI 14 t` for the text area); the reply is read by looking at
//      what `stdin.read` hands to Ink (Ink itself drops such a reply: it is no key).
//   3. The answer, or `replyMs` of silence (the old size is kept), settles the state. A
//      changed cell size bumps `generation` and is stored as the program's verdict
//      (`setSixelSupport`), so everything that keys pictures by the cell size makes new
//      ones; nothing is scaled from the old picture.

import { cellOfReplies, parseTerminalReplies } from "./detect.js"
import { setSixelSupport } from "./support.js"
import type { CellSize } from "./types.js"

const ESC = "\u001b"

/** Cell size and text area, asked for in one write (no DA1: sixel was settled at start). */
const CELL_QUERY = `${ESC}[16t${ESC}[14t`

/** The quiet time after the last resize before the terminal is asked. */
export const RESIZE_SETTLE_MS = 250

/** The longest wait for the terminal's reply. */
export const REPLY_WAIT_MS = 300

/**
 * The smallest growth of the cell height that counts as a font zoom. A smaller one can be
 * the rounding of a cell size worked out from the text area (`CSI 14 t`).
 */
const FONT_ZOOM_MIN = 1.1

/** The most of the reply text kept while waiting (a reply is a few bytes). */
const KEEP_CHARS = 128

/**
 * What the screens see.
 *
 * @property cell - the cell size in pixels, `undefined` when it is not known.
 * @property settled - no resize is in progress (the size and the cell size are final).
 * @property generation - counts the changes of the cell size.
 * @property magnify - how much larger the font is than at start-up (1 or more): the
 *     viewer enlarges its figure by it, since a picture that fills its area hardly changes
 *     in pixels when the font is zoomed.
 */
export type CellState = {
    cell: CellSize | undefined
    settled: boolean
    generation: number
    magnify: number
}

/** What the watcher uses of the output stream (a real or a fake terminal). */
export type WatchStream = Pick<
    NodeJS.WriteStream,
    "isTTY" | "columns" | "rows" | "write"
> & {
    on(event: "resize", listener: () => void): unknown
    off(event: "resize", listener: () => void): unknown
}

/** What the watcher uses of the input stream. */
export type WatchInput = Pick<NodeJS.ReadStream, "read">

/** Do two cell sizes differ? */
const differs = (a: CellSize | undefined, b: CellSize | undefined): boolean =>
    a?.width !== b?.width || a?.height !== b?.height

/**
 * Watches the terminal's size and asks for the cell size again after each resize.
 *
 * @param stream - the terminal.
 * @param stdin - where the reply is read from (none: the old size is always kept).
 * @param cell - the cell size known now.
 * @param settleMs - the quiet time after a resize.
 * @param replyMs - the longest wait for the reply.
 */
export class CellWatcher {
    private current: CellState
    private readonly first: CellSize | undefined
    private readonly listeners = new Set<() => void>()
    private settleTimer: NodeJS.Timeout | undefined
    private replyTimer: NodeJS.Timeout | undefined
    private waiting = false
    private heard = ""
    private originalRead: NodeJS.ReadStream["read"] | undefined
    private readWrapper: NodeJS.ReadStream["read"] | undefined

    constructor(
        private readonly stream: WatchStream,
        private readonly stdin: WatchInput | undefined,
        cell: CellSize | undefined,
        private readonly settleMs: number = RESIZE_SETTLE_MS,
        private readonly replyMs: number = REPLY_WAIT_MS,
    ) {
        this.current = { cell, settled: true, generation: 0, magnify: 1 }
        this.first = cell
    }

    /** The state now; the same object until it changes (for `useSyncExternalStore`). */
    get snapshot(): CellState {
        return this.current
    }

    /**
     * @param listener - called after every change of the state.
     * @returns the function that removes it.
     */
    readonly subscribe = (listener: () => void): (() => void) => {
        this.listeners.add(listener)
        return () => {
            this.listeners.delete(listener)
        }
    }

    /** Starts watching: the resizes, and the input for the reply. */
    install(): void {
        if (this.readWrapper !== undefined) return
        this.stream.on("resize", this.onResize)
        const { stdin } = this
        if (stdin === undefined) return
        const read = stdin.read
        const self = this
        this.originalRead = read
        this.readWrapper = function (this: unknown, ...args: unknown[]): unknown {
            const chunk = (read as (...a: unknown[]) => unknown).apply(stdin, args)
            if (chunk !== null && chunk !== undefined) self.listen(String(chunk))
            return chunk
        } as NodeJS.ReadStream["read"]
        stdin.read = this.readWrapper
    }

    /** Stops: the timers, the resize listener, the input wrapper (when still on top). */
    uninstall(): void {
        this.clear()
        this.waiting = false
        this.stream.off("resize", this.onResize)
        const { stdin } = this
        if (stdin !== undefined && stdin.read === this.readWrapper && this.originalRead)
            stdin.read = this.originalRead
        this.readWrapper = undefined
        this.listeners.clear()
    }

    private clear(): void {
        if (this.settleTimer !== undefined) clearTimeout(this.settleTimer)
        if (this.replyTimer !== undefined) clearTimeout(this.replyTimer)
        this.settleTimer = undefined
        this.replyTimer = undefined
    }

    private set(next: CellState): void {
        this.current = next
        for (const listener of [...this.listeners]) listener()
    }

    /** A resize: unsettled, and the quiet period starts again. */
    private readonly onResize = (): void => {
        this.clear()
        this.waiting = false
        if (this.current.settled) this.set({ ...this.current, settled: false })
        this.settleTimer = setTimeout(() => this.ask(), this.settleMs)
        this.settleTimer.unref()
    }

    /** The size has been still: ask the terminal, or settle on the old size at once. */
    private ask(): void {
        this.settleTimer = undefined
        if (this.stdin === undefined || this.stream.isTTY !== true) {
            this.finish(undefined)
            return
        }
        this.waiting = true
        this.heard = ""
        this.replyTimer = setTimeout(() => this.finish(undefined), this.replyMs)
        this.replyTimer.unref()
        this.stream.write(CELL_QUERY)
    }

    /** Text the input handed to Ink: a reply to the question, when one is open. */
    private listen(text: string): void {
        if (!this.waiting) return
        this.heard = (this.heard + text).slice(-KEEP_CHARS)
        const cell = cellOfReplies(
            parseTerminalReplies(this.heard),
            this.stream.columns,
            this.stream.rows,
        )
        if (cell !== undefined) this.finish(cell)
    }

    /** Ends the wait: a new cell size is stored and announced, then the state settles. */
    private finish(cell: CellSize | undefined): void {
        this.clear()
        this.waiting = false
        const was = this.current
        const changed = cell !== undefined && differs(cell, was.cell)
        if (changed) setSixelSupport({ supported: true, cell, reason: "" })
        const now = changed ? cell : was.cell
        const growth = now && this.first ? now.height / this.first.height : 1
        this.set({
            cell: now,
            magnify: growth >= FONT_ZOOM_MIN ? growth : 1,
            settled: true,
            generation: was.generation + (changed ? 1 : 0),
        })
    }
}
