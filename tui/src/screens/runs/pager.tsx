// SPDX-License-Identifier: GPL-3.0-or-later

// The ONE pager of a run's texts: `useRunWatch` (a page whose run another copy deleted),
// `TextPager` and `RunLogScreen` (`view run.LOG`). `open runs` and the logs menu both
// open it, so it lives here, in the folder of the runs, and `menus/` imports it.

import { Box, Text } from "ink"
import { type ReactNode, useEffect, useMemo, useState } from "react"
import { LOGS_FLOW } from "../../core/environment.js"
import { messageOf } from "../../core/file-system.js"
import { wrapLine } from "../../core/terminal.js"
import {
    RUN_GONE,
    readLogText,
    runExists,
} from "../../store/run/run.js"
import { pagerLines } from "../../store/view/view.js"
import { cornerLabels, Frame, footerExtraLines } from "../../ui/frame.js"
import {
    type Design,
    type LegendItem, legendFor, legendOf, moveLegend } from "../../ui/grid.js"
import {
    useNote,
} from "../../ui/input.js"
import {
    type KeyInput,
    keys,
    useBodyColumns,
    useBodyRows,
    useKeys,
    useNav,
    useScreenActive,
} from "../../ui/interaction.js"
import {
    PagerLine, PagerPrompt, pageKey, pageLegend, pagerFullLegend, usePager,
} from "../../ui/pager.js"
import { Panel, useTheme } from "../../ui/theme.js"


/** The lines of keys the frame's footer holds without growing (its logo is lower). */
export const BASE_LEGEND_LINES = 3

// ========================================================================================
// 2. The pager: `useRunWatch`, `TextPager` and `RunLogScreen`
// ========================================================================================

/** The keys of the pager, fullest first (the frame reserves their height). */
const PAGER_FULL: LegendItem[] = [
    ...pagerFullLegend(),
    legendFor("close", keys.escape, keys.back),
]

/** The keys of a brief pager: it scrolls and closes, nothing else. */
const BRIEF_FULL: LegendItem[] = [
    pageLegend.next,
    pageLegend.prev,
    legendFor("move", [keys.up, keys.down]),
    legendFor("close", keys.escape, keys.back),
]

/** Whether a press scrolls a text: an arrow up or down, a page, Home or End. */
const scrolls = (press: KeyInput): boolean =>
    pageKey(press) !== undefined ||
    [keys.up, keys.down, keys.home, keys.end].some((key) => press.is(key))

/** The rows of the pager's panel that are not text: its borders and the status line. */
const PAGER_CHROME_ROWS = 3

/** The columns the pager's panel gives up: its two border columns and the padding. */
const PAGER_CHROME_COLUMNS = 4

/**
 * Watches the folder of a run for a page that shows it: another copy of the program may
 * delete the run while the page is open. Only the page on top looks (every
 * `watch.pollSeconds`, and at once when a page comes back to the top). When the folder is
 * gone the hook reports it; the page shows `this run was deleted` and the hook closes it
 * after `watch.closeSeconds` (or at any key), so nothing crashes and nothing stays on
 * screen.
 *
 * @param runDir - the run folder.
 * @param close - what closes the page (default: pop it off the screen stack).
 * @returns `true` once the folder was found gone.
 */
export function useRunWatch(runDir: string, close?: () => void): boolean {
    const nav = useNav()
    const leave = close ?? nav.pop
    const active = useScreenActive()
    const [gone, setGone] = useState(false)

    useEffect(() => {
        if (!active) return
        const look = (): void => {
            if (!runExists(runDir)) setGone(true)
        }
        look()
        const timer = setInterval(look, LOGS_FLOW.watch.pollSeconds * 1000)
        return () => clearInterval(timer)
    }, [active, runDir])

    useEffect(() => {
        if (!gone || !active) return
        const timer = setTimeout(leave, LOGS_FLOW.watch.closeSeconds * 1000)
        return () => clearTimeout(timer)
    }, [gone, active, leave])

    // any key closes it sooner; the keys of the page itself are off while it is gone
    useKeys(() => leave(), gone)
    return gone
}

/**
 * The read-only pager of the program, ONE for every text of a run: its `run.LOG` (see
 * [[RunLogScreen]]) and every view of the logs menu. The keys are those of [[usePager]]
 * (shift+↓ and PgDn a page down, shift+↑ and PgUp a page up, the arrows a line or
 * sideways, Home and End, find, go to a line, mark and copy); Esc closes (or drops the
 * mark first). The text is read once; a refusal (no file, too large, deleted) is the note,
 * and a run deleted while the page is open closes it with `this run was deleted`.
 *
 * @param props.title - the title of the screen (`logs`).
 * @param props.subtitle - what is shown (`run.LOG`, `settings.json`), none when left out.
 * @param props.corner - the corner text (`cornerLabel`).
 * @param props.runDir - the run folder, watched for its deletion.
 * @param props.design - `"blocky"` on the logs pages, `"smooth"` when left out.
 * @param props.load - reads the text (it may throw: the message is the note).
 * @param props.brief - only scroll and close: no find, go to, mark or copy.
 * @param props.counter - the frame's counter (`statistics [2 / 2]`), none when left out.
 * @param props.onClose - what Esc does instead of popping the page (the page of a
 *     screen that has several).
 * @param props.onLeft - what the left arrow does instead of a sideways step (lines are
 *     wrapped, so there is nothing to scroll sideways); with it the legend names `back`.
 * @returns the screen.
 */
export function TextPager(props: {
    title: string
    subtitle?: string
    corner: string | readonly string[]
    runDir: string
    load: () => string
    design?: Design
    counter?: string
    brief?: boolean
    onClose?: () => void
    onLeft?: { label: string; run: () => void }
}): ReactNode {
    const { title, subtitle, corner, runDir, load, design = "smooth" } = props
    const { counter, onClose, onLeft, brief = false } = props
    const full = brief ? BRIEF_FULL : PAGER_FULL
    const nav = useNav()
    const close = onClose ?? nav.pop
    const theme = useTheme()
    const columns = useBodyColumns()
    const gone = useRunWatch(runDir, close)
    const { note, say, clear } = useNote()
    const [askKeys, setAskKeys] = useState<LegendItem[]>([])
    const panel = design === "blocky" ? "double" : "round"
    const width = Math.max(1, columns - PAGER_CHROME_COLUMNS)
    // a line wider than the page continues on the next row, so no text runs off the edge
    // biome-ignore lint/correctness/useExhaustiveDependencies: `load` is read once per page
    const loaded = useMemo((): { lines: string[] } | { error: string } => {
        try {
            const raw = pagerLines(load(), LOGS_FLOW.pager.tabWidth)
            return { lines: raw.flatMap((line) => wrapLine(line, width)) }
        } catch (error) {
            const why = messageOf(error, "cannot read the file")
            return { error: why }
        }
    }, [runDir, width])
    const lines = "lines" in loaded ? loaded.lines : []
    const pageRows = Math.max(
        1,
        useBodyRows(footerExtraLines(full, columns, BASE_LEGEND_LINES, design)) -
            PAGER_CHROME_ROWS,
    )
    const pager = usePager({
        lines,
        rows: pageRows,
        width,
        overlap: LOGS_FLOW.pager.overlap,
        sideStep: LOGS_FLOW.pager.sideStep,
        say,
    })

    useKeys((press) => {
        if (gone) return
        clear()
        if (onLeft && press.is(keys.left)) {
            onLeft.run()
            return
        }
        if ((!brief || scrolls(press)) && pager.handle(press)) return
        if (press.is(keys.escape) || press.is(keys.back)) close()
    }, pager.asking === undefined)

    const error = gone ? RUN_GONE : "error" in loaded ? loaded.error : undefined
    const shown = error !== undefined ? { text: error, error: true } : note
    const scrollLegend = legendOf([
        pager.can.pageDown && pageLegend.next,
        pager.can.pageUp && pageLegend.prev,
        moveLegend({ up: pager.can.up, down: pager.can.down }),
    ])
    return (
        <Frame
            design={design}
            title={title}
            subtitle={subtitle}
            corner={corner}
            counter={counter}
            legend={
                pager.asking
                    ? askKeys
                    : [
                        ...(brief ? scrollLegend : pager.legend),
                        ...(onLeft ? [legendFor(onLeft.label, keys.left)] : []),
                        legendFor("close", keys.escape, keys.back),
                    ]
            }
            legendFull={onLeft ? [...full, legendFor("runs", keys.left)] : full}
            note={shown?.text}
            noteIsError={shown?.error}
        >
            <Panel style={panel} paddingX={1} flexDirection="column" flexGrow={1}>
                {pager.shown.map((line) => (
                    <PagerLine key={line.index} text={line.text} look={line.look} />
                ))}
                <Box flexGrow={1} />
                {pager.asking ? (
                    <PagerPrompt pager={pager} onLegend={setAskKeys} />
                ) : (
                    <Text color={theme.mt} wrap="truncate-end">
                        {pager.status}
                    </Text>
                )}
            </Panel>
        </Frame>
    )
}

/**
 * The `run.LOG` of a run: the ONE screen both `open runs` (`^l`) and `logs > view run.LOG`
 * open, the logs menu's pager page.
 *
 * @param props.projectId - the project, for the corner.
 * @param props.runId - the run, for the corner.
 * @param props.runDir - the run folder.
 * @returns the screen.
 */
export function RunLogScreen(props: {
    projectId: string
    runId: string
    runDir: string
}): ReactNode {
    const { projectId, runId, runDir } = props
    return (
        <TextPager
            design="blocky"
            title="logs"
            subtitle="run.LOG"
            corner={cornerLabels(projectId, runId)}
            runDir={runDir}
            load={() => readLogText(runDir)}
        />
    )
}
