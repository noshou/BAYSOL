// SPDX-License-Identifier: GPL-3.0-or-later

// Run folders: the status, the liveness and the settling of the runs of a project.

import { hostname } from "node:os"
import { join } from "node:path"
import { RUN_FLOW } from "../../core/environment.js"
import {
    checkJsonFile,
    entryNames,
    isDict,
    isFile,
    isFolder,
    parseJson,
    readJson,
    withFileLock,
    writeAtomic,
    writeJson,
} from "../../core/file-system.js"
import {
    archivePath,
    compareRunNames,
    isCompanionArchive,
    readRunText,
    runExists,
} from "../run/run.js"

// ========================================================================================
// 1. Run folder: status, liveness, settle
// ========================================================================================

/**
 * The runs of a project, named by their start time. While it goes a run is a flat folder
 * that Julia fills (the TUI claims it):
 *
 *     <project>/runs/<run name>/run.json   {"status": "running" | "done" | "failed" |
 *                                        "aborted", ...}
 *                               run.LOG, <model>.xlsx, ... (no subfolders)
 *
 * once over, the TUI packs it into ONE `<project>/runs/<run name>.7z` and removes the
 * folder. `runs/` is made by a run, not by a new project ([[hasRuns]]). Nothing here
 * deletes or overwrites a run.
 */

/** The folder of a project that holds its runs. */
const runsFolder = "runs"

/** The file of a run folder that says how the run ended. */
const runFileName = "run.json"

/**
 * How a run stands, as `run.json` says. `interrupted` is never written by Julia: it is
 * what a `running` run becomes when nobody is running it any more (see [[markStaleRuns]]).
 */
export type RunStatus = "running" | "done" | "failed" | "aborted" | "interrupted"

/** The statuses a `run.json` may hold; anything else reads as unknown. */
const statuses: readonly string[] = ["running", "done", "failed", "aborted", "interrupted"]

/** The lock file of a project's runs folder that serializes claims and sweeps. */
export const startLockName = ".start"

/**
 * The marker a starter leaves in a run folder it has claimed until Julia writes its own
 * `run.json` (loading can take a minute): `{pid, host, time}`, renewed while it waits.
 * The folder counts as live meanwhile, so a second start is refused.
 */
export const CLAIM_FILE = ".claim"

/**
 * The names of the runs of a project.
 *
 * @returns the folders and `<name>.7z` archives under `runs/` (not the dot-names, which
 *     are locks), each run once, oldest first ([[compareRunNames]]); empty if none.
 */
export function runIds(projectDir: string): string[] {
    const dir = join(projectDir, runsFolder)
    const ext = RUN_FLOW.archive.extension
    const ids = new Set<string>()
    for (const name of entryNames(dir)) {
        // a name with a dot in front is a lock (`.start.lock`), never a run
        if (name.startsWith(".")) continue
        if (isFolder(join(dir, name))) ids.add(name)
        else if (
            name.endsWith(ext) &&
            name.length > ext.length &&
            !isCompanionArchive(name) &&
            isFile(join(dir, name))
        )
            ids.add(name.slice(0, -ext.length))
    }
    return [...ids].sort(compareRunNames)
}

/** Whether a project has at least one run folder. */
export function hasRuns(projectDir: string): boolean {
    return runIds(projectDir).length > 0
}

/**
 * How one run ended, from its `run.json`.
 *
 * @returns the status, or `undefined` when the file is missing, unreadable or says
 *     something else.
 */
export function runStatus(projectDir: string, id: string): RunStatus | undefined {
    const status = readRunObject(join(projectDir, runsFolder, id))?.status
    return typeof status === "string" && statuses.includes(status)
        ? (status as RunStatus)
        : undefined
}

/** The folder of a run. */
export function runDirOf(projectDir: string, id: string): string {
    return join(projectDir, runsFolder, id)
}

/** The error of a start or a deletion refused because a run is live. */
export class RunInProgressError extends Error {
    constructor(readonly pid: number) {
        super(`a run is in progress (pid ${pid})`)
    }
}

/**
 * The JSON object in a file.
 *
 * @returns the object, or `undefined` when the file is missing, unreadable or no object.
 */
function readObject(file: string): Record<string, unknown> | undefined {
    const value = readJson<undefined>(file, undefined)
    return isDict(value) ? value : undefined
}

/** The `run.json` of a run: the plain file of its folder, else the one in its archive.
 *
 * @returns the object, or `undefined` when the run has none or it is unreadable.
 */
export function readRunObject(runDir: string): Record<string, unknown> | undefined {
    const plain = readObject(join(runDir, runFileName))
    if (plain !== undefined || !isFile(archivePath(runDir))) return plain
    try {
        const value: unknown = JSON.parse(readRunText(runDir, runFileName))
        return isDict(value) ? value : undefined
    } catch {
        return undefined
    }
}

/**
 * The shape problem of a `run.json` value. It must be an object with a known `status`
 * and, when it has one, a `models` list.
 *
 * @returns the problem, or `undefined` when the value is fine.
 */
export function runJsonProblem(value: unknown): string | undefined {
    if (!isDict(value)) return "not an object"
    if (typeof value.status !== "string" || !statuses.includes(value.status))
        return `status must be one of ${statuses.join(", ")}`
    if (value.models !== undefined && !Array.isArray(value.models))
        return "models must be a list"
    return undefined
}

/**
 * Why the `run.json` of a run cannot be used. A run with no `run.json` has no problem.
 *
 * @returns the reason (`not valid JSON`, `not an object`, ...), or `undefined`.
 */
export function runFileProblem(runDir: string): string | undefined {
    const checked = checkJsonFile(join(runDir, runFileName))
    if (checked !== undefined)
        return "problem" in checked ? checked.problem : runJsonProblem(checked.value)
    if (!isFile(archivePath(runDir))) return undefined
    let text: string
    try {
        text = readRunText(runDir, runFileName)
    } catch {
        return undefined // the archive does not hold it: nothing to check
    }
    try {
        return runJsonProblem(parseJson(text))
    } catch {
        return "not valid JSON"
    }
}

/**
 * A run as the lists read it: its name, path and `run.json` object.
 *
 * @property id - the run's name.
 * @property dir - the run's path: its folder when it has one, else where it would be (the
 *     archive is `<dir>.7z`).
 * @property json - the `run.json` object, `undefined` when missing or unreadable.
 * @property problem - why the `run.json` is damaged (see [[runFileProblem]]), if it is.
 */
export type RunEntry = {
    id: string
    dir: string
    json: Record<string, unknown> | undefined
    problem: string | undefined
}

/**
 * The runs of a project, newest first, each with its `run.json` read (shared by the run
 * list and the `open runs` list).
 *
 * @returns one entry per run still there when read (one deleted since the listing is
 *     skipped).
 */
export function newestRuns(projectDir: string): RunEntry[] {
    const entries: RunEntry[] = []
    for (const id of runIds(projectDir).reverse()) {
        const dir = runDirOf(projectDir, id)
        if (!runExists(dir)) continue // deleted since `runIds` looked
        entries.push({ id, dir, json: readRunObject(dir), problem: runFileProblem(dir) })
    }
    return entries
}

/** The time of a `yyyy-MM-ddTHH:mm:ssZ` string, the way Julia writes times. */
function isoTime(text: unknown): number | undefined {
    if (typeof text !== "string" || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/.test(text))
        return undefined
    const t = Date.parse(text)
    return Number.isNaN(t) ? undefined : t
}

/** A time as Julia writes it. */
export function isoStamp(ms: number): string {
    return `${new Date(ms).toISOString().slice(0, 19)}Z`
}

/** Whether a process with this id exists here (one of another user, EPERM, exists too). */
function pidExists(pid: number): boolean {
    try {
        process.kill(pid, 0)
        return true
    } catch (error) {
        return (error as NodeJS.ErrnoException).code === "EPERM"
    }
}

/** Whether a time is recent enough for a heartbeat. */
const fresh = (time: number | undefined, now: number): boolean =>
    time !== undefined && now - time < RUN_FLOW.liveness.staleSeconds * 1000

/**
 * The pid of a live run (Julia's rule exactly): its `run.json` says `running`, the
 * heartbeat is under a minute old and, on this host, its process exists. A folder with no
 * `run.json` yet but a fresh claim of a living starter is live too.
 *
 * @returns the pid (0 when it is not known), or `undefined` when the run is not live.
 */
export function livePid(runDir: string, now: number = Date.now()): number | undefined {
    const json = readObject(join(runDir, runFileName))
    if (json !== undefined && json.status !== "running") return undefined
    const record = json ?? readObject(join(runDir, CLAIM_FILE))
    if (record === undefined) return undefined
    if (!fresh(isoTime(json ? record.heartbeat : record.time), now)) return undefined
    const pid = Number.isInteger(record.pid) ? (record.pid as number) : undefined
    if (pid !== undefined && record.host === hostname() && !pidExists(pid)) return undefined
    return pid ?? 0
}

/** The live run of a project, if there is one (a project has at most one). */
export function liveRun(
    projectDir: string,
    now: number = Date.now(),
): { id: string; pid: number } | undefined {
    for (const id of runIds(projectDir)) {
        const pid = livePid(runDirOf(projectDir, id), now)
        if (pid !== undefined) return { id, pid }
    }
    return undefined
}

/**
 * Refuses when a run of the project is live.
 *
 * @throws [[RunInProgressError]] (`a run is in progress (pid N)`).
 */
export function assertNoLiveRun(projectDir: string): void {
    const live = liveRun(projectDir)
    if (live !== undefined) throw new RunInProgressError(live.pid)
}

/**
 * Gives a run that is no longer going its final status, by an atomic replace of
 * `run.json` under its lock. The status changes only if it is `running` when read again
 * under the lock, and with `ifStale` only if the run is not live, so a live run of
 * another copy is never touched. A folder with no `run.json` (a start that never got to
 * Julia) gets a small one.
 *
 * @param options - `ifStale`: leave a live run alone (the startup sweep); without it the
 *     caller knows the run is over (its own child has exited).
 * @throws FileInUseError if another copy holds the lock of `run.json` for 3 s.
 */
export function settleRun(
    runDir: string,
    status: RunStatus,
    options: { ifStale?: boolean } = {},
): boolean {
    const file = join(runDir, runFileName)
    return withFileLock(
        file,
        () => {
            const json = readObject(file)
            const ended = isoStamp(Date.now())
            if (json !== undefined) {
                if (json.status !== "running") return false
                if (options.ifStale && livePid(runDir) !== undefined) return false
                writeAtomic(
                    file,
                    writeJson({ ...json, status, ended: json.ended ?? ended }),
                    { createParents: false },
                )
                return true
            }
            const claim = readObject(join(runDir, CLAIM_FILE))
            // no file and no claim is no run of ours: not a folder to name a status for
            if (options.ifStale && (claim === undefined || livePid(runDir) !== undefined))
                return false
            const started = isoTime(claim?.time) === undefined ? ended : claim?.time
            writeAtomic(
                file,
                writeJson({ schema: 1, status, ui: "tui", started, ended }),
                { createParents: false },
            )
            return true
        },
        { createParents: false },
    )
}

/**
 * The startup sweep for one project: every `running` run that is not live (Julia killed,
 * reboot, starter died) becomes `interrupted`. It runs under the project's `.start` lock,
 * so it never meets a folder in the middle of being claimed.
 *
 * @throws FileInUseError if a lock stays taken for 3 s.
 */
export function markStaleRuns(projectDir: string): string[] {
    const runs = join(projectDir, runsFolder)
    if (!isFolder(runs)) return []
    return withFileLock(
        join(runs, startLockName),
        () =>
            runIds(projectDir).filter((id) =>
                settleRun(runDirOf(projectDir, id), "interrupted", { ifStale: true }),
            ),
        { createParents: false },
    )
}
