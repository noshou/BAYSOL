// SPDX-License-Identifier: LGPL-3.0-or-later

// Models: the model files of a project, and the generated files written in the background.

import { lstatSync, mkdirSync, statSync } from "node:fs"
import { basename, join } from "node:path"
import {
    extractNamesSync,
    isSafeEntryName,
    type Locked,
    listEntries,
} from "../../core/archive.js"
import { entryNames, messageOf } from "../../core/file-system.js"
import { checkPath } from "../lists.js"
import {
    extractPack,
    type Pack,
    packAdd,
    packAddAsync,
    packChangeAsync,
    packFile,
    packNames,
    packProblem,
    packRemove,
    packState,
} from "../packs.js"
import { lockedIn } from "./project-folders.js"

// ========================================================================================
// 3. Models
// ========================================================================================

/**
 * The models of a project: the structure files (`.cif` or `.pdb`) in its `models.7z`
 * archive (`store/packs.ts`; `notes/models-7z.md`), or, for a project that has no archive
 * yet, in its old `models/` folder. A model is always a COPY of the user's file; it leaves
 * the list only by [[deleteModel]]. No archive, an empty one and a missing folder all mean
 * no models. The old folder is never changed or removed here.
 */

/** The file extensions a model may have, lower case, without the dot. */
const modelExtensions: ReadonlySet<string> = new Set(["cif", "pdb"])

/** The message for a copy that failed for a reason the checks could not see. */
const copyFailed = "could not copy the file!"

/**
 * The old `models/` folder of a project, read while the project has no `models.7z`.
 *
 * @param projectDir - the project's folder.
 * @returns `<project>/models`; it may not exist.
 */
export function modelsDir(projectDir: string): string {
    return join(projectDir, "models")
}

/**
 * Whether a file name has an extension a model may have.
 *
 * @param fileName - the name.
 * @returns the answer (case does not matter).
 */
export function accepted(fileName: string): boolean {
    const dot = fileName.lastIndexOf(".")
    return (
        dot >= 0 &&
        !fileName.includes("/") &&
        modelExtensions.has(fileName.slice(dot + 1).toLowerCase())
    )
}

/** The pack of the models: `models.7z`, and the `models/` folder it replaced. */
export const MODELS_PACK: Pack = {
    archive: "models.7z",
    folder: "models",
    accepts: accepted,
}

/** @returns the path of a project's `models.7z` (it may not exist). */
export const modelsArchive = (projectDir: string): string =>
    packFile(projectDir, MODELS_PACK)

/**
 * The names of the models of a project.
 *
 * @param projectDir - the project's folder.
 * @returns the `.cif` and `.pdb` files of its `models.7z` (the entry list, nothing is
 *     extracted), else of its `models/` folder, sorted without regard to case; empty when
 *     there are none, whether the archive and the folder are missing, empty or emptied.
 */
export function listModels(projectDir: string): string[] {
    return packNames(projectDir, MODELS_PACK)
}

/**
 * Why `models.7z` cannot be read (the models of the old folder are listed meanwhile).
 *
 * @returns a short sentence, `undefined` when the archive is fine or there is none.
 */
export const modelsProblem = (projectDir: string): string | undefined =>
    packProblem(projectDir, MODELS_PACK)

/**
 * Puts models into a folder (made if need be) under their names: extracted from
 * `models.7z` in one run of 7-Zip, or copied from the old folder.
 *
 * @param projectDir - the project's folder.
 * @param names - the models, as [[listModels]] gives them.
 * @param into - the folder.
 * @throws ArchiveError for a name the project has no model of, or a 7-Zip that is missing
 *     or fails.
 */
export function extractModels(
    projectDir: string,
    names: readonly string[],
    into: string,
): void {
    extractPack(projectDir, MODELS_PACK, names, into)
}

/** The model prompt takes only structure files. */
const ONLY_STRUCTURES = { accept: accepted, message: "only .cif and .pdb files" }

/**
 * What is wrong with a path as the file to add as a model.
 *
 * The checks run in this order: empty, not absolute, not there, a folder, the wrong
 * kind of file, not readable, name taken.
 *
 * @param path - the path typed.
 * @param existing - the names of the models there are.
 * @returns a short message (42 characters at most), or `undefined` if it is fine.
 */
export function modelPathProblem(
    path: string,
    existing: readonly string[],
): string | undefined {
    const problem = checkPath(path, 42, ONLY_STRUCTURES)
    if (problem !== undefined) return problem
    const lower = basename(path).toLowerCase()
    return existing.some((n) => n.toLowerCase() === lower)
        ? "a model with that name exists"
        : undefined
}

/**
 * Adds a copy of a file to the project's `models.7z` (made if need be, from the old
 * `models/` folder plus the file, which stays) under the same name, as one atomic
 * rewrite of the archive under its lock. The original is not touched and no model is
 * overwritten.
 *
 * @param projectDir - the project's folder.
 * @param path - the file to copy.
 * @returns the archive the model is in now.
 * @throws ProjectGoneError if the project's folder does not exist (it is not made);
 *     PackNameTaken if a model of that name is there; ArchiveError if 7-Zip is missing or
 *     fails; an error if the file cannot be read; the archive is then as it was.
 */
export function addModel(projectDir: string, path: string): string {
    const archive = modelsArchive(projectDir)
    return lockedIn(projectDir, archive, () => {
        packAdd(projectDir, MODELS_PACK, basename(path), path)
        return archive
    })
}

/**
 * The outcome of [[addModels]].
 *
 * @property copied - the names of the models added.
 * @property skipped - the paths left out, each with its reason.
 */
export type AddResult = {
    copied: string[]
    skipped: [path: string, reason: string][]
}

/**
 * Adds each of the files as [[addModel]] does; the ones that fail [[modelPathProblem]] (or
 * whose copy fails) are left out. A name that comes twice is added once (the first
 * wins). Nothing here throws.
 *
 * @param projectDir - the project's folder.
 * @param paths - the files.
 * @returns what was copied and what was skipped.
 */
export function addModels(projectDir: string, paths: readonly string[]): AddResult {
    const result: AddResult = { copied: [], skipped: [] }
    for (const path of paths) {
        const existing = [...listModels(projectDir), ...result.copied]
        let reason = modelPathProblem(path, existing)
        if (reason === undefined) {
            try {
                addModel(projectDir, path)
            } catch {
                reason = copyFailed
            }
        }
        if (reason === undefined) result.copied.push(basename(path))
        else result.skipped.push([path, reason])
    }
    return result
}

/**
 * Deletes a model, for good: only one that [[listModels]] lists, by its plain name (a path
 * is refused). The archive is rewritten without it and without the files generated
 * from it; the models of an old `models/` folder are packed without it first and the
 * folder is left as it was.
 *
 * @param projectDir - the project's folder.
 * @param modelName - the model's name.
 * @returns `true` if the model was deleted.
 */
export function deleteModel(projectDir: string, modelName: string): boolean {
    if (!listModels(projectDir).includes(modelName)) return false
    try {
        return lockedIn(projectDir, modelsArchive(projectDir), () =>
            packRemove(
                projectDir,
                MODELS_PACK,
                modelName,
                generatedOf(projectDir, modelName),
            ),
        )
    } catch {
        return false
    }
}

// ========================================================================================
// 4. Models written in the background, and the generated files
// ========================================================================================

/**
 * The files Julia generates from the models (the canonical `.pdb` of a `.cif`, the
 * `.pka` of PROPKA, the hydrogenated `<stem>_pH<pH>_<ff>_<method>.pdb` with its
 * `.balance`) are kept in `models.7z` under this folder name, so [[listModels]] (which
 * accepts no entry with a `/`) never shows them. See `notes/models-7z.md`.
 */
export const GENERATED_DIR = "generated"

/** The archive's entry of a generated file. */
const generatedEntry = (file: string): string => `${GENERATED_DIR}/${file}`

/** Whether an archive entry is a generated file. */
const isGeneratedEntry = (entry: string): boolean => entry.startsWith(`${GENERATED_DIR}/`)

/** The stem Julia keys its files by: a model's file name without the last extension. */
const stemOfModel = (file: string): string => {
    const dot = file.lastIndexOf(".")
    return dot > 0 ? file.slice(0, dot) : file
}

/**
 * Whether a generated file (its plain name) comes from the model with this stem: the
 * stem's own `.pdb` and `.pka`, or anything that starts `<stem>_` (pH, model and chain
 * variants). A stem that is a prefix of another model's takes that one's files too: the
 * price is a repeated hydrogenation, never a stale file.
 */
function generatedFrom(stem: string, file: string): boolean {
    return file === `${stem}.pdb` || file === `${stem}.pka` || file.startsWith(`${stem}_`)
}

/** The archive entries of the files generated from a model. */
function generatedOf(projectDir: string, modelName: string): string[] {
    const stem = stemOfModel(modelName)
    return [...generatedFiles(projectDir).keys()]
        .filter((file) => generatedFrom(stem, file))
        .map(generatedEntry)
}

/** What a [[Locked]] step of the models archive is: the project's lock on the file. */
const modelsLock =
    (projectDir: string): Locked =>
    (step) =>
        lockedIn(projectDir, modelsArchive(projectDir), step)

/** The generated files of a project: plain names, sizes (none without an archive). */
export function generatedFiles(projectDir: string): Map<string, number> {
    const found = new Map<string, number>()
    const archive = modelsArchive(projectDir)
    if (packState(projectDir, MODELS_PACK).kind !== "packed") return found
    for (const e of listEntries(archive))
        if (isGeneratedEntry(e.name))
            found.set(e.name.slice(GENERATED_DIR.length + 1), e.size)
    return found
}

/**
 * Puts the generated files of the project into `<into>/generated` (made, empty when there
 * are none), the folder to give Julia as its cache for the run.
 *
 * @returns that folder.
 * @throws ArchiveError for a 7-Zip that is missing or fails.
 */
export function extractGenerated(projectDir: string, into: string): string {
    const folder = join(into, GENERATED_DIR)
    mkdirSync(folder, { recursive: true })
    const names = [...generatedFiles(projectDir).keys()].map(generatedEntry)
    if (names.length > 0) extractNamesSync(modelsArchive(projectDir), names, into)
    return folder
}

/**
 * After a run: stores what Julia generated into `models.7z`, asynchronously. Takes the
 * regular files of the top of `folder` that the archive does not hold (or holds with
 * another size) and that come from a model the project still has; a project without
 * `models.7z` stores nothing (Julia used its normal cache).
 *
 * @param folder - the cache folder the run used ([[extractGenerated]] made it).
 * @returns how many files were stored.
 * @throws ArchiveError, ProjectGoneError, FileInUseError, as [[addModelsAsync]].
 */
export async function packGenerated(projectDir: string, folder: string): Promise<number> {
    const found = new Map<string, string>()
    for (const name of entryNames(folder)) {
        const path = join(folder, name)
        try {
            if (!lstatSync(path).isFile()) continue
        } catch {
            continue
        }
        if (name.includes(".tmp.") || !isSafeEntryName(generatedEntry(name))) continue
        found.set(name, path)
    }
    let stored = 0
    await packChangeAsync(
        projectDir,
        MODELS_PACK,
        (state) => {
            if (state.kind !== "packed") return undefined
            const held = generatedFiles(projectDir)
            const stems = state.names.map(stemOfModel)
            const add = new Map<string, string>()
            for (const [name, path] of found) {
                if (!stems.some((stem) => generatedFrom(stem, name))) continue
                if (held.get(name) === statSync(path).size) continue
                add.set(generatedEntry(name), path)
            }
            stored = add.size
            return add.size === 0 ? undefined : { add }
        },
        modelsLock(projectDir),
    )
    return stored
}

/**
 * [[addModels]] without blocking the screen: the files that pass [[modelPathProblem]] are
 * added in ONE background rewrite of `models.7z` (the writes of this process queue, the
 * archive's lock is held only for the final rename). A failed rewrite skips every file
 * of the batch with [[copyFailed]] (an [[ArchiveError]] says why in `problem`).
 *
 * @returns what was copied and skipped, as [[addModels]]; `problem` is the archive's
 *     error message when the rewrite failed.
 * @throws never.
 */
export async function addModelsAsync(
    projectDir: string,
    paths: readonly string[],
): Promise<AddResult & { problem?: string }> {
    const result: AddResult & { problem?: string } = { copied: [], skipped: [] }
    const files = new Map<string, string>()
    const existing = [...listModels(projectDir)]
    for (const path of paths) {
        const reason = modelPathProblem(path, [...existing, ...files.keys()])
        if (reason === undefined) files.set(basename(path), path)
        else result.skipped.push([path, reason])
    }
    if (files.size === 0) return result
    try {
        await packAddAsync(projectDir, MODELS_PACK, files, modelsLock(projectDir))
        result.copied.push(...files.keys())
    } catch (error) {
        result.problem = messageOf(error, copyFailed)
        for (const path of files.values()) result.skipped.push([path, copyFailed])
    }
    return result
}

/**
 * [[deleteModel]] without blocking the screen, and the files generated from the model go
 * with it (a model of the same name added later starts clean).
 *
 * @returns whether the model was deleted; `false` when it was not there or the archive
 *     could not be rewritten.
 * @throws never.
 */
export async function deleteModelAsync(
    projectDir: string,
    modelName: string,
): Promise<boolean> {
    try {
        return await packChangeAsync(
            projectDir,
            MODELS_PACK,
            (state) => {
                if (!state.names.includes(modelName)) return undefined
                const generated = generatedOf(projectDir, modelName)
                return { drop: [modelName, ...generated] }
            },
            modelsLock(projectDir),
        )
    } catch {
        return false
    }
}
