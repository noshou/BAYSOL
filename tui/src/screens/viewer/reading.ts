// SPDX-License-Identifier: GPL-3.0-or-later

// The layout of the viewer, and the reading of a workbook, a table file and the plots.

import { readFileSync, statSync } from "node:fs"
import { basename, relative, sep } from "node:path"
import { isFile } from "../../core/file-system.js"
import { readRunText } from "../../store/run/run.js"
import type { FigurePair } from "../../store/view/view.js"
import {
    openWorkbook,
    type Plot,
    splitPlots,
    VIEWER_LIMITS,
    ViewerFileError,
    type Workbook,
} from "../../store/view/view.js"

// ========================================================================================
// 2. The file viewer
// ========================================================================================

/**
 * The rows the frame and the app keep: title and the gap under it, the footer (a note
 * row, the three rows of the logo and the keys), the theme line. The panel takes all that
 * is left, so the grid uses every row (`useBodyRows` keeps more, for screens whose footer
 * may grow).
 */
export const FRAME_ROWS = 7

/** The rows inside the panel that are not data: tabs line and the borders, status line. */
export const TABS_AND_STATUS_ROWS = 4

/** The rows of a sheet's letters line and its rule; a frozen header adds the same. */
export const LETTER_ROWS = 2
export const HEADER_ROWS = 2

/** The cells a column costs beyond its text (a space each side and the bar), a tab's. */
export const COLUMN_EXTRA = 3
export const TAB_EXTRA = 3

/** How many cells a sideways step moves a plot. */
export const PLOT_STEP = 4

/**
 * Where the figures of a run's plots are rendered.
 *
 * @property dir - the plot folder of the run (`<plot folder>/<run>`).
 * @property pairs - each figure's run-side name and its name in `dir` (`figurePairs`).
 * @property own - the dest stems of every figure of the run (`ownStems`): a numbered file
 *     of another model is never taken for this plot's figure.
 * @property writable - the sixel cache may be written to the run (it is not live).
 */
export type Figures = {
    dir: string
    pairs: FigurePair[]
    own: readonly string[]
    writable: boolean
}

/** The cursor, and the first row and column shown, of one sheet. */
export type Pos = { row: number; column: number; top: number; left: number }

/** Where a plot is scrolled to. */
export type PlotPos = { top: number; left: number }

/** What opening the file gave: the workbook, or the sentence that says why not. */
export type Opened = { book: Workbook } | { error: string }

/** The sentence for a failure to open a file (a viewer error says its own). */
export const viewerMessage = (error: unknown): string =>
    error instanceof ViewerFileError ? error.message : "cannot read that file"

/**
 * Opens a workbook without throwing.
 *
 * @param file - gives the path to parse (it may throw, as making a copy does).
 * @param name - the file's name as shown.
 * @returns the workbook, or the error's sentence.
 */
export function openedFrom(file: () => string, name: string): Opened {
    try {
        return { book: openWorkbook(file(), basename(name)) }
    } catch (error) {
        return { error: viewerMessage(error) }
    }
}

/**
 * The plots file read: its plots, or none (missing, unreadable, empty, no plot in it). The
 * file is read from its plain place or, for a packed run, from the run's archive (`runDir`
 * is the run folder the path is in); nothing is extracted to disk.
 */
export function readPlots(path: string | undefined, runDir: string | undefined): Plot[] {
    if (path === undefined || path === "") return []
    try {
        if (runDir !== undefined && !isFile(path)) {
            const rel = relative(runDir, path).split(sep).join("/")
            return splitPlots(readRunText(runDir, rel, VIEWER_LIMITS.maxBytes))
        }
        if (statSync(path).size > VIEWER_LIMITS.maxBytes) return []
        return splitPlots(readFileSync(path, "utf-8"))
    } catch {
        return []
    }
}
