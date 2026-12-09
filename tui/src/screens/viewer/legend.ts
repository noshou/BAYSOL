// SPDX-License-Identifier: LGPL-3.0-or-later

// The viewer legend: the sheet legend and the rows its fullest legend needs.

import { footerExtraLines } from "../../ui/frame.js"
import {
    type Design,
    type LegendItem,
    legendBack,
    legendFor,
    legendOf,
    moveLegend,
} from "../../ui/grid.js"
import { keys } from "../../ui/interaction.js"
import { pageLegend } from "../../ui/pager.js"

// ========================================================================================
// 1. The file viewer
// ========================================================================================

/** The lines the viewer's frame is laid out for: one band, a column of three. */
const BASE_LEGEND_LINES = 3

/**
 * The keys the viewer's footer must have room for, so it does not change height while the
 * user works: everything its sheets mode or its plots mode can show for this workbook at
 * once (the longer of the two by the lines they take at this width).
 *
 * @param base - what the workbook has: a plots file.
 * @param columns - the width of the body; the sheets legend when left out.
 * @param design - the page's design.
 * @returns the items.
 */
export function viewerFullLegend(
    base: { hasPlots: boolean },
    columns?: number,
    design: Design = "smooth",
): LegendItem[] {
    const all = { up: true, down: true, left: true, right: true }
    const facts = {
        ...base,
        sheets: 3,
        active: 1,
        move: all,
        pages: { up: true, down: true },
        zoom: { in: true, out: true },
        cells: true,
        marked: true,
        hasFormulas: true,
        matches: true,
    }
    const sheets = viewerLegend({ ...facts, plots: false, graphics: undefined })
    if (!base.hasPlots || columns === undefined) return sheets
    const plots = viewerLegend({ ...facts, plots: true, graphics: false })
    const rows = (items: LegendItem[]) => legendExtraRows(items, columns, design)
    return rows(plots) > rows(sheets) ? plots : sheets
}

/**
 * The rows a footer with these keys takes beyond those its frame is laid out for. The keys
 * go in as many bands as the width needs (never cut), so a narrow terminal has a taller
 * footer; the grid gives those rows up.
 *
 * @param items - the legend (the fullest, or the one shown).
 * @param columns - the width of the body (`useBodyColumns`).
 * @param design - the page's design: a blocky footer's box adds its two rows.
 * @returns the rows, 0 when the keys fit one band (smooth).
 */
export function legendExtraRows(
    items: readonly LegendItem[],
    columns: number,
    design: Design,
): number {
    return footerExtraLines(items, columns, BASE_LEGEND_LINES, design)
}

/**
 * What the viewer's legend depends on.
 *
 * @property plots - the plots mode is on.
 * @property sheets - how many tabs there are.
 * @property active - the tab shown (0-based): previous exists from the second on, next
 *     until the last.
 * @property hasPlots - a plots file is there (the plots key works).
 * @property move - which arrows can move now (an edge has none past it).
 * @property pages - whether a page down or up moves anything.
 * @property zoom - whether a larger (`in`) or smaller (`out`) plot size exists.
 * @property cells - a sheet is shown, or a Unicode plot: find, go to, mark and copy work.
 * @property marked - a range is marked (`mark` becomes `unmark`).
 * @property hasFormulas - the sheet has formulas (the formulas key works).
 * @property matches - a search found something (the match keys work).
 * @property graphics - the graphics view is possible for this plot (a sixel terminal and a
 *     rendered figure): `false` offers it, `true` offers the way back to Unicode; left out
 *     or `undefined` it is not offered. While it is shown (`true`) the plot is a picture:
 *     no find, go to, mark or copy.
 */
export type ViewerFacts = {
    plots: boolean
    sheets: number
    active: number
    hasPlots: boolean
    move: { up: boolean; down: boolean; left: boolean; right: boolean }
    pages: { up: boolean; down: boolean }
    zoom: { in: boolean; out: boolean }
    cells: boolean
    marked: boolean
    hasFormulas: boolean
    matches: boolean
    graphics?: boolean | undefined
}

/**
 * The keys of the viewer that work now, back last.
 *
 * @param facts - the state.
 * @returns the items (the frame lays them out in as many bands as the width needs).
 */
export function viewerLegend(facts: ViewerFacts): LegendItem[] {
    const next = facts.active < facts.sheets - 1 && legendFor("next", keys.tab)
    const prev = facts.active > 0 && legendFor("prev", keys.shiftTab)
    const zoom = facts.plots
        ? [
            facts.zoom.in && legendFor("zoom in", keys.zoomIn),
            facts.zoom.out && legendFor("zoom out", keys.zoomOut),
        ]
        : []
    // a sheet, or a Unicode plot (a picture has no lines to find, mark or copy)
    const on = facts.cells && !(facts.plots && facts.graphics === true)
    // the order puts the keys in columns of three that fit one band at 80 columns
    return legendOf([
        next,
        prev,
        moveLegend(facts.move),
        facts.pages.down && pageLegend.next,
        facts.pages.up && pageLegend.prev,
        ...zoom,
        on && legendFor("find", keys.find),
        on && legendFor("go to", keys.jump),
        on && legendFor(facts.marked ? "unmark" : "mark", keys.mark),
        on && facts.matches && legendFor("next match", keys.nextMatch),
        on && facts.matches && legendFor("prev match", keys.prevMatch),
        on && !facts.plots && facts.hasFormulas && legendFor("formulas", keys.formulas),
        on && legendFor("copy", keys.copy),
        facts.plots && legendFor(facts.graphics ? "unicode" : "graphics", keys.plotType),
        facts.hasPlots && legendFor(facts.plots ? "sheets" : "plots", keys.plots),
        legendBack,
    ])
}
