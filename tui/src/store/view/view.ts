// SPDX-License-Identifier: GPL-3.0-or-later

// View: the read-only file view (sheets, cache, workbook tree, plot graphics).
//
// The parts are in this folder; code outside it imports from this file.

export {
    touchCopy,
    trimCopies,
} from "./cache.js"

export {
    type ColumnDescriptions,
    cellDescription,
    DESCRIPTION_CELLS,
    describeColumn,
    descriptionGroup,
    fitDescription,
    WORST_COUNTER,
} from "./column-descriptions.js"

export {
    cacheServes,
    canGraphics,
    centreCells,
    chosenView,
    compileNothingNote,
    cropImage,
    type FigurePair,
    figurePairs,
    GRAPHICS_UNSUPPORTED,
    graphicsRefusal,
    listRendered,
    maxPanCells,
    mayRender,
    ownStems,
    PLOT_NOT_RENDERED,
    padImage,
    paperColour,
    pixelBox,
    plotStem,
    provision,
    renderedFile,
    sameBox,
    unrenderedTex,
    zoomLevels,
} from "./plot-graphics.js"

export {
    buildSheet,
    type CellAt,
    COPY_LIMIT,
    type CopyWhat,
    cellDisplay,
    cellRef,
    clampTop,
    clipboardSequence,
    columnLabel,
    copyText,
    expandTabs,
    findCells,
    firstShown,
    fitCount,
    fitWidths,
    lastTop,
    looksNumeric,
    matchFrom,
    matchIndex,
    matchStep,
    openWorkbook,
    type Plot,
    pagerLines,
    pagerStatus,
    pageTop,
    parseJump,
    pickPlotFile,
    plotWidth,
    type Sheet,
    shownCells,
    sliceCells,
    splitPlots,
    stripAnsi,
    VIEWER_LIMITS,
    ViewerFileError,
    type ViewerLimits,
    type Workbook,
} from "./sheets.js"

export {
    discardTree,
    expandWorkbook,
    isWorkbookName,
    rebuildWorkbook,
    rebuildWorkbookAsync,
    treeEntries,
    WORKBOOK_MARK,
} from "./workbook-tree.js"
