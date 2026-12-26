// SPDX-License-Identifier: GPL-3.0-or-later

// The reference of a project: `<project>/model-references.json`, which Julia reads
// (`{"*": {"tag", "software", "refChi2", "fit", "rescale"}}`).
//
// A project has ONE reference fit, the entry under the key `*` ([[PROJECT_REFERENCE_KEY]]):
// the curve (`fit`, a file of `reference-fit/`), the program that made it, the
// depositor's χ² and whether the curve is rescaled onto the measured one. The data screen
// edits it. The run draws that curve with the data and the MAP curve of EVERY model (with
// both χ², on the model's own figure and in the model's LOG) and alone in the comparison
// figure.
//
// The file is SPARSE: nothing set, no entry. Julia ignores any other key with a note. The
// columns and the units of the curve were chosen when it was imported into
// `reference-fit/`, so `fit` is only the name of that file.

import { join } from "node:path"
import {
    checkJsonFile,
    isDict,
    isFile,
    quarantine,
    readJson,
    writeAtomic,
    writeJson,
} from "../../core/file-system.js"
import { lockedIn } from "../projects/projects.js"

/**
 * The project's reference.
 *
 * @property tag - what the curve is called (`fit3_model1`).
 * @property software - the program that made it (`MultiFoXS 2-state`).
 * @property refChi2 - the depositor's χ² with its method (`MultiFoXS 2-state 0.79`).
 * @property fit - the file of `reference-fit/` that is the curve (`fit3.tsv`).
 * @property rescale - whether the curve is scaled onto the measured one (a normalized
 *     fit file).
 */
export type ModelReference = {
    tag: string
    software: string
    refChi2: string
    fit: string
    rescale: boolean
}

/** A reference with nothing set. */
export const EMPTY_MODEL_REFERENCE: ModelReference = {
    tag: "",
    software: "",
    refChi2: "",
    fit: "",
    rescale: false,
}

/** The longest any of the texts is (cells), so every screen can show it. */
export const MAX_REFERENCE_TEXT = 40

/** The key of the project's one reference in the file. */
export const PROJECT_REFERENCE_KEY = "*"

/** @returns the path of a project's `model-references.json`. */
export const modelReferencesFile = (projectDir: string): string =>
    join(projectDir, "model-references.json")

/** The JSON keys of an entry, by field. */
const jsonKey: Record<keyof ModelReference, string> = {
    tag: "tag",
    software: "software",
    refChi2: "refChi2",
    fit: "fit",
    rescale: "rescale",
}

/** @returns an entry as the file holds it: only what is set, in the JSON keys. */
function toEntry(ref: ModelReference): Record<string, unknown> {
    const out: Record<string, unknown> = {}
    for (const field of ["tag", "software", "refChi2", "fit"] as const)
        if (ref[field].trim() !== "") out[jsonKey[field]] = ref[field].trim()
    if (ref.rescale) out[jsonKey.rescale] = true
    return out
}

/** @returns an entry of the file as a [[ModelReference]]; what is not valid is unset. */
function fromEntry(entry: unknown): ModelReference {
    const ref = { ...EMPTY_MODEL_REFERENCE }
    if (!isDict(entry)) return ref
    for (const field of ["tag", "software", "refChi2", "fit"] as const) {
        const value = entry[jsonKey[field]]
        if (typeof value === "string") ref[field] = value
        else if (typeof value === "number") ref[field] = String(value)
    }
    ref.rescale = entry[jsonKey.rescale] === true
    return ref
}

/**
 * The shape problem of a `model-references.json` value. The key `*` must hold an object,
 * its texts must be text and `rescale` must be `true` or `false`.
 *
 * @returns the problem, or `undefined` when the value is fine.
 */
export function modelReferencesProblem(value: unknown): string | undefined {
    if (!isDict(value)) return "not an object"
    const entry = value[PROJECT_REFERENCE_KEY]
    if (entry === undefined) return undefined
    if (!isDict(entry)) return `"${PROJECT_REFERENCE_KEY}" must be an object`
    for (const field of ["tag", "software", "refChi2", "fit"] as const) {
        const text = entry[jsonKey[field]]
        if (text !== undefined && typeof text !== "string" && typeof text !== "number")
            return `${jsonKey[field]} must be text`
    }
    if (entry.rescale !== undefined && typeof entry.rescale !== "boolean")
        return "rescale must be true or false"
    return undefined
}

/**
 * Why the project's `model-references.json` cannot be used. A missing file has no
 * problem.
 *
 * @returns the notice that names the file and the reason, or `undefined`.
 */
export function modelReferencesNotice(projectDir: string): string | undefined {
    const checked = checkJsonFile(modelReferencesFile(projectDir))
    if (checked === undefined) return undefined
    const why =
        "problem" in checked ? checked.problem : modelReferencesProblem(checked.value)
    return why === undefined ? undefined : `model-references.json unusable: ${why}`
}

/**
 * The project's one reference, read without a lock (a screen's read; a save re-reads under
 * the lock). A missing or unreadable file gives all unset; [[modelReferencesNotice]]
 * says why.
 *
 * @returns the reference (all unset when it has none).
 */
export function projectReference(projectDir: string): ModelReference {
    const content = readJson(modelReferencesFile(projectDir), null)
    if (!isDict(content)) return { ...EMPTY_MODEL_REFERENCE }
    return fromEntry(content[PROJECT_REFERENCE_KEY])
}

/**
 * Saves the project's one reference under the lock of the file, inside the project, as the
 * file's only entry. A reference with nothing set leaves the file without an entry; nothing
 * is made when there is no file and nothing to put in it. A file that is not an object is
 * kept as `model-references.json.corrupt` and replaced.
 *
 * @throws ProjectGoneError, FileInUseError, or what the write throws.
 */
export function saveProjectReference(projectDir: string, ref: ModelReference): void {
    const file = modelReferencesFile(projectDir)
    lockedIn(projectDir, file, () => {
        const stored = readJson(file, undefined)
        if (stored !== undefined && !isDict(stored)) quarantine(file)
        const entry = toEntry(ref)
        const out: Record<string, unknown> = {}
        if (Object.keys(entry).length > 0) out[PROJECT_REFERENCE_KEY] = entry
        else if (!isFile(file)) return
        writeAtomic(file, writeJson(out), { createParents: false })
    })
}
