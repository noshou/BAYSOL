// SPDX-License-Identifier: LGPL-3.0-or-later

// Claim (the run folder, the input snapshot, the stale sweeps) and the output tail.

import { createHash } from "node:crypto"
import { mkdirSync, readFileSync, rmSync, symlinkSync } from "node:fs"
import { hostname } from "node:os"
import { join } from "node:path"
import { stripVTControlCharacters } from "node:util"
import { cacheDir, RUN_FLOW } from "../../core/environment.js"
import {
    copyOver,
    isFile,
    isFolder,
    withFileLock,
    writeAtomic,
    writeJson,
} from "../../core/file-system.js"
import { bufferFile } from "../buffer.js"
import { dataJsonFile, dataTsvFile } from "../data/data.js"
import { packState } from "../packs.js"
import {
    CLAIM_FILE,
    extractGenerated,
    extractModels,
    GENERATED_DIR,
    inProject,
    isoStamp,
    listProjects,
    liveRun,
    lockedIn,
    MODELS_PACK,
    markStaleRuns,
    modelsArchive,
    projectFile,
    RunInProgressError,
    runDirOf,
    settleRun,
    startLockName,
} from "../projects/projects.js"
import {
    copyReferences,
    modelReferencesFile,
    referencesArchive,
} from "../references/references.js"
import { modelSettingsFile, modelStem, settingsFile } from "../settings/settings.js"
import { RUN_FILES, runCacheFolder, runModelsFolder } from "./archive.js"
import { runStamp } from "./stamp.js"

// ========================================================================================
// 3. Claim
// ========================================================================================

/**
 * Starting a run, before any process exists: the NAME of the run folder, the CLAIM of it
 * (one locked step that scans for a live run and makes the folder, so two copies cannot
 * both win) and the SNAPSHOT of the inputs (Julia reads only that copy, so editing the
 * project during a run changes nothing). Rules: notes/run-design.md, "Concurrency".
 */

/**
 * A claimed run folder.
 *
 * @property id - its name (`runStamp`).
 * @property dir - the folder.
 */
export type ClaimedRun = { id: string; dir: string }

/**
 * Writes (renews) the claim marker of a run folder: this process, this host, now.
 *
 * @throws if the folder is gone.
 */
export function writeClaim(runDir: string): void {
    const claim = { pid: process.pid, host: hostname(), time: isoStamp(Date.now()) }
    writeAtomic(join(runDir, CLAIM_FILE), writeJson(claim), { createParents: false })
}

/**
 * Claims a new run folder of a project. Under the lock `<project>/runs/.start` it looks
 * for a live run and, if none, makes `runs/<name>/` with a NON-recursive `mkdir` (a taken
 * name tries the next millisecond) and leaves the claim marker, which keeps the folder
 * live until Julia writes its own `run.json`. The project must exist.
 *
 * @param now - the time in ms (the clock when left out; tests give a fixed one).
 * @throws [[RunInProgressError]] (`a run is in progress (pid N)`); `ProjectGoneError` for
 *     a project that is not there; [[FileInUseError]] if the lock stays taken for 3 s;
 *     Error if no free name is found in `claim.maxStampTries` milliseconds.
 */
export function claimRun(projectDir: string, now: number = Date.now()): ClaimedRun {
    return inProject(projectDir, () => {
        const runs = join(projectDir, "runs")
        try {
            mkdirSync(runs) // not recursive: a missing project is an error, not made again
        } catch (error) {
            if ((error as NodeJS.ErrnoException).code !== "EEXIST") throw error
        }
        return withFileLock(
            join(runs, startLockName),
            () => {
                const live = liveRun(projectDir)
                if (live !== undefined) throw new RunInProgressError(live.pid)
                const tries = RUN_FLOW.claim.maxStampTries
                for (let ms = Math.floor(now), n = 0; n < tries; ms++, n++) {
                    const id = runStamp(ms)
                    const dir = runDirOf(projectDir, id)
                    try {
                        mkdirSync(dir)
                    } catch (error) {
                        if ((error as NodeJS.ErrnoException).code === "EEXIST") continue
                        throw error
                    }
                    writeClaim(dir)
                    return { id, dir }
                }
                throw new Error("no free name for the run folder")
            },
            { createParents: false },
        )
    })
}

/** The files of a project the snapshot copies, in the order they are locked and copied. */
function snapshotFiles(projectDir: string): [string, string][] {
    return [
        [settingsFile(projectDir), RUN_FILES.settings],
        [bufferFile(projectDir), RUN_FILES.buffer],
    ]
}

/**
 * Copies the inputs of a run into its flat folder (reference fits as
 * `reference-fit-<file>`), each under the lock of its own file (`settings.json`,
 * `buffer.json`, then `data.tsv` outside `data.json`, the data writer's order), so a
 * save in another copy is waited for. A project without `settings.json` gets `{}` (the
 * defaults). `model-settings.json`, `model-references.json`, the reference curves
 * (`reference-fit.7z` or the old folder) and `project.json` are copied when present. The
 * models are not copied: Julia lists them in `models.json` when the run starts, except for
 * a project that keeps them in `models.7z` ([[stageModels]] writes that file).
 *
 * @throws if a file the run needs (`buffer.json`, `data.tsv`, `data.json`) is missing,
 *     [[FileInUseError]], `ProjectGoneError`.
 */
export function snapshotInputs(projectDir: string, runDir: string): void {
    const logs = runDir
    mkdirSync(logs, { recursive: true })
    for (const [from, name] of snapshotFiles(projectDir)) {
        lockedIn(projectDir, from, () => {
            if (isFile(from)) copyOver(from, join(logs, name))
            else if (name === RUN_FILES.settings) writeAtomic(join(logs, name), "{}\n")
            else throw new Error(`the project has no ${name}`)
        })
    }
    const tsv = dataTsvFile(projectDir)
    const json = dataJsonFile(projectDir)
    lockedIn(projectDir, [tsv, json], () => {
        for (const [from, name] of [
            [tsv, RUN_FILES.dataTable],
            [json, RUN_FILES.dataInfo],
        ] as const) {
            if (!isFile(from)) throw new Error(`the project has no ${name}`)
            copyOver(from, join(logs, name))
        }
    })
    // `project.json` (with the notes) travels with the run into its archive
    const project = projectFile(projectDir)
    lockedIn(projectDir, project, () => {
        if (isFile(project)) copyOver(project, join(logs, "project.json"))
    })
    // the optional inputs, under their own locks: per-model settings and reference curves
    const models = modelSettingsFile(projectDir)
    lockedIn(projectDir, models, () => {
        if (isFile(models)) copyOver(models, join(logs, RUN_FILES.modelSettings))
    })
    const modelReferences = modelReferencesFile(projectDir)
    lockedIn(projectDir, modelReferences, () => {
        if (isFile(modelReferences))
            copyOver(modelReferences, join(logs, RUN_FILES.modelReferences))
    })
    // the reference curves (`reference-fit.7z`, or the old folder) and the models
    // (extracted when the project keeps them in `models.7z`) under the archive's lock
    lockedIn(projectDir, referencesArchive(projectDir), () => {
        copyReferences(projectDir, logs)
    })
    stageModels(projectDir, runDir)
}

/** The names the run's own files use: a model may not take them (Julia's rule). */
const RESERVED_MODEL_NAMES: readonly string[] = ["run", "compare"]

/**
 * When the project keeps its models in `models.7z`, extracts them into the run's own
 * temporary folder ([[runModelsFolder]]) and writes the run's `models.json` with those
 * paths, which Julia keeps when it finds the file: so Julia reads the models as it always
 * did, a path to a file, and needs no 7-Zip. The entries follow Julia's own rule
 * (`_projectModels`): file names in byte order, the stem as the name, `-2`, `-3`, ... for
 * a taken stem or a name of the run's own files. A project without an archive is left to
 * Julia (the old `models/` folder).
 *
 * The same archive holds the files Julia generated in earlier runs (hydrogenated
 * structures, PROPKA output): they are extracted into the run's own cache folder
 * ([[runCache]]), which the launcher gives Julia as `BAYSOL_CACHE`, so a repeated run finds
 * them and the files of a new one are stored after the run ([[packGenerated]]). The
 * components Julia downloads stay in the shared cache: the folder holds a link to it.
 *
 * @param sharedCache - the shared cache folder, only asked for when the project is packed.
 *
 * @returns the folder the models were extracted into, `undefined` when there is none.
 * @throws ArchiveError (7-Zip missing or failing), ProjectGoneError, FileInUseError.
 */
export function stageModels(
    projectDir: string,
    runDir: string,
    sharedCache: () => string = cacheDir,
): string | undefined {
    const archive = modelsArchive(projectDir)
    return lockedIn(projectDir, archive, () => {
        const state = packState(projectDir, MODELS_PACK)
        if (state.kind !== "packed") return undefined
        const folder = runModelsFolder(runDir)
        rmSync(folder, { recursive: true, force: true })
        const names = [...state.names].sort()
        extractModels(projectDir, names, folder)
        const used = new Set<string>(RESERVED_MODEL_NAMES)
        const entries = names.map((file) => {
            const path = join(folder, file)
            const stem = modelStem(file)
            let name = stem
            for (let k = 2; used.has(name); k++) name = `${stem}-${k}`
            used.add(name)
            const bytes = readFileSync(path)
            return {
                name,
                path,
                size: bytes.length,
                sha256: createHash("sha256").update(bytes).digest("hex"),
            }
        })
        writeAtomic(join(runDir, RUN_FILES.models), `${JSON.stringify(entries, null, 2)}\n`)
        const cache = runCacheFolder(runDir)
        rmSync(cache, { recursive: true, force: true })
        linkComponents(extractGenerated(projectDir, cache), sharedCache())
        return folder
    })
}

/**
 * Links the component files Julia downloads (`components/` of its cache) to the shared
 * cache, so a run with its own cache folder does not fetch them again. Where a link
 * cannot be made (Windows without the right) Julia downloads them again.
 */
function linkComponents(cache: string, shared: string): void {
    try {
        const components = join(shared, "components")
        mkdirSync(components, { recursive: true })
        symlinkSync(components, join(cache, "components"), "dir")
    } catch {
        // no link: the components are fetched into this run's cache
    }
}

/**
 * @returns the cache folder of a run whose project keeps its models in `models.7z`
 *     ([[stageModels]] made it), `undefined` for the other projects (Julia then uses the
 *     shared cache).
 */
export function runCache(runDir: string): string | undefined {
    const folder = join(runCacheFolder(runDir), GENERATED_DIR)
    return isFolder(folder) ? folder : undefined
}

/** Removes the folders [[stageModels]] made for a run (the models are in the project). */
export function unstageModels(runDir: string): void {
    rmSync(runModelsFolder(runDir), { recursive: true, force: true })
    rmSync(runCacheFolder(runDir), { recursive: true, force: true })
}

/**
 * The startup sweep of every project ([[markStaleRuns]]). A project that cannot be swept
 * (a lock held, a folder gone) is skipped; the sweep never stops the program starting.
 */
export function markAllStaleRuns(projectsRoot: string): string[] {
    const changed: string[] = []
    for (const id of listProjects(projectsRoot)) {
        try {
            for (const run of markStaleRuns(join(projectsRoot, id)))
                changed.push(`${id}/${run}`)
        } catch {
            // a lock held for too long, a project that went away: the next one
        }
    }
    return changed
}

/**
 * Gives up a claimed run whose start failed before Julia ran: the folder stays (a run is
 * never deleted) marked `failed`; the caller writes the reason into `run.LOG`.
 */
export function abandonClaim(runDir: string): boolean {
    try {
        return settleRun(runDir, "failed")
    } catch {
        return false
    }
}

// ========================================================================================
// 4. Output tail
// ========================================================================================

/**
 * The live output of a run, as lines for the run screen. Julia's output is not fit as it
 * comes: a progress bar rewrites its line with a carriage return, and colour and cursor
 * codes are escapes. One small state per stream (stdout, stderr), the last lines of both.
 */

/** The state of one stream: the unfinished line, a `\r` just seen, an unfinished escape. */
type Channel = { pending: string; cr: boolean; carry: string }

/** An escape sequence cut short at the end of a chunk. */
// biome-ignore lint/suspicious/noControlCharactersInRegex: that is what is matched
const CUT_ESCAPE = /\x1b(?:\[[\x20-\x3f]*|\][^\x07\x1b]*)?$/

/** The columns a tab is shown as. */
const TAB = "    "

/** The last lines of the output of a process, cleaned for display. */
export class OutputTail {
    private readonly done: string[] = []
    private readonly channels: Channel[] = []

    constructor(private readonly max: number) {}

    /**
     * Takes a piece of a stream. A line ends at a newline; a carriage return not followed
     * by one sends the writing back to the line start (the next text replaces it); escape
     * sequences are dropped (one cut by the chunk's end waits for the next), a tab is
     * spaces, other control characters are dropped.
     *
     * @param channel - which stream (0 and 1: each has its own unfinished line).
     */
    feed(channel: number, chunk: string): void {
        this.channels[channel] ??= { pending: "", cr: false, carry: "" }
        const ch = this.channels[channel] as Channel
        let text = ch.carry + chunk
        ch.carry = CUT_ESCAPE.exec(text)?.[0] ?? ""
        text = stripVTControlCharacters(text.slice(0, text.length - ch.carry.length))
        for (const c of text) {
            if (c === "\n") {
                this.done.push(ch.pending)
                ch.pending = ""
                ch.cr = false
            } else if (c === "\r") ch.cr = true
            else if (c === "\t" || (c >= " " && c !== "\x7f")) {
                if (ch.cr) ch.pending = ""
                ch.cr = false
                ch.pending += c === "\t" ? TAB : c
            }
        }
        if (this.done.length > this.max) this.done.splice(0, this.done.length - this.max)
    }

    /** The lines so far: the finished ones, then each stream's unfinished line. */
    get lines(): string[] {
        const open = this.channels.map((c) => c.pending).filter((p) => p !== "")
        return [...this.done, ...open]
    }
}
