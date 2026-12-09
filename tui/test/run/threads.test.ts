// SPDX-License-Identifier: LGPL-3.0-or-later

// Tests of store/run/threads.ts: the threads a run starts with.

import assert from "node:assert/strict"
import { test } from "node:test"
import {
    defaultThreads,
    ROSETTA_MAX_THREADS,
    THREAD_MEMORY_BYTES,
} from "../../src/store/run/run.js"

const GIB = 1024 ** 3

test("threads: the cores minus one, within the free RAM", () => {
    assert.equal(defaultThreads(8, 64 * GIB), 7)
    assert.equal(defaultThreads(16, 64 * GIB), 15)
    // one thread per THREAD_MEMORY_BYTES of free RAM
    assert.equal(defaultThreads(32, 10 * GIB), Math.floor(10 * GIB / THREAD_MEMORY_BYTES))
    assert.equal(defaultThreads(32, 10 * GIB), 3)
})

test("threads: many cores with little RAM, one core, no RAM", () => {
    assert.equal(defaultThreads(64, 4 * GIB), 1)
    assert.equal(defaultThreads(1, 64 * GIB), 1)
    assert.equal(defaultThreads(2, 64 * GIB), 1)
    assert.equal(defaultThreads(8, 0), 1)
    assert.equal(defaultThreads(0, 0), 1)
})

test("threads: under Rosetta at most the Rosetta limit", () => {
    assert.equal(defaultThreads(16, 64 * GIB, true), ROSETTA_MAX_THREADS)
    assert.equal(defaultThreads(3, 64 * GIB, true), 2)
    assert.equal(defaultThreads(16, 64 * GIB, false), 15)
})
