// SPDX-License-Identifier: LGPL-3.0-or-later

// Sixel: the sixel pictures of the terminal (support, detection, encoding, raster, cache).
//
// The parts are in this folder; code outside it imports from this file.

export {
    cacheMatches,
    formatSixelHeader,
    parseSixelCache,
    parseSixelHeader,
    readSixelCache,
    SIXEL_ENCODER,
    type SixelCacheEntry,
    sixelCacheName,
    writeRunBytes,
    writeSixelCache,
} from "./cache.js"

export { detectSixel, judgeSixel, parseTerminalReplies } from "./detect.js"

export { encodeSixel } from "./encode.js"

export { RASTER_FORMATS, rasterise } from "./raster.js"

export { getSixelSupport, setSixelSupport } from "./support.js"

export type { CellSize, RgbaImage, SixelBox } from "./types.js"

export {
    type CellState,
    CellWatcher,
    REPLY_WAIT_MS,
    RESIZE_SETTLE_MS,
    type WatchStream,
} from "./watch.js"
