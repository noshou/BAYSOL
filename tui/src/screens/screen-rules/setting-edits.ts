// SPDX-License-Identifier: LGPL-3.0-or-later

// Setting edits: the rules of the settings editors, from typed text to a value.

import { totalmem } from "node:os"
import { type NumberRules, padWidth, parseNumber, wrapText } from "../../core/terminal.js"
import {
    colourWords,
    listedName,
    looksLikeCode,
    parseColourCode,
    splitTopLevel,
} from "../../store/colour/colour.js"
import {
    type LadderMap,
    type LadderRung,
    type PartKind,
    SettingDef,
    type SettingValue,sameValue,
    validateValue
} from "../../store/settings/settings.js"
import { type KeyInput, keys } from "../../ui/interaction.js"
import { TextBuffer } from "../../ui/text/text.js"

// ========================================================================================
// 3. Settings: typed text to a value, and how a value shows
// ========================================================================================

/** How an edit ended: with a value, abandoned, or by ^x (leave the whole sheet). */
export type EditEnd<V> = { kind: "done"; value: V } | { kind: "cancel" } | { kind: "back" }

/**
 * A set of choices being toggled (the `set` settings, shown as tabs): `options`,
 * `selected`, the `focus`ed tab and the last `error`.
 */
export type TabsEdit = {
    options: readonly string[]
    selected: ReadonlySet<string>
    focus: number
    error?: string
}

/** What Esc says when no choice is on: a set needs at least one. */
export const PICK_ONE_NOTE = "pick one or more"

/**
 * Opens a set of choices with the first tab in focus.
 *
 * @param choices - every choice of the setting.
 * @param current - the choices that are on.
 */
export function openTabs(choices: readonly string[], current: readonly string[]): TabsEdit {
    return { options: choices, selected: new Set(current), focus: 0 }
}

/**
 * One key on the tabs: arrows move, Tab cycles, Enter/Space toggle, Esc ends (one must be
 * on). Returns the next state and the end, if Esc or ^x ended it.
 *
 * @param edit - the state.
 * @param press - the key.
 */
export function stepTabs(
    edit: TabsEdit,
    press: KeyInput,
): { state: TabsEdit; end?: EditEnd<string[]> } {
    const n = edit.options.length
    const moved = (focus: number) => ({ state: { ...edit, focus, error: undefined } })
    if (press.is(keys.back)) return { state: edit, end: { kind: "back" } }
    if (press.is(keys.escape)) {
        if (edit.selected.size === 0) return { state: { ...edit, error: PICK_ONE_NOTE } }
        const value = edit.options.filter((o) => edit.selected.has(o))
        return { state: edit, end: { kind: "done", value } }
    }
    if (press.is(keys.enter) || press.is(keys.mark)) {
        const option = edit.options[edit.focus] as string
        const selected = new Set(edit.selected)
        if (!selected.delete(option)) selected.add(option)
        return { state: { ...edit, selected, error: undefined } }
    }
    if (press.is(keys.right)) return moved(Math.min(n - 1, edit.focus + 1))
    if (press.is(keys.left)) return moved(Math.max(0, edit.focus - 1))
    if (press.is(keys.tab)) return moved((edit.focus + 1) % n)
    return { state: edit }
}

/** The longest text typed into a setting (a tuple is one line). */
export const maxSettingText = 60

/** The most digits of a whole number taken: what a 64 bit number says exactly. */
const maxIntDigits = 15

/** What a number setting accepts as text, for `parseNumber` (not its limits). */
export const numberRules: Record<"int" | "float", NumberRules> = {
    int: {
        whole:         true,
        signed:        true,
        maxDigits:     maxIntDigits,
        digitsMessage: `${maxIntDigits} digits at most`,
    },
    float: {},
}

/** One part of a tuple as typed: a number, or a colour (a name or a code, as typed). */
export function parsePart(
    kind: PartKind,
    text: string,
): { value: number | string } | { error: string } {
    if (kind !== "colour") return parseNumber(text, numberRules[kind])
    return { value: text.trim() }
}

/** The words that stand for "not given" in an optional number: blank, these. */
const nullWords = ["auto", "none"]

/** What an optional number shows when it is not given: `auto` (whole), `none` (float). */
const nullWord = (def: SettingDef): string =>
    def.kind === "optionalInt" ? "auto" : "none"

/** A hyphen that is a minus (`lo-hi`), not the sign of an exponent (`1e-3`). */
const rangeHyphen = /(?<![eE])-/

/** The `lo-hi` pairs of a text such as `0.1-0.2, 0.5-0.6` (blank or `none`: no range). */
function parseRanges(text: string): { value: number[][] } | { error: string } {
    const t = text.trim()
    if (t === "" || t.toLowerCase() === "none") return { value: [] }
    const pairs: number[][] = []
    for (const piece of t.split(",")) {
        const ends = piece.split(rangeHyphen)
        if (ends.length !== 2) return { error: "ranges are lo-hi, with commas" }
        const nums: number[] = []
        for (const end of ends) {
            const n = parseNumber(end)
            if ("error" in n) return { error: `${piece.trim()}: ${n.error}` }
            nums.push(n.value)
        }
        pairs.push(nums)
    }
    return { value: pairs }
}

/** The words of a list typed with commas or blanks between them. */
const listWords = (text: string): string[] =>
    text.split(/[\s,]+/).filter((w) => w !== "")

/** One size as typed: `76x5` (also `76 x 5`, `76×5`); the `x` is joined to its numbers. */
const sizeText = /^(\d+)x(\d+)$/

/** The `WIDTHxHEIGHT` sizes of a text such as `76x5, 100x9`. */
function parseSizes(text: string): { value: number[][] } | { error: string } {
    const sizes: number[][] = []
    for (const word of listWords(text.replace(/\s*[x×]\s*/gi, "x"))) {
        const m = sizeText.exec(word)
        if (m === null) return { error: "a size is WIDTHxHEIGHT: 76x5" }
        sizes.push([Number(m[1]), Number(m[2])])
    }
    return { value: sizes }
}

/** A tuple value from its parts: an array, or an object keyed by the names of the parts. */
export function tupleOf(def: SettingDef, parts: (number | string)[]): SettingValue {
    return def.isRecord
        ? Object.fromEntries(def.partNames.map((n, i) => [n, parts[i] as number]))
        : parts
}

/** Whether a setting is a tuple with a colour part (`colour, opacity`). */
export const hasColourPart = (def: SettingDef): boolean =>
    def.kind === "tuple" && def.partKinds.includes("colour")

/**
 * The tuple the parts make, checked as a whole: the value `validateValue` accepts, or the
 * error.
 *
 * @param def - the tuple setting.
 * @param parts - one value for each part, in order.
 */
export function finishTuple(
    def: SettingDef,
    parts: (number | string)[],
): { value: SettingValue } | { error: string } {
    const checked = validateValue(def, tupleOf(def, parts))
    return checked.ok ? { value: checked.value } : { error: checked.error }
}

// --- a number typed into the value cell of the sheet

/** The longest text typed into a number (what a cell can show beside its cursor). */
export const maxNumberText = 16

/** What the editor says when a character past [[maxNumberText]] is refused. */
export const CAP_NOTE = `${maxNumberText} characters at most`

/** The lines of a message under a value in the table (an error): two at most. */
const noteLinesMax = 2

/**
 * A message under a value, wrapped to the column in at most two lines.
 *
 * @param text - the message.
 * @param cells - the room.
 */
export function noteLines(text: string, cells: number): string[] {
    return wrapText(text, cells).slice(0, noteLinesMax)
}

/** The rows an inline error may take under the table row (reserved while editing). */
export const NUMBER_NOTE_ROWS = noteLinesMax

/**
 * An `int` or `float` being typed into its row: `def`, the `buffer`, the last `error`
 * (cleared by the next key).
 */
export type NumberEdit = { def: SettingDef; buffer: TextBuffer; error?: string }

/**
 * Opens a number for editing: its value as text, the cursor at the end.
 *
 * @param def - the setting (an `int` or a `float`).
 * @param current - its value now.
 */
export function openNumber(def: SettingDef, current: SettingValue): NumberEdit {
    const empty = new TextBuffer("", undefined, maxNumberText)
    return { def, buffer: empty.replace(String(current)) }
}

/** Whether a press typed only blanks: a number never has one. */
const isBlank = (press: KeyInput): boolean => press.typed && press.text.trim() === ""

/**
 * One key while a number is typed: editing keys change the text (past the cap it says so,
 * blanks are dropped), Enter takes a number within the setting's limits, Esc drops the
 * edit, ^x leaves the sheet. Returns the next state and the end, if the key ended it.
 *
 * @param edit - the state.
 * @param press - the key.
 */
export function stepNumber(
    edit: NumberEdit,
    press: KeyInput,
): { state: NumberEdit; end?: EditEnd<number> } {
    if (press.is(keys.escape)) return { state: edit, end: { kind: "cancel" } }
    if (press.is(keys.back)) return { state: edit, end: { kind: "back" } }
    if (press.is(keys.enter)) {
        const parsed = parseSetting(edit.def, edit.buffer.text)
        if ("error" in parsed) return { state: { ...edit, error: parsed.error } }
        return { state: edit, end: { kind: "done", value: parsed.value as number } }
    }
    if (isBlank(press)) return { state: edit }
    if (press.typed && edit.buffer.full) return { state: { ...edit, error: CAP_NOTE } }
    let buffer: TextBuffer
    if (press.typed) buffer = edit.buffer.insert(press.text)
    else if (press.is(keys.backspace)) buffer = edit.buffer.backspace()
    else if (press.is(keys.delete)) buffer = edit.buffer.delete()
    else if (press.is(keys.left)) buffer = edit.buffer.left()
    else if (press.is(keys.right)) buffer = edit.buffer.right()
    else if (press.is(keys.home)) buffer = edit.buffer.home()
    else if (press.is(keys.end)) buffer = edit.buffer.end()
    else return { state: edit }
    return { state: { ...edit, buffer, error: undefined } }
}

/**
 * Pasted text into a number: inserted at the cursor, blanks dropped.
 *
 * @param edit - the state.
 * @param text - what was pasted.
 */
export function pasteNumber(edit: NumberEdit, text: string): NumberEdit {
    return {
        ...edit,
        buffer: edit.buffer.insert(text.replace(/\s+/g, "")),
        error: undefined,
    }
}

// --- a tuple edited part by part

/**
 * A tuple being edited: `def`, the `texts` of each part (a colour part holds its name or
 * code), the `focus`ed part, the `fresh` number parts not yet typed into (the first key
 * replaces them) and the last `error` (cleared by the next key).
 */
export type TupleEdit = {
    def: SettingDef
    texts: readonly string[]
    focus: number
    fresh: ReadonlySet<number>
    error?: string
}

/**
 * What a key did to a tuple: the next state, the end if it ended the edit, and `pick`
 * when Enter on a colour part asks for that part's picker.
 */
export type TupleStep = { state: TupleEdit; end?: EditEnd<SettingValue>; pick?: boolean }

/** Whether the part in focus is a colour. */
const colourFocused = (edit: TupleEdit): boolean =>
    edit.def.partKinds[edit.focus] === "colour"

/**
 * Opens a tuple with each part as it is now, the first part in focus.
 *
 * @param def - the setting (a `tuple`).
 * @param current - its value now.
 */
export function openTuple(def: SettingDef, current: SettingValue): TupleEdit {
    return {
        def,
        texts: tupleParts(def, current).map(String),
        focus: 0,
        fresh: new Set(def.partKinds.flatMap((k, i) => (k === "colour" ? [] : [i]))),
    }
}

/**
 * Reads every part with `parsePart`, then checks the tuple (`finishTuple`); a wrong part
 * takes the focus.
 */
function commitTuple(edit: TupleEdit): TupleStep {
    const { def } = edit
    const parts: (number | string)[] = []
    for (const [i, kind] of def.partKinds.entries()) {
        const part = parsePart(kind, edit.texts[i] as string)
        if ("error" in part)
            return {
                state: { ...edit, focus: i, error: `${def.partNames[i]}: ${part.error}` },
            }
        parts.push(part.value)
    }
    const done = finishTuple(def, parts)
    if ("error" in done) return { state: { ...edit, error: done.error } }
    return { state: edit, end: { kind: "done", value: done.value } }
}

/** The text of the part in focus replaced, the part no longer fresh. */
function withText(edit: TupleEdit, text: string): TupleEdit {
    const fresh = new Set(edit.fresh)
    fresh.delete(edit.focus)
    const texts = edit.texts.map((t, i) => (i === edit.focus ? text : t))
    return { ...edit, texts, fresh, error: undefined }
}

/** The text of the part in focus as a buffer to type into (empty while still fresh). */
function bufferOfFocus(edit: TupleEdit): TextBuffer {
    const text = edit.fresh.has(edit.focus) ? "" : (edit.texts[edit.focus] as string)
    return new TextBuffer(text, undefined, maxNumberText)
}

/**
 * One key while a tuple is edited: arrows and Tab move between parts; text goes into a
 * number part (the first key replaces its old text); Enter takes the tuple on a number
 * part and asks for the picker (`pick`) on a colour part; Esc drops, ^x leaves.
 *
 * @param edit - the state.
 * @param press - the key.
 */
export function stepTuple(edit: TupleEdit, press: KeyInput): TupleStep {
    const n = edit.def.partNames.length
    const focusOn = (to: number): TupleStep => ({
        state: { ...edit, focus: Math.max(0, Math.min(n - 1, to)), error: undefined },
    })
    if (press.is(keys.escape)) return { state: edit, end: { kind: "cancel" } }
    if (press.is(keys.back)) return { state: edit, end: { kind: "back" } }
    if (press.is(keys.enter))
        return colourFocused(edit) ? { state: edit, pick: true } : commitTuple(edit)
    if (press.is(keys.left) || press.is(keys.up)) return focusOn(edit.focus - 1)
    if (press.is(keys.right) || press.is(keys.down)) return focusOn(edit.focus + 1)
    if (press.is(keys.tab)) return focusOn((edit.focus + 1) % n)
    if (colourFocused(edit) || isBlank(press)) return { state: edit }
    const buffer = bufferOfFocus(edit)
    if (press.typed) {
        if (buffer.full) return { state: { ...edit, error: CAP_NOTE } }
        return { state: withText(edit, buffer.insert(press.text).text) }
    }
    if (press.is(keys.backspace)) return { state: withText(edit, buffer.backspace().text) }
    return { state: edit }
}

/**
 * Puts the picker's colour into the focused part, then moves on (from the last part, takes
 * the tuple).
 *
 * @param edit - the state (the colour part in focus).
 * @param colour - the name or code picked.
 */
export function takeColour(edit: TupleEdit, colour: string): TupleStep {
    const next = withText(edit, colour)
    if (edit.focus < edit.def.partNames.length - 1)
        return { state: { ...next, focus: edit.focus + 1 } }
    return commitTuple(next)
}

/**
 * Pasted text into the focused number part: blanks dropped, replacing the old text if
 * fresh (a colour part is unchanged).
 *
 * @param edit - the state.
 * @param text - what was pasted.
 */
export function pasteTuple(edit: TupleEdit, text: string): TupleEdit {
    if (colourFocused(edit)) return edit
    const buffer = bufferOfFocus(edit).insert(text.replace(/\s+/g, ""))
    return withText(edit, buffer.text)
}

/**
 * What a `choice` setting's text names: a choice typed in full, or its ASCII spelling
 * (`A`, `A^-1`, `nm`, `nm^-1`, `1/nm`), else the text itself (which then fails the check).
 */
function choiceWord(def: SettingDef, text: string): string {
    const t = text.trim()
    if (def.choices.includes(t)) return t
    const plain = t.toLowerCase().replace(/[\s^]/g, "")
    const found = def.choices.find((c) => {
        const spelt = c.toLowerCase().replace("⁻¹", "").replace("å", "a")
        return plain === spelt || plain === `${spelt}-1` || plain === `1/${spelt}`
    })
    return found ?? t
}

// --- the retry ladder, as the ladder editor shows it

/**
 * What each failure class is called in the ladder editor, in the order Julia tries them
 * (`LADDER_CLASSES`). The class id is what `settings.json` keeps.
 */
export const LADDER_CONDITIONS: Readonly<Record<string, string>> = {
    stepCollapse: "step size collapsed",
    splitChains: "chains disagree",
    divergent: "divergent draws",
    structural: "kinked c1 profile",
    marginal: "near the R̂/ESS limits",
    generic: "any other failure",
}

/** The plain-language name of a failure class (the id itself if it has none). */
export const conditionLabel = (cls: string): string => LADDER_CONDITIONS[cls] ?? cls

/** The most characters of a rung's name. */
export const MAX_RUNG_NAME = 60

/** The most rungs of one failure class the sampler would reach: it reruns 3 times. */
export const LADDER_RERUNS = 3

/**
 * The two overrides that are no setting of the catalog (only a rung has them), as the
 * editor needs to know them: the kind, a starting value and what they do.
 */
type LadderOnly = { type: "int" | "bool"; value: SettingValue; text: string }
const LADDER_ONLY: Readonly<Record<string, LadderOnly>> =
    {
        RNG_SEED_STEP: {
            type: "int",
            value: 1,
            text: "added to the run seed for this rung",
        },
        SAMPLE_C1: { type: "bool", value: false, text: "sample c1 as a fifth parameter" },
    }

/** The synthetic definitions of the ladder-only overrides, made once. */
const ladderOnlyDefs = new Map<string, SettingDef>(
    Object.entries(LADDER_ONLY).map(([name, one]) => [
        name,
        new SettingDef(
            name,
            { default: one.value, type: one.type, limits: {} },
            "sampler",
            "retry ladder",
            one.text,
        ),
    ]),
)

/**
 * The definition a rung's override is edited by: the catalog's own setting, or a
 * synthetic one for `RNG_SEED_STEP` and `SAMPLE_C1`.
 *
 * @returns the definition, `undefined` for a name the editor cannot edit.
 */
export function overrideDef(ladder: SettingDef, name: string): SettingDef | undefined {
    return ladder.overrideDefs.get(name) ?? ladderOnlyDefs.get(name)
}

/**
 * The settings a rung may still get an override for: `ladder.overridable` (read from the
 * catalog, never listed here) and the two ladder-only keys, less those it already has,
 * as far as they can be edited.
 */
export function addableOverrides(ladder: SettingDef, rung: LadderRung): string[] {
    const names = [...new Set([...ladder.overridable, ...ladderOnlyDefs.keys()])]
    return names.filter(
        (n) => !(n in rung.overrides) && overrideDef(ladder, n) !== undefined,
    )
}

/** What an override's setting does, for the picker (empty if the catalog says nothing). */
export const overrideDescription = (ladder: SettingDef, name: string): string =>
    overrideDef(ladder, name)?.description ?? ""

/** An override's value as the settings sheets show it. */
export function overrideValueText(
    ladder: SettingDef,
    name: string,
    value: SettingValue,
): string {
    const def = overrideDef(ladder, name)
    return def === undefined ? String(value) : valueText(def, value)
}

/**
 * The ladder in one short phrase for the settings table: `default`, `off`, or how many
 * classes differ from the default (`edited: 2 of 6 classes`).
 */
function ladderSummary(map: LadderMap, base: LadderMap): string {
    const classes = Object.keys(base)
    if (classes.every((c) => (map[c] ?? []).length === 0)) return "off"
    const edited = classes.filter(
        (c) => JSON.stringify(map[c] ?? []) !== JSON.stringify(base[c] ?? []),
    ).length
    return edited === 0 ? "default" : `edited: ${edited} of ${classes.length} classes`
}

/** One rung of the ladder: its failure class and its place among that class's rungs. */
export type RungRef = { cls: string; index: number }

/** Every rung, in the order tried: by class (the order of `classes`), then in the class. */
export function ladderRungs(map: LadderMap, classes: readonly string[]): RungRef[] {
    return classes.flatMap((cls) => (map[cls] ?? []).map((_, index) => ({ cls, index })))
}

/** The place of a rung in `ladderRungs` (-1 if there is none like it). */
export const rungPlace = (
    map: LadderMap,
    classes: readonly string[],
    ref: RungRef,
): number =>
    ladderRungs(map, classes).findIndex((r) => r.cls === ref.cls && r.index === ref.index)

/** The rung a reference names. */
export const rungOf = (map: LadderMap, ref: RungRef): LadderRung | undefined =>
    map[ref.cls]?.[ref.index]

/** How many overrides a rung has, said for the list: `3 overrides`. */
const overrideCount = (rung: LadderRung): string => {
    const n = Object.keys(rung.overrides).length
    return `${n} ${n === 1 ? "override" : "overrides"}`
}

/** A rung's row of the list: `condition ▸ name ▸ N overrides`, the conditions aligned. */
export function rungRowText(rung: LadderRung, cls: string, conditionWidth: number): string {
    const name = rung.name === "" ? "(unnamed)" : rung.name
    const condition = padWidth(conditionLabel(cls), conditionWidth)
    return `${condition} ▸ ${name} ▸ ${overrideCount(rung)}`
}

/** The map with the rung `index` of `cls` replaced (`index` at the end appends). */
export function putRung(
    map: LadderMap,
    cls: string,
    index: number,
    r: LadderRung,
): LadderMap {
    const rungs = [...(map[cls] ?? [])]
    rungs[Math.min(index, rungs.length)] = r
    return { ...map, [cls]: rungs }
}

/** The map without the rung `index` of `cls` (`undefined` index: the whole class). */
export function dropRung(
    map: LadderMap,
    cls: string,
    index: number | undefined,
): LadderMap {
    const rungs = index === undefined ? [] : (map[cls] ?? []).filter((_, i) => i !== index)
    return { ...map, [cls]: rungs }
}

/** The map with the rung `index` of `cls` moved by `by` places (kept inside the class). */
export function moveRung(
    map: LadderMap,
    cls: string,
    index: number,
    by: number,
): LadderMap {
    const rungs = [...(map[cls] ?? [])]
    const to = index + by
    if (to < 0 || to >= rungs.length) return map
    const [one] = rungs.splice(index, 1)
    rungs.splice(to, 0, one as LadderRung)
    return { ...map, [cls]: rungs }
}

/**
 * The rung under another condition: it leaves its class and ends the rungs of the new
 * one (the order tried is by class, then by place in it).
 *
 * @returns the map and where the rung is now; the same map and place if the class is
 *     the rung's own or the rung does not exist.
 */
export function recondition(
    map: LadderMap,
    ref: RungRef,
    cls: string,
): { map: LadderMap; ref: RungRef } {
    const rung = rungOf(map, ref)
    if (rung === undefined || cls === ref.cls) return { map, ref }
    const gone = dropRung(map, ref.cls, ref.index)
    const next = putRung(gone, cls, (gone[cls] ?? []).length, rung)
    return { map: next, ref: { cls, index: (next[cls] ?? []).length - 1 } }
}

/** The map with a rung's name changed. */
export function renameRung(map: LadderMap, ref: RungRef, name: string): LadderMap {
    const rung = rungOf(map, ref)
    return rung === undefined ? map : putRung(map, ref.cls, ref.index, { ...rung, name })
}

/** The map with one override of a rung set (a new one ends the rung's list). */
export function setOverride(
    map: LadderMap,
    ref: RungRef,
    name: string,
    value: SettingValue,
): LadderMap {
    const rung = rungOf(map, ref)
    if (rung === undefined) return map
    const overrides = { ...rung.overrides, [name]: value }
    return putRung(map, ref.cls, ref.index, { ...rung, overrides })
}

/** The map without one override of a rung. */
export function dropOverride(map: LadderMap, ref: RungRef, name: string): LadderMap {
    const rung = rungOf(map, ref)
    if (rung === undefined) return map
    const overrides = Object.fromEntries(
        Object.entries(rung.overrides).filter(([n]) => n !== name),
    )
    return putRung(map, ref.cls, ref.index, { ...rung, overrides })
}

/** The map with one override moved by `by` places in its rung's list. */
export function moveOverride(
    map: LadderMap,
    ref: RungRef,
    name: string,
    by: number,
): LadderMap {
    const rung = rungOf(map, ref)
    if (rung === undefined) return map
    const entries = Object.entries(rung.overrides)
    const from = entries.findIndex(([n]) => n === name)
    const to = from + by
    if (from < 0 || to < 0 || to >= entries.length) return map
    const [one] = entries.splice(from, 1)
    entries.splice(to, 0, one as [string, SettingValue])
    return putRung(map, ref.cls, ref.index, {
        ...rung,
        overrides: Object.fromEntries(entries),
    })
}

/**
 * What typed text means for a typed setting (number, optional number, `set` of
 * blank-separated choices, font, tuple as comma-separated parts, `lo-hi` ranges, chain
 * letters, colour and marker words, sizes like `76x5, 100x9`): the value `validateValue`
 * accepts, or the error. An empty font is the default font.
 */
export function parseSetting(
    def: SettingDef,
    text: string,
): { value: SettingValue } | { error: string } {
    let raw: unknown
    if (def.kind === "ranges") {
        const ranges = parseRanges(text)
        if ("error" in ranges) return ranges
        raw = ranges.value
    } else if (def.kind === "strings") {
        const t = text.trim()
        raw = /^(all)?$/i.test(t) ? [] : [...t.replace(/[\s,]+/g, "")]
    } else if (def.kind === "colours") {
        raw = colourWords(text)
    } else if (def.kind === "markers") raw = listWords(text)
    else if (def.kind === "sizes") {
        const sizes = parseSizes(text)
        if ("error" in sizes) return sizes
        raw = sizes.value
    } else if (def.kind === "set") raw = text.split(/\s+/).filter((w) => w !== "")
    else if (def.kind === "choice") raw = choiceWord(def, text)
    else if (def.kind === "font") raw = text.trim() === "" ? def.default : text.trim()
    else if (def.kind === "path") raw = text.trim()
    else if (def.kind === "tuple") {
        const words = splitTopLevel(text)
        if (words.length !== def.partNames.length)
            return {
                error: `needs ${def.partNames.length} values: ${def.partNames.join(", ")}`,
            }
        const parts: (number | string)[] = []
        for (const [i, word] of words.entries()) {
            const part = parsePart(def.partKinds[i] as PartKind, word)
            if ("error" in part) return { error: `${def.partNames[i]}: ${part.error}` }
            parts.push(part.value)
        }
        raw = tupleOf(def, parts)
    } else if (
        def.kind.startsWith("optional") &&
        (text.trim() === "" || nullWords.includes(text.trim().toLowerCase()))
    ) {
        raw = null
    } else {
        const whole = def.kind === "int" || def.kind === "optionalInt"
        const parsed = parseNumber(text, numberRules[whole ? "int" : "float"])
        if ("error" in parsed) return parsed
        raw = parsed.value
    }
    const checked = validateValue(def, raw)
    return checked.ok ? { value: checked.value } : { error: checked.error }
}

// --- colours and fonts: a name picked from a list

/** The longest name typed to narrow a list of colours or fonts. */
export const maxNameText = 40

/**
 * The names a typed text narrows a list to: all for no text, else prefix matches, else
 * substring matches (case-blind).
 *
 * @param names - the whole list.
 * @param typed - the text.
 */
export function narrow(names: readonly string[], typed: string): string[] {
    const t = typed.trim().toLowerCase()
    if (t === "") return [...names]
    const prefix = names.filter((n) => n.toLowerCase().startsWith(t))
    return prefix.length > 0 ? prefix : names.filter((n) => n.toLowerCase().includes(t))
}

/**
 * The index of a name in a list, 0 if absent.
 *
 * @param names - the list.
 * @param name - the name (case does not matter).
 */
export function indexOfPick(names: readonly string[], name: string): number {
    const t = name.toLowerCase()
    const at = names.findIndex((n) => n.toLowerCase() === t)
    return Math.max(at, 0)
}

/** The kinds of setting picked from a list of names. */
export type ListKind = "colour" | "font"

/**
 * What Enter takes in a colour or font picker: a typed colour code, else the highlighted
 * name, else (no font list) the typed text; or the error.
 *
 * @param kind - what is picked.
 * @param names - every name there is (empty for fonts on a machine with no list).
 * @param typed - the text in the field.
 * @param highlighted - the name highlighted in the narrowed list, if any.
 */
export function pickValue(
    kind: ListKind,
    names: readonly string[],
    typed: string,
    highlighted: string | undefined,
): { value: string } | { error: string } {
    const text = typed.trim()
    if (kind === "colour" && parseColourCode(text) !== undefined) return { value: text }
    if (kind === "colour" && looksLikeCode(text)) return { error: "not a colour code" }
    if (highlighted !== undefined) return { value: highlighted }
    if (kind === "colour" && listedName(text) !== undefined) return { value: text }
    if (kind === "font" && names.length === 0 && text !== "") return { value: text }
    return { error: kind === "colour" ? "not a known colour" : "not a known font" }
}

// --- what a sheet shows

/** The words the value cell uses for the two values of a yes/no setting. */
const yesNo = { true: "yes", false: "no" } as const

/**
 * The parts of a tuple value, in order.
 *
 * @param def - the tuple setting.
 * @param value - its value (an array, or an object keyed by the names of the parts).
 */
export function tupleParts(def: SettingDef, value: SettingValue): (number | string)[] {
    return def.isRecord
        ? def.partNames.map((n) => (value as Record<string, number>)[n] as number)
        : [...(value as (number | string)[])]
}

/** The setting whose percent is shown as memory on this machine (see [`memoryHint`]). */
export const MEMORY_SETTING = "MEMORY_HEADROOM"

const GIB = 2 ** 30

/**
 * What a memory-headroom percent means on this machine, as `10 % = 1.5 GiB of 15.3 GiB`,
 * or `undefined` while the text is not a number (mid-typing). Live while editing: the
 * caller passes the text being typed.
 *
 * @param text - the percent, as typed or as saved.
 * @param total - the machine's total memory in bytes (the default asks the OS).
 */
export function memoryHint(text: string, total: number = totalmem()): string | undefined {
    const percent = Number(text.trim())
    if (text.trim() === "" || !Number.isFinite(percent)) return undefined
    const gib = (bytes: number): string => (bytes / GIB).toFixed(1)
    return `${text.trim()} % = ${gib((percent / 100) * total)} GiB of ${gib(total)} GiB`
}

/**
 * A value as a sheet shows it and as it is typed again to edit it: yes or no, the
 * choices that are on (`pdf png`), a tuple as its parts (`gray40, 0.6`), else as is.
 * Uncut: the caller fits it to its cell.
 *
 * @param def - the setting.
 * @param value - its value.
 */
export function valueText(def: SettingDef, value: SettingValue): string {
    if (typeof value === "boolean") return yesNo[`${value}`]
    if (value === null) return nullWord(def)
    if (def.kind === "ranges")
        return (value as number[][]).length === 0
            ? "none"
            : (value as number[][]).map(([lo, hi]) => `${lo}-${hi}`).join(", ")
    if (def.kind === "strings")
        return (value as string[]).length === 0 ? "all" : (value as string[]).join(", ")
    if (def.kind === "set") return (value as string[]).join(" ")
    if (def.kind === "colours" || def.kind === "markers")
        return (value as string[]).join(", ")
    if (def.kind === "sizes")
        return (value as number[][]).map(([w, h]) => `${w}x${h}`).join(", ")
    if (def.kind === "ladder")
        return ladderSummary(value as LadderMap, def.default as LadderMap)
    if (def.kind === "tuple") return tupleParts(def, value).join(", ")
    if (def.kind === "path" && value === "") return "(default)"
    return String(value)
}

/**
 * The colour a swatch shows: a colour setting's own, or the colour part of a tuple;
 * `undefined` if none.
 *
 * @param def - the setting.
 * @param value - its value.
 */
export function swatchColour(def: SettingDef, value: SettingValue): string | undefined {
    if (def.kind === "colour") return value as string
    if (def.kind === "tuple" && def.partKinds[0] === "colour")
        return tupleParts(def, value)[0] as string
    return undefined
}

/**
 * The drafts after a setting gets a value: none if it is the saved value.
 *
 * @param drafts - setting name to its unsaved value.
 * @param name - the setting.
 * @param saved - the saved value of the setting.
 * @param value - the new value.
 */
export function withDraft(
    drafts: ReadonlyMap<string, SettingValue>,
    name: string,
    saved: SettingValue,
    value: SettingValue,
): Map<string, SettingValue> {
    const next = new Map(drafts)
    if (sameValue(saved, value)) next.delete(name)
    else next.set(name, value)
    return next
}

/**
 * [[withDraft]] for a model's settings: while the model overrides a setting, a value
 * equal to the project's counts as a change, because saving it removes the override.
 *
 * @param settings - the model's settings (its value now, whether it is overridden, the
 *     project's value).
 */
export function withModelDraft(
    drafts: ReadonlyMap<string, SettingValue>,
    name: string,
    settings: {
        get: (name: string) => SettingValue
        isSaved: (name: string) => boolean
        resetValue: (name: string) => SettingValue
    },
    value: SettingValue,
): Map<string, SettingValue> {
    const removes = settings.isSaved(name) && sameValue(value, settings.resetValue(name))
    if (removes) return new Map(drafts).set(name, value)
    return withDraft(drafts, name, settings.get(name), value)
}
