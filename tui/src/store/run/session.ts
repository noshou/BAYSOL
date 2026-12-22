// SPDX-License-Identifier: GPL-3.0-or-later

// Session: the Julia child process of one run, its phases, and the quit and kill hooks.

import { type ChildProcess, spawn } from "node:child_process"
import { appendFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import {
    bundleProgram,
    cacheDir,
    RUN_FLOW,
    readSystem,
    repoRoot,
} from "../../core/environment.js"
import { messageOf } from "../../core/file-system.js"
import { settleWrites } from "../packs.js"
import { packGenerated, runStatus, settleRun } from "../projects/projects.js"
import { packRun } from "./archive.js"
import {
    abandonClaim,
    claimRun,
    OutputTail,
    runCache,
    snapshotInputs,
    unstageModels,
    writeClaim,
} from "./claim-and-output.js"
import { briefError, firstErrorLine, readLogText } from "./logs.js"
import { groupAlive, signalGroup } from "./process-group.js"
import { type Stages, stagesAfter } from "./stages.js"
import { machineThreads } from "./threads.js"
import { closeAllWarmUps, type WarmSpawner, WarmUp } from "./warm-up.js"

// ========================================================================================
// 5. Session
// ========================================================================================

/**
 * One run of a project, from the claimed folder to its end: the snapshot, the Julia child,
 * the live output, the end, and the abort. Julia knows nothing of this program. The screen
 * only watches a [[RunSession]].
 */

/** What the run is doing: runs, is stopped, is packed (`run/archive.ts`), or is over. */
export type RunPhase = "running" | "aborting" | "packing" | "done" | "failed" | "aborted"

/** Whether a phase is an end: the run is over. */
export const isEnd = (phase: RunPhase): boolean =>
    phase === "done" || phase === "failed" || phase === "aborted"

/**
 * What a screen shows of a run. A new object for every change, so it can be compared.
 *
 * @property id - the run's name (its stamp).
 * @property project - the project's name.
 * @property phase - see [[RunPhase]].
 * @property lines - the tail of the output, oldest first.
 * @property startedMs - when it was started (ms since 1970).
 * @property endedMs - when the child ended (`undefined` while it runs).
 * @property note - something to tell the user (a failed start).
 * @property stages - where the scaffold chain is (absent: no scaffold model runs).
 */
export type RunView = {
    readonly id: string
    readonly project: string
    readonly phase: RunPhase
    readonly lines: readonly string[]
    readonly startedMs: number
    readonly endedMs: number | undefined
    readonly note: string | undefined
    readonly stages?: Stages | undefined
}

/**
 * What a launcher needs to start the child.
 *
 * @property projectDir - the project's folder.
 * @property runDir - the claimed run folder.
 * @property temperature - the buffer's temperature, °C.
 * @property cache - the run's own cache folder (`BAYSOL_CACHE`), absent: the shared one.
 */
export type LaunchSpec = {
    projectDir: string
    runDir: string
    temperature: number
    cache?: string
}

/**
 * Starts the process that fits the project: a child with three pipes in a process group
 * of its own (`detached`), so the abort can signal the group. The real one starts Julia
 * ([[juliaLauncher]]); the tests give a script.
 */
export type Launcher = (spec: LaunchSpec) => ChildProcess

/**
 * What Julia runs: the package `BAYSOLRun` (`tui/julia`; in a packaged run it is part of
 * the sysimage, so nothing is compiled at start). The values are `ARGS[1..3]` (project,
 * temperature, run folder), never spliced into the code.
 */
const juliaProgram =
    "using BAYSOLRun; BAYSOLRun.runProject(ARGS[1]; temperature = parse(Float64, " +
    "ARGS[2]), ui = :tui, runDir = ARGS[3])"

/** The Julia program to start: the `JULIA` environment variable, else `julia`. */
export function juliaCommand(env: Record<string, string | undefined>): string {
    const named = (env.JULIA ?? "").trim()
    return named === "" ? "julia" : named
}

/**
 * The arguments of the Julia child: no start-up file, no colour codes, the threads of
 * `assets/data/run_flow.json`, the environment of the package `BAYSOLRun` (`tui/julia`
 * of a checkout), then `-e` the program and its three values (project, temperature,
 * run folder).
 *
 * @param root - the package folder, or `undefined` (packaged: the sysimage holds BAYSOL and
 *     `BAYSOLRun`, and the launcher chose the environment).
 */
export function juliaArgs(
    spec: LaunchSpec,
    root: string | undefined,
    threads: string,
): string[] {
    return [
        "--startup-file=no",
        "--color=no",
        `--threads=${threads}`,
        ...(root === undefined ? [] : [`--project=${join(root, "tui", "julia")}`]),
        "-e",
        juliaProgram,
        spec.projectDir,
        String(spec.temperature),
        spec.runDir,
    ]
}

let traceCount = 0

/**
 * The `--trace-compile` flag of a Julia child when `BAYSOL_TRACE_COMPILE` names a folder
 * (the packaging build records what the TUI tests make Julia compile): one file per child.
 * With it, `BAYSOL_JULIA_TARGET` names the code target of the child, so that a traced run
 * gives the same numbers on every processor.
 */
export function traceFlag(
    env: Record<string, string | undefined>,
    pid: number,
): string[] {
    const dir = env.BAYSOL_TRACE_COMPILE
    if (!dir) return []
    traceCount += 1
    const target = env.BAYSOL_JULIA_TARGET
    return [
        ...(target ? [`--cpu-target=${target}`] : []),
        `--trace-compile=${join(dir, `tui-${pid}-${traceCount}.jl`)}`,
    ]
}

/**
 * The threads of a run: `BAYSOL_THREADS` (the setup wizard's choice), else the pattern of
 * `run_flow.json` (`auto,1`). `auto` becomes [[machineThreads]], so the number follows the
 * machine at the time of the run.
 */
function juliaThreads(): string {
    const auto = String(machineThreads())
    return process.env.BAYSOL_THREADS || RUN_FLOW.julia.threads.replace("auto", auto)
}

/**
 * The real launcher: `julia ... -e 'using BAYSOLRun; BAYSOLRun.runProject(...)'` in its own
 * process group, with this program's cache folder and three pipes.
 *
 * @returns the child. A Julia that cannot be started arrives as its `error` event.
 */
export const juliaLauncher: Launcher = (spec) => {
    const packaged = bundledCommand(process.env, spec)
    const [command, args] = packaged ?? [
        juliaCommand(process.env),
        [
            ...traceFlag(process.env, process.pid),
            ...juliaArgs(spec, repoRoot(), juliaThreads()),
        ],
    ]
    return spawn(command, args, {
        detached: true,
        windowsHide: true,
        stdio: ["pipe", "pipe", "pipe"],
        env: {
            ...process.env,
            BAYSOL_CACHE: spec.cache ?? cacheDir(),
            ...(packaged ? { JULIA_NUM_THREADS: juliaThreads() } : {}),
        },
    })
}

/** The `baysol` executable of the bundle (`BAYSOL_BUNDLE`), or `undefined` without one. */
function bundledExe(env: Record<string, string | undefined>): string | undefined {
    const bundle = env.BAYSOL_BUNDLE
    if (!bundle) return undefined
    const exe = bundleProgram(readSystem(), bundle)
    return existsSync(exe) ? exe : undefined
}

/**
 * The packaged app's way to a fit: the `baysol` executable beside this program
 * (`BAYSOL_BUNDLE`) with `run-tui PROJECT TEMPERATURE RUNDIR`.
 *
 * @returns the command and its arguments, or `undefined` when there is no bundle (a
 *     checkout starts Julia instead).
 */
export function bundledCommand(
    env: Record<string, string | undefined>,
    spec: LaunchSpec,
): [string, string[]] | undefined {
    const exe = bundledExe(env)
    if (exe === undefined) return undefined
    return [exe, ["run-tui", spec.projectDir, String(spec.temperature), spec.runDir]]
}

/**
 * The warm-up process of the packaged app: `baysol serve`, which unpacks itself and waits
 * for one JSON line on its input (the run), see [[WarmUp]].
 *
 * @returns the command and its arguments, or `undefined` when there is no bundle.
 */
export function serveCommand(
    env: Record<string, string | undefined>,
): [string, string[]] | undefined {
    const exe = bundledExe(env)
    return exe === undefined ? undefined : [exe, ["serve"]]
}

/**
 * The real spawner of a [[WarmUp]]: `baysol serve` in a process group of its own, with the
 * shared cache folder (the run's own arrives with the run) and `threads`.
 *
 * @returns the child, or `undefined` without a bundle (a source checkout has nothing to
 *     unpack, so nothing is warmed up).
 */
const serveSpawner: WarmSpawner = (threads) => {
    const command = serveCommand(process.env)
    if (command === undefined) return undefined
    return spawn(command[0], command[1], {
        detached: true,
        windowsHide: true,
        stdio: ["pipe", "pipe", "pipe"],
        env: { ...process.env, BAYSOL_CACHE: cacheDir(), JULIA_NUM_THREADS: threads },
    })
}

/** A warm-up for one opened project: the real spawner and the threads of a run. */
export const newWarmUp = (): WarmUp => new WarmUp(serveSpawner, juliaThreads)

/**
 * Appends text to the run's `run.LOG` (made if Julia never got to). The file has one
 * writer: this is only called once Julia is gone.
 *
 * @param text - what to add; an `=== ERRORS ===` heading goes first when the log has none.
 */
function appendToLog(runDir: string, text: string): void {
    mkdirSync(runDir, { recursive: true })
    const file = join(runDir, "run.LOG")
    let before = ""
    try {
        before = readFileSync(file, "utf-8")
    } catch {
        writeFileSync(file, "")
    }
    const head = before.includes("=== ERRORS ===") ? "\n" : "\n=== ERRORS ===\n"
    appendFileSync(file, `${head}${text}\n`)
}

/**
 * The first error of a run's `run.LOG` ERRORS section in a few words, for the note row
 * of a failed run (`tui: ...` lines stay as they are); the full text stays in the log.
 *
 * @returns the line, or `undefined` when the log cannot be read or has no error.
 */
function failureNote(runDir: string): string | undefined {
    try {
        const line = firstErrorLine(readLogText(runDir))
        return line === undefined || line.startsWith("tui: ") ? line : briefError(line)
    } catch {
        return undefined
    }
}

/** The elapsed time as a clock. */
export function elapsedText(ms: number): string {
    const total = Math.max(0, Math.floor(ms / 1000))
    const s = String(total % 60).padStart(2, "0")
    const m = Math.floor(total / 60) % 60
    const h = Math.floor(total / 3600)
    return h > 0 ? `${h}:${String(m).padStart(2, "0")}:${s}` : `${m}:${s}`
}

/** The sessions that have not ended; the quit paths abort them. */
const active = new Set<RunSession>()

/** Sleeps. */
const sleep = (ms: number): Promise<void> => new Promise((r) => setTimeout(r, ms))

/** How long the end waits for the child's pipes to drain after it exited (ms). */
const DRAIN_MS = 500

/**
 * A run in progress or just over. Create one with [[RunSession.begin]]; watch it with
 * [[RunSession.subscribe]]; stop it with [[RunSession.abort]].
 */
export class RunSession {
    /** Settles with the final phase once the run is over. */
    readonly done: Promise<RunPhase>
    private resolveDone!: (phase: RunPhase) => void
    private readonly listeners = new Set<() => void>()
    private readonly tail: OutputTail
    private current: RunView
    private stopping: string | undefined
    private killed = false
    private childExited: Promise<void>
    private childClosed: Promise<void>
    private readonly timers: NodeJS.Timeout[] = []
    private aborting: Promise<void> | undefined
    private ending = false

    private constructor(
        private readonly projectDir: string,
        private readonly runDir: string,
        private readonly child: ChildProcess,
        id: string,
        project: string,
        private readonly pack: (runDir: string) => Promise<number>,
    ) {
        this.done = new Promise((resolve) => {
            this.resolveDone = resolve
        })
        this.tail = new OutputTail(RUN_FLOW.screen.tailLines)
        this.current = {
            id,
            project,
            phase: "running",
            lines: [],
            startedMs: Date.now(),
            endedMs: undefined,
            note: undefined,
        }
        this.childExited = new Promise((resolve) => child.once("exit", () => resolve()))
        this.childClosed = new Promise((resolve) => child.once("close", () => resolve()))
        this.watch()
    }

    /**
     * Starts a run: claims the run folder (a live run refuses it), copies the inputs and
     * starts the child. If a step fails the folder is marked `failed` and the error is
     * thrown.
     *
     * @param launcher - what starts the child, [[juliaLauncher]] when left out.
     * @param pack - what packs the run once it is over, [[packRun]] when left out.
     * @throws [[RunInProgressError]] (`a run is in progress (pid N)`), `ProjectGoneError`,
     *     [[FileInUseError]], or the error of a missing input file.
     */
    static begin(
        projectDir: string,
        temperature: number,
        launcher: Launcher = juliaLauncher,
        pack: (runDir: string) => Promise<number> = packRun,
    ): RunSession {
        const claimed = claimRun(projectDir)
        let child: ChildProcess
        try {
            snapshotInputs(projectDir, claimed.dir)
            child = launcher({
                projectDir,
                runDir: claimed.dir,
                temperature,
                cache: runCache(claimed.dir),
            })
        } catch (error) {
            try {
                appendToLog(
                    claimed.dir,
                    `tui: could not start: ${(error as Error).message}`,
                )
            } finally {
                unstageModels(claimed.dir)
                abandonClaim(claimed.dir)
            }
            throw error
        }
        const name = projectDir.split(/[\\/]/).filter(Boolean).pop() ?? projectDir
        const session = new RunSession(
            projectDir,
            claimed.dir,
            child,
            claimed.id,
            name,
            pack,
        )
        active.add(session)
        return session
    }

    /** What the screen shows now; the same object until something changes. */
    get view(): RunView {
        return this.current
    }

    /** Calls `listener` after every change of the view. */
    subscribe = (listener: () => void): (() => void) => {
        this.listeners.add(listener)
        return () => {
            this.listeners.delete(listener)
        }
    }

    /** The view as a snapshot for `useSyncExternalStore`. */
    snapshot = (): RunView => this.current

    /** Changes the view and tells the listeners. */
    private update(change: Partial<RunView>): void {
        this.current = { ...this.current, ...change }
        for (const listener of this.listeners) listener()
    }

    /** Wires the child: its output, its end, and the claim marker's renewal. */
    private watch(): void {
        const { child } = this
        // the stages are read from whole lines of stdout, so a scrolled line still counts
        let rest = ""
        const readStages = (text: string) => {
            const lines = (rest + text).split(/\r?\n/)
            rest = lines.pop() ?? ""
            this.update({ stages: lines.reduce(stagesAfter, this.current.stages) })
        }
        const feed = (channel: number) => (chunk: Buffer) => {
            const text = chunk.toString("utf-8")
            if (channel === 0) readStages(text)
            this.tail.feed(channel, text)
            this.update({ lines: this.tail.lines })
        }
        child.stdout?.on("data", feed(0))
        child.stderr?.on("data", feed(1))
        // Julia ends the run when this pipe reaches end of file, so it stays open
        child.stdin?.on("error", () => {})
        // a Julia that cannot be started: there is no exit, only this event
        child.once("error", (error) => {
            this.update({ note: `could not start julia: ${error.message}` })
            void this.finish(null, null, `could not start julia: ${error.message}`)
        })
        child.once("exit", (code, signal) => void this.finish(code, signal))
        // while Julia loads there is no run.json: the marker keeps the folder live
        const renew = setInterval(() => {
            try {
                if (runStatus(this.projectDir, this.current.id) === undefined)
                    writeClaim(this.runDir)
            } catch {
                // the folder is gone; nothing to keep alive
            }
        }, RUN_FLOW.liveness.claimRefreshSeconds * 1000)
        renew.unref()
        this.timers.push(renew)
    }

    /** Ends the run once the child has: final status if Julia gave none, [[done]]. */
    private async finish(
        code: number | null,
        signal: NodeJS.Signals | null,
        problem?: string,
    ): Promise<void> {
        if (this.ending) return
        this.ending = true
        for (const timer of this.timers) clearInterval(timer)
        await Promise.race([this.childClosed, sleep(DRAIN_MS)])
        this.update({ endedMs: Date.now() })
        try {
            let status = runStatus(this.projectDir, this.current.id)
            if (status === undefined || status === "running") {
                // Julia did not finish its files: the run is over all the same
                const stopped = this.stopping !== undefined
                const how =
                    problem ??
                    (stopped
                        ? `aborted from the terminal interface (${this.stopping})`
                        : `julia ended unexpectedly (${signal ?? `exit code ${code}`})`)
                appendToLog(
                    this.runDir,
                    `tui: ${how}${this.killed ? "; killed after the grace time" : ""}`,
                )
                settleRun(this.runDir, stopped ? "aborted" : "failed")
                status = stopped ? "aborted" : "failed"
            } else if (this.killed) {
                appendToLog(this.runDir, "tui: julia was killed after the grace time")
            }
            let note = this.current.note
            const phase: RunPhase =
                status === "done" ? "done" : status === "aborted" ? "aborted" : "failed"
            // a failed run tells why: the first line of its ERRORS section
            if (phase === "failed" && note === undefined)
                note = failureNote(this.runDir)
            // a pack that fails leaves the folder as it was; the outcome is unchanged
            this.update({ phase: "packing", note })
            try {
                await this.pack(this.runDir)
            } catch (error) {
                const why = messageOf(error, "unknown error")
                note = `not packed: ${why}`
            }
            // what Julia generated goes into the project's `models.7z`, in the background
            // after a run that did not finish, the complete scaffold models stay too
            const cache = runCache(this.runDir)
            if (cache !== undefined) {
                try {
                    await packGenerated(this.projectDir, cache, phase !== "done")
                } catch (error) {
                    const why = messageOf(error, "unknown error")
                    const lead = note === undefined ? "" : `${note}; `
                    note = `${lead}generated files not stored: ${why}`
                }
            }
            this.update({ phase, note })
        } catch (error) {
            this.update({ phase: "failed", note: (error as Error).message })
        } finally {
            unstageModels(this.runDir)
            active.delete(this)
            this.resolveDone(this.current.phase)
        }
    }

    /**
     * Stops the run: SIGTERM to the child's process group, a few seconds for Julia to
     * finish its log, then SIGKILL; the end follows as for any end. Calling it again
     * returns the same promise.
     *
     * @param reason - what asked for it, e.g. `^c`; it goes into the run's errors.
     */
    abort(reason: string): Promise<void> {
        this.aborting ??= this.stop(reason)
        return this.aborting
    }

    /** The steps of [[abort]]. */
    private async stop(reason: string): Promise<void> {
        if (this.current.endedMs !== undefined) {
            await this.done
            return
        }
        const pid = this.child.pid
        this.stopping = reason
        this.update({ phase: "aborting" })
        if (pid !== undefined) {
            const { graceSeconds, killWaitSeconds } = RUN_FLOW.abort
            signalGroup(pid, "SIGTERM")
            let gone = await Promise.race([
                this.childExited.then(() => true),
                sleep(graceSeconds * 1000).then(() => false),
            ])
            if (!gone || groupAlive(pid)) {
                this.killed = true
                signalGroup(pid, "SIGKILL")
                gone = await Promise.race([
                    this.childExited.then(() => true),
                    sleep(killWaitSeconds * 1000).then(() => false),
                ])
            }
            // a child that will not even die: end the run without it
            if (!gone) void this.finish(null, "SIGKILL")
        }
        await this.done
    }

    /** Kills the group at once, for the last gasp of the process (no waiting, no files). */
    killNow(): void {
        const pid = this.child.pid
        if (pid !== undefined) signalGroup(pid, "SIGKILL")
    }
}

/** @returns whether a run is going (it has not ended yet). */
export function hasActiveRuns(): boolean {
    return active.size > 0
}

/**
 * Stops every run going and waits until each is over, and for the writes of the archives
 * still going (^c, ^d, SIGHUP, SIGTERM).
 */
export async function quitAll(reason: string): Promise<void> {
    closeAllWarmUps()
    await Promise.all([...active].map((session) => session.abort(reason)))
    // a write of `models.7z` or `reference-fit.7z` in the background finishes first
    await settleWrites()
}

/**
 * Kills the process group of every run going, synchronously: only for the process's
 * `exit` event, when nothing can be awaited (a crash). Julia's end-of-input watch is the
 * backstop.
 */
export function killAllNow(): void {
    closeAllWarmUps()
    for (const session of active) session.killNow()
}
