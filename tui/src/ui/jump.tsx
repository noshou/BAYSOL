// SPDX-License-Identifier: GPL-3.0-or-later

// The jump list: one popup, opened with `^/` on every screen, that goes to any place of
// the program. The user types; the list narrows with the shared matcher ([[rankMatches]]).

import { Box, Text } from "ink"
import { type ReactElement, type ReactNode, useMemo, useState } from "react"
import { padWidth, truncate } from "../core/terminal.js"
import { answerOf, unsavedChanges } from "./input.js"
import {
    CursorList,
    keys,
    ListText,
    useKeys,
    useListCursor,
    useTerminalSize,
} from "./interaction.js"
import { rankMatches } from "./match.js"
import { TextField, useTextBuffer } from "./text/text.js"
import { Bright, Panel, useTheme } from "./theme.js"

/**
 * One place the jump list can go to.
 *
 * @property label - the name shown (`project demo`, `settings`).
 * @property path - where the place is, read like a path (`projects/demo/settings`); it
 *     is searched too, and tells two places of one name apart.
 * @property kind - a short word shown muted after the name (`project`, `setting`).
 * @property screens - the screens to open above the first one, from the lowest; the last
 *     is shown. `ctrl+x` then goes to the one below, as usual.
 */
export type JumpEntry = {
    label: string
    path: string
    kind: string
    screens: () => ReactElement[]
}

/** The rows of the popup that are not list entries: border, key row and the input row. */
const chrome = 5

/** The most rows of the list. */
const maxRows = 12

/**
 * The popup: an input over a list of the places that match it.
 *
 * @param props.entries - every place, the ones to show first first (ties keep this order).
 * @param props.onJump - called with the screens of the place that Enter took.
 * @param props.onClose - called when the popup is left (Esc, or the jump key again).
 * @returns the popup box, to be placed over the screen.
 */
export function JumpList(props: {
    entries: readonly JumpEntry[]
    onJump: (screens: ReactElement[]) => void
    onClose: () => void
}): ReactNode {
    return (
        <Bright>
            <JumpPopup {...props} />
        </Bright>
    )
}

/** The popup itself, read under [[Bright]]. */
function JumpPopup({
    entries,
    onJump,
    onClose,
}: {
    entries: readonly JumpEntry[]
    onJump: (screens: ReactElement[]) => void
    onClose: () => void
}): ReactNode {
    const theme = useTheme()
    const { columns, rows } = useTerminalSize()
    const input = useTextBuffer()
    // the entry waiting for the answer to "discard the unsaved changes?"
    const [asking, setAsking] = useState<{ entry: JumpEntry; changes: number }>()
    const query = input.buffer.text
    const found = useMemo(
        () => rankMatches(entries, query, (e) => `${e.label} ${e.path} ${e.kind}`),
        [entries, query]
    )
    const pageSize = Math.max(1, Math.min(maxRows, rows - chrome - 2))
    const cursor = useListCursor(found.length, pageSize)
    const width = Math.min(columns - 4, 100)
    const labelCells = Math.min(
        40,
        Math.max(8, ...found.slice(0, pageSize).map((e) => e.label.length))
    )

    useKeys((press) => {
        if (asking !== undefined) {
            const answer = answerOf(press, false)
            if (answer === "no") setAsking(undefined)
            else if (answer === "yes") onJump(asking.entry.screens())
            return
        }
        if (press.is(keys.escape) || press.is(keys.jumpList)) onClose()
        else if (press.is(keys.enter)) {
            const entry = found[cursor.index]
            if (entry === undefined) return
            const changes = unsavedChanges()
            if (changes === 0) onJump(entry.screens())
            else setAsking({ entry, changes })
        } else if (press.is(keys.up)) cursor.move(-1)
        else if (press.is(keys.down)) cursor.move(1)
        else if (press.is(keys.pageUp)) cursor.move(-pageSize)
        else if (press.is(keys.pageDown)) cursor.move(pageSize)
        else input.edit(press)
    })

    return (
        <Panel flexDirection="column" paddingX={1} width={width}>
            <Box justifyContent="center">
                <Text color={theme.mt}>
                    jump: {keys.enter.label}   close: {keys.escape.label}
                </Text>
            </Box>
            <Box columnGap={1}>
                <Text color={theme.mt}>go to:</Text>
                <TextField
                    buffer={input.buffer}
                    width={width - 12}
                    placeholder="type a name"
                />
            </Box>
            {asking !== undefined ? (
                <Text color={theme.er}>
                    discard {asking.changes} unsaved
                    change{asking.changes === 1 ? "" : "s"}?
                    {keys.enter.label} discard   {keys.escape.label} keep
                </Text>
            ) : found.length === 0 ? (
                <Text color={theme.mt}>nothing matches</Text>
            ) : (
                <CursorList
                    items={found}
                    index={cursor.index}
                    offset={cursor.offset}
                    lines={pageSize}
                    row={(e, on) => (
                        <Box columnGap={1}>
                            <ListText on={on}>
                                {padWidth(truncate(e.label, labelCells), labelCells)}
                            </ListText>
                            <Text color={theme.mt}>
                                {truncate(`${e.kind}  ${e.path}`, width - labelCells - 8)}
                            </Text>
                        </Box>
                    )}
                />
            )}
        </Panel>
    )
}
