// SPDX-License-Identifier: GPL-3.0-or-later

// The pure parts of the plot graphics view (sixel): which rendered file belongs to a plot
// tab, the render gate, the cache-or-render decision, and the pixel arithmetic of box,
// zoom, pan and centring. No React or terminal. I/O is in `screens/viewer/graphics.ts`.
//

import { readdirSync } from "node:fs"
import { basename, extname } from "node:path"
import { destinationName, type PlotUnit, runFolder } from "../run/run.js"
import {
    cacheMatches,
    RASTER_FORMATS,
    type RgbaImage,
    type SixelBox,
    type SixelCacheEntry,
} from "../sixel/sixel.js"

// ========================================================================================
// 1. The rendered files and the render gate
// ========================================================================================

/** The name of a file without its folder and its last extension. */
const stemOf = (name: string): string => {
    const base = basename(name)
    return base.slice(0, base.length - extname(base).length)
}

/** The rendered figure formats in order of preference (the PDF is what LaTeX makes). */
const RENDERED_ORDER = RASTER_FORMATS

/**
 * The names of the rendered figures (`.pdf`, `.svg`, `.png`) in a folder.
 *
 * @param dir - the folder (the plot folder of a run).
 * @returns the file names; none when the folder is not there.
 */
export function listRendered(dir: string): string[] {
    try {
        return readdirSync(dir).filter((f) =>
            (RASTER_FORMATS as readonly string[]).includes(extname(f).toLowerCase()),
        )
    } catch {
        return []
    }
}

/**
 * The rendered file of a plot, by name. A file with a `-2`, `-3`, ... suffix (see
 * `freeNames` of `run/plot-files.ts`) comes after the exact name, then the lowest number.
 * A numbered file whose stem is a figure of the run itself (`own`) belongs to that figure,
 * so `m1` never takes `m1-2.pdf` when `m1-2` is a plot of the run.
 *
 * @param listing - the names of the rendered files ([[listRendered]]).
 * @param stem - the plot's name in the folder (no extension).
 * @param own - the dest stems of every figure of the run ([[ownStems]]).
 * @returns the file name, `undefined` when the plot is not rendered.
 */
export function renderedFile(
    listing: readonly string[],
    stem: string,
    own: readonly string[] = [],
): string | undefined {
    for (const ext of RENDERED_ORDER) {
        const exact = listing.find((f) => f === `${stem}${ext}`)
        if (exact !== undefined) return exact
    }
    const numbered = listing
        .map((f) => ({ f, m: /^(.*)-(\d+)$/.exec(stemOf(f)) }))
        .filter((e) => e.m !== null && e.m[1] === stem && !own.includes(stemOf(e.f)))
        .sort((a, b) => Number(a.m?.[2]) - Number(b.m?.[2]))
    return numbered[0]?.f
}

/**
 * The plots of a unit: the run-side name of each `.tex` figure (what the sixel cache is
 * named for) and the name it has in the plot folder (what is rendered there).
 */
export type FigurePair = { stem: string; dest: string }

/** The [[FigurePair]]s of a unit's `.tex` figures. */
export const figurePairs = (unit: PlotUnit): FigurePair[] =>
    unit.tex.map((rel) => ({
        stem: stemOf(rel),
        dest: stemOf(destinationName(unit, rel)),
    }))

/**
 * The `.tex` figures of a unit that have no rendered file in its plot folder. This is the
 * render gate: "render plots" is offered while this list is not empty, and then renders
 * just these, so a figure is never rendered twice.
 *
 * @param unit - the model or comparison.
 * @param listing - the names of the rendered files in its plot folder.
 * @param own - the dest stems of every figure of the run ([[ownStems]]).
 * @returns the `.tex` paths (as in `unit.tex`) without a rendered file.
 */
export function unrenderedTex(
    unit: PlotUnit,
    listing: readonly string[],
    own: readonly string[] = [],
): string[] {
    return unit.tex.filter((rel) => {
        const stem = stemOf(destinationName(unit, rel))
        return renderedFile(listing, stem, own) === undefined
    })
}

/**
 * Is the "render plots" action to be offered? True only while a unit has figures and not
 * every one of them is rendered ([[unrenderedTex]]); once rendered, never again.
 *
 * @param unit - the model or comparison.
 * @param root - the plot folder (`plotRoot`).
 * @param own - the dest stems of every figure of the run ([[ownStems]]).
 */
export const mayRender = (
    unit: PlotUnit,
    root: string,
    own: readonly string[] = [],
): boolean =>
    unit.tex.length > 0 &&
    unrenderedTex(unit, listRendered(runFolder(root, unit)), own).length > 0

/**
 * The dest stems of the figures of every unit of a run: the names the run's own figures
 * have in the plot folder. [[renderedFile]] uses them to tell the files of other models.
 *
 * @param units - every unit of the run (its models and its comparison, `plotUnit`).
 */
export const ownStems = (units: readonly PlotUnit[]): string[] =>
    units.flatMap((u) => figurePairs(u).map((p) => p.dest))

/**
 * The error note of "compile plots" when nothing is compiled. A run heading or a model
 * without `.tex` figures has no plots to compile. A model whose figures are all rendered
 * has its plots already rendered.
 *
 * @param units - the units the key acts on (none for a run heading).
 */
export function compileNothingNote(units: readonly { tex: readonly string[] }[]): string {
    if (units.some((u) => u.tex.length > 0)) return "plots are already rendered"
    return "no plots (.tex) to compile"
}

// ========================================================================================
// 2. Which figure is a plot tab
// ========================================================================================

/**
 * The file-name part of each posterior histogram, by the label the Unicode plot is titled
 * with (a mirror of `PLOT_HIST_PARAMS` in `src/pipeline/pipeline.jl`: label and file).
 */
const HISTOGRAM_FILES: Readonly<Record<string, string>> = {
    "ρₑ": "rhoE",
    "δρ₁": "deltaRho1",
    "δρ₂": "deltaRho2",
    "δρ₃": "deltaRho3",
    scale: "scale",
    bkgrndCorr: "bkgrndCorr",
    "bkgrnd corr": "bkgrndCorr",
    c1: "c1",
}

/** The endings that mark a figure other than the fit. */
const OTHER_FIGURE = /^compare$|_(residuals|hist_.+|compar(e|ison).*)$/

/**
 * The figure that a plot tab of the plots text stands for. The tabs are titled by what the
 * Unicode plot says (`fit`, `residuals (3 off the plot)`, the label of a histogram, ...),
 * the figures by their file names (`<name>`, `<name>_residuals`, `<name>_hist_c1`).
 *
 * @param title - the tab's title.
 * @param stems - the run-side names of the unit's figures (no extension).
 * @param plotCount - how many plot tabs the unit has: a unit with one figure and one tab
 *     is that figure whatever the title says.
 * @returns the figure's stem; `undefined` for a tab with no figure (it stays Unicode).
 */
export function plotStem(
    title: string,
    stems: readonly string[],
    plotCount: number,
): string | undefined {
    const t = title.trim()
    const one = (list: readonly string[]): string | undefined =>
        list.length === 1 ? list[0] : undefined
    if (/^fit\b/i.test(t)) return one(stems.filter((s) => !OTHER_FIGURE.test(s)))
    if (/^residuals\b/i.test(t)) return one(stems.filter((s) => s.endsWith("_residuals")))
    const file = HISTOGRAM_FILES[t]
    if (file !== undefined) return one(stems.filter((s) => s.endsWith(`_hist_${file}`)))
    if (/^compar/i.test(t))
        return one(stems.filter((s) => /^compare$|_compar(e|ison)/.test(s)))
    return stems.length === 1 && plotCount === 1 ? stems[0] : undefined
}

// ========================================================================================
// 3. The view state and the cache decision
// ========================================================================================

/**
 * What decides whether the graphics view exists for a plot.
 *
 * @property supported - the terminal draws sixel and its cell size is known.
 * @property hasSource - the figure is rendered (a `.pdf`, `.svg` or `.png` file).
 * @property cached - a sixel cache of the figure is in the run.
 */
export type GraphicsFacts = { supported: boolean; hasSource: boolean; cached: boolean }

/** Can the graphics view be shown (and the toggle offered)? */
export const canGraphics = (f: GraphicsFacts): boolean =>
    f.supported && (f.hasSource || f.cached)

/**
 * Does a sixel cache serve the box now wanted? Only a cache of that box at the known cell
 * size does ([[cacheMatches]]); a cache made for another terminal size is no cache here.
 *
 * @param entry - the cache read for the plot, `undefined` for none.
 * @param wanted - the box now wanted, `undefined` while the cell size is not known.
 */
export function cacheServes(
    entry: SixelCacheEntry | undefined,
    wanted: SixelBox | undefined,
): boolean {
    return entry !== undefined && wanted !== undefined && cacheMatches(entry.header, wanted)
}

/** The ONE note for a terminal that cannot draw sixel, wherever graphics are offered. */
export const GRAPHICS_UNSUPPORTED = "terminal can only display unicode graphics"

/** The ONE note for a plot with no rendered figure, wherever graphics are offered. */
export const PLOT_NOT_RENDERED = "plot not rendered"

/** [[GRAPHICS_UNSUPPORTED]], with the reason of the verdict when one is known. */
const unsupportedNote = (reason: string | undefined): string =>
    reason ? `${GRAPHICS_UNSUPPORTED} (${reason})` : GRAPHICS_UNSUPPORTED

/**
 * What the plot-type key says when the graphics view cannot be shown: the key must never
 * be silent. Two short notes cover every reason, the same ones every place that offers
 * graphics shows: [[GRAPHICS_UNSUPPORTED]] and [[PLOT_NOT_RENDERED]].
 *
 * @param facts.supported - the terminal draws sixel with a known cell size.
 * @param facts.reason - why the terminal is unsupported (the verdict's reason), if known.
 * @param facts.hasFigures - the run has a figure folder and figure names for this model.
 * @param facts.hasStem - this plot tab matches one of the figures.
 * @param facts.hasSource - the figure is rendered.
 * @param facts.cached - a sixel cache of the figure is in the run.
 * @returns the text and whether it is an error; `undefined` when the view can switch.
 */
export function graphicsRefusal(facts: {
    supported: boolean
    reason?: string
    hasFigures: boolean
    hasStem: boolean
    hasSource: boolean
    cached: boolean
}): { text: string; error: boolean } | undefined {
    if (!facts.supported) return { text: unsupportedNote(facts.reason), error: true }
    if (!facts.hasFigures || !facts.hasStem || (!facts.hasSource && !facts.cached))
        return { text: PLOT_NOT_RENDERED, error: true }
    return undefined
}

/**
 * Which view a plot opens in: graphics whenever it is possible ([[canGraphics]]: a sixel
 * terminal and a rendered figure or a cache), else Unicode (a terminal without sixel, or a
 * figure that is not rendered). A choice made with the key wins.
 *
 * @param facts - the plot's facts.
 * @param pick - the user's last choice, `undefined` before any.
 * @returns `"graphics"` only when it is possible ([[canGraphics]]).
 */
export function chosenView(
    facts: GraphicsFacts,
    pick: "graphics" | "unicode" | undefined,
): "graphics" | "unicode" {
    if (!canGraphics(facts)) return "unicode"
    return pick ?? "graphics"
}

/**
 * Where the pixels of the fit view come from.
 *
 * - `cache`: the cache file serves the box.
 * - `render-write`: rasterise and encode, then write the cache (the fit view only).
 * - `render`: rasterise and encode, nothing is cached (a zoomed view, or a run that must
 *   not be written to).
 * - `none`: nothing to show (no matching cache and no source).
 *
 * @param entry - the cache read for the plot, `undefined` for none.
 * @param wanted - the box now wanted.
 * @param zoom - the zoom factor (1 is the fit view; the cache holds only that).
 * @param hasSource - the figure is rendered.
 * @param writable - the run may be written to.
 */
export function provision(
    entry: SixelCacheEntry | undefined,
    wanted: SixelBox,
    zoom: number,
    hasSource: boolean,
    writable = true,
): "cache" | "render-write" | "render" | "none" {
    if (zoom === 1 && entry !== undefined && cacheMatches(entry.header, wanted))
        return "cache"
    if (!hasSource) return "none"
    return zoom === 1 && writable ? "render-write" : "render"
}

// ========================================================================================
// 4. Pixels
// ========================================================================================

/** The sixel bands are six pixel rows high: a box is cut to a multiple of that. */
const SIXEL_BAND = 6

/** The zoom factors of the graphics view, in steps like the Unicode sizes. */
const GRAPHIC_ZOOMS: readonly number[] = [1, 1.5, 2, 3, 4]

/** The longest side a zoomed raster may have (memory: 8192 x 8192 x 4 bytes is 256 MB). */
const ZOOM_MAX_SIDE = 4096

/**
 * The pixel box of an area of cells.
 *
 * @param columns - cells across.
 * @param rows - cells down.
 * @param cell - the cell size in pixels.
 * @returns the box; its height is cut down to whole sixel bands so the last band cannot
 *     spill into the row under the area.
 */
export function pixelBox(
    columns: number,
    rows: number,
    cell: { width: number; height: number },
): SixelBox {
    const h = rows * cell.height
    return {
        widthPx: Math.max(1, columns * cell.width),
        heightPx: Math.max(SIXEL_BAND, h - (h % SIXEL_BAND)),
        cell: { width: cell.width, height: cell.height },
    }
}

/** The zoom factors usable with a box: the raster at that factor must not be huge. */
export function zoomLevels(box: SixelBox, magnify = 1): number[] {
    // the first level is the font zoom, held to what the largest raster allows
    const largest = ZOOM_MAX_SIDE / Math.max(box.widthPx, box.heightPx)
    const first = Math.max(1, Math.min(magnify, largest, Math.max(...GRAPHIC_ZOOMS)))
    return GRAPHIC_ZOOMS.map((z) => z * first).filter(
        (z) =>
            z === first ||
            (box.widthPx * z <= ZOOM_MAX_SIDE && box.heightPx * z <= ZOOM_MAX_SIDE),
    )
}

/**
 * The most a view can be panned, in cells: what the image sticks out past the area.
 *
 * @param imagePx - the image's size along the axis, in pixels.
 * @param areaCells - the area's size along the axis, in cells.
 * @param cellPx - one cell along the axis, in pixels.
 */
export const maxPanCells = (imagePx: number, areaCells: number, cellPx: number): number =>
    Math.max(0, Math.ceil(imagePx / cellPx) - areaCells)

/**
 * The cells to leave before an image to centre it in an area (0 when it fills it).
 *
 * @param areaPx - the area's size along the axis, in pixels.
 * @param imagePx - the image's size along the axis, in pixels.
 * @param cellPx - one cell along the axis, in pixels.
 */
export const centreCells = (areaPx: number, imagePx: number, cellPx: number): number =>
    Math.max(0, Math.floor((areaPx - imagePx) / 2 / cellPx))

/**
 * A window of an image (the part that a pan shows).
 *
 * @param image - the image.
 * @param left - the first pixel column (clamped so the window stays inside).
 * @param top - the first pixel row (clamped likewise).
 * @param width - the window's width (cut to what the image has).
 * @param height - the window's height (cut likewise).
 * @returns a new image; the image itself when the window is all of it.
 */
export function cropImage(
    image: RgbaImage,
    left: number,
    top: number,
    width: number,
    height: number,
): RgbaImage {
    const w = Math.min(width, image.width)
    const h = Math.min(height, image.height)
    if (w === image.width && h === image.height) return image
    const x = Math.max(0, Math.min(left, image.width - w))
    const y = Math.max(0, Math.min(top, image.height - h))
    const data = new Uint8Array(w * h * 4)
    for (let row = 0; row < h; row++) {
        const from = ((y + row) * image.width + x) * 4
        data.set(image.data.subarray(from, from + w * 4), row * w * 4)
    }
    return { width: w, height: h, data }
}

/**
 * The colour of a figure's paper: its top-left pixel, composed onto white when it is
 * transparent. The figure's own background colour (`PLOT_COLOUR_BG`) is painted over the
 * whole page, so the corner is that colour.
 *
 * @param image - the figure's pixels.
 * @returns `[r, g, b]`, white for an empty image.
 */
export function paperColour(image: RgbaImage): [number, number, number] {
    if (image.data.length < 4) return [255, 255, 255]
    const a = (image.data[3] ?? 255) / 255
    const mix = (v: number | undefined): number =>
        Math.round((v ?? 255) * a + 255 * (1 - a))
    return [mix(image.data[0]), mix(image.data[1]), mix(image.data[2])]
}

/**
 * The image centred on a canvas of `width` x `height` pixels in `paper`, every pixel
 * opaque: the image's own transparent pixels are composed onto the paper, so no pixel of
 * the result is left for the terminal's background. An image larger than the canvas is
 * cropped (centred).
 *
 * @param image - the pixels.
 * @param width - the canvas width in pixels.
 * @param height - the canvas height in pixels.
 * @param paper - `[r, g, b]` of the canvas and of what shows through.
 * @returns a new `width` x `height` image, alpha 255 everywhere.
 */
export function padImage(
    image: RgbaImage,
    width: number,
    height: number,
    paper: readonly [number, number, number],
): RgbaImage {
    const data = new Uint8Array(width * height * 4)
    for (let i = 0; i < data.length; i += 4) {
        data[i] = paper[0]
        data[i + 1] = paper[1]
        data[i + 2] = paper[2]
        data[i + 3] = 255
    }
    const dx = Math.floor((width - image.width) / 2)
    const dy = Math.floor((height - image.height) / 2)
    for (let y = 0; y < image.height; y++) {
        const ty = y + dy
        if (ty < 0 || ty >= height) continue
        for (let x = 0; x < image.width; x++) {
            const tx = x + dx
            if (tx < 0 || tx >= width) continue
            const from = (y * image.width + x) * 4
            const to = (ty * width + tx) * 4
            const a = (image.data[from + 3] ?? 255) / 255
            for (let k = 0; k < 3; k++)
                data[to + k] = Math.round(
                    (image.data[from + k] ?? 0) * a + (paper[k] ?? 255) * (1 - a),
                )
        }
    }
    return { width, height, data }
}

/**
 * Does a frame made for one box serve as the stand-in for another while that is made?
 * Only the same box at the same cell size does (a zoom or pan step, another plot): a
 * frame of another box is scaled by the terminal or sticks out of the area, so none is
 * shown until the right one is ready.
 *
 * @param made - the box the frame was made for.
 * @param wanted - the box now wanted.
 */
export const sameBox = (made: SixelBox, wanted: SixelBox): boolean =>
    made.widthPx === wanted.widthPx &&
    made.heightPx === wanted.heightPx &&
    made.cell.width === wanted.cell.width &&
    made.cell.height === wanted.cell.height
