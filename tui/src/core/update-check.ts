// SPDX-License-Identifier: GPL-3.0-or-later

// Update check: asks GitHub for the newest release. The main menu shows a notice when a
// newer version exists. The check never blocks the menu and never stops the program.
//
// Contents:
//   1. Settings: the data file, the opt-out and its environment variable
//   2. Versions: reading and comparing version numbers
//   3. The cache: when a check is due, and the saved answer
//   4. The check: the request, the notice, and the one start-up call (the only I/O)

import { join } from "node:path"
import {
    appDir,
    cacheFolder,
    ensureDir,
    lazy,
    readAssetJson,
    readSystem,
    version,
} from "./environment.js"
import { readJson, writeAtomic, writeJson } from "./file-system.js"

// ========================================================================================
// 1. Settings: the data file, the opt-out and its environment variable
// ========================================================================================

/** What `assets/data/update_check.json` holds. */
export type UpdateData = {
    updateCheck: boolean
    url: string
    userAgent: string
    timeoutSeconds: number
    intervalHours: number
}

/** The bundled defaults. Read on first use only. */
const updateData = lazy(() => readAssetJson<UpdateData>("data", "update_check.json"))

/** The environment variable that turns the check off when it is `1`. */
const UPDATE_ENV_VAR = "BAYSOL_NO_UPDATE_CHECK"

/** The user's file in the BAYSOL folder. `{ "updateCheck": false }` turns the check off. */
const UPDATE_SETTINGS_FILE = "update-check.json"

/** The file in the cache folder that keeps the last answer. */
const UPDATE_CACHE_FILE = "update-cache.json"

/** The milliseconds in one hour. */
const MS_PER_HOUR = 60 * 60 * 1000

/** The milliseconds in one second. */
const MS_PER_SECOND = 1000

/**
 * Whether the check may run. The environment variable wins, then the user's file, then the
 * bundled default.
 *
 * @param data - the bundled defaults.
 * @param env - the environment of the process.
 * @param user - the parsed user file, `undefined` when there is none.
 * @returns `true` when the check is on.
 */
export function checkWanted(
    data: Pick<UpdateData, "updateCheck">,
    env: Record<string, string | undefined>,
    user: unknown,
): boolean {
    if (env[UPDATE_ENV_VAR] === "1") return false
    if (typeof user === "object" && user !== null && "updateCheck" in user) {
        return user.updateCheck === true
    }
    return data.updateCheck
}

// ========================================================================================
// 2. Versions: reading and comparing version numbers
// ========================================================================================

/** A version as `[major, minor, patch]`. */
export type Version = readonly [number, number, number]

/** A version text: an optional `v`, three numbers, then the end or a space. */
const versionText = /^v?(\d+)\.(\d+)\.(\d+)(?=$|\s)/

/**
 * Reads the numbers of a version text. The release name after the numbers is ignored.
 *
 * @param text - a tag such as `v0.7.0`, or a version such as `v0.6.1 manegre`.
 * @returns the version, or `undefined` when the text has no version (a `build-*` tag, or
 *     `unknown`).
 */
export function parseVersion(text: string | undefined): Version | undefined {
    const match = versionText.exec((text ?? "").trim())
    if (match === null) return undefined
    return [Number(match[1]), Number(match[2]), Number(match[3])]
}

/**
 * Compares two versions, major first.
 *
 * @returns `true` when `latest` is a higher version than `current`.
 */
export function isNewer(latest: Version, current: Version): boolean {
    for (let i = 0; i < 3; i++) {
        if (latest[i] !== current[i]) return latest[i] > current[i]
    }
    return false
}

// ========================================================================================
// 3. The cache: when a check is due, and the saved answer
// ========================================================================================

/** The saved answer: when the last check ran, and the tag it found (none on failure). */
export type UpdateCache = { checkedAt: number; latest?: string }

/**
 * Reads the saved answer. Anything else than the expected shape counts as no answer.
 *
 * @returns the answer, or `undefined`.
 */
export function readCache(saved: unknown): UpdateCache | undefined {
    if (typeof saved !== "object" || saved === null) return undefined
    const { checkedAt, latest } = saved as Record<string, unknown>
    if (typeof checkedAt !== "number" || !Number.isFinite(checkedAt)) return undefined
    if (latest !== undefined && typeof latest !== "string") return undefined
    return latest === undefined ? { checkedAt } : { checkedAt, latest }
}

/**
 * Whether a new request must run. It runs with no answer, after the interval, and when the
 * clock went back (the saved time lies in the future).
 *
 * @param cache - the saved answer, `undefined` for none.
 * @param now - the current time in milliseconds.
 * @param intervalMs - the least time between two requests.
 * @returns `true` when a request is due.
 */
export function checkDue(
    cache: UpdateCache | undefined,
    now: number,
    intervalMs: number,
): boolean {
    if (cache === undefined) return true
    const age = now - cache.checkedAt
    return age < 0 || age >= intervalMs
}

// ========================================================================================
// 4. The check: the request, the notice, and the one start-up call (the only I/O)
// ========================================================================================

/** The `fetch` the check uses. Injected, so a test needs no network. */
export type FetchFn = (url: string, init: RequestInit) => Promise<Response>

/** The request settings: where, as whom, how long to wait, how often. */
export type UpdateRequest = {
    url: string
    userAgent: string
    timeoutMs: number
    intervalMs: number
}

/** The side effects of a check, each injected. */
export type UpdateDeps = {
    fetch: FetchFn
    now: () => number
    read: () => unknown
    write: (cache: UpdateCache) => void
}

/**
 * Reads the tag name from the body of a GitHub release.
 *
 * @param body - the parsed JSON body.
 * @returns the `tag_name`, or `undefined` when the body has none.
 */
export function tagOf(body: unknown): string | undefined {
    if (typeof body !== "object" || body === null) return undefined
    // biome-ignore lint/style/useNamingConvention: the field name of the GitHub API
    const tag = (body as { tag_name?: unknown }).tag_name
    return typeof tag === "string" ? tag : undefined
}

/**
 * Asks the release URL for the newest tag. It sends no user data.
 *
 * @returns the tag, or `undefined` on any error or timeout.
 */
export async function fetchLatestTag(
    request: UpdateRequest,
    fetchFn: FetchFn,
): Promise<string | undefined> {
    try {
        const response = await fetchFn(request.url, {
            headers: {
                "User-Agent": request.userAgent,
                // biome-ignore lint/style/useNamingConvention: the HTTP header name
                Accept: "application/vnd.github+json",
            },
            signal: AbortSignal.timeout(request.timeoutMs),
        })
        if (!response.ok) return undefined
        return tagOf(await response.json())
    } catch {
        return undefined
    }
}

/**
 * The notice for the main menu.
 *
 * @param latest - the newest tag found, `undefined` for none.
 * @param current - the running version text.
 * @returns `update ready: <version> (open setup to update)`, or `undefined` when no newer
 *     version is known.
 */
export function updateNotice(
    latest: string | undefined,
    current: string | undefined,
): string | undefined {
    const newest = parseVersion(latest)
    const running = parseVersion(current)
    if (newest === undefined || running === undefined) return undefined
    if (!isNewer(newest, running)) return undefined
    return `update ready: ${newest.join(".")} (open setup to update)`
}

/**
 * Runs the check when it is wanted and due, else reads the saved answer. Never throws.
 *
 * @param current - the running version text.
 * @param wanted - whether the check is on (see [[checkWanted]]).
 * @param request - the request settings.
 * @param deps - the side effects, injected.
 * @returns the notice, or `undefined` when there is none.
 */
export async function checkForUpdate(
    current: string | undefined,
    wanted: boolean,
    request: UpdateRequest,
    deps: UpdateDeps,
): Promise<string | undefined> {
    if (!wanted || parseVersion(current) === undefined) return undefined
    let cache = readCache(deps.read())
    const now = deps.now()
    if (checkDue(cache, now, request.intervalMs)) {
        const latest = await fetchLatestTag(request, deps.fetch)
        cache = latest === undefined ? { checkedAt: now } : { checkedAt: now, latest }
        try {
            deps.write(cache)
        } catch {
            // the answer is kept for this run only
        }
    }
    return updateNotice(cache?.latest, current)
}

/** The check of this process, made once. */
let started: Promise<string | undefined> | undefined

/**
 * The notice of this process. The first call starts the check with the real settings,
 * the file system and the clock. Later calls share its answer. Never rejects.
 *
 * @returns the notice, or `undefined` when there is none.
 */
export function updateNoticeOnStart(): Promise<string | undefined> {
    started ??= runRealCheck()
    return started
}

/** Runs [[checkForUpdate]] with the real files, clock and `fetch`. */
async function runRealCheck(): Promise<string | undefined> {
    try {
        const data = updateData()
        const user = readJson(join(appDir(), UPDATE_SETTINGS_FILE), undefined)
        const wanted = checkWanted(data, process.env, user)
        const dir = cacheFolder(readSystem())
        const file = join(dir, UPDATE_CACHE_FILE)
        return await checkForUpdate(
            version,
            wanted,
            {
                url: data.url,
                userAgent: data.userAgent,
                timeoutMs: data.timeoutSeconds * MS_PER_SECOND,
                intervalMs: data.intervalHours * MS_PER_HOUR,
            },
            {
                fetch: (url, init) => fetch(url, init),
                now: () => Date.now(),
                read: () => readJson(file, undefined),
                write: (cache) => {
                    ensureDir(dir)
                    writeAtomic(file, writeJson(cache))
                },
            },
        )
    } catch {
        return undefined
    }
}
