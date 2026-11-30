// SPDX-License-Identifier: LGPL-3.0-or-later

// Compresses one native file for the SEA assets of `baysol-tui` (stage `tui` of
// `bysl pkg`): `node compress-native.ts <in> <out>`. The output is the magic `BRO1`, the
// size of the original as a 32-bit little-endian number, then the brotli stream (quality
// 11, 16 MiB window). The reader is `core/native-assets.ts` (`unpackNative`); keep the
// two in step. Brotli is built into Node, so the packaged program needs no other codec.
// Node runs the TypeScript itself (type stripping), so there is nothing to compile.

import { readFileSync, writeFileSync } from "node:fs"
import { brotliCompressSync, constants } from "node:zlib"

const [input, output] = process.argv.slice(2)
if (input === undefined || output === undefined) {
    console.error("usage: node compress-native.ts <in> <out>")
    process.exit(2)
}
const data = readFileSync(input)
const packed = brotliCompressSync(data, {
    params: {
        [constants.BROTLI_PARAM_QUALITY]: 11,
        [constants.BROTLI_PARAM_LGWIN]: 24,
        [constants.BROTLI_PARAM_SIZE_HINT]: data.length,
    },
})
const header = Buffer.alloc(8)
header.write("BRO1", 0, "latin1")
header.writeUInt32LE(data.length, 4)
writeFileSync(output, Buffer.concat([header, packed]))
