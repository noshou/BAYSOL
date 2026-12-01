// SPDX-License-Identifier: LGPL-3.0-or-later

// Tests of store/warm-up.ts: `baysol serve` in the background while a project is open.
// The real one is replaced by `support/fake-serve.ts`, which prints `ready`, waits for ONE
// input line and then behaves as the fake Julia.

import assert from "node:assert/strict"
import { type ChildProcess, spawn } from "node:child_process"
import { existsSync, readFileSync, rmSync } from "node:fs"
import { join } from "node:path"
import { test } from "node:test"
import { fileURLToPath } from "node:url"
import { type Launcher, quitAll } from "../src/store/run.js"
import {
    closeAllWarmUps,
    openWarmUps,
    UNPACKING_NOTICE,
    unpackingNotice,
    WarmUp,
} from "../src/store/warm-up.js"
import { tempDir } from "./support/fixtures.js"

const serve = fileURLToPath(new URL("./support/fake-serve.ts", import.meta.url))
const parent = fileURLToPath(new URL("./support/warm-parent.ts", import.meta.url))

/** What a test needs of one warm-up on the fake serve. */
type Rig = {
    warm: WarmUp
    spawns: () => number
    threadsGiven: () => string[]
    pids: () => number[]
    lines: () => string[]
    dir: string
}

/** A warm-up whose spawner starts the fake serve with `env` on top of the environment. */
function rig(env: Record<string, string> = {}, threads: () => string = () => "3"): Rig {
    const dir = tempDir()
    const given: string[] = []
    const children: ChildProcess[] = []
    const warm = new WarmUp((n) => {
        given.push(n)
        const child = spawn(process.execPath, ["--import", "tsx", serve], {
            detached: true,
            stdio: ["pipe", "pipe", "pipe"],
            env: {
                ...process.env,
                FAKE_PIDFILE: join(dir, `pid${given.length}`),
                FAKE_LINEFILE: join(dir, "lines"),
                ...env,
                JULIA_NUM_THREADS: n,
            },
        })
        children.push(child)
        return child
    }, threads)
    return {
        warm,
        spawns: () => given.length,
        threadsGiven: () => given,
        pids: () => children.map((c) => c.pid as number),
        lines: () =>
            existsSync(join(dir, "lines"))
                ? readFileSync(join(dir, "lines"), "utf-8").split("\n").filter(Boolean)
                : [],
        dir,
    }
}

/** Waits until `ok()` holds (polling), or fails after `ms`. */
async function until(ok: () => boolean, what: string, ms = 30000): Promise<void> {
    const end = Date.now() + ms
    while (!ok()) {
        assert.ok(Date.now() < end, `timed out waiting for ${what}`)
        await new Promise((r) => setTimeout(r, 25))
    }
}

/** Whether a process exists. */
function alive(pid: number): boolean {
    try {
        process.kill(pid, 0)
        return true
    } catch {
        return false
    }
}

const never: Launcher = () => {
    throw new Error("the fallback must not start")
}

/** The launch spec of a run. */
const spec = (runDir: string) => ({
    projectDir: "/proj",
    runDir,
    temperature: 21.5,
    cache: "/cache/run",
})

test("warm-up: unpacking until the process says ready", async () => {
    const r = rig({ FAKE_READY_MS: "300" })
    const seen: string[] = []
    r.warm.subscribe(() => seen.push(r.warm.view.phase))
    assert.equal(r.warm.view.phase, "idle")
    r.warm.start()
    assert.equal(r.warm.view.phase, "unpacking")
    await until(() => r.warm.view.phase === "ready", "ready")
    assert.deepEqual(seen, ["unpacking", "ready"])
    assert.equal(r.spawns(), 1, "one process, started once")
    r.warm.start()
    assert.equal(r.spawns(), 1, "a second start does not start a second process")
    r.warm.close()
    await until(() => !alive(r.pids()[0] as number), "the child to end")
})

test("warm-up: the process gets the threads of the start", async () => {
    let n = 5
    const r = rig({}, () => String(n))
    r.warm.start()
    await until(() => r.warm.view.phase === "ready", "ready")
    assert.deepEqual(r.threadsGiven(), ["5"])
    const pid = r.pids()[0] as number
    n = 2
    r.warm.restart()
    // a threads change: the old process is killed and a new one starts with the new value
    await until(() => !alive(pid), "the old process to end")
    assert.deepEqual(r.threadsGiven(), ["5", "2"])
    assert.equal(r.warm.view.phase === "unpacking" || r.warm.view.phase === "ready", true)
    r.warm.close()
})

test("warm-up: closing the project kills the process and starts no other", async () => {
    const r = rig()
    r.warm.start()
    await until(() => r.warm.view.phase === "ready", "ready")
    const pid = r.pids()[0] as number
    assert.ok(alive(pid))
    r.warm.close()
    assert.equal(r.warm.view.phase, "idle")
    await until(() => !alive(pid), "the child to end")
    r.warm.start()
    r.warm.restart()
    assert.equal(r.spawns(), 1, "a closed warm-up never starts again")
    assert.equal(openWarmUps() >= 0, true)
})

test("warm-up: opening another project closes the first", async () => {
    // the menu closes the warm-up of the project it leaves and starts the new one's
    const first = rig()
    const second = rig()
    first.warm.start()
    await until(() => first.warm.view.phase === "ready", "the first ready")
    const pid = first.pids()[0] as number
    first.warm.close()
    second.warm.start()
    await until(() => second.warm.view.phase === "ready", "the second ready")
    await until(() => !alive(pid), "the first child to end")
    assert.ok(alive(second.pids()[0] as number))
    second.warm.close()
})

test("warm-up: quit and ^c close every warm-up", async () => {
    const a = rig()
    const b = rig()
    a.warm.start()
    b.warm.start()
    await until(() => a.warm.view.phase === "ready", "a ready")
    await until(() => b.warm.view.phase === "ready", "b ready")
    const pids = [...a.pids(), ...b.pids()]
    // the ^c / ^d / SIGTERM path
    await quitAll("^c")
    await until(() => pids.every((p) => !alive(p)), "both children to end")
    assert.equal(a.warm.view.phase, "idle")
    assert.equal(b.warm.view.phase, "idle")
    // and the last-gasp path, which closes them without waiting
    const c = rig()
    c.warm.start()
    await until(() => c.warm.view.phase === "ready", "c ready")
    closeAllWarmUps()
    await until(() => !alive(c.pids()[0] as number), "c's child to end")
})

const noWindows = { skip: process.platform === "win32" }
test("warm-up: a crashed parent leaves no process behind", noWindows, async () => {
    // the parent is killed with SIGKILL: no cleanup code runs, only the operating system
    // closes the pipe, and the waiting process ends by itself because its input ended
    const dir = tempDir()
    const pidfile = join(dir, "pid1")
    const host = spawn(process.execPath, ["--import", "tsx", parent], {
        stdio: ["ignore", "pipe", "inherit"],
        env: { ...process.env, FAKE_PIDFILE: pidfile },
    })
    let out = ""
    host.stdout?.on("data", (c) => {
        out += c.toString()
    })
    await until(() => out.includes("up"), "the warm-up to be ready in the parent")
    const child = Number(readFileSync(pidfile, "utf-8").split(" ")[0])
    assert.ok(alive(child), "the waiting process is up")
    host.kill("SIGKILL")
    await until(() => !alive(child), "the waiting process to end by itself")
    rmSync(dir, { recursive: true, force: true })
})

test("warm-up: the run is handed over, the process becomes its child", async () => {
    const r = rig({ FAKE_MODE: "hang" })
    r.warm.start()
    await until(() => r.warm.view.phase === "ready", "ready")
    const runDir = join(r.dir, "run")
    const child = r.warm.launcher(never)(spec(runDir))
    assert.equal(child.pid, r.pids()[0], "the waiting process is the run's child")
    assert.equal(r.spawns(), 1, "no second process for the run")
    assert.equal(r.warm.view.phase, "idle", "the process now belongs to the run")
    await until(() => r.lines().length === 1, "the line to arrive")
    const line = JSON.parse(r.lines()[0] as string)
    assert.deepEqual(Object.keys(line), ["project", "temperature", "runDir", "cache"])
    assert.deepEqual(line, {
        project: "/proj",
        temperature: 21.5,
        runDir,
        cache: "/cache/run",
    })
    // the input stays open (it is the run's lifeline); closing it ends the run
    assert.equal(child.stdin?.writable, true)
    // no fresh serve while the run goes
    assert.equal(r.spawns(), 1)
    child.kill("SIGKILL")
    await until(() => !alive(child.pid as number), "the run to end")
    // the run is over and the project is still open: a fresh serve follows at once
    await until(() => r.spawns() === 2, "a fresh serve")
    assert.ok(["unpacking", "ready"].includes(r.warm.view.phase as string))
    r.warm.close()
    await until(() => !alive(r.pids()[1] as number), "the fresh serve to end")
})

test("warm-up: no fresh serve after the run when the project was closed", async () => {
    const r = rig({ FAKE_MODE: "hang" })
    r.warm.start()
    await until(() => r.warm.view.phase === "ready", "ready")
    const child = r.warm.launcher(never)(spec(join(r.dir, "run")))
    await until(() => r.lines().length === 1, "the line to arrive")
    r.warm.close() // the project is closed while the run goes: the run keeps its process
    assert.ok(alive(child.pid as number), "the run is not killed by the close")
    child.kill("SIGKILL")
    await until(() => !alive(child.pid as number), "the run to end")
    await new Promise((resolve) => setTimeout(resolve, 300))
    assert.equal(r.spawns(), 1, "nothing starts after the close")
    assert.equal(r.warm.view.phase, "idle")
})

test("warm-up: not ready yet or dead, the run starts its own process", async () => {
    // still unpacking: the fallback starts the run
    const slow = rig({ FAKE_READY_MS: "60000" })
    slow.warm.start()
    let started = 0
    const fallback: Launcher = () => {
        started += 1
        return spawn(process.execPath, ["-e", ""], { stdio: "pipe" })
    }
    slow.warm.launcher(fallback)(spec(join(slow.dir, "run")))
    assert.equal(started, 1)
    assert.equal(slow.lines().length, 0, "nothing was written to the unready process")
    slow.warm.close()

    // died before ready: failed, and the fallback again
    const dead = rig({ FAKE_DIE: "1" })
    dead.warm.start()
    await until(() => dead.warm.view.phase === "failed", "failed")
    dead.warm.launcher(fallback)(spec(join(dead.dir, "run")))
    assert.equal(started, 2)
    assert.equal(dead.spawns(), 1, "a failed warm-up is not started again by itself")
    dead.warm.close()
    assert.equal(dead.warm.view.phase, "idle")
})

test("warm-up: without a process to start (a source checkout) it stays idle", () => {
    const warm = new WarmUp(
        () => undefined,
        () => "1",
    )
    warm.start()
    assert.equal(warm.view.phase, "idle")
    let started = 0
    warm.launcher(() => {
        started += 1
        return spawn(process.execPath, ["-e", ""], { stdio: "pipe" })
    })(spec("/r"))
    assert.equal(started, 1)
    warm.close()
})

test("warm-up: unpacking shows only where shift+r would be", () => {
    assert.equal(unpackingNotice(true, "unpacking"), UNPACKING_NOTICE)
    // a project that cannot run shows nothing about unpacking
    assert.equal(unpackingNotice(false, "unpacking"), undefined)
    // ready: shift+r itself is shown; idle and failed: nothing to wait for
    assert.equal(unpackingNotice(true, "ready"), undefined)
    assert.equal(unpackingNotice(true, "idle"), undefined)
    assert.equal(unpackingNotice(true, "failed"), undefined)
})
