// SPDX-License-Identifier: GPL-3.0-or-later

// The file actions of `open runs`: "move tex" (figures into the plot folder), "move data"
// (workbooks and the comparison table into the data folder), and "compile plots" (LaTeX
// on the figures). They act on a whole run or one row. Files go into a folder named for the
// run, and never replace a file that is there.
//
// Contents:
//   1. Where files go: the folders and the names
//   2. Getting the files out of a run
//   3. Move and compile

import { spawn } from "node:child_process"
import {
    accessSync,
    constants,
    copyFileSync,
    lstatSync,
    readFileSync,
    rmSync,
    statSync,
} from "node:fs"
import { basename, extname, isAbsolute, join, relative, sep } from "node:path"
import { extractEntries, withTempFolder } from "../../core/archive.js"
import {
    appDir,
    ensureDir,
    findExecutable,
    PLOTS_FLOW,
    readSystem,
    type System,
} from "../../core/environment.js"
import { isFile } from "../../core/file-system.js"
import { displayWidth, truncate, truncateStart } from "../../core/terminal.js"
import {
    GENERATED_DIR,
    generatedFiles,
    listModels,
    modelsArchive,
    modelsProblem,
    topologies,
} from "../projects/models.js"
import { isWorkbookName, rebuildWorkbookAsync } from "../view/view.js"
import { archivesHolding } from "./run.js"

// ========================================================================================
// 1. Where files go
// ========================================================================================

/** The name the comparison goes by in a unit (as in the run list). */
const COMPARISON = "comparison"

/**
 * One model of a run (or its comparison) whose files an action takes.
 *
 * @property projectDir - the project's folder.
 * @property project - the project's folder name.
 * @property run - the run's name (its stamp).
 * @property runDir - the run's path (its folder, which may be packed away).
 * @property name - the model's name, or `comparison`.
 * @property tex - its `.tex` figures, paths relative to the run folder.
 * @property data - its data files (the workbook, or the comparison table), paths relative
 *     to the run folder.
 */
export type PlotUnit = {
    projectDir: string
    project: string
    run: string
    runDir: string
    name: string
    tex: readonly string[]
    data: readonly string[]
}

/** The [[PlotUnit]] of a model (or the comparison) of a run of a project. */
export const plotUnit = (
    projectDir: string,
    run: { id: string; dir: string },
    model: { name: string; tex: readonly string[]; workbook?: string | undefined },
): PlotUnit => ({
    projectDir,
    project: basename(projectDir),
    run: run.id,
    runDir: run.dir,
    name: model.name,
    tex: model.tex,
    data:
        model.workbook === undefined
            ? []
            : [relative(run.dir, model.workbook).split(sep).join("/")],
})

/**
 * The plot folder: the setting "plot dir" (`FIGURES_DIR`), or, when it is empty, the
 * `plots` folder of the BAYSOL data folder. ONE folder for all the projects.
 *
 * @param setting - the value of the setting.
 * @param dataFolder - the BAYSOL data folder, the program's own when left out.
 * @returns the folder's path (it is not made here).
 */
export function plotRoot(setting: unknown, dataFolder: () => string = appDir): string {
    return typeof setting === "string" && setting.trim() !== ""
        ? setting.trim()
        : join(dataFolder(), PLOTS_FLOW.folder)
}

/**
 * The data folder: the setting "data dir" (`TABLE_DIR`), or, when it is empty, the `data`
 * folder of the BAYSOL data folder. ONE folder for all the projects.
 *
 * @param setting - the value of the setting.
 * @param dataFolder - the BAYSOL data folder, the program's own when left out.
 * @returns the folder's path (it is not made here).
 */
export function dataRoot(setting: unknown, dataFolder: () => string = appDir): string {
    return typeof setting === "string" && setting.trim() !== ""
        ? setting.trim()
        : join(dataFolder(), PLOTS_FLOW.dataFolder)
}

/**
 * The model folder: `models` in the BAYSOL data folder. ONE folder for all the projects;
 * it has no setting (a setting is also a keyword of Julia, which never copies models).
 *
 * @param dataFolder - the BAYSOL data folder, the program's own when left out.
 * @returns the folder's path (it is not made here).
 */
export function modelRoot(dataFolder: () => string = appDir): string {
    return join(dataFolder(), PLOTS_FLOW.modelFolder)
}

/**
 * The folder a run's files go into: `<destination>/<project>/<run>`.
 *
 * @param root - the plot, data or model folder ([[plotRoot]], [[dataRoot]],
 *     [[modelRoot]]).
 * @param unit - a unit of the run.
 * @returns the path (made when the files are put).
 */
export const runFolder = (root: string, unit: PlotUnit): string =>
    join(root, unit.project, unit.run)

/**
 * Every file of the project's `models.7z`, as archive entries: the models as they were
 * added and the files Julia made of them (`generated/`: the internal `.cif`, the
 * hydrogenated structures, the PROPKA output). Nothing is left out. A project with no
 * `models.7z` gives none.
 *
 * @param projectDir - the project's folder.
 * @returns the archive entries, the models first, each part sorted.
 */
export function modelFiles(projectDir: string): string[] {
    if (modelsProblem(projectDir) !== undefined) return []
    const generated = [...generatedFiles(projectDir).keys()].sort()
    const models = listModels(projectDir)
    return [
        ...models,
        ...topologies(projectDir, models),
        ...generated.map((f) => `${GENERATED_DIR}/${f}`),
    ]
}

/**
 * The name a unit's file has in the destination folder, keyed off the model: the file's
 * own name (`<model>.tex`, `<model>_hist_c1.tex`, `<model>.xlsx`); the comparison's
 * (`compare.tsv`) becomes `<project>-compare.*`.
 */
export function destinationName(unit: PlotUnit, rel: string): string {
    const base = basename(rel)
    if (unit.name !== COMPARISON) return base
    return `${unit.project}-compare${base.replace(/^compare/, "")}`
}

/** A name with `-<k>` before its extension (`a.tex` is `a-2.tex`). */
const numbered = (name: string, k: number): string => {
    const ext = extname(name)
    return `${name.slice(0, name.length - ext.length)}-${k}${ext}`
}

/**
 * The names the files of one unit are put under in a folder without taking the place of a
 * file there: their own, or, when one of them is taken, all of them with `-2`, `-3`, ...
 * before the extension (the first number that frees every name), so the files of one unit
 * stay together.
 *
 * @param folder - the destination.
 * @param names - the names the files would have.
 * @returns the names to use, in the order of `names`.
 */
export function freeNames(folder: string, names: readonly string[]): string[] {
    for (let k = 1; ; k++) {
        const out = names.map((n) => (k === 1 ? n : numbered(n, k)))
        if (!out.some((n) => taken(join(folder, n)))) return out
    }
}

/**
 * Is a name taken? Any entry counts, a dangling symbolic link too: `existsSync` follows the
 * link and reports it missing, but the copy that must not replace it fails on it (EEXIST),
 * and [[putFiles]] would then ask for the same names again for ever.
 *
 * @param path - the entry's path.
 */
function taken(path: string): boolean {
    try {
        lstatSync(path)
        return true
    } catch (error) {
        return (error as NodeJS.ErrnoException).code !== "ENOENT"
    }
}

// ========================================================================================
// 2. Getting the files out of a run
// ========================================================================================

/**
 * Puts files of a unit into the temporary folder `tmp`, flat, under their own names: from
 * the plain files of its run where they are and from the run's archive otherwise.
 *
 * @param rels - the files, paths relative to the run folder.
 * @returns each file's name in `tmp`, in the order of `rels`.
 * @throws [[ArchiveError]] when the archive cannot be read, Error when a file is not
 *     there.
 */
async function bring(
    unit: PlotUnit,
    rels: readonly string[],
    tmp: string,
): Promise<string[]> {
    const byArchive = new Map<string, string[]>()
    for (const rel of rels) {
        const plain = join(unit.runDir, ...rel.split("/"))
        if (isFile(plain)) {
            copyFileSync(plain, join(tmp, basename(rel)))
            continue
        }
        const archives = archivesHolding(unit.runDir, rel)
        const archive = archives[0]
        if (archive === undefined) throw new Error(`no ${basename(rel)} in the run`)
        // a workbook is held as its XML tree: a proper .xlsx is zipped from it
        if (isWorkbookName(rel))
            await rebuildWorkbookAsync(archives, rel, join(tmp, basename(rel)))
        else byArchive.set(archive, [...(byArchive.get(archive) ?? []), rel])
    }
    for (const [archive, names] of byArchive) {
        await withTempFolder("extract", async (from) => {
            await extractEntries(archive, names, from)
            for (const rel of names)
                copyFileSync(join(from, ...rel.split("/")), join(tmp, basename(rel)))
        })
    }
    return rels.map((rel) => basename(rel))
}

/**
 * Copies files from `tmp` into `folder` under names that are free, never replacing a file.
 * A name taken between the check and the copy (another copy of the program) makes the
 * whole set go again under the next number; what this call copied before is removed then.
 *
 * @param copies - `[name in tmp, name wanted in folder]` for each file.
 * @returns how many files were put.
 */
function putFiles(
    tmp: string,
    folder: string,
    copies: readonly (readonly [string, string])[],
): number {
    ensureDir(folder)
    for (;;) {
        const names = freeNames(
            folder,
            copies.map(([, wanted]) => wanted),
        )
        const made: string[] = []
        try {
            copies.forEach(([from], i) => {
                const to = join(folder, names[i] as string)
                copyFileSync(join(tmp, from), to, constants.COPYFILE_EXCL)
                made.push(to)
            })
            return made.length
        } catch (error) {
            for (const file of made) rmSync(file, { force: true })
            if ((error as NodeJS.ErrnoException).code !== "EEXIST") throw error
        }
    }
}

// ========================================================================================
// 3. Move and compile
// ========================================================================================

/** The cells left in a note row of `room` cells after `head` (at least 12). */
const restOf = (room: number, head: string): number =>
    Math.max(12, room - displayWidth(head))

/** The text of a count: `1 plot`, `3 plots`. */
const plots = (n: number): string => `${n} plot${n === 1 ? "" : "s"}`

/** What a move takes: the `.tex` figures, the data files or the model files. */
export type MoveKind = "tex" | "data" | "model"

/**
 * Move tex / move data / move models: copies the `.tex` figures (to the plot folder), the
 * data files, the workbooks and the comparison table (to the data folder), or every file
 * of `models.7z` ([[modelFiles]], to the model folder), of the units into the folder, in
 * `<project>/<run>` ([[runFolder]]). The originals stay (they are in the run's archive, or
 * in `models.7z`); a file of the same name there is never replaced: the unit's files take
 * `-2`, `-3`, ... ([[freeNames]]). A move of models takes the files of the first unit only
 * (they belong to the project, not to a model).
 *
 * @param kind - which files.
 * @param units - the models (and comparison) to take.
 * @param root - the destination folder ([[plotRoot]], [[dataRoot]] or [[modelRoot]]).
 * @param room - the cells of the note row; only the folder in the note is cut to fit it.
 * @param only - for a move of models: the archive entries to take (all when left out).
 * @returns what to tell the user.
 * @throws Error naming what is wrong: nothing to move, an unreadable archive, a folder
 *     that cannot be written.
 */
export async function moveFiles(
    kind: MoveKind,
    units: readonly PlotUnit[],
    root: string,
    room = Number.POSITIVE_INFINITY,
    only?: readonly string[],
): Promise<string> {
    const filesOf = (u: PlotUnit): readonly string[] =>
        kind === "tex"
            ? u.tex
            : kind === "data"
                ? u.data
                : modelFiles(u.projectDir).filter(
                    (e) => only === undefined || only.includes(e),
                )
    const given = kind === "model" ? units.slice(0, 1) : units
    const taking = given
        .map((u) => ({ unit: u, rels: filesOf(u) }))
        .filter((t) => t.rels.length > 0)
    if (taking.length === 0)
        throw new Error(
            kind === "tex"
                ? "no plots (.tex) to move"
                : kind === "data"
                    ? "no data to move"
                    : "no models to move",
        )
    let count = 0
    for (const { unit, rels } of taking) {
        await withTempFolder("move", async (tmp) => {
            if (kind === "model") {
                await extractEntries(modelsArchive(unit.projectDir), rels, tmp)
                count += putFiles(
                    tmp,
                    runFolder(root, unit),
                    rels.map((e) => [e, basename(e)]),
                )
                return
            }
            const names = await bring(unit, rels, tmp)
            count += putFiles(
                tmp,
                runFolder(root, unit),
                names.map((n, i) => [n, destinationName(unit, rels[i] as string)]),
            )
        })
    }
    const noun = kind === "model" ? "model file" : "data file"
    const files = `${count} ${noun}${count === 1 ? "" : "s"}`
    const what = kind === "tex" ? plots(count) : files
    const head = `moved ${what} to `
    // only the folder (data) is cut, from its start: the end names it
    return head + truncateStart(root, restOf(room, head))
}

/**
 * Which LaTeX compiler to run, never guessing a different one. A path that is set must be
 * an executable file (or a program name on the `PATH`) named `lualatex`, `xelatex` or
 * `pdflatex`; an empty setting looks for `lualatex`, then `xelatex`, on the `PATH`
 * (`pdflatex` cannot load the fonts of the figures, so it is never picked by itself).
 *
 * @param setting - the value of the setting "latex compiler path".
 * @param system - the machine whose `PATH` is searched.
 * @returns the path, or `problem`: the sentence that says what to do.
 */
export function findCompiler(
    setting: unknown,
    system: System = readSystem(),
): { path: string } | { problem: string } {
    const set = typeof setting === "string" ? setting.trim() : ""
    if (set !== "") {
        const found = isAbsolute(set) ? executable(set) : findExecutable(system, set)
        const engines = PLOTS_FLOW.accepted.join(", ")
        const stem = basename(set)
            .replace(/\.(exe|cmd|bat)$/i, "")
            .toLowerCase()
        if (found === undefined)
            return { problem: "the latex compiler path is not an executable" }
        if (!PLOTS_FLOW.accepted.includes(stem))
            return { problem: `latex compiler must be ${engines}` }
        return { path: found }
    }
    for (const name of PLOTS_FLOW.searched) {
        const found = findExecutable(system, name)
        if (found !== undefined) return { path: found }
    }
    return { problem: 'no LaTeX compiler found: set "latex compiler path"' }
}

/** The path itself when it is an executable file. */
function executable(file: string): string | undefined {
    try {
        accessSync(file, constants.X_OK)
        return statSync(file).isFile() ? file : undefined
    } catch {
        return undefined
    }
}

/**
 * The first error of a LaTeX log, as one line. A package error (`! Package fontspec
 * Error:`) has its words on the next lines, so the first of them is added: a missing font
 * then names the font.
 *
 * @param log - the text of the `.log` file.
 * @returns the line, or `undefined` when the log holds no error line.
 */
export function latexProblem(log: string): string | undefined {
    const lines = log.split("\n")
    const at = lines.findIndex((l) => l.startsWith("!"))
    if (at < 0) return undefined
    const head = (lines[at] as string).trim()
    if (!head.endsWith(":")) return head
    const next = lines
        .slice(at + 1, at + 6)
        .map((l) => l.replace(/^\([^)]*\)\s*/, "").trim())
        .find((l) => l !== "")
    return next === undefined ? head : `${head} ${next}`
}

/**
 * Runs the compiler on one `.tex` file in `cwd`.
 *
 * @returns `undefined` when it produced the PDF, else why not (the first error line of the
 *     LaTeX log, else what the compiler printed).
 */
function compileOne(
    compiler: string,
    cwd: string,
    tex: string,
): Promise<string | undefined> {
    return new Promise((resolve) => {
        const args = [...PLOTS_FLOW.engineArguments, tex]
        let said = ""
        let timedOut = false
        const child = spawn(compiler, args, { cwd, stdio: ["ignore", "pipe", "pipe"] })
        const limit = PLOTS_FLOW.compileSeconds
        const timer = setTimeout(() => {
            timedOut = true
            child.kill("SIGKILL")
        }, limit * 1000)
        const collect = (chunk: Buffer): void => {
            said = (said + chunk.toString("utf-8")).slice(-4096)
        }
        child.stdout.on("data", collect)
        child.stderr.on("data", collect)
        child.once("error", (error) => {
            clearTimeout(timer)
            resolve(`could not run ${compiler}: ${error.message}`)
        })
        let settled = false
        const finish = (code: number | null): void => {
            if (settled) return
            settled = true
            clearTimeout(timer)
            const pdf = join(cwd, `${basename(tex, ".tex")}.pdf`)
            if (timedOut) {
                resolve(`timed out after ${limit} s`)
            } else if (code === 0 && isFile(pdf)) {
                resolve(undefined)
            } else {
                resolve(problemOf(code))
            }
        }
        const problemOf = (code: number | null): string => {
            let log = ""
            try {
                log = readFileSync(join(cwd, `${basename(tex, ".tex")}.log`), "utf-8")
            } catch {
                // no LaTeX log: the compiler's own words
            }
            const font = missingFont(log)
            if (font !== undefined) return fontMessage(font)
            const line = latexProblem(log) ?? said.trim().split("\n").pop()
            return line || `${basename(compiler)} ended with code ${code}`
        }
        // "close" gives the output; after "exit" a helper that keeps the pipes open
        // cannot hold this up, so the result comes 1 s later at the latest
        let late: NodeJS.Timeout | undefined
        child.once("exit", (code) => {
            late = setTimeout(() => finish(code), 1000)
        })
        child.once("close", (code) => {
            if (late !== undefined) clearTimeout(late)
            finish(code)
        })
    })
}

/**
 * The font a LaTeX log says it cannot find (`fontspec`: `The font "X" cannot be found`).
 *
 * @param log - the text of the `.log` file.
 * @returns the font name, or `undefined` when the log names no missing font.
 */
function missingFont(log: string): string | undefined {
    return /The font "([^"]+)" cannot be found/.exec(log)?.[1]
}

/**
 * What to tell the user for a missing font. The font name comes first, so a cut note
 * still shows it.
 *
 * @param font - the font name the log names.
 * @returns the sentence: the font, and what to do about it.
 */
function fontMessage(font: string): string {
    return `font "${font}" is not installed: install it or change the plot font`
}

/**
 * Compile plots: extracts (or copies) the units' `.tex` figures into a temporary folder
 * (always removed), runs the compiler on each there, and puts the PDFs into the plot
 * folder, in the run's folder ([[runFolder]]), named for the model, never replacing a
 * file ([[freeNames]]). Figures that
 * fail are named in the result; the others are still made.
 *
 * @param units - the models (and comparison) to take.
 * @param root - the plot folder ([[plotRoot]]).
 * @param compilerSetting - the "latex compiler path" setting ([[findCompiler]]).
 * @param room - the cells of the note row; only the folder or the compiler's first
 *     complaint (data) is cut to fit it.
 * @returns what to tell the user.
 * @throws Error naming what is wrong: nothing to compile, no compiler (the message says
 *     to set the path), an unreadable archive, or every figure failed.
 */
export async function compilePlots(
    units: readonly PlotUnit[],
    root: string,
    compilerSetting: unknown,
    room = Number.POSITIVE_INFINITY,
): Promise<string> {
    const withPlots = units.filter((u) => u.tex.length > 0)
    if (withPlots.length === 0) throw new Error("no plots (.tex) to compile")
    const compiler = findCompiler(compilerSetting)
    if ("problem" in compiler) throw new Error(compiler.problem)
    let made = 0
    const failed: string[] = []
    for (const unit of withPlots) {
        await withTempFolder("compile", async (tmp) => {
            const names = await bring(unit, unit.tex, tmp)
            const done: [string, string][] = []
            for (const [i, name] of names.entries()) {
                const why = await compileOne(compiler.path, tmp, name)
                if (why !== undefined) {
                    failed.push(`${why} (${unit.name}/${name})`)
                    continue
                }
                const wanted = destinationName(unit, unit.tex[i] as string)
                done.push([
                    `${basename(name, ".tex")}.pdf`,
                    `${basename(wanted, ".tex")}.pdf`,
                ])
            }
            made += putFiles(tmp, runFolder(root, unit), done)
        })
    }
    if (made === 0) {
        const head = "no plot compiled: "
        throw new Error(head + truncate(failed[0] ?? "", restOf(room, head)))
    }
    if (failed.length > 0) {
        // the failures matter more than the folder: name the first one
        const head = `compiled ${plots(made)}, ${failed.length} failed: `
        return head + truncate(failed[0] ?? "", restOf(room, head))
    }
    const head = `compiled ${plots(made)} to `
    return head + truncateStart(root, restOf(room, head))
}
