// SPDX-License-Identifier: LGPL-3.0-or-later

// Frame: the rendered frames of the terminal (render, worker, cache).
//
// The parts are in this folder; code outside it imports from this file.

export {
    ByteLru,
    type Frame,
    type FrameJob,
    FrameLru,
    FrameQueue,
    frameKey,
} from "./cache.js"

export { type RenderRequest, renderFrame, renderOffThread } from "./render.js"
