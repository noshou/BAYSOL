// SPDX-License-Identifier: GPL-3.0-or-later

// Project folders: creating, naming, listing and deleting the projects.

import { lstatSync, mkdirSync, rmSync } from "node:fs"
import { basename, join } from "node:path"
import { ensureDir, projectsRoot } from "../../core/environment.js"
import {
    entryNames,
    isDict,
    isFile,
    isFolder,
    ParentMissingError,
    readJson,
    sortNoCase,
    UnusableFileError,
    withFileLock,
    writeAtomic,
    writeJson,
} from "../../core/file-system.js"
import { NAME_BLANK, tooLong } from "../../core/terminal.js"
import { type Note, notesProblem, storedNotes } from "../notes.js"
import { assertNoLiveRun, startLockName } from "./run-folders.js"

// ========================================================================================
// 2. Projects
// ========================================================================================

/**
 * The projects: one folder each in the `projects` folder, named by its id. A folder is a
 * project when its `project.json` says so. Anything else there is left alone, but its name
 * stays taken. A new project gets a copy of the global `settings.json`.
 *
 * A name is new without regard to case. It uses letters, digits, `.`, `_` and `-`, starts
 * with a letter or digit, is at most 40 characters, and is not a Windows device name.
 */

/**
 * A project the user is working in.
 *
 * @property id - the project's name (also its folder's name).
 * @property dir - the project's folder.
 */
export type ProjectRef = { id: string; dir: string }

/** The most characters a project name may have. */
const maxName = 40

/** The name of the file that makes a folder a project. */
const projectFileName = "project.json"

/**
 * The `project.json` of a project folder (id, creation time and the notes).
 *
 * @param projectDir - the project's folder.
 * @returns its path; the file may be missing.
 */
export function projectFile(projectDir: string): string {
    return join(projectDir, projectFileName)
}

/** Names a Windows file system keeps for devices, whatever the extension. */
const reserved: ReadonlySet<string> = new Set([
    "con",
    "prn",
    "aux",
    "nul",
    ...[1, 2, 3, 4, 5, 6, 7, 8, 9].flatMap((n) => [`com${n}`, `lpt${n}`]),
])

/** What a name may be made of: the characters every file system takes. */
const nameCharacters = /^[A-Za-z0-9._-]+$/

/** What a name must start with. */
const nameStart = /^[A-Za-z0-9]/

/** The message of a name that is taken by a project or by anything else in the folder. */
const takenMessage = "that project already exists!"

/** The message of a name that is taken by a folder with a `project.json` of no use. */
const brokenMessage = "that name is taken by a broken project folder!"

/**
 * What is wrong with `id` as the name of a new project, as a short message (the main
 * menu has room for 29 characters; the broken-folder one is longer). The checks run in
 * order: empty, too long, characters, first character, trailing dot, reserved name,
 * taken by a broken project folder, taken.
 *
 * @param existing - every name already in the projects folder, projects or not.
 * @param broken - the names of the folders that have a `project.json` that cannot be
 *     used ([[brokenNames]]): they are neither listed nor free.
 */
export function projectNameProblem(
    id: string,
    existing: readonly string[],
    broken: readonly string[] = [],
): string | undefined {
    const lower = id.toLowerCase()
    const same = (names: readonly string[]) => names.some((n) => n.toLowerCase() === lower)
    if (id.trim() === "") return NAME_BLANK
    if (id.length > maxName) return tooLong("name", maxName)
    if (!nameCharacters.test(id)) return "use only a-z 0-9 . _ -"
    if (!nameStart.test(id)) return "start with a letter or digit"
    if (id.endsWith(".")) return "must not end with a dot"
    if (reserved.has(lower.split(".")[0] ?? "")) return "reserved name, pick another"
    if (same(broken)) return brokenMessage
    if (same(existing)) return takenMessage
    return undefined
}

/**
 * What a `project.json` holds.
 *
 * @property id - the project's name, the same as its folder's.
 * @property created - the time it was made (ISO 8601, UTC), if the file says.
 * @property notes - the project's notes ([[Note]]), if valid; invalid ones still open
 *     the project, and [[readProjectNotes]] tells what is wrong.
 */
export type ProjectInfo = {
    id: string
    created?: string
    notes?: Note[]
}

/**
 * The `project.json` of a project folder.
 *
 * @returns what it holds, or `undefined` if the folder is not a project: no such file,
 *     text that is not JSON, not an object, or an `id` that is not the folder's name.
 */
export function readProject(dir: string): ProjectInfo | undefined {
    const file = join(dir, projectFileName)
    if (!isFile(file)) return undefined
    const info = readJson<undefined>(file, undefined)
    if (!isDict(info)) return undefined
    if (info.id !== basename(dir)) return undefined
    const created = info.created
    const ok = notesProblem(info.notes) === undefined
    const notes = ok ? (info.notes as Note[] | undefined) : undefined
    return {
        id: info.id,
        ...(typeof created === "string" && { created }),
        ...(notes !== undefined && { notes }),
    }
}

/**
 * The notes of a project, from its `project.json`.
 *
 * @param projectDir - the project's folder.
 * @returns the notes, empty for none.
 * @throws UnusableFileError (kind `project`) when the file has notes that
 *     [[notesProblem]] refuses (the file is left alone) or is not a project's.
 */
export function readProjectNotes(projectDir: string): Note[] {
    const info = readJson<undefined>(join(projectDir, projectFileName), undefined)
    if (!isDict(info) || info.id !== basename(projectDir))
        throw new UnusableFileError("project.json unusable", "project")
    const why = notesProblem(info.notes)
    if (why !== undefined) throw new UnusableFileError(why, "project")
    return Array.isArray(info.notes) ? (info.notes as Note[]) : []
}

/**
 * Writes the notes of a project into its `project.json` (other keys kept) atomically,
 * under the file's lock. An empty list takes the `notes` key off.
 *
 * @param projectDir - the project's folder.
 * @param notes - the notes; they must keep the rules of [[notesProblem]].
 * @throws UnusableFileError (kind `project`) for notes that break the rules or a file that
 *     is not a project's (nothing is written); ProjectGoneError when the folder is gone.
 */
export function writeProjectNotes(projectDir: string, notes: readonly Note[]): void {
    const stored = storedNotes(notes)
    const why = notesProblem(stored)
    if (why !== undefined) throw new UnusableFileError(why, "project")
    const file = join(projectDir, projectFileName)
    inProject(projectDir, () =>
        withFileLock(
            file,
            () => {
                const info = readJson<undefined>(file, undefined)
                if (!isDict(info) || info.id !== basename(projectDir))
                    throw new UnusableFileError("project.json unusable", "project")
                const { notes: _old, ...rest } = info
                writeAtomic(
                    file,
                    writeJson({ ...rest, ...(stored !== undefined && { notes: stored }) }),
                    { createParents: false },
                )
            },
            { createParents: false },
        ),
    )
}

/**
 * The names of the folders of a projects folder that have a `project.json` that cannot
 * be used ([[readProject]]): [[listProjects]] hides them, but their names are taken.
 */
export function brokenNames(root: string): string[] {
    return entryNames(root).filter((name) => {
        const dir = join(root, name)
        return isFolder(dir) && isFile(join(dir, projectFileName)) && !readProject(dir)
    })
}

/**
 * The notice for the projects that [[listProjects]] hides because their `project.json`
 * cannot be used, so that a damaged file is named and not just missing from the list.
 *
 * @param root - the projects folder.
 * @returns the notice, or `undefined` if every project folder is fine.
 */
export function damagedProjectsNotice(root: string): string | undefined {
    const names = brokenNames(root)
    return names.length === 0
        ? undefined
        : `project.json unusable, not listed: ${names.join(", ")}`
}

/**
 * The ids of the projects in a projects folder.
 *
 * @returns the ids, sorted without regard to case; empty if there is none.
 */
export function listProjects(root: string): string[] {
    const projects = entryNames(root).filter((name) => {
        const dir = join(root, name)
        return isFolder(dir) && readProject(dir) !== undefined
    })
    return sortNoCase(projects)
}

/**
 * The error of a write into a project whose folder is gone (another copy deleted it).
 * Nothing is made then, so a write never brings it back as a broken folder.
 */
export class ProjectGoneError extends ParentMissingError {
    constructor(readonly projectDir: string) {
        super(projectDir)
        this.message = `project ${basename(projectDir)} no longer exists`
    }
}

/**
 * Runs a write inside a project's folder, which must exist already. Use
 * `createParents: false` ([[FolderOptions]]) for the folders the work makes itself.
 *
 * @throws [[ProjectGoneError]] if the folder is not there before the work or goes
 *     missing during it; whatever `fn` throws.
 */
export function inProject<T>(projectDir: string, fn: () => T): T {
    if (!isFolder(projectDir)) throw new ProjectGoneError(projectDir)
    try {
        return fn()
    } catch (error) {
        const gone =
            error instanceof ParentMissingError ||
            (error as NodeJS.ErrnoException).code === "ENOENT"
        if (gone && !isFolder(projectDir)) throw new ProjectGoneError(projectDir)
        throw error
    }
}

/** [[inProject]] around the files' locks (nested, in order, never making parents). */
export function lockedIn<T>(projectDir: string, files: string | string[], fn: () => T): T {
    const options = { createParents: false }
    const locked = (rest: string[]): T =>
        rest.length === 0
            ? fn()
            : withFileLock(rest[0], () => locked(rest.slice(1)), options)
    return inProject(projectDir, () => locked([files].flat()))
}

/**
 * The error of a name that is not valid or is taken.
 *
 * @param reason - what [[projectNameProblem]] says, short enough for the main menu.
 */
export class InvalidNameError extends Error {
    constructor(
        readonly reason: string,
        readonly id: string,
    ) {
        super(reason)
    }
}

/**
 * What [[createProject]] leaves to the settings module.
 *
 * @property prepareGlobal - makes and checks the global `settings.json` before anything
 *     is made (it may throw: then no project is made).
 * @property copySettings - copies the global `settings.json` into the folder it is given
 *     as the project's own (it may throw: the half-made project is removed).
 */
export type CreateHooks = {
    prepareGlobal: () => void
    copySettings: (projectDir: string) => void
}

/**
 * Makes a project: its folder, its `project.json` and, through the hook, a copy of the
 * global settings.
 *
 * @throws [[InvalidNameError]] if the name is not valid or is taken, and anything the
 *     hooks throw. A half-made project is removed again (only the folder this call made).
 */
export function createProject(
    appRoot: string,
    id: string,
    hooks: CreateHooks,
    now: Date = new Date(),
): string {
    const root = ensureDir(projectsRoot(appRoot))
    const problem = projectNameProblem(id, entryNames(root), brokenNames(root))
    if (problem !== undefined) throw new InvalidNameError(problem, id)
    const dir = join(root, id)
    hooks.prepareGlobal()
    try {
        mkdirSync(dir)
    } catch {
        throw new InvalidNameError(takenMessage, id)
    }
    try {
        writeAtomic(
            join(dir, projectFileName),
            writeJson({ id, created: now.toISOString() }),
        )
        hooks.copySettings(dir)
        return dir
    } catch (error) {
        rmSync(dir, { recursive: true, force: true })
        throw error
    }
}

/**
 * Deletes a project's folder and everything in it, for good, unless a check fails: the
 * id is a valid project name (so no path), the folder is a real directory (not a link)
 * directly below `<root>/projects`, it is a project (readable `project.json`, same id),
 * and no run is live (checked under the lock that claims a run, so none starts before
 * the removal).
 *
 * @throws [[RunInProgressError]] (`a run is in progress (pid N)`) for a live run; Error
 *     with a clear message when a check fails; nothing is deleted then. A folder already
 *     gone is not an error.
 */
export function deleteProject(appRoot: string, id: string): void {
    if (id === "" || !nameCharacters.test(id) || !nameStart.test(id))
        throw new Error(`not a project name: "${id}"`)
    const dir = join(projectsRoot(appRoot), id)
    let stat: ReturnType<typeof lstatSync>
    try {
        stat = lstatSync(dir)
    } catch (error) {
        if ((error as NodeJS.ErrnoException).code === "ENOENT") return
        throw error
    }
    if (stat.isSymbolicLink()) throw new Error(`${id} is a link, not a project folder`)
    if (!stat.isDirectory()) throw new Error(`${id} is not a folder`)
    if (readProject(dir)?.id !== id) throw new Error(`${id} is not a valid project`)
    // a live run protects its project; the check shares the lock that claims a run, so a
    // run cannot be started between the check and the removal
    const runs = join(dir, "runs")
    if (isFolder(runs))
        withFileLock(
            join(runs, startLockName),
            () => {
                assertNoLiveRun(dir)
                rmSync(dir, { recursive: true, force: true })
            },
            { createParents: false },
        )
    else rmSync(dir, { recursive: true, force: true })
}
