// SPDX-License-Identifier: LGPL-3.0-or-later

// A stand-in for the interface in the crash test of the warm-up: it opens a `WarmUp` on
// the fake serve, says `up` once the child is ready, then idles until the test kills it
// with SIGKILL (no cleanup code runs, as in a crash). The child must end by itself.
import { spawn } from "node:child_process"
import { fileURLToPath } from "node:url"
import { WarmUp } from "../../src/store/run/run.js"

const serve = fileURLToPath(new URL("./fake/serve.js", import.meta.url))
const warm = new WarmUp(
    () =>
        spawn(process.execPath, ["--import", "tsx", serve], {
            detached: true,
            stdio: ["pipe", "pipe", "pipe"],
            env: process.env,
        }),
    () => "2",
)
warm.subscribe(() => {
    if (warm.view.phase === "ready") process.stdout.write("up\n")
})
warm.start()
setInterval(() => {}, 1000)
