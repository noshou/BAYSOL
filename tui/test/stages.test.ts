// SPDX-License-Identifier: GPL-3.0-or-later

import assert from "node:assert/strict"
import { test } from "node:test"
import { type Stages, stageLine, stagesAfter } from "../src/store/run/stages.js"

const read = (lines: string[]): Stages | undefined =>
    lines.reduce(stagesAfter, undefined as Stages | undefined)

test("stages: the scaffold lines of a run, up to the fit", () => {
    const lines = [
        "=== model ring ===",
        "scaffold: stages: hydrogens minimize fit",
        "scaffold: hydrogens: frame 1 of 2 (OpenMM)",
        "scaffold: minimize: frame 1 of 2 (OpenMM)",
    ]
    const now = read(lines)
    assert.ok(now)
    assert.equal(stageLine(now), "✓ hydrogens  ▸ minimize  · fit  frame 1 of 2 (OpenMM)")
    const fit = read([...lines, "scaffold: fit: 2 structure(s) ready", "chain 1"])
    assert.ok(fit)
    assert.equal(stageLine(fit), "✓ hydrogens  ✓ minimize  ▸ fit")
    assert.equal(read([...lines, "=== model crambin ==="]), undefined)
})
