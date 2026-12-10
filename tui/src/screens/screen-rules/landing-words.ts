// SPDX-License-Identifier: LGPL-3.0-or-later

// Landing words: the options and questions of the recipes and the landings.

import { truncate, truncateStart } from "../../core/terminal.js"
import { type Drafts, MAX_ROWS } from "../../store/lists.js"
import { type Note, notesProblem } from "../../store/notes.js"
import type { Question } from "../../ui/input.js"
import { keys } from "../../ui/interaction.js"

// ========================================================================================
// 4. Landing words: the options and questions of the recipes and the landings
// ========================================================================================

/** The message when there is no recipe to load. */
export const NO_RECIPES = "no global recipes!"

/** The message when a name prompt of the landing is left. */
export const NOT_SAVED = "not saved"

/** The message when there is no room for one more recipe. */
export const TOO_MANY_RECIPES = `${MAX_ROWS} recipes at most!`

/** The note of a recipe that was loaded over a buffer that has solutes. */
export const REPLACES_HINT = `replaces the buffer at ${keys.save.label}`

/** The cells of a name that a question always keeps. */
const MIN_NAME = 8

/** A count with its noun: `1 solute`, `12 solutes`. */
export function plural(n: number, word: string): string {
    return `${n} ${word}${n === 1 ? "" : "s"}`
}

/** What the buffer landing can do besides opening the two tables. */
export type LandingId = "buffer" | "custom" | "load" | "new" | "save"

/** One option of the buffer landing. */
export type LandingOption = { id: LandingId; label: string }

/**
 * The buffer landing's options: the buffer, the custom solutes, `load a recipe`, `new
 * recipe` and, for a buffer with solutes, `save current recipe globally`.
 *
 * @param buffer - the solutes of the buffer, `"unusable"` for a file that cannot be used.
 * @param custom - the custom solutes, `"unusable"` likewise.
 */
export function bufferLandingOptions(
    buffer: number | "unusable",
    custom: number | "unusable",
): LandingOption[] {
    const options: LandingOption[] = [
        {
            id: "buffer",
            label: `buffer (${buffer === "unusable" ? "?" : plural(buffer, "solute")})`,
        },
        { id: "custom", label: `custom solutes (${custom === "unusable" ? "?" : custom})` },
        { id: "load", label: "load a recipe" },
        { id: "new", label: "new recipe" },
    ]
    if (typeof buffer === "number" && buffer > 0)
        options.push({ id: "save", label: "save current recipe globally" })
    return options
}

/**
 * A recipe's line in the load dropdown: `SEC buffer (3)`, `Tris pH (1, custom)` for a
 * template.
 *
 * @param template - what a template recipe is (`builtin`, `custom`, `table`, `invalid`).
 */
export function recipeChoice(name: string, solutes: number, template?: string): string {
    const kind = template === undefined ? "" : `, ${template}`
    return `${name} (${solutes}${kind})`
}

/**
 * A name cut with an ellipsis to fit its room (at least 8 cells kept).
 *
 * @param name - the name.
 * @param room - the cells the whole note may take.
 * @param fixed - the cells the rest of the note takes.
 */
export function fitName(name: string, room: number, fixed: number): string {
    return truncate(name, Math.max(MIN_NAME, room - fixed))
}

/** A question that asks to replace something, its name cut to fit the note. */
function replaceQuestion(lead: string, name: string, room: number): Question {
    const end = '"?'
    return {
        text: `${lead}${fitName(name, room, lead.length + end.length)}${end}`,
        yes: "replace",
        no: "keep",
    }
}

/**
 * The question at the first `^w` of a recipe loaded over a buffer: `replace 3 solutes
 * with recipe "NAME"?` (`... solutes and notes ...` with notes); `replace` or `keep`.
 *
 * @param n - how many solutes the buffer has.
 * @param recipe - the recipe's name.
 * @param room - the cells the note line has.
 * @param notes - the recipe has notes, which replace the buffer's: `and notes` is said.
 */
export function replaceBufferQuestion(
    n: number,
    recipe: string,
    room: number,
    notes = false,
    template = false,
): Question {
    const what = `${plural(n, "solute")}${notes ? " and notes" : ""}`
    const kind = template ? "template" : "recipe"
    return replaceQuestion(`replace ${what} with ${kind} "`, recipe, room)
}

/**
 * The question when the saved buffer has template-following rows: `save "NAME" as a
 * template? its rows follow pH, T`; `template` (Enter), `plain recipe` (`shift+x`) or
 * `cancel` (Esc, nothing saved).
 */
export function saveAsTemplateQuestion(name: string, room: number): Question {
    const tail = ' as a template? its rows follow pH, T'
    const shown = fitName(name, room, `save ""${tail}`.length)
    const text = `save "${shown}"${tail}`
    return { text, yes: "template", other: "plain recipe", no: "cancel" }
}

/**
 * The question when a recipe of that name exists: `replace "NAME"?`, `replace` or `keep`.
 */
export function replaceRecipeQuestion(name: string, room: number): Question {
    return replaceQuestion('replace "', name, room)
}

/** The message of a saved recipe: `saved as "NAME"`. */
export function savedAs(name: string, room: number): string {
    return `saved as "${fitName(name, room, 'saved as ""'.length)}"`
}

/** The message for a file that cannot be used: `recipes.json unusable!`. */
export function unusable(file: string): string {
    return `${file} unusable!`
}

/**
 * The drafts of a notes list with one note's text replaced (what the editor's `^w` hands
 * to the list's save). Throws the message of [[notesProblem]] when the list is invalid.
 *
 * @param drafts - the list's drafts.
 * @param index - the row of the note.
 * @param text - its new text.
 */
export function withNoteText(
    drafts: Drafts<Note>,
    index: number,
    text: string,
): Drafts<Note> {
    const next = drafts.set(index, { ...(drafts.value(index) as Note), text })
    const why = notesProblem(next.toSave())
    if (why !== undefined) throw new Error(why)
    return next
}

/**
 * The counter under the notes: `line 3/12  col 7  482 characters`.
 *
 * @param line - the line of the cursor, from 1.
 * @param lines - how many lines the text has.
 * @param column - the cell of the cursor in its line, from 1.
 * @param used - the characters of the text.
 */
export function notesCounter(
    line: number,
    lines: number,
    column: number,
    used: number,
): string {
    return `line ${line}/${lines}  col ${column}  ${used} characters`
}

/** The most cells of the owner in the title of the editor (the title keeps its own). */
const OWNER_CELLS = 24

/**
 * The editor title `<owner> / <note title>`, the owner cut from its start so it fits the
 * narrowest terminal.
 *
 * @param owner - the project's id, `buffer` or a recipe's name.
 * @param title - the note's title.
 */
export function noteScreenTitle(owner: string, title: string): string {
    return `${truncateStart(owner, OWNER_CELLS)} / ${title}`
}
