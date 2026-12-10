// SPDX-License-Identifier: LGPL-3.0-or-later

// The read-only file viewer (a workbook or a delimited file, with its plots text behind
// `shift+p`) and its legends. `runs/open-runs.tsx` is the screen that leads to it.
//
// Contents:
//   1. The viewer legend: the sheet legend and the rows its fullest legend needs
//   2. `SheetViewerScreen`: the read-only viewer of a workbook, a table file or plots

export {
    legendExtraRows,
    type ViewerFacts,
    viewerFullLegend,
    viewerLegend,
} from "./legend.js"

export {
    readPlots,
} from "./reading.js"

export {
    SheetViewerScreen,
} from "./sheet-screen.js"
