// SPDX-License-Identifier: LGPL-3.0-or-later

// Threads: how many Julia threads a run gets on this machine.
//
// One core stays free for the interface and the system, and every thread keeps the chains
// of its own fit in memory, so the number is also limited by the RAM that is free when the
// process starts (a busy machine gets fewer threads, an idle one more).

import { spawnSync } from "node:child_process"
import { availableParallelism, freemem } from "node:os"

/**
 * The memory one fit thread is counted at (bytes): its chains and caches. Only the unit
 * that turns free RAM into a thread count; the fit has its own memory budget.
 */
export const THREAD_MEMORY_BYTES = 3 * 1024 ** 3

/** The most threads under Rosetta 2: with more, Julia's garbage collector hung there. */
export const ROSETTA_MAX_THREADS = 4

/**
 * The threads a run starts with.
 *
 * @param cores - the logical cores.
 * @param freeBytes - the RAM that is free now.
 * @param rosetta - whether the program runs translated by Rosetta 2.
 * @returns the cores minus one, at most as many as `freeBytes` pays for at
 *     [[THREAD_MEMORY_BYTES]] each, at most [[ROSETTA_MAX_THREADS]] under Rosetta, never
 *     below 1.
 */
export function defaultThreads(cores: number, freeBytes: number, rosetta = false): number {
    const byCores = Math.max(1, Math.floor(cores) - 1)
    const byMemory = Math.max(1, Math.floor(freeBytes / THREAD_MEMORY_BYTES))
    const limit = rosetta ? ROSETTA_MAX_THREADS : Number.POSITIVE_INFINITY
    return Math.max(1, Math.min(byCores, byMemory, limit))
}

/** Whether this process runs under Rosetta 2 (a Mac's `sysctl.proc_translated` is 1). */
function underRosetta(platform: string = process.platform): boolean {
    if (platform !== "darwin" || process.arch !== "x64") return false
    const out = spawnSync("sysctl", ["-n", "sysctl.proc_translated"], { encoding: "utf-8" })
    return out.status === 0 && out.stdout.trim() === "1"
}

/** [[defaultThreads]] of this machine as it is now. */
export const machineThreads = (): number =>
    defaultThreads(availableParallelism(), freemem(), underRosetta())
