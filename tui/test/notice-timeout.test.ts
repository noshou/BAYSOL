// SPDX-License-Identifier: GPL-3.0-or-later

import assert from "node:assert/strict"
import { test } from "node:test"
import { noticeSeconds } from "../src/ui/grid.js"

test("noticeSeconds: absent or invalid is 5 seconds", () => {
    for (const bad of [undefined, "", "soon", "-5", "1.0e7"])
        assert.equal(noticeSeconds(bad), 5)
})

test("noticeSeconds: 0 is never, the limits are 1.5 s and one day", () => {
    assert.equal(noticeSeconds("0"), 0)
    assert.equal(noticeSeconds("1"), 1.5)
    assert.equal(noticeSeconds("2.125"), 2.125)
    assert.equal(noticeSeconds(" 30 "), 30)
    assert.equal(noticeSeconds("999999999"), 86400)
})
