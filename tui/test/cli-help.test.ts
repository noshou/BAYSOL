// SPDX-License-Identifier: GPL-3.0-or-later

// `baysol-tui --help` prints a usage text (it printed nothing and exited 0).

import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { test } from "node:test"
import { helpRequested, helpText, versionRequested } from "../src/core/cli-help.js"

test("--help and -h ask for the help text, other arguments do not", () => {
    assert.equal(helpRequested(["node", "main.js", "--help"]), true)
    assert.equal(helpRequested(["node", "main.js", "-h"]), true)
    assert.equal(helpRequested(["node", "main.js", "--view", "a.xlsx"]), false)
    assert.equal(helpRequested(["node", "main.js"]), false)
    // the executable and the script are not arguments
    assert.equal(helpRequested(["--help", "--help"]), false)
})

test("the help text names the program, the version and every option", () => {
    const text = helpText("v9.9.9 test")
    assert.match(text, /v9\.9\.9 test/)
    assert.match(text, /--view FILE/)
    assert.match(text, /--help/)
    assert.ok(text.endsWith("\n"))
    for (const line of text.split("\n")) assert.ok(line.length <= 92)
})

test("the program prints the help text and exits 0 without a terminal", () => {
    const run = spawnSync(process.execPath, ["--import", "tsx", "src/main.tsx", "--help"], {
        cwd: new URL("..", import.meta.url),
        encoding: "utf8",
        timeout: 60000,
        stdio: ["ignore", "pipe", "pipe"],
    })
    assert.equal(run.status, 0)
    assert.match(run.stdout, /Usage:/)
    assert.match(run.stdout, /--view FILE/)
})

test("--version and -V ask for the version line, other words do not", () => {
    assert.equal(versionRequested(["node", "main.js", "--version"]), true)
    assert.equal(versionRequested(["node", "main.js", "-V"]), true)
    assert.equal(versionRequested(["node", "main.js", "--help"]), false)
    assert.equal(versionRequested(["--version"]), false)
})
