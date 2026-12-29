// SPDX-License-Identifier: GPL-3.0-or-later

// Where the cursor starts on a screen that navigate opened. Navigate states
// what the user chose (`setFocus`); the screen that lists it reads that once, when it
// opens (`useFocus`), and puts its cursor there. A screen that was not opened by the
// navigate reads nothing, so its cursor starts at the first row as usual.

import { useState } from "react"

/**
 * One thing to select on a screen.
 *
 * @property kind - which list it is in (`setting`, `run`, `data option`); a screen reads
 *     only its own kind.
 * @property name - which row of that list: the id of the row, never its position.
 */
export type Focus = { kind: string; name: string }

/** The cursor positions that wait for the screens that open next. */
let waiting: readonly Focus[] = []

/**
 * Names the rows that the screens, opened next, select. It replaces any earlier ones.
 *
 * @param focus - one row for each list of the place; none to clear.
 */
export function setFocus(focus: readonly Focus[] = []): void {
    waiting = focus
}

/**
 * Reads the row that navigate chose in this list. It is read once, when the screen
 * opens, and it is not read again.
 *
 * @param kind - the list of the screen.
 * @returns the id of the row to select, or `undefined` when the screen was not opened by
 *     navigate (or it chose another list).
 */
export function useFocus(kind: string): string | undefined {
    const [name] = useState(() => {
        const found = waiting.find((f) => f.kind === kind)
        if (found !== undefined) waiting = waiting.filter((f) => f !== found)
        return found?.name
    })
    return name
}
