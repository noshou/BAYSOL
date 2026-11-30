// SPDX-License-Identifier: LGPL-3.0-or-later

// A stand-in for `baysol serve` in the tests of the warm-up: it records its pid (and
// the threads it was given) in `FAKE_PIDFILE`, prints `ready` after `FAKE_READY_MS`
// (default 50) ms, then waits for ONE line on its input. When the input ends first it
// exits by itself, as the real one does (the interface closed or crashed). When the
// line arrives it is appended to `FAKE_LINEFILE` and the process becomes the fake
// Julia of `support/fake-julia.ts` for that run (`FAKE_MODE`, default `done`), whose
// own end-of-input handling takes over. `FAKE_DIE=1` exits 1 at once, before `ready`.
import { appendFileSync, writeFileSync } from "node:fs"

if (process.env.FAKE_DIE === "1") process.exit(1)
if (process.env.FAKE_PIDFILE)
    writeFileSync(
        process.env.FAKE_PIDFILE,
        `${process.pid} ${process.env.JULIA_NUM_THREADS ?? ""}\n`,
    )

const exitWhenInputEnds = (): void => process.exit(0)
process.stdin.on("end", exitWhenInputEnds)
let seen = ""
const onData = (chunk: Buffer): void => {
    seen += chunk.toString("utf-8")
    const end = seen.indexOf("\n")
    if (end < 0) return
    process.stdin.off("data", onData)
    process.stdin.off("end", exitWhenInputEnds)
    const line = seen.slice(0, end)
    if (process.env.FAKE_LINEFILE) appendFileSync(process.env.FAKE_LINEFILE, `${line}\n`)
    const spec = JSON.parse(line) as {
        project: string
        temperature: number
        runDir: string
    }
    process.argv = [
        process.argv[0] as string,
        process.argv[1] as string,
        spec.project,
        String(spec.temperature),
        spec.runDir,
    ]
    void import("./fake-julia.js")
}
process.stdin.on("data", onData)
setTimeout(
    () => process.stdout.write("ready\n"),
    Number(process.env.FAKE_READY_MS ?? 50),
)
