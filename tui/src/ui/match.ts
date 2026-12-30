// SPDX-License-Identifier: GPL-3.0-or-later

// The one matcher of every type-to-find list: navigate, the pagers and the sheet
// viewer. A line matches when each word of the query matches it. A word matches in four
// ways, best first: `exact` (a whole word of the text), `prefix` (the start of a word
// of the text), `contains` (anywhere in the text) and `fuzzy`. The first three are the
// "correct" matches and are found here, with no typo. A fuzzy match is made by `frizbee`
// (SIMD fuzzy matching in WebAssembly): the letters of the word in order, with up to one
// typo (a letter missing from the text) for each four letters of the word. A word of three
// letters or fewer is never fuzzy. A correct match always comes before a fuzzy one.
//
// `initMatcher` loads the WebAssembly once at the start of the program. Until it ran
// (and in a test that does not call it) there are no fuzzy matches, only the correct ones.

import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import frizbee, { Haystacks, Matcher } from "frizbee"
import { inSingleExecutable, readNativeAsset } from "../core/native-assets.js"

/** The asset key of the WebAssembly file of `frizbee` in the single executable. */
const FRIZBEE_WASM = "native/frizbee.wasm"

/** Whether `initMatcher` finished. */
let ready = false

/** Why `initMatcher` failed, until it works. */
let failure: string | undefined

/**
 * Why the typo tier is off, so a screen can say it instead of finding less in silence.
 *
 * @returns the reason, or `undefined` when the matcher is ready.
 */
export function fuzzyProblem(): string | undefined {
    return ready ? undefined : (failure ?? "not loaded yet")
}

/**
 * The WebAssembly file of the npm package. `import.meta.resolve` does not exist in the
 * packed program, so this runs only outside it.
 */
function npmWasm(): Uint8Array {
    const file = import.meta.resolve("frizbee/frizbee_wasm_bg.wasm")
    return readFileSync(fileURLToPath(file))
}

/**
 * Loads the WebAssembly of `frizbee`. Call it once before the first fuzzy match: it reads
 * the bytes from the assets of the packed program (in memory: a start writes no file to
 * the cache), else from the npm package.
 *
 * @returns once the matcher is ready; later calls return at once.
 * @throws if the file cannot be read or is not a WebAssembly module.
 */
export async function initMatcher(): Promise<void> {
    if (ready) return
    try {
        const bytes = inSingleExecutable() ? readNativeAsset(FRIZBEE_WASM) : npmWasm()
        // biome-ignore lint/style/useNamingConvention: the option name of frizbee
        await frizbee({ module_or_path: bytes })
        ready = true
        failure = undefined
    } catch (error) {
        failure = error instanceof Error ? error.message : String(error)
        throw error
    }
}

/** How well a text matches a query, best first. */
type MatchKind = "exact" | "prefix" | "contains" | "fuzzy"

/**
 * The result of a match.
 *
 * @property kind - the worst way in which a word of the query matched.
 * @property fuzzy - how many words of the query matched only as a fuzzy match.
 * @property cost - the sum of the offsets and the fuzzy scores, lower is better; sorts the
 *     matches with the same kind and the same number of fuzzy words.
 */
export type Match = { kind: MatchKind; fuzzy: number; cost: number }

const kindOrder: Record<MatchKind, number> = { exact: 0, prefix: 1, contains: 2, fuzzy: 3 }

/**
 * The most typos a query word may have.
 *
 * @param word - the query word.
 * @returns one for each four letters, so 0 for a word of 1 to 3 letters (no fuzzy match).
 */
export function typoLimit(word: string): number {
    return Math.floor(word.length / 4)
}

/**
 * The Greek letters: the lower case symbol, its name, and the Latin letters that it looks
 * like (the first) or sounds like. A query word of any of them finds the symbol and the
 * name, so `rho`, `p`, `r` and the symbol all find `ρ`.
 */
const GREEK: Record<string, readonly [name: string, ...letters: string[]]> = {
    α: ["alpha", "a"],
    β: ["beta", "b"],
    γ: ["gamma", "y", "g"],
    δ: ["delta", "d"],
    ε: ["epsilon", "e"],
    ζ: ["zeta", "z"],
    η: ["eta", "n", "e", "h"],
    θ: ["theta", "o", "th"],
    ι: ["iota", "i"],
    κ: ["kappa", "k"],
    λ: ["lambda", "l"],
    μ: ["mu", "u", "m"],
    ν: ["nu", "n", "v"],
    ξ: ["xi", "x", "ks"],
    ο: ["omicron", "o"],
    π: ["pi", "n", "p"],
    ρ: ["rho", "p", "r"],
    σ: ["sigma", "s"],
    τ: ["tau", "t"],
    υ: ["upsilon", "u", "y"],
    φ: ["phi", "f", "ph"],
    χ: ["chi", "x", "ch"],
    ψ: ["psi", "y", "ps"],
    ω: ["omega", "w", "o"],
}

/** Signs of the science texts and the words that find them. */
const SIGNS: Record<string, string> = {
    "\u00c5": " angstrom ",
    "\u212b": " angstrom ",
    "°": " degree deg ",
    "±": " plusminus pm ",
    "×": " times x ",
    "∞": " infinity ",
    "≤": " le ",
    "≥": " ge ",
    "≈": " approx ",
    "→": " to ",
}

/** The text in a form that can be searched: no accent, lower case, subscripts as digits. */
function plain(text: string): string {
    // the signs first: `Å` would lose its ring in the decomposition
    const signs = text.replace(/[\u00c5\u212b°±×∞≤≥≈→]/gu, (c) => SIGNS[c] ?? c)
    return signs
        .normalize("NFKD")
        .replace(/\p{M}/gu, "")
        .toLowerCase()
        .replace(/ς/gu, "σ")
}

/**
 * A text of the program as it is searched. A Greek letter in it adds its name, in place
 * and again as a word, and the Latin letters it looks like (`ρₑ` adds `rhoe`, `rho`, `r`,
 * `p`), so a query in any of the forms finds it. Accents go, subscripts and superscripts
 * become digits and letters (`c₁` is `c1`), and the case is ignored.
 *
 * @param text - a text of the program.
 * @returns the text to search.
 */
function foldText(text: string): string {
    const lower = plain(text)
    if (!/[α-ω]/u.test(lower)) return lower
    const letters = new Set<string>()
    const row = (c: string) => GREEK[c] ?? [c]
    const spelled = lower.replace(/[α-ω]/gu, (c) => row(c)[0] as string)
    // glued with the next letters: `pe` for `ρₑ`; each letter alone: `r`, `p`
    const look = lower.replace(/[α-ω]/gu, (c) => row(c)[1] ?? c)
    for (const c of lower) for (const x of GREEK[c] ?? []) letters.add(x)
    return `${lower} ${spelled} ${look} ${[...letters].join(" ")}`
}

/** What the user typed, as it is matched: like [[foldText]], a Greek letter is its name. */
function foldQuery(query: string): string {
    return plain(query).replace(/[α-ω]/gu, (c) => GREEK[c]?.[0] ?? c)
}

/** The words of a text: runs of letters and digits, lower case. */
function wordsOf(text: string): string[] {
    return text.toLowerCase().split(/[^\p{L}\p{N}]+/u).filter((w) => w !== "")
}

/** How one query word matches the text with no typo: its kind and cost, `null` if not. */
function correctMatch(word: string, text: string, tokens: string[]): Match | null {
    if (tokens.includes(word)) return { kind: "exact", fuzzy: 0, cost: 0 }
    if (tokens.some((t) => t.startsWith(word))) return { kind: "prefix", fuzzy: 0, cost: 0 }
    const at = text.indexOf(word)
    if (at >= 0) return { kind: "contains", fuzzy: 0, cost: at / (text.length + 1) }
    return null
}

/**
 * The fuzzy score of one word against each of the texts, in one call.
 *
 * @param word - the query word, four letters or more.
 * @param texts - the texts.
 * @returns for each text its score (higher is better), `undefined` for no match; all
 *     `undefined` while the matcher is not ready.
 */
function fuzzyScores(word: string, texts: readonly string[]): (number | undefined)[] {
    const scores: (number | undefined)[] = texts.map(() => undefined)
    if (!ready || texts.length === 0) return scores
    const matcher = new Matcher(word, { maxTypos: typoLimit(word), casing: "ignore" })
    const haystacks = new Haystacks([...texts])
    try {
        for (const m of matcher.matchList(haystacks)) scores[m.index] = m.score
    } finally {
        matcher.free()
        haystacks.free()
    }
    return scores
}

/**
 * Matches many texts against a query.
 *
 * @param query - what the user typed; the words are separated by spaces.
 * @param texts - the texts to search.
 * @returns for each text its [[Match]], `null` when a word of the query matches nowhere.
 *     An empty query matches every text as `exact` with cost 0.
 */
function matchTexts(query: string, texts: readonly string[]): (Match | null)[] {
    const words = wordsOf(foldQuery(query))
    if (words.length === 0) return texts.map(() => ({ kind: "exact", fuzzy: 0, cost: 0 }))
    const lowers = texts.map(foldText)
    const tokens = lowers.map(wordsOf)
    const results: (Match | null)[] = texts.map(() => ({
        kind: "exact",
        fuzzy: 0,
        cost: 0,
    }))
    for (const word of words) {
        // the texts the word still has to match with a typo
        const open: number[] = []
        texts.forEach((_, i) => {
            const have = results[i]
            if (have === null || have === undefined) return
            const m = correctMatch(word, lowers[i] as string, tokens[i] as string[])
            if (m === null) {
                if (typoLimit(word) > 0) open.push(i)
                else results[i] = null
                return
            }
            if (kindOrder[m.kind] > kindOrder[have.kind]) have.kind = m.kind
            have.cost += m.cost
        })
        const scores = fuzzyScores(word, open.map((i) => lowers[i] as string))
        open.forEach((i, k) => {
            const have = results[i]
            const score = scores[k]
            if (have === null || have === undefined) return
            if (score === undefined) results[i] = null
            else {
                have.kind = "fuzzy"
                have.fuzzy += 1
                have.cost -= score
            }
        })
    }
    return results
}

/**
 * Matches a text against a query ([[matchTexts]] for one text).
 *
 * @param query - what the user typed.
 * @param text - the text to search.
 * @returns the match, or `null` when a word of the query matches nowhere.
 */
export function matchText(query: string, text: string): Match | null {
    return matchTexts(query, [text])[0] ?? null
}

/**
 * Whether a text holds the query in a correct way (exact, prefix or contains): the
 * match that "next match" and "previous match" step through in a pager. No typo, so no
 * need for the WebAssembly.
 *
 * @param query - what the user typed.
 * @param text - the text to search.
 * @returns `true` for a correct match, `false` for a typo match or none.
 */
export function containsMatch(query: string, text: string): boolean {
    const words = wordsOf(foldQuery(query))
    const lower = foldText(text)
    const tokens = wordsOf(lower)
    return words.every((w) => correctMatch(w, lower, tokens) !== null)
}

/**
 * The items that match a query, best first: by kind, then by cost, then in the order of
 * the list (the sort is stable, so a tie keeps the order of the caller, for example the
 * items of the current project first).
 *
 * @param items - the items.
 * @param query - what the user typed.
 * @param textOf - the text of an item that the query is matched against.
 * @returns the matching items; all of them, in order, for an empty query.
 */
export function rankMatches<T>(
    items: readonly T[],
    query: string,
    textOf: (item: T) => string
): T[] {
    const matches = matchTexts(query, items.map(textOf))
    const scored: { item: T; m: Match; at: number }[] = []
    items.forEach((item, at) => {
        const m = matches[at]
        if (m !== null && m !== undefined) scored.push({ item, m, at })
    })
    scored.sort(
        (x, y) =>
            kindOrder[x.m.kind] - kindOrder[y.m.kind] ||
            x.m.fuzzy - y.m.fuzzy ||
            x.m.cost - y.m.cost ||
            x.at - y.at
    )
    return scored.map((s) => s.item)
}
