// SPDX-License-Identifier: GPL-3.0-or-later

// The read-only viewer screen of a workbook, a table file or plots, and its tab bar.

import { join } from "node:path"
import { Box, Text } from "ink"
import { Fragment, type ReactNode, useEffect, useMemo, useState } from "react"
import { isFile } from "../../core/file-system.js"
import {
    clampIndex,
    displayWidth,
    padWidth,
    truncate,
    writeTerminal,
} from "../../core/terminal.js"
import { materializeRunFileAsync, type PlotFile } from "../../store/run/run.js"
import { getSixelSupport } from "../../store/sixel/sixel.js"
import {
    type CellAt,
    type CopyWhat,
    cacheServes,
    canGraphics,
    cellDescription,
    cellRef,
    chosenView,
    clipboardSequence,
    columnLabel,
    copyText,
    findCells,
    firstShown,
    fitCount,
    fitDescription,
    fitWidths,
    graphicsRefusal,
    listRendered,
    looksNumeric,
    matchFrom,
    matchIndex,
    matchStep,
    maxPanCells,
    PLOT_NOT_RENDERED,
    parseJump,
    pickPlotFile,
    pixelBox,
    plotStem,
    renderedFile,
    type Sheet,
    shownCells,
    VIEWER_LIMITS,
    zoomLevels,
} from "../../store/view/view.js"
import { useCellSize } from "../../ui/cell-size.js"
import { Frame } from "../../ui/frame.js"
import { type Design, type LegendItem, legendFor, legendOf } from "../../ui/grid.js"
import { Prompt, useNote } from "../../ui/input.js"
import {
    type KeyInput,
    keys,
    scrollWindow,
    useBodyColumns,
    useKeys,
    useNav,
    useTerminalSize,
} from "../../ui/interaction.js"
import { PagerLine, PagerPrompt, pageKey, usePager } from "../../ui/pager.js"
import { hideSixelNow, SixelArea } from "../../ui/sixel-view.js"
import { Bar, linesOf, Panel, Rule, useTheme } from "../../ui/theme.js"
import { type GraphicTarget, useCacheEntry, useGraphicFrame } from "./graphics.js"
import { legendExtraRows, viewerFullLegend, viewerLegend } from "./legend.js"
import {
    COLUMN_EXTRA,
    type Figures,
    FRAME_ROWS,
    HEADER_ROWS,
    LETTER_ROWS,
    type Opened,
    openedFrom,
    PLOT_STEP,
    type PlotPos,
    type Pos,
    readPlots,
    TAB_EXTRA,
    TABS_AND_STATUS_ROWS,
    viewerMessage,
} from "./reading.js"

/**
 * The tab bar: one tab per name, the active one inverted, a `‹` or `›` where tabs are
 * out of reach. Only draws.
 *
 * @param props.names - the tabs.
 * @param props.active - the active tab.
 * @param props.first - the first tab shown.
 * @param props.count - how many are shown.
 * @returns the line.
 */
function TabBar(props: {
    names: string[]
    active: number
    first: number
    count: number
}): ReactNode {
    const { names, active, first, count } = props
    const theme = useTheme()
    const max = VIEWER_LIMITS.maxTabName
    const shown = names.slice(first, first + count)
    return (
        <Box columnGap={1}>
            <Text color={theme.mt}>{first > 0 ? "‹" : " "}</Text>
            {shown.map((name, i) => {
                const on = first + i === active
                return (
                    <Text
                        // biome-ignore lint/suspicious/noArrayIndexKey: a tab is its place
                        key={first + i}
                        bold={on}
                        color={on ? theme.bg : theme.mt}
                        backgroundColor={on ? theme.fg : undefined}
                    >
                        {` ${truncate(name, max)} `}
                    </Text>
                )
            })}
            <Text color={theme.mt}>{first + count < names.length ? "›" : " "}</Text>
        </Box>
    )
}

/**
 * The read-only file viewer: a tabbed frame with two modes over the same tabs. The
 * workbook mode has one tab per sheet (a delimited file is one tab) and a scrollable grid
 * (cursor cell, widths fitted to the text, a header row kept in view). The plots mode
 * (`shift+p`) has one tab per terminal plot of a plots file, painted in the theme's
 * colours and read with the pager's keys ([[usePager]]) when bigger than the panel.
 * Nothing is ever written.
 *
 * @param props.workbookPath - the workbook or delimited file.
 * @param props.plotsPath - the plots text file; without it (or with no plot in it) the
 *     plots key is not offered and does nothing.
 * @param props.plotFiles - the same plots written at several sizes (width, rows of the
 *     tallest plot): the largest that fits the panel is shown and picked again when the
 *     window changes, the plot tab kept; `plotsPath` is the fallback (and for a caller
 *     with no sizes the only file).
 * @param props.runDir - the run folder the plots files are in: a plots file that is not on
 *     disk is read from its archive (`<run>.7z`).
 * @param props.figures - where the rendered figures of these plots are (the run's plot
 *     folder) and the figures' names: with it, and on a terminal that draws sixel, the
 *     plots mode can show the figures as graphics (`shift+t`); without it Unicode only.
 * @param props.title - the title of the screen, `view` when left out.
 * @param props.design - `"blocky"` (the logs pages) or `"smooth"` (`open runs`, default).
 * @param props.corner - the text at the top right of the title row; none when left out.
 * @returns the screen.
 */
export function SheetViewerScreen(props: {
    workbookPath: string
    plotsPath?: string
    plotFiles?: PlotFile[]
    runDir?: string
    figures?: Figures
    title?: string
    subtitle?: string
    corner?: string | readonly string[]
    design?: Design
}): ReactNode {
    const { workbookPath, plotsPath, plotFiles = [], title = "view", corner } = props
    const { runDir } = props
    const { subtitle: subtitleProp } = props
    const { design = "smooth" } = props
    const border = linesOf(design)
    const panel = design === "blocky" ? "double" : "round"
    const nav = useNav()
    const theme = useTheme()
    const columnsAvailable = useBodyColumns()
    const limits = VIEWER_LIMITS

    // ---- what is read (once)
    // a plain file is parsed at once; a workbook that is only in the run's archive is made
    // into a copy on disk and parsed afterwards, while the screen shows `loading…`
    const archived = useMemo(
        () => runDir !== undefined && !isFile(workbookPath),
        [workbookPath, runDir],
    )
    const plainOpened = useMemo(
        (): Opened | undefined =>
            archived ? undefined : openedFrom(() => workbookPath, workbookPath),
        [archived, workbookPath],
    )
    const [archivedOpened, setArchivedOpened] = useState<
        { key: string; opened: Opened } | undefined
    >()
    const loadKey = `${runDir}\0${workbookPath}`
    useEffect(() => {
        if (!archived || runDir === undefined) return
        // a load that is over after the screen is gone (or the file changed) is dropped
        let live = true
        materializeRunFileAsync(runDir, workbookPath).then(
            (file) =>
                // parsed after the screen has drawn once more, not in the same turn
                setImmediate(() => {
                    if (live)
                        setArchivedOpened({
                            key: loadKey,
                            opened: openedFrom(() => file, workbookPath),
                        })
                }),
            (error: unknown) => {
                if (live)
                    setArchivedOpened({
                        key: loadKey,
                        opened: { error: viewerMessage(error) },
                    })
            },
        )
        return () => {
            live = false
        }
    }, [archived, runDir, workbookPath, loadKey])
    // `undefined` while the copy is made and the workbook parsed
    const opened: Opened | undefined = archived
        ? archivedOpened?.key === loadKey
            ? archivedOpened.opened
            : undefined
        : plainOpened
    // the plots come at several sizes: the largest file that fits the panel is read, and
    // another one when the window changes (the tabs are the same in every size)
    const { rows: terminalRows } = useTerminalSize()
    const innerWidth = columnsAvailable - 4
    // a plot is drawn right up to the panel's border (no padding), so a plot as wide as
    // the 80-column window less its margins and borders fits
    const plotRoom = columnsAvailable - 2
    const pickRows = Math.max(
        1,
        terminalRows -
            FRAME_ROWS -
            legendExtraRows(
                viewerFullLegend({ hasPlots: true }, columnsAvailable, design),
                columnsAvailable,
                design,
            ) -
            TABS_AND_STATUS_ROWS,
    )
    // the zoom keys pick another size of the plots than the automatic one; the files go
    // from the smallest to the largest by area
    const [zoom, setZoom] = useState<number | undefined>()
    const bySize = plotFiles
        .map((_, i) => i)
        .sort(
            (a, b) =>
                (plotFiles[a]?.width ?? 0) * (plotFiles[a]?.rows ?? 0) -
                (plotFiles[b]?.width ?? 0) * (plotFiles[b]?.rows ?? 0),
        )
    const autoAt = pickPlotFile(plotFiles, plotRoom, pickRows)
    const pickedAt = zoom !== undefined && zoom < plotFiles.length ? zoom : autoAt
    const sizeAt = pickedAt === undefined ? -1 : bySize.indexOf(pickedAt)
    /** Steps to the next larger (1) or smaller (-1) plot size; `false` at the end. */
    const zoomTo = (dir: 1 | -1): boolean => {
        const next = bySize[sizeAt + dir]
        if (sizeAt < 0 || next === undefined) return false
        setZoom(next)
        return true
    }
    const picked = pickedAt === undefined ? undefined : plotFiles[pickedAt]
    const pickedPath = picked?.path
    const plots = useMemo(() => {
        // no sizes (or an unreadable one): the plain plots file
        const sized = readPlots(pickedPath, runDir)
        return sized.length > 0 ? sized : readPlots(plotsPath, runDir)
    }, [pickedPath, plotsPath, runDir])

    // ---- state
    const [mode, setMode] = useState<"sheets" | "plots">("sheets")
    const [tab, setTab] = useState(0)
    const [plotTab, setPlotTab] = useState(0)
    const [tabFirst, setTabFirst] = useState(0)
    const [positions, setPositions] = useState<Record<number, Pos>>({})
    const { note, say, clear } = useNote()
    // find, jump, mark, copy and formulas (sheets mode)
    const [asking, setAsking] = useState<"find" | "jump" | undefined>()
    const [askKeys, setAskKeys] = useState<LegendItem[]>([])
    const [search, setSearch] = useState("")
    const [mark, setMark] = useState<{ tab: number; at: CellAt } | undefined>()
    const [copying, setCopying] = useState(false)
    const [showFormulas, setShowFormulas] = useState(false)

    const book = opened !== undefined && "book" in opened ? opened.book : undefined
    const names = mode === "plots" ? plots.map((p) => p.title) : (book?.names ?? [])
    const active = mode === "plots" ? plotTab : tab

    // the sheet is parsed when its tab is first shown; a failure is a note, not a crash
    const loaded = useMemo((): { sheet: Sheet } | { error: string } | undefined => {
        if (book === undefined) return undefined
        try {
            return { sheet: book.sheet(tab) }
        } catch {
            return { error: "cannot read that sheet" }
        }
    }, [book, tab])
    const sheet = loaded !== undefined && "sheet" in loaded ? loaded.sheet : undefined

    const cursor: Pos = positions[tab] ?? { row: 0, column: 0, top: 0, left: 0 }

    // what the cells show (a formula's text with `shift+u`) and what the search finds in it
    const hasFormulas = sheet?.formulas !== undefined
    const formulasOn = showFormulas && hasFormulas
    const texts = useMemo(
        () => (sheet ? shownCells(sheet, formulasOn) : []),
        [sheet, formulasOn],
    )
    const found = useMemo(() => findCells(texts, search), [texts, search])
    const foundKeys = useMemo(
        () => new Set(found.map((m) => `${m.row}:${m.column}`)),
        [found],
    )
    const foundAt = matchIndex(found, cursor.row, cursor.column)
    const range =
        mark !== undefined && mark.tab === tab
            ? {
                r0: Math.min(mark.at.row, cursor.row),
                r1: Math.max(mark.at.row, cursor.row),
                c0: Math.min(mark.at.column, cursor.column),
                c1: Math.max(mark.at.column, cursor.column),
            }
            : undefined

    // ---- the legend: the keys that work now, in as many bands as the width needs; the
    // footer reserves the height of the fullest one (`legendFull`), so it never moves
    const fullLegend = viewerFullLegend(
        { hasPlots: plots.length > 0 },
        columnsAvailable,
        design,
    )
    const footerExtra = legendExtraRows(fullLegend, columnsAvailable, design)

    // ---- layout
    const framed = sheet?.header ? HEADER_ROWS : 0
    const pageRows = Math.max(
        1,
        terminalRows -
            FRAME_ROWS -
            footerExtra -
            TABS_AND_STATUS_ROWS -
            (mode === "plots" ? 0 : LETTER_ROWS + framed),
    )
    const rowWidth = String(sheet?.rows ?? 1).length
    const gutter = rowWidth + 2
    const formulaWidths = useMemo(
        () =>
            sheet && formulasOn
                ? fitWidths(texts, sheet.columns, VIEWER_LIMITS)
                : undefined,
        [sheet, formulasOn, texts],
    )
    const widths = formulaWidths ?? sheet?.widths ?? []
    const sizes = widths.map((w) => w + COLUMN_EXTRA)
    const room = innerWidth - gutter
    const firstBody = sheet?.header ? 1 : 0
    const bodyCount = Math.max(0, (sheet?.rows ?? 0) - firstBody)

    // the window that shows the cursor (also after a resize); stored offsets keep it still
    const rowTop = (r: number) => Math.max(r, firstBody) - firstBody
    const top = scrollWindow(rowTop(cursor.row), cursor.top, pageRows, bodyCount)
    const left = sheet ? firstShown(sizes, cursor.left, cursor.column, room) : 0
    const shownColumns = sheet ? fitCount(sizes, left, room) : 0

    const tabSizes = names.map(
        (n) => displayWidth(truncate(n, limits.maxTabName)) + TAB_EXTRA,
    )
    const tabRoom = innerWidth
    const first = firstShown(tabSizes, tabFirst, active, tabRoom)
    const tabCount = fitCount(tabSizes, first, tabRoom - 2)

    // ---- the plots mode
    const plot = plots[plotTab]
    const plotLines = useMemo(() => (plot ? plot.body.split("\n") : []), [plot])
    // a Unicode plot is a text of several pages: the one pager of the program, its place
    // kept per plot tab
    const pager = usePager({
        id: plotTab,
        lines: plotLines,
        rows: pageRows,
        width: plotRoom,
        overlap: 0,
        sideStep: PLOT_STEP,
        screenEnds: true,
        say,
    })

    // ---- the graphics view: the rendered figure of this plot as a sixel picture. It is
    // possible with a sixel terminal and a rendered figure (or a cache of it); it opens by
    // default whenever it is possible, and falls back to Unicode otherwise. Zoom and pan
    // act on the picture the way they act on the Unicode plot while it is shown.
    const support = getSixelSupport()
    const { figures } = props
    const rendered = useMemo(
        () => (figures === undefined ? [] : listRendered(figures.dir)),
        [figures],
    )
    const stemHere =
        figures === undefined || plot === undefined
            ? undefined
            : plotStem(
                plot.title,
                figures.pairs.map((p) => p.stem),
                plots.length,
            )
    const destHere = figures?.pairs.find((p) => p.stem === stemHere)?.dest
    const fileHere =
        destHere === undefined
            ? undefined
            : renderedFile(rendered, destHere, figures?.own)
    /** The graphics target of a plot tab (`undefined`: no figure for it). */
    const targetOfTab = (index: number): GraphicTarget | undefined => {
        const tabPlot = plots[index]
        if (figures === undefined || tabPlot === undefined || runDir === undefined)
            return undefined
        const stem = plotStem(
            tabPlot.title,
            figures.pairs.map((p) => p.stem),
            plots.length,
        )
        const dest = figures.pairs.find((p) => p.stem === stem)?.dest
        const file =
            dest === undefined ? undefined : renderedFile(rendered, dest, figures.own)
        if (stem === undefined) return undefined
        return {
            runDir,
            stem,
            source: file === undefined ? undefined : join(figures.dir, file),
            writable: figures.writable,
        }
    }
    const target = useMemo(
        (): GraphicTarget | undefined => {
            if (figures === undefined || stemHere === undefined || runDir === undefined)
                return undefined
            return {
                runDir,
                stem: stemHere,
                source: fileHere === undefined ? undefined : join(figures.dir, fileHere),
                writable: figures.writable,
            }
        },
        [figures, stemHere, fileHere, runDir],
    )
    // the plots a page turn is likely to show next: made in the background
    const ahead = [plotTab + 1, plotTab - 1, plotTab + 2]
        .map(targetOfTab)
        .filter((t): t is GraphicTarget => t?.source !== undefined)
    const { cell, settled, magnify } = useCellSize()
    const sixelOn = support.supported && settled && cell !== undefined && mode === "plots"
    const [entry, setEntry] = useCacheEntry(target, support.supported && mode === "plots")
    const cellPx = cell ?? { width: 1, height: 1 }
    // the box now wanted (the same one `provision` gets): a cache of another box or cell
    // size is no cache for this view
    const wantedBox = pixelBox(plotRoom, pageRows, cellPx)
    const cached = cacheServes(entry, cell === undefined ? undefined : wantedBox)
    const graphicFacts = {
        supported: sixelOn,
        hasSource: fileHere !== undefined,
        cached,
    }
    const [pick, setPick] = useState<"graphics" | "unicode" | undefined>()
    const graphicsPossible = target !== undefined && canGraphics(graphicFacts)
    const view = target === undefined ? "unicode" : chosenView(graphicFacts, pick)
    const wantGraphics = sixelOn && view === "graphics"
    // a font zoom enlarges the figure; only a figure file can be rendered enlarged
    const levels = zoomLevels(wantedBox, target?.source === undefined ? 1 : magnify)
    const [graphicZooms, setGraphicZooms] = useState<Record<number, number>>({})
    const [graphicPans, setGraphicPans] = useState<Record<number, PlotPos>>({})
    const zoomAt = Math.min(graphicZooms[plotTab] ?? 0, levels.length - 1)
    const graphicPan = graphicPans[plotTab] ?? { top: 0, left: 0 }
    const gfx = useGraphicFrame({
        target,
        ahead,
        levels,
        enabled: wantGraphics,
        cell: cellPx,
        columns: plotRoom,
        rows: pageRows,
        zoom: levels[zoomAt] ?? 1,
        pan: graphicPan,
        entry,
        stored: setEntry,
    })
    const showing = wantGraphics && gfx.frame !== undefined
    // a picture is on its way (the first one, another plot, a resize): the area stays
    // blank. The Unicode plot shows only when picked, or when no picture can be made
    const held =
        !showing &&
        gfx.error === undefined &&
        mode === "plots" &&
        support.supported &&
        cell !== undefined &&
        pick !== "unicode" &&
        (fileHere !== undefined || entry !== undefined)
    const pictured = showing || held
    const graphicMaxLeft =
        gfx.full === undefined ? 0 : maxPanCells(gfx.full.width, plotRoom, cellPx.width)
    const graphicMaxTop =
        gfx.full === undefined ? 0 : maxPanCells(gfx.full.height, pageRows, cellPx.height)
    const graphicLeft = Math.min(graphicPan.left, graphicMaxLeft)
    const graphicTop = Math.min(graphicPan.top, graphicMaxTop)
    const panGraphic = (dTop: number, dLeft: number, absolute = false) =>
        setGraphicPans((s) => ({
            ...s,
            [plotTab]: {
                top: Math.min(
                    graphicMaxTop,
                    Math.max(0, (absolute ? 0 : graphicTop) + dTop),
                ),
                left: Math.min(
                    graphicMaxLeft,
                    Math.max(0, (absolute ? 0 : graphicLeft) + dLeft),
                ),
            },
        }))
    /** A step to a larger (1) or smaller (-1) zoom of the picture; `false` at the end. */
    const zoomGraphic = (dir: 1 | -1): boolean => {
        const next = zoomAt + dir
        if (next < 0 || next >= levels.length) return false
        setGraphicZooms((s) => ({ ...s, [plotTab]: next }))
        setGraphicPans((s) => ({ ...s, [plotTab]: { top: 0, left: 0 } }))
        return true
    }

    // ---- the legend: only the keys that work now (an arrow stops at an edge, the previous
    // tab is missing on the first, the next one on the last); the footer keeps the height
    // of the fullest legend (`legendFull`), so it never moves
    // the moves and pages of the plots mode: the picture's pan, or the pager's
    const plotMove =
        mode !== "plots"
            ? undefined
            : pictured
                ? {
                    up: graphicTop > 0,
                    down: graphicTop < graphicMaxTop,
                    left: graphicLeft > 0,
                    right: graphicLeft < graphicMaxLeft,
                }
                : pager.can
    const plotPages =
        mode !== "plots"
            ? undefined
            : pictured
                ? { up: graphicTop > 0, down: graphicTop < graphicMaxTop }
                : { up: false, down: false }
    const legend = viewerLegend({
        plots: mode === "plots",
        sheets: names.length,
        active,
        hasPlots: plots.length > 0,
        move: plotMove ?? {
            up: sheet !== undefined && cursor.row > 0,
            down: sheet !== undefined && cursor.row < sheet.rows - 1,
            left: sheet !== undefined && cursor.column > 0,
            right: sheet !== undefined && cursor.column < sheet.columns - 1,
        },
        pages: plotPages ?? {
            up: sheet !== undefined && cursor.row > 0,
            down: sheet !== undefined && cursor.row < sheet.rows - 1,
        },
        zoom: pictured
            ? { in: zoomAt < levels.length - 1, out: zoomAt > 0 }
            : { in: sizeAt >= 0 && sizeAt < bySize.length - 1, out: sizeAt > 0 },
        cells:
            mode === "plots"
                ? !pictured && plotLines.length > 0
                : sheet !== undefined && sheet.rows > 0,
        marked: mode === "plots" ? pager.can.marked : range !== undefined,
        hasFormulas,
        matches: mode === "plots" ? pager.can.matches : found.length > 0,
        graphics: pictured ? true : graphicsPossible ? view === "graphics" : undefined,
    })
    const copyLegend = legendOf([
        legendFor("cell", keys.copyCell),
        legendFor("row", keys.copyRow),
        legendFor("column", keys.copyColumn),
        legendFor("cancel", keys.escape),
    ])

    // ---- moves in the sheet
    /** Puts the cursor on a cell, keeping it in view, and forgets nothing else. */
    const place = (row: number, column: number) => {
        if (sheet === undefined) return
        const r = clampIndex(row, sheet.rows)
        const c = clampIndex(column, sheet.columns)
        setPositions((s) => ({
            ...s,
            [tab]: {
                row: r,
                column: c,
                top: scrollWindow(rowTop(r), top, pageRows, bodyCount),
                left: firstShown(sizes, left, c, room),
            },
        }))
    }

    const switchTab = (to: number) => {
        const next = clampIndex(to, names.length)
        if (mode === "plots") setPlotTab(next)
        else setTab(next)
        setMark(undefined)
        setTabFirst(0)
    }

    /** Copies what was asked through the terminal and says what went. */
    const copy = (what: CopyWhat) => {
        const out = copyText(texts, what)
        if ("error" in out) return say(out.error, true)
        if (!writeTerminal(clipboardSequence(out.text))) return say("no terminal", true)
        setMark(undefined)
        say(out.note)
    }

    /** Puts the cursor on a match (the search found some) and says where it is. */
    const goToMatch = (at: number | undefined, list: readonly CellAt[] = found) => {
        const m = at === undefined ? undefined : list[at]
        if (m === undefined) return say("no match")
        place(m.row, m.column)
    }

    /** `/` took a text: an empty one ends the search. */
    const submitFind = (text: string) => {
        setAsking(undefined)
        setSearch(text)
        if (text === "") return
        const list = findCells(texts, text)
        goToMatch(matchFrom(list, cursor.row, cursor.column), list)
    }

    /** Go to (`shift+j`) took a cell, a row or a column. */
    const submitJump = (text: string) => {
        setAsking(undefined)
        if (sheet === undefined) return
        const to = parseJump(text, cursor, sheet.rows, sheet.columns)
        if ("error" in to) return say(to.error, true)
        place(to.row, to.column)
    }

    // ---- keys
    useKeys((press: KeyInput) => {
        clear()
        if (copying) {
            setCopying(false)
            if (sheet === undefined) return
            const here = { row: cursor.row, column: cursor.column }
            if (press.is(keys.copyCell)) copy({ kind: "range", from: here, to: here })
            else if (press.is(keys.copyRow)) copy({ kind: "row", row: cursor.row })
            else if (press.is(keys.copyColumn))
                copy({ kind: "column", column: cursor.column })
            return
        }
        if (press.is(keys.back)) {
            // blanked BEFORE the screen below is drawn: the unmount cleanup would erase
            // after Ink wrote it and leave the area blank
            hideSixelNow()
            return nav.depth > 1 ? nav.pop() : nav.quit()
        }
        // no plots written: the key does nothing
        if (press.is(keys.plots)) {
            if (plots.length === 0) return
            // the picture is blanked BEFORE the sheet is drawn: the unmount cleanup erases
            // after Ink wrote it and would leave the sheet blank
            hideSixelNow()
            setMode((m) => (m === "plots" ? "sheets" : "plots"))
            return setTabFirst(0)
        }
        // shift+tab is tested first: a plain `keys.tab` matches either press
        if (press.is(keys.shiftTab)) return active > 0 && switchTab(active - 1)
        if (press.is(keys.tab)) return active < names.length - 1 && switchTab(active + 1)
        if (press.is(keys.plotType)) {
            // a key the legend does not show does nothing (it is shown with the plots
            // open); once shown, a switch says which view it chose and a refusal why
            if (plots.length === 0 || mode !== "plots") return
            const refusal = graphicsRefusal({
                supported: sixelOn,
                reason: support.reason,
                hasFigures: figures !== undefined && runDir !== undefined,
                hasStem: stemHere !== undefined,
                hasSource: fileHere !== undefined,
                cached,
            })
            if (refusal !== undefined || !graphicsPossible)
                return say(refusal?.text ?? PLOT_NOT_RENDERED, true)
            if (view === "graphics") hideSixelNow()
            say(view === "graphics" ? "unicode plot" : "graphics view")
            return setPick(view === "graphics" ? "unicode" : "graphics")
        }
        // the page keys are read before the arrows: a plain arrow also matches shift+arrow
        const turn = pageKey(press)
        if (mode === "plots" && pictured) {
            // the same keys as the Unicode plot, acting on the picture
            if (turn !== undefined) panGraphic(turn === "down" ? graphicMaxTop : 0, 0, true)
            else if (press.is(keys.zoomIn)) zoomGraphic(1)
            else if (press.is(keys.zoomOut)) zoomGraphic(-1)
            else if (press.is(keys.up)) panGraphic(-1, 0)
            else if (press.is(keys.down)) panGraphic(1, 0)
            else if (press.is(keys.left)) panGraphic(0, -PLOT_STEP)
            else if (press.is(keys.right)) panGraphic(0, PLOT_STEP)
            else if (press.is(keys.home)) panGraphic(0, 0, true)
            else if (press.is(keys.end)) panGraphic(graphicMaxTop, 0, true)
            return
        }
        if (mode === "plots") {
            if (press.is(keys.zoomIn)) zoomTo(+1)
            else if (press.is(keys.zoomOut)) zoomTo(-1)
            else pager.handle(press)
            return
        }
        if (sheet === undefined) return
        const { row, column } = cursor
        if (turn !== undefined)
            return place(row + (turn === "down" ? pageRows : -pageRows), column)
        if (press.is(keys.escape) && range !== undefined) return setMark(undefined)
        if (sheet.rows > 0) {
            if (press.is(keys.find)) return setAsking("find")
            if (press.is(keys.jump)) return setAsking("jump")
            if (press.is(keys.mark))
                return setMark(range ? undefined : { tab, at: { row, column } })
            if (press.is(keys.copy)) {
                if (range === undefined) return setCopying(true)
                return copy({
                    kind: "range",
                    from: { row: range.r0, column: range.c0 },
                    to: { row: range.r1, column: range.c1 },
                })
            }
            if (press.is(keys.formulas)) {
                if (!hasFormulas) return // not in the legend: ignored
                return setShowFormulas((v) => !v)
            }
            if (press.is(keys.prevMatch) || press.is(keys.nextMatch)) {
                if (search === "") return // not in the legend before a search: ignored
                const dir = press.is(keys.prevMatch) ? -1 : 1
                return goToMatch(matchStep(found, row, column, dir))
            }
        }
        if (press.is(keys.up)) place(row - 1, column)
        else if (press.is(keys.down)) place(row + 1, column)
        else if (press.is(keys.left)) place(row, column - 1)
        else if (press.is(keys.right)) place(row, column + 1)
        else if (press.is(keys.home)) place(row, 0)
        else if (press.is(keys.end)) place(row, sheet.columns - 1)
    }, asking === undefined && pager.asking === undefined)

    // ---- drawing
    const subtitle = [subtitleProp, mode === "plots" ? "plots" : undefined]
        .filter(Boolean)
        .join(" · ")

    /** One cell: the text cut to its column, in the colour its state gives. */
    const cellView = (r: number, c: number, bold: boolean): ReactNode => {
        const w = widths[c] as number
        const raw = texts[r]?.[c] ?? ""
        const cut = truncate(raw, w)
        const pad = " ".repeat(Math.max(0, w - displayWidth(cut)))
        const text = looksNumeric(raw) ? pad + cut : padWidth(cut, w)
        const here = r === cursor.row && c === cursor.column
        const marked =
            range !== undefined &&
            r >= range.r0 &&
            r <= range.r1 &&
            c >= range.c0 &&
            c <= range.c1
        return (
            <Text
                bold={bold || here}
                underline={foundKeys.has(`${r}:${c}`)}
                color={here || marked ? theme.bg : theme.fg}
                backgroundColor={here ? theme.fg : marked ? theme.mt : undefined}
            >
                {` ${text} `}
            </Text>
        )
    }

    // the columns in view
    const shownIndices = Array.from({ length: shownColumns }, (_, k) => left + k)

    /** A line of the grid: the row number, then the columns that are in view. */
    const rowLine = (r: number, bold: boolean): ReactNode => (
        <Text>
            <Text color={r === cursor.row ? theme.fg : theme.mt} bold={r === cursor.row}>
                {` ${String(r + 1).padStart(rowWidth)} `}
            </Text>
            {shownIndices.map((c) => (
                <Fragment key={c}>
                    <Bar style={border} />
                    {cellView(r, c, bold)}
                </Fragment>
            ))}
        </Text>
    )

    const ruleWidths = [gutter, ...shownIndices.map((c) => (widths[c] ?? 0) + 2)]

    const status = ((): string => {
        if (mode === "plots" && showing)
            return (
                `plot ${plotTab + 1} / ${plots.length} · graphics · ` +
                `zoom ${Number((levels[zoomAt] ?? 1).toFixed(2))}x`
            )
        if (mode === "plots" && held)
            return `plot ${plotTab + 1} / ${plots.length} · graphics: rendering...`
        if (mode === "plots")
            return plot
                ? `plot ${plotTab + 1} / ${plots.length} · ` +
                    (wantGraphics ? `graphics: ${gfx.error ?? "rendering..."} · ` : "") +
                    (picked ? `${picked.width}x${picked.rows} · ` : "") +
                    pager.status
                : "no plots"
        if (sheet === undefined) return ""
        // a marked range names its rows, so it takes the place of the row counter (the
        // sentence after them must keep its room, `DESCRIPTION_CELLS`)
        const parts = [
            range === undefined
                ? `${cellRef(cursor.row, cursor.column)} · ` +
                    `row ${cursor.row + 1} / ${sheet.fullRows}`
                : `${cellRef(cursor.row, cursor.column)} · ` +
                    `range ${cellRef(range.r0, range.c0)}:${cellRef(range.r1, range.c1)}`,
        ]
        if (search !== "" && sheet.rows > 0)
            parts.push(
                foundAt === undefined
                    ? `${found.length} matches`
                    : `match ${foundAt + 1} / ${found.length}`,
            )
        if (formulasOn) parts.push("formulas")
        if (sheet.fullRows > sheet.rows || sheet.fullColumns > sheet.columns)
            parts.push(
                `cut: ${sheet.rows} of ${sheet.fullRows} rows, ` +
                    `${sheet.columns} of ${sheet.fullColumns} columns`,
            )
        // the column's sentence goes last, cut to the room left, so the rest stays whole
        const line = parts.join(" · ")
        const said = cellDescription(
            sheet.name,
            sheet.cells,
            sheet.header,
            cursor.row,
            cursor.column,
        )
        const room = innerWidth - displayWidth(line) - 3
        return said === undefined || room < 8
            ? line
            : `${line} · ${fitDescription(said, room)}`
    })()

    const failure =
        opened !== undefined && "error" in opened
            ? opened.error
            : loaded !== undefined && "error" in loaded
                ? loaded.error
                : undefined
    const shownNote = copying
        ? {
            text:
                `copy: cell (${keys.copyCell.label}), row (${keys.copyRow.label}), ` +
                `column (${keys.copyColumn.label})?`,
            error: false,
        }
        : (note ?? (failure ? { text: failure, error: true } : undefined))

    return (
        <Frame
            design={design}
            title={title}
            subtitle={subtitle}
            corner={corner}
            legend={asking || pager.asking ? askKeys : copying ? copyLegend : legend}
            legendFull={fullLegend}
            note={shownNote?.text}
            noteIsError={shownNote?.error}
        >
            <TabBar names={names} active={active} first={first} count={tabCount} />
            {/* a rendered figure has no box drawn around it: the border would be crossed by
                any pixel the terminal's cells do not divide evenly, so the same space is a
                padding of the theme's colour (the picture area is the same size) */}
            <Panel
                style={panel}
                {...(pictured
                    ? { borderStyle: undefined, paddingX: 1, paddingY: 1 }
                    : { paddingX: mode === "plots" ? 0 : 1 })}
                flexDirection="column"
                flexGrow={1}
            >
                {pictured ? (
                    <SixelArea
                        columns={plotRoom}
                        rows={pageRows}
                        cell={cellPx}
                        frame={gfx.frame}
                    />
                ) : mode === "plots" ? (
                    pager.shown.map((line) => (
                        <PagerLine key={line.index} text={line.text} look={line.look} />
                    ))
                ) : sheet === undefined || sheet.rows === 0 ? (
                    <Text color={theme.mt}>
                        {opened === undefined
                            ? "loading…"
                            : (failure ?? "this sheet is empty")}
                    </Text>
                ) : (
                    <>
                        <Text color={theme.mt}>
                            {" ".repeat(gutter)}
                            {shownIndices.map((c) => (
                                <Fragment key={c}>
                                    <Bar style={border} />
                                    <Text
                                        bold={c === cursor.column}
                                        color={c === cursor.column ? theme.fg : theme.mt}
                                    >
                                        {` ${padWidth(columnLabel(c), widths[c] ?? 0)} `}
                                    </Text>
                                </Fragment>
                            ))}
                        </Text>
                        <Rule
                            style={border}
                            part="mid"
                            widths={ruleWidths}
                            options={{ frame: false }}
                        />
                        {sheet.header ? (
                            <>
                                {rowLine(0, true)}
                                <Rule
                                    style={border}
                                    part="mid"
                                    widths={ruleWidths}
                                    options={{ frame: false }}
                                />
                            </>
                        ) : null}
                        {Array.from(
                            { length: Math.min(pageRows, bodyCount - top) },
                            (_, k) => firstBody + top + k,
                        ).map((r) => (
                            <Fragment key={r}>{rowLine(r, false)}</Fragment>
                        ))}
                    </>
                )}
                <Box flexGrow={1} />
                {mode === "plots" && pager.asking ? (
                    <PagerPrompt pager={pager} onLegend={setAskKeys} />
                ) : asking ? (
                    <Prompt
                        label={asking === "find" ? "find:" : "go to (B7, row 7, column B):"}
                        initial={asking === "find" ? search : ""}
                        maxLength={VIEWER_LIMITS.maxColumnWidth * 2}
                        take={asking === "find" ? "find" : "go"}
                        onLegend={setAskKeys}
                        onSubmit={asking === "find" ? submitFind : submitJump}
                        onCancel={() => setAsking(undefined)}
                    />
                ) : (
                    <Text color={theme.mt} wrap="truncate-end">
                        {status}
                    </Text>
                )}
            </Panel>
        </Frame>
    )
}
