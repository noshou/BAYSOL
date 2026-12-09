// SPDX-License-Identifier: LGPL-3.0-or-later

// Process groups: signalling and probing the group of a child that leads one (`detached`).
// Shared by the run (store/run/run.ts) and the warm-up (store/run/warm-up.ts).

import { spawnSync } from "node:child_process"
import { isWindows, readSystem } from "../../core/environment.js"

/**
 * Sends a signal to a child's whole process group. On Windows, which has no signal
 * groups, `taskkill /T` ends the tree.
 *
 * @param pid - the child's pid, also its group's id (it leads the group).
 */
export function signalGroup(pid: number, signal: NodeJS.Signals): void {
    if (isWindows(readSystem())) {
        spawnSync("taskkill", ["/pid", String(pid), "/T", "/F"], { windowsHide: true })
        return
    }
    try {
        process.kill(-pid, signal)
    } catch (error) {
        if ((error as NodeJS.ErrnoException).code === "ESRCH") return
        try {
            process.kill(pid, signal)
        } catch {
            // it is gone
        }
    }
}

/** Whether anything of a process group is still alive. */
export function groupAlive(pid: number): boolean {
    if (isWindows(readSystem())) return false
    try {
        process.kill(-pid, 0)
        return true
    } catch (error) {
        return (error as NodeJS.ErrnoException).code === "EPERM"
    }
}
