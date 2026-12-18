// SPDX-License-Identifier: GPL-3.0-or-later

import assert from "node:assert/strict"
import { test } from "node:test"
import {
    checkDue,
    checkForUpdate,
    checkWanted,
    fetchLatestTag,
    isNewer,
    parseVersion,
    readCache,
    tagOf,
    type UpdateCache,
    type UpdateDeps,
    type UpdateRequest,
    updateNotice,
} from "../src/core/update-check.js"

const HOUR = 60 * 60 * 1000
const request: UpdateRequest = {
    url: "https://example.invalid/releases/latest",
    userAgent: "baysol-update-check",
    timeoutMs: 4000,
    intervalMs: 24 * HOUR,
}

/** A response with a JSON body, or a failed one. */
function reply(body: unknown, ok = true): Response {
    return new Response(JSON.stringify(body), { status: ok ? 200 : 500 })
}

/** Deps with a fixed clock, a saved answer and a list of writes. */
function deps(options: {
    now?: number
    saved?: unknown
    fetch?: UpdateDeps["fetch"]
    writes?: UpdateCache[]
    failWrite?: boolean
}): UpdateDeps & { calls: number } {
    const state = { calls: 0 }
    return {
        get calls() {
            return state.calls
        },
        fetch: async (url, init) => {
            state.calls += 1
            if (options.fetch) return options.fetch(url, init)
            // biome-ignore lint/style/useNamingConvention: the field name of the GitHub API
            return reply({ tag_name: "v0.7.0" })
        },
        now: () => options.now ?? 1_000_000_000_000,
        read: () => options.saved,
        write: (cache) => {
            if (options.failWrite) throw new Error("read-only folder")
            options.writes?.push(cache)
        },
    }
}

test("parseVersion reads a tag and a version, ignores the release name", () => {
    assert.deepEqual(parseVersion("v0.7.0"), [0, 7, 0])
    assert.deepEqual(parseVersion("0.6.1"), [0, 6, 1])
    assert.deepEqual(parseVersion("v0.6.1 manegre"), [0, 6, 1])
    assert.equal(parseVersion("build-2026-12-18"), undefined)
    assert.equal(parseVersion("unknown"), undefined)
    assert.equal(parseVersion(undefined), undefined)
})

test("isNewer compares major, then minor, then patch", () => {
    assert.equal(isNewer([0, 7, 0], [0, 6, 1]), true)
    assert.equal(isNewer([1, 0, 0], [0, 99, 99]), true)
    assert.equal(isNewer([0, 6, 2], [0, 6, 1]), true)
    assert.equal(isNewer([0, 6, 1], [0, 6, 1]), false)
    assert.equal(isNewer([0, 6, 0], [0, 6, 1]), false)
})

test("updateNotice shows one line only for a newer version", () => {
    assert.equal(
        updateNotice("v0.7.0", "v0.6.1 manegre"),
        "update ready: 0.7.0 (open setup to update)",
    )
    assert.equal(updateNotice("v0.6.1", "v0.6.1 manegre"), undefined)
    assert.equal(updateNotice("build-x", "v0.6.1 manegre"), undefined)
    assert.equal(updateNotice(undefined, "v0.6.1 manegre"), undefined)
    assert.equal(updateNotice("v0.7.0", "unknown"), undefined)
})

test("checkWanted: the environment variable wins over the user file", () => {
    const on = { updateCheck: true }
    assert.equal(checkWanted(on, {}, undefined), true)
    assert.equal(checkWanted(on, {}, { updateCheck: false }), false)
    assert.equal(checkWanted(on, { BAYSOL_NO_UPDATE_CHECK: "1" }, undefined), false)
    assert.equal(checkWanted({ updateCheck: false }, {}, { updateCheck: true }), true)
    assert.equal(checkWanted(on, { BAYSOL_NO_UPDATE_CHECK: "0" }, undefined), true)
})

test("readCache accepts only the expected shape", () => {
    assert.deepEqual(readCache({ checkedAt: 5, latest: "v0.7.0" }), {
        checkedAt: 5,
        latest: "v0.7.0",
    })
    assert.deepEqual(readCache({ checkedAt: 5 }), { checkedAt: 5 })
    assert.equal(readCache({ checkedAt: "5" }), undefined)
    assert.equal(readCache({ latest: "v0.7.0" }), undefined)
    assert.equal(readCache(["x"]), undefined)
    assert.equal(readCache(undefined), undefined)
})

test("checkDue waits for the interval and for a clock that went back", () => {
    assert.equal(checkDue(undefined, 100, HOUR), true)
    assert.equal(checkDue({ checkedAt: 100 }, 100 + HOUR - 1, HOUR), false)
    assert.equal(checkDue({ checkedAt: 100 }, 100 + HOUR, HOUR), true)
    assert.equal(checkDue({ checkedAt: 100 }, 50, HOUR), true)
})

test("tagOf reads tag_name and nothing else", () => {
    // biome-ignore lint/style/useNamingConvention: the field name of the GitHub API
    assert.equal(tagOf({ tag_name: "v0.7.0" }), "v0.7.0")
    assert.equal(tagOf({ name: "x" }), undefined)
    assert.equal(tagOf(null), undefined)
    assert.equal(tagOf("v0.7.0"), undefined)
})

test("fetchLatestTag sends the User-Agent and a timeout, and no user data", async () => {
    let seen: { url: string; init: RequestInit } | undefined
    const tag = await fetchLatestTag(request, async (url, init) => {
        seen = { url, init }
        // biome-ignore lint/style/useNamingConvention: the field name of the GitHub API
        return reply({ tag_name: "v0.7.0" })
    })
    assert.equal(tag, "v0.7.0")
    assert.equal(seen?.url, request.url)
    const headers = seen?.init.headers as Record<string, string>
    assert.equal(headers["User-Agent"], "baysol-update-check")
    assert.ok(seen?.init.signal instanceof AbortSignal)
})

test("fetchLatestTag gives nothing on a failed reply or a thrown error", async () => {
    assert.equal(
        await fetchLatestTag(request, async () => reply({}, false)),
        undefined,
    )
    assert.equal(
        await fetchLatestTag(request, async () => {
            throw new Error("offline")
        }),
        undefined,
    )
})

test("checkForUpdate asks once, saves the answer and shows the notice", async () => {
    const writes: UpdateCache[] = []
    const d = deps({ writes })
    const notice = await checkForUpdate("v0.6.1 manegre", true, request, d)
    assert.equal(notice, "update ready: 0.7.0 (open setup to update)")
    assert.equal(d.calls, 1)
    assert.deepEqual(writes, [{ checkedAt: 1_000_000_000_000, latest: "v0.7.0" }])
})

test("checkForUpdate uses the saved answer inside the interval", async () => {
    const now = 1_000_000_000_000
    const saved = { checkedAt: now - HOUR, latest: "v0.7.0" }
    const d = deps({ now, saved })
    const notice = await checkForUpdate("v0.6.1 manegre", true, request, d)
    assert.equal(notice, "update ready: 0.7.0 (open setup to update)")
    assert.equal(d.calls, 0)
})

test("checkForUpdate asks again after the interval", async () => {
    const now = 1_000_000_000_000
    const d = deps({ now, saved: { checkedAt: now - 25 * HOUR, latest: "v0.6.1" } })
    const notice = await checkForUpdate("v0.6.1 manegre", true, request, d)
    assert.equal(notice, "update ready: 0.7.0 (open setup to update)")
    assert.equal(d.calls, 1)
})

test("checkForUpdate does nothing when off or when the version is unknown", async () => {
    const off = deps({})
    assert.equal(await checkForUpdate("v0.6.1", false, request, off), undefined)
    assert.equal(off.calls, 0)
    const unknown = deps({})
    assert.equal(await checkForUpdate("unknown", true, request, unknown), undefined)
    assert.equal(unknown.calls, 0)
})

test("checkForUpdate records a failure and shows nothing", async () => {
    const writes: UpdateCache[] = []
    const d = deps({
        writes,
        fetch: async () => {
            throw new Error("offline")
        },
    })
    assert.equal(await checkForUpdate("v0.6.1", true, request, d), undefined)
    assert.deepEqual(writes, [{ checkedAt: 1_000_000_000_000 }])
})

test("checkForUpdate still shows the notice when the answer cannot be saved", async () => {
    const d = deps({ failWrite: true })
    const notice = await checkForUpdate("v0.6.1 manegre", true, request, d)
    assert.equal(notice, "update ready: 0.7.0 (open setup to update)")
})
