// SPDX-License-Identifier: GPL-3.0-or-later

// The cell size of the terminal as a screen sees it: the verdict taken at start-up, kept
// true while the program runs (a zoom of the terminal changes it) and flagged unsettled
// while the terminal is being resized. The watching is `store/sixel/watch.ts`; this file
// is its wiring ([[installCellWatch]], once in `main.tsx` after the terminal was asked)
// and the hook the screens read ([[useCellSize]]).

import { useSyncExternalStore } from "react"
import {
    type CellState,
    CellWatcher,
    getSixelSupport,
} from "../store/sixel/sixel.js"

/** The watcher of the program's terminal, once installed. */
let watcher: CellWatcher | undefined

/** The state with no watcher (tests, no sixel): the verdict, always settled. */
let still: CellState = {
    cell: undefined,
    settled: true,
    generation: 0,
    magnify: 1,
}

/** The state to give while no watcher runs; the same object while the verdict is. */
function stillState(): CellState {
    const cell = getSixelSupport().cell
    if (cell !== still.cell) still = { cell, settled: true, generation: 0, magnify: 1 }
    return still
}

const noop = (): void => {}

/**
 * Starts watching the program's terminal for a changed cell size, when it draws sixel.
 * Call once, after `setSixelSupport` and before Ink renders.
 *
 * @returns the function that stops it.
 */
export function installCellWatch(): () => void {
    const support = getSixelSupport()
    if (!support.supported || watcher !== undefined) return noop
    const made = new CellWatcher(process.stdout, process.stdin, support.cell)
    made.install()
    watcher = made
    return () => {
        made.uninstall()
        if (watcher === made) watcher = undefined
    }
}

/**
 * The cell size now and whether it is final. Renders again when either changes.
 *
 * @returns the cell size in pixels (`undefined`: not known), `settled`: false while the
 *     terminal is being resized, when no picture should be made or drawn, and `magnify`:
 *     the font zoom since start-up.
 */
export function useCellSize(): CellState {
    return useSyncExternalStore(
        (listener) => watcher?.subscribe(listener) ?? noop,
        () => watcher?.snapshot ?? stillState(),
    )
}
