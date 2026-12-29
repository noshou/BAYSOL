// SPDX-License-Identifier: GPL-3.0-or-later

import assert from "node:assert/strict"
import { before, describe, it } from "node:test"
import {
    containsMatch,
    initMatcher,
    matchText,
    rankMatches,
    typoLimit,
} from "../../src/ui/match.js"

before(async () => {
    await initMatcher()
})

describe("the typo limit", () => {
    it("is one error for each four letters", () => {
        const limits = [1, 3, 4, 7, 8, 12].map((n) => typoLimit("x".repeat(n)))
        assert.deepEqual(limits, [0, 0, 1, 1, 2, 3])
    })
})

describe("matching a text", () => {
    it("gives the kinds in the order exact, prefix, contains, fuzzy", () => {
        assert.equal(matchText("plot", "the plot of a fit")?.kind, "exact")
        assert.equal(matchText("plo", "the plot of a fit")?.kind, "prefix")
        assert.equal(matchText("lot", "the plot of a fit")?.kind, "contains")
        assert.equal(matchText("sttings", "global settings")?.kind, "fuzzy")
    })
    it("lets a word of three letters or fewer have no fuzzy match", () => {
        assert.equal(matchText("pot", "plot"), null)
        assert.equal(matchText("fti", "the fit"), null)
    })
    it("finds the letters of a longer word in order, with a typo for each four", () => {
        assert.equal(matchText("stngs", "global settings")?.kind, "fuzzy")
        assert.equal(matchText("sxttings", "global settings")?.kind, "fuzzy")
        assert.equal(matchText("zzzzzzzz", "global settings"), null)
    })
    it("needs every word of the query, in any order", () => {
        assert.notEqual(matchText("fit plot", "the plot of a fit"), null)
        assert.equal(matchText("fit table", "the plot of a fit"), null)
    })
    it("matches everything for an empty query, ignoring case", () => {
        assert.deepEqual(matchText("  ", "x"), { kind: "exact", fuzzy: 0, cost: 0 })
        assert.equal(matchText("PLOT", "Plot")?.kind, "exact")
    })
    it("uses the worst kind of the words", () => {
        assert.equal(matchText("plot lot", "the plot")?.kind, "contains")
    })
})

describe("containsMatch", () => {
    it("is true for a correct match and false for a fuzzy match", () => {
        assert.equal(containsMatch("lot", "the plot"), true)
        assert.equal(containsMatch("sttings", "global settings"), false)
        assert.equal(containsMatch("zzz", "the plot"), false)
    })
})

describe("ranking", () => {
    const items = ["a plot of fits", "plot", "the ploter", "ptlotting", "sample plots"]
    it("puts exact before prefix before contains before fuzzy", () => {
        assert.deepEqual(rankMatches(items, "plot", (s) => s), [
            "a plot of fits",
            "plot",
            "the ploter",
            "sample plots",
            "ptlotting",
        ])
    })
    it("keeps the list order among equals; an empty query returns all", () => {
        assert.deepEqual(rankMatches(["b", "a", "c"], "", (s) => s), ["b", "a", "c"])
        const same = ["x plot", "y plot"]
        assert.deepEqual(rankMatches(same, "plot", (s) => s), same)
    })
})

describe("the pager find", () => {
    it("finds the text as it is, or its words in any order, never a typo", async () => {
        const { findLines } = await import("../../src/ui/pager.js")
        const lines = ["alpha beta", "beta then alpha", "alfa beta", "a.b", "x"]
        assert.deepEqual(findLines(lines, "alpha"), [0, 1])
        assert.deepEqual(findLines(lines, "beta alpha"), [0, 1])
        assert.deepEqual(findLines(lines, "a.b"), [3])
        assert.deepEqual(findLines(lines, "!!"), [])
        assert.deepEqual(findLines(lines, ""), [])
    })
})
