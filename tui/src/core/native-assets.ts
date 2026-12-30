// SPDX-License-Identifier: GPL-3.0-or-later

// Native files inside the single executable. A program or Node addon cannot run from the
// executable's own bytes. The build stores each one as an asset (`native/<name>`), and the
// first use writes it to disk.
//
// They go in ONE cache folder, `<cache>/native/`. It is not a temporary folder: many Linux
// systems mount `/tmp` noexec. A stamp file (`.version`: the version and each file's size)
// says which version is there. A different or missing stamp empties the folder and extracts
// again. If the folder cannot be emptied (Windows keeps a loaded `.node` or `.dll` locked),
// the file goes to this process's temporary folder instead.
//
// The build brotli-compresses the assets (`dev/compress-native.ts`). The header holds the
// original size, so a reused extracted file costs no decompression.

import {
    chmodSync,
    existsSync,
    mkdirSync,
    readdirSync,
    readFileSync,
    renameSync,
    rmSync,
    statSync,
    writeFileSync,
} from "node:fs"
import { basename, join } from "node:path"
import { getRawAsset, isSea } from "node:sea"
import { brotliDecompressSync } from "node:zlib"
import { assetPath, cacheDir, version } from "./environment.js"
import { scratchFolder } from "./scratch.js"

/**
 * The compressed native of a key in the packed layout (the Linux build: a plain Node, the
 * bundle and `native/` and `assets/` folders instead of the single executable). The file is
 * named like the key with `_` for `/`.
 */
const packedNative = (key: string): string =>
    join(assetPath(".."), "native", key.replaceAll("/", "_"))

/**
 * Whether the natives come with the program: as assets of the single executable, or as the
 * files of the packed layout.
 */
export const inSingleExecutable = (): boolean =>
    isSea() || existsSync(packedNative("native/resvg.node"))

/** A native file as the cache sees it: its size, and how to get its bytes (on demand). */
export type Payload = { size: number; read: () => Uint8Array }

/** A plain byte array as a [[Payload]]; a payload stays as it is. */
const payloadOf = (bytes: Uint8Array | Payload): Payload =>
    bytes instanceof Uint8Array ? { size: bytes.length, read: () => bytes } : bytes

/** The magic that starts a compressed asset, then the original size (uint32, LE). */
const MAGIC = "BRO1"
const HEADER = 8

/**
 * A compressed asset (written by `dev/compress-native.ts`) as a [[Payload]]: the
 * size comes from the header, the bytes are inflated only when asked for.
 *
 * @throws Error if the asset lacks the header or inflates to another size.
 */
export function unpackNative(asset: Uint8Array): Payload {
    const view = Buffer.from(asset.buffer, asset.byteOffset, asset.byteLength)
    if (view.length < HEADER || view.toString("latin1", 0, 4) !== MAGIC)
        throw new Error("a native asset is not in the compressed format")
    const size = view.readUInt32LE(4)
    return {
        size,
        read: () => {
            const raw = brotliDecompressSync(view.subarray(HEADER))
            if (raw.length !== size)
                throw new Error(`a native asset inflated to ${raw.length}, not ${size}`)
            return raw
        },
    }
}

/** The name of the stamp file inside the native folder. */
const STAMP = ".version"

/** What the stamp holds: the version and the size of each extracted file. */
type Stamp = { version: string; files: Record<string, number> }

/** Reads the stamp; `undefined` if it is missing or not a stamp. */
function readStamp(dir: string): Stamp | undefined {
    try {
        const stamp = JSON.parse(readFileSync(join(dir, STAMP), "utf-8")) as Stamp
        if (
            typeof stamp.version !== "string" ||
            typeof stamp.files !== "object" ||
            stamp.files === null
        )
            return undefined
        return stamp
    } catch {
        return undefined
    }
}

/** Writes a file through a uniquely named neighbour renamed into place. */
function writeAtomic(target: string, bytes: Uint8Array | string, mode?: number): void {
    const temporary = `${target}.${process.pid}.tmp`
    try {
        writeFileSync(temporary, bytes)
        if (mode !== undefined) chmodSync(temporary, mode)
        renameSync(temporary, target)
    } finally {
        rmSync(temporary, { force: true })
    }
}

/**
 * Puts one native file in the cache's native folder, keeping that folder to one version.
 *
 * @param dir - the native folder (`<cache>/native`).
 * @param name - the file name.
 * @param bytes - the file.
 * @param current - the version of this program.
 * @param remove - removes one entry of the folder (replaceable to simulate a locked file).
 * @returns the path of the file.
 * @throws if the folder cannot be emptied or written.
 */
export function placeInCache(
    dir: string,
    name: string,
    file: Uint8Array | Payload,
    current: string,
    remove: (path: string) => void = (path) =>
        rmSync(path, { recursive: true, force: true }),
): string {
    const bytes = payloadOf(file)
    const target = join(dir, name)
    let stamp = readStamp(dir)
    if (
        stamp !== undefined &&
        stamp.version === current &&
        stamp.files[name] === bytes.size
    ) {
        try {
            if (statSync(target).size === bytes.size) return target
        } catch {
            // gone: extracted again below
        }
    }
    mkdirSync(dir, { recursive: true })
    if (stamp === undefined || stamp.version !== current) {
        // another version, or no usable stamp: nothing of it stays
        for (const entry of readdirSync(dir)) remove(join(dir, entry))
        stamp = { version: current, files: {} }
    }
    writeAtomic(target, bytes.read(), 0o755)
    stamp.files[name] = bytes.size
    writeAtomic(join(dir, STAMP), JSON.stringify(stamp))
    return target
}

/**
 * Puts one native file in a plain folder (the temporary fallback), replacing a file there.
 */
function placeIn(dir: string, name: string, file: Uint8Array | Payload): string {
    const bytes = payloadOf(file)
    const target = join(dir, name)
    try {
        if (statSync(target).size === bytes.size) return target
    } catch {
        // not there yet
    }
    mkdirSync(dir, { recursive: true })
    writeAtomic(target, bytes.read(), 0o755)
    return target
}

/**
 * The bytes of a native asset, inflated in memory. Nothing is written to disk: use it for
 * a file that a program reads itself (the WebAssembly of `frizbee`), so a start leaves no
 * file in the cache.
 *
 * @param key - the asset key, `native/<file name>`.
 * @throws Error if the program is not the single executable or has no such asset.
 */
export function readNativeAsset(key: string): Uint8Array {
    return nativePayload(key).read()
}

/** The compressed asset of a key as a [[Payload]]; throws if the program has none. */
function nativePayload(key: string): Payload {
    if (!inSingleExecutable())
        throw new Error(`${key}: not running from the single executable`)
    return unpackNative(
        isSea()
            ? new Uint8Array(getRawAsset(key))
            : new Uint8Array(readFileSync(packedNative(key))),
    )
}

/**
 * The path of a native asset on disk, written the first time (see the top of this file).
 *
 * @param key - the asset key, `native/<file name>`.
 * @returns the absolute path of the extracted file (executable bit set).
 * @throws Error if the program is not the single executable or has no such asset.
 */
export function extractNativeAsset(key: string): string {
    const bytes = nativePayload(key)
    return placeNative(
        () => join(cacheDir(), "native"),
        () => scratchFolder("native"),
        basename(key),
        bytes,
        version,
    )
}

/**
 * [[placeInCache]], and when that fails, a plain folder of this process's temporary files.
 * The cache is never touched by the fallback, and no second copy goes in it.
 *
 * @param cache - the native folder of the cache (asked for lazily: the cache may be
 *     unusable).
 * @param fallback - the temporary folder (asked for only when needed).
 */
export function placeNative(
    cache: () => string,
    fallback: () => string,
    name: string,
    bytes: Uint8Array | Payload,
    current: string,
    remove?: (path: string) => void,
): string {
    try {
        return placeInCache(cache(), name, bytes, current, remove)
    } catch {
        return placeIn(fallback(), name, bytes)
    }
}

/**
 * Loads a native Node addon from a file and returns its exports.
 *
 * @param file - the path of the `.node` file.
 */
export function loadNativeAddon(file: string): Record<string, unknown> {
    const holder: { exports: Record<string, unknown> } = { exports: {} }
    process.dlopen(holder, file)
    return holder.exports
}
