// SPDX-License-Identifier: LGPL-3.0-or-later

// Warm-up: `baysol serve` in the background while a project is open.
//
// The packaged `baysol` is UPX-packed and unpacks itself into memory at every start (a few
// seconds, and nothing of it can be kept for the next start). So the interface starts one
// `baysol serve` as soon as a project is opened; it unpacks and prints `ready`, then waits
// for ONE JSON line on its input. `shift+r` hands the run to that process, which becomes
// the run's process (the run screen watches it as it watches any run child), instead of
// starting a new one. The process is killed when the project is closed, when another is
// opened, on quit and on ^c, and it ends by itself when its input closes (the interface
// crashed), so none is left behind to hold memory.

import type { ChildProcess } from "node:child_process"
import { signalGroup } from "./process-group.js"
import type { Launcher, LaunchSpec } from "./run.js"

/**
 * Where the warm-up is: `idle` (nothing started, closed, or handed to a run), `unpacking`
 * (started, not `ready` yet), `ready` (waiting for a run), `failed` (it ended or could not
 * start before it was used: a run starts its own process instead).
 */
export type WarmPhase = "idle" | "unpacking" | "ready" | "failed"

/** What a screen reads: the phase, a new object at every change. */
export type WarmView = { readonly phase: WarmPhase }

/**
 * Starts the warm-up process with `threads` (the value of `JULIA_NUM_THREADS`): a child
 * with three pipes in a process group of its own. `undefined` when there is nothing to
 * warm up (a source checkout).
 */
export type WarmSpawner = (threads: string) => ChildProcess | undefined

/** The line `baysol serve` prints when it has loaded and waits for the run. */
const READY_LINE = /^ready\r?$/m

/** Every warm-up that is not closed; the quit paths close them. */
const live = new Set<WarmUp>()

/**
 * One warm-up for one opened project. Make it with a spawner, [[WarmUp.start]] it when the
 * project is opened, give [[WarmUp.launcher]] to `RunSession.begin`, [[WarmUp.close]] it
 * when the project is closed.
 */
export class WarmUp {
    private current: WarmView = { phase: "idle" }
    private child: ChildProcess | undefined
    private closed = false
    private running = false
    private readonly listeners = new Set<() => void>()

    /**
     * @param spawner - starts `baysol serve`, see [[WarmSpawner]].
     * @param threads - the `JULIA_NUM_THREADS` of a start, read at every start so a change
     *     of the machine or the setting reaches the next one.
     * @param kill - ends the process group of a child, the whole group by default.
     */
    constructor(
        private readonly spawner: WarmSpawner,
        private readonly threads: () => string,
        private readonly kill: (pid: number) => void = (pid) =>
            signalGroup(pid, "SIGKILL"),
    ) {
        live.add(this)
    }

    /** What a screen shows now; the same object until the phase changes. */
    get view(): WarmView {
        return this.current
    }

    /** Calls `listener` after every change of the phase. */
    subscribe = (listener: () => void): (() => void) => {
        this.listeners.add(listener)
        return () => {
            this.listeners.delete(listener)
        }
    }

    /** The view as a snapshot for `useSyncExternalStore`. */
    snapshot = (): WarmView => this.current

    /** Changes the phase and tells the listeners. */
    private setPhase(phase: WarmPhase): void {
        if (phase === this.current.phase) return
        this.current = { phase }
        for (const listener of this.listeners) listener()
    }

    /**
     * Starts the process: `unpacking` until it says `ready`. Does nothing when closed,
     * when one is already going or handed to a run (the next start follows the run's
     * end), or when the spawner has nothing to start.
     */
    start(): void {
        if (this.closed || this.child !== undefined || this.running) return
        let child: ChildProcess | undefined
        try {
            child = this.spawner(this.threads())
        } catch {
            this.setPhase("failed")
            return
        }
        if (child === undefined) return
        this.child = child
        this.setPhase("unpacking")
        let seen = ""
        const onData = (chunk: Buffer): void => {
            if (this.child !== child || this.current.phase !== "unpacking") return
            seen += chunk.toString("utf-8")
            if (READY_LINE.test(seen)) this.setPhase("ready")
        }
        const drain = (): void => {}
        child.stdout?.on("data", onData)
        child.stderr?.on("data", drain)
        // the input is the run's lifeline; a write to a dead child must not throw
        child.stdin?.on("error", () => {})
        const gone = (): void => {
            // an old child, or one handed to a run: not this warm-up's business any more
            if (this.child !== child) return
            this.child = undefined
            this.setPhase(this.closed ? "idle" : "failed")
        }
        child.once("exit", gone)
        child.once("error", gone)
        handlers.set(child, { onData, drain })
    }

    /**
     * Ends the process and never starts another: the project was closed, another was
     * opened, or the program quits. A run that was handed the process keeps it.
     */
    close(): void {
        this.closed = true
        live.delete(this)
        this.stop()
        this.setPhase("idle")
    }

    /**
     * Ends the process and starts a new one (the threads or a setting changed). While a
     * run has the process nothing is started: its end starts one with the new values.
     */
    restart(): void {
        if (this.closed) return
        this.stop()
        this.setPhase("idle")
        this.start()
    }

    /** Kills the waiting child, if there is one. */
    private stop(): void {
        const child = this.child
        this.child = undefined
        if (child?.pid !== undefined && child.exitCode === null) this.kill(child.pid)
    }

    /**
     * The launcher for `RunSession.begin`: when the process is `ready` it gets the run as
     * one JSON line (project, temperature, run folder, the run's cache folder) and is the
     * run's child, with its input left open (Julia ends the run when that input closes);
     * otherwise `fallback` starts a process, as without a warm-up. When the run's child
     * ends, a new warm-up process starts, unless this one was closed meanwhile.
     *
     * @param fallback - what starts the child when nothing is ready (the real launcher).
     */
    launcher(fallback: Launcher): Launcher {
        return (spec: LaunchSpec): ChildProcess => {
            const child = this.child
            const usable =
                this.current.phase === "ready" &&
                child !== undefined &&
                child.exitCode === null &&
                child.stdin?.writable === true
            if (!usable || child === undefined) return fallback(spec)
            const line = JSON.stringify({
                project: spec.projectDir,
                temperature: spec.temperature,
                runDir: spec.runDir,
                cache: spec.cache,
            })
            child.stdin?.write(`${line}\n`)
            this.release(child)
            child.once("exit", () => {
                this.running = false
                this.start()
            })
            return child
        }
    }

    /** Lets go of a child that is handed to a run: the run's watchers take over. */
    private release(child: ChildProcess): void {
        const own = handlers.get(child)
        if (own) {
            child.stdout?.off("data", own.onData)
            child.stderr?.off("data", own.drain)
            handlers.delete(child)
        }
        this.child = undefined
        this.running = true
        this.setPhase("idle")
    }
}

/** The data handlers a warm-up put on a child, taken off at the handoff. */
const handlers = new WeakMap<
    ChildProcess,
    { onData: (chunk: Buffer) => void; drain: () => void }
>()

/**
 * Closes every warm-up (the quit paths: ^c, ^d, SIGHUP, SIGTERM, and the last gasp of the
 * process). Synchronous, so it also works in the `exit` event.
 */
export function closeAllWarmUps(): void {
    for (const warm of [...live]) warm.close()
}

/** @returns how many warm-ups are open (tests). */
export const openWarmUps = (): number => live.size

/** What stands where `shift+r` will appear while the process unpacks. */
export const UNPACKING_NOTICE = "unpacking baysol..."

/**
 * The text for the project menu while `baysol serve` unpacks: only when the project could
 * run (so `shift+r` would be there). A project that cannot run shows nothing about it.
 *
 * @param runnable - whether the project is in a state to run.
 * @param phase - the warm-up's phase.
 * @returns the text, or `undefined`.
 */
export function unpackingNotice(runnable: boolean, phase: WarmPhase): string | undefined {
    return runnable && phase === "unpacking" ? UNPACKING_NOTICE : undefined
}
