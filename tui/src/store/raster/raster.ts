// SPDX-License-Identifier: LGPL-3.0-or-later

// Raster: the raster images of the terminal (cache, scale).
//
// The parts are in this folder; code outside it imports from this file.

export { decodeRaster, encodeRaster, RASTER_MAX_RAW, rasterCacheName } from "./cache.js"

export { flattenOnWhite, resizeRgba } from "./scale.js"
