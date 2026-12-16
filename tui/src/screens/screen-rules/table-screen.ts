// SPDX-License-Identifier: GPL-3.0-or-later

// The table screen: its legends, its cursor, rows, marks and saving.

import { useCallback, useEffect, useRef, useState } from "react"
import { saveErrorNote } from "../../core/file-system.js"
import { Drafts, type Row, rowMark } from "../../store/lists.js"
import { footerExtraLines } from "../../ui/frame.js"
import {
    entryLegend,
    type LegendItem,
    legendBack,
    legendFor,
    legendOf,
    type Moves,
    moveLegend,
} from "../../ui/grid.js"
import {
    destructiveQuestion,
    type NoteLine,
    questionLegend,
    useConfirm,
    useDiscardGuard,
} from "../../ui/input.js"
import {
    type KeyInput,
    keys,
    type ListCursor,
    useBodyColumns,
    useBodyRows,
    useListCursor,
    useNav,
} from "../../ui/interaction.js"
import { FIND_ROWS, type TableFind, useTableFind } from "./table-find.js"

// ========================================================================================
// 1. Tables and forms
// ========================================================================================

// Legends are pure functions of what a screen is doing and list only the keys that work
// now; an open prompt or question supplies its own (`entryLegend`, `questionLegend`).

/**
 * What a table's legend depends on: `rows`, `cursor` (meaningless for no rows), what
 * `canEdit`/`canAdd`/`canRemove`/`canUndo` allow, `locked`, `dirty` changes; `removeLabel`
 * names `^r` (`remove` marks, `delete` erases the saved entry at once).
 */
export type TableFacts = {
    rows: number
    cursor: number
    canEdit: boolean
    canAdd: boolean
    locked: boolean
    canRemove: boolean
    canUndo: boolean
    removeLabel?: string
    dirty: boolean
}

/**
 * Legend of a table with nothing open over it: `back`, `save` if unsaved, `edit`, the
 * arrows, `remove`/`undo` where they act, the find and sort keys, then the add keys when
 * there is room.
 *
 * @param facts - what the table allows now.
 * @param adds - the add keys of this table (`add solute ^n`, ...); shown only when
 *     `facts.canAdd`.
 * @param editLabel - what Enter does on a row, `"edit"` when left out.
 * @param more - items after `remove`: the find and sort keys of a table of named rows.
 */
export function tableLegend(
    facts: TableFacts,
    adds: LegendItem[],
    editLabel = "edit",
    more: LegendItem[] = [],
): LegendItem[] {
    const { rows, cursor, locked } = facts
    return legendOf([
        legendBack,
        facts.dirty && !locked && legendFor("save", keys.save),
        facts.canEdit && legendFor(editLabel, keys.enter),
        moveLegend({ up: rows > 0 && cursor > 0, down: rows > 0 && cursor < rows - 1 }),
        facts.canRemove &&
            !locked && legendFor(facts.removeLabel ?? "remove", keys.remove),
        facts.canUndo && !locked && legendFor("undo", keys.undo),
        ...more,
        ...(facts.canAdd ? adds : []),
    ])
}

/**
 * What a form legend depends on: a cell `editing`, which arrows `moves` the cursor,
 * `canRestore` (`^u` on a changed cell), `complete` (`^w` would accept), `acceptLabel`.
 */
export type FormFacts = {
    editing: boolean
    moves: Moves
    canRestore: boolean
    complete: boolean
    acceptLabel: string
}

/**
 * Legend of a form page: the prompt's keys while a cell is open, else `cancel`, `accept`
 * (complete forms only), `edit`, the arrows and `restore` (changed cells only).
 *
 * @param facts - what the form is doing.
 */
export function formLegend(facts: FormFacts): LegendItem[] {
    if (facts.editing) return entryLegend({ count: 0 })
    return legendOf([
        legendFor("cancel", keys.escape),
        facts.complete && legendFor(facts.acceptLabel, keys.save),
        legendFor("edit", keys.enter),
        moveLegend(facts.moves),
        facts.canRestore && legendFor("undo", keys.undo),
    ])
}

// ========================================================================================
// 2. The table screen: cursor, rows, marks and saving
// ========================================================================================

// Shared mechanics of the tables of editable rows. A screen calls `useTableScreen`, draws
// a `DataTable` in a `Frame`, and handles its own keys when `handleKey` returns false. A
// form hands an item back through `replaceAt` or `append`; nothing is saved before `^w`.

/** The rows a `DataTable` takes besides its rows: header, rule and `n / total` counter. */
const TABLE_CHROME_ROWS = 3

/** The key lines that `useBodyRows` already allows for (see `Frame` in `ui/frame.tsx`). */
const FRAME_LEGEND_LINES = 3

/**
 * What a table screen is set up with. `items` is the file's content, read once; `added`
 * are extra unsaved rows after it. `save` writes the items (throws on failure); `check`
 * gives the first unsavable row as `[index, message]`, asked at `^w`. `extraRows` and
 * `extraChanges` count rows and unsaved changes kept outside the table. `adds` and
 * `rowKeys` list every key the legend can show, so the footer height is known. `locked`:
 * file unusable, every changing key refused. `erase`: `^r` on a saved row asks
 * `destructiveQuestion(what name)` and Enter calls `remove`, which deletes that entry from
 * disk at once (throws on failure); left out, `^r` only marks the row and `^w` removes it.
 * `removeLabel` names a marking `^r`. `label` enables find (`/`) and sort (`shift+s`);
 * `sorted` sorts on open (needs `label`).
 *
 * @typeParam V - the item of a row.
 */
export type TableScreenOptions<V> = {
    items:      readonly V[]
    added?:     readonly V[]
    save:       (items: V[]) => void
    check:      (drafts: Drafts<V>) => [number, string] | undefined
    extraRows?: number
    adds?: LegendItem[]
    rowKeys?:   LegendItem[]
    extraChanges?: number
    locked?:    string
    removeLabel?: string
    erase?:     {
        what:   string
        name:   (saved: V) => string
        remove: (saved: V) => void
    }
    label?:     (item: V) => string
    sorted?:    boolean
}

/**
 * What a table screen gets back: `drafts`, `rows`, `cursor`, `pageSize` and `width` for
 * `DataTable`; `current` (the item under the cursor), `canEdit`, `canAdd` (room, no lock),
 * `locked`; `frameNote` and `frameNoteIsError`; `setNote` (cleared by the next key),
 * `mark` (`*`, `-` or a space), `replaceAt`, `append` (cursor on it), `adopt` (new
 * drafts, e.g. after an add flow); `legendFull` (reserves the footer height), `legend`
 * (the answers while a question is open, else `tableLegend`), `handleKey` (true when
 * handled), `finder` (the open finder under the table, else null).
 *
 * @typeParam V - the item of a row.
 */
export type TableScreen<V> = {
    drafts:           Drafts<V>
    rows:             Row<V>[]
    cursor:           ListCursor
    pageSize:         number
    width:            number
    current:          V | undefined
    canEdit:          boolean
    canAdd:           boolean
    locked:           boolean
    frameNote:        string | undefined
    frameNoteIsError: boolean
    setNote:          (text: string | undefined, isError?: boolean) => void
    mark:             (row: Row<V>) => string
    replaceAt:        (i: number, item: V) => void
    append:           (item: V) => void
    adopt:            (drafts: Drafts<V>, focusLast: boolean) => void
    legendFull:       LegendItem[]
    legend:           (adds: LegendItem[], editLabel?: string) => LegendItem[]
    handleKey:        (press: KeyInput) => boolean
    finder:           TableFind["element"]
}

/**
 * State and keys of a table of editable rows. `handleKey` returns true for: up/down; `^r`
 * marks a row for removal; `^u` undoes; `^w` checks every row (the cursor moves to a bad
 * one) and else saves; `^x` leaves through `nav.pop`, asking `discard N changes?` first;
 * while a question is open it takes every key. Other keys clear the note and return
 * false. With `erase`, `^r` on a saved row asks and deletes it at once.
 *
 * @typeParam V - the item of a row.
 * @param options - see [[TableScreenOptions]].
 */
export function useTableScreen<V>(options: TableScreenOptions<V>): TableScreen<V> {
    const { items, save, check, extraRows = 0, extraChanges = 0, locked, erase } = options
    const { added = [], label, sorted } = options
    const findKeys = label
        ? [legendFor("find", keys.find), legendFor("sort", keys.sort)]
        : []
    const width = useBodyColumns()
    // the fullest legend: both arrows, every key that acts on a row, and the adds
    const legendFull = tableLegend(
        {
            rows: 2,
            cursor: 1,
            canEdit: true,
            canAdd: true,
            locked: false,
            canRemove: true,
            canUndo: true,
            removeLabel: erase ? "delete" : options.removeLabel,
            dirty: true,
        },
        [...(options.adds ?? []), ...(options.rowKeys ?? []), ...findKeys],
    )
    // footer rows beyond the frame's three lines (the blocky footer box takes two more)
    const footerExtra = footerExtraLines(legendFull, width, FRAME_LEGEND_LINES, "blocky")
    const nav = useNav()
    const [drafts, setDrafts] = useState<Drafts<V>>(() => {
        const start = Drafts.of(items)
        const first = label && sorted ? start.sorted(label) : start
        return added.reduce((d, item) => d.add(item), first)
    })
    const [note, setNoteState] = useState<NoteLine | undefined>(
        locked ? { text: locked, error: true } : undefined,
    )
    const [focusLast, setFocusLast] = useState(false)
    const bodyRows = useBodyRows(TABLE_CHROME_ROWS + extraRows + footerExtra)
    // the finder takes rows under the table; it moves the cursor through a ref because the
    // cursor is made from the page size that depends on it
    const goRef = useRef<(i: number) => void>(() => undefined)
    const goTo = useCallback((i: number) => goRef.current(i), [])
    const find = useTableFind(drafts.rows, label, goTo)
    const pageSize = find.open ? Math.max(3, bodyRows - FIND_ROWS) : bodyRows
    const cursor = useListCursor(drafts.length, pageSize)
    goRef.current = cursor.set
    const guard = useDiscardGuard(drafts.count + extraChanges)
    const removal = useConfirm()

    // a row added to the end is under the cursor once the render that has it is done
    useEffect(() => {
        if (!focusLast) return
        cursor.set(drafts.length - 1)
        setFocusLast(false)
    }, [focusLast, cursor.set, drafts.length])

    const setNote = useCallback((text: string | undefined, isError = true) => {
        setNoteState(text === undefined ? undefined : { text, error: isError })
    }, [])
    const replaceAt = useCallback((i: number, item: V) => {
        setDrafts((d) => d.set(i, item))
    }, [])
    const append = useCallback((item: V) => {
        setDrafts((d) => d.add(item))
        setFocusLast(true)
    }, [])

    /** Takes a new set of drafts, optionally putting the cursor on the last row. */
    const adopt = useCallback((next: Drafts<V>, focusEnd: boolean) => {
        setDrafts(next)
        if (focusEnd) setFocusLast(true)
    }, [])

    const write = () => {
        try {
            save(drafts.toSave())
        } catch (error) {
            return setNote(saveErrorNote(error))
        }
        setDrafts(drafts.commit())
        setNote("saved", false)
    }

    /** `^w`: tell the first problem, else write the file. */
    const saveAll = () => {
        const found = check(drafts)
        if (found) {
            setNote(`row ${found[0] + 1}: ${found[1]}`)
            return cursor.set(found[0])
        }
        write()
    }

    /** `^r` on a saved row of an `erase` table: Enter deletes the entry now. */
    const eraseRow = (i: number, saved: V, how: NonNullable<typeof erase>) => {
        removal.ask(destructiveQuestion(`${how.what} ${how.name(saved)}`), () => {
            try {
                how.remove(saved)
            } catch (error) {
                return setNote(saveErrorNote(error))
            }
            setDrafts((d) => d.drop(i))
            setNote("deleted", false)
        })
    }

    /** `shift+s`: the rows in alphabetical order, the cursor staying on its row. */
    const sortRows = (by: (item: V) => string) => {
        const row = drafts.rows[cursor.index]
        const next = drafts.sorted(by)
        setDrafts(next)
        if (row) cursor.set(next.rows.indexOf(row))
    }

    const handleKey = (press: KeyInput): boolean => {
        if (guard.handleKey(press) || removal.handleKey(press)) return true
        // an open finder takes every key itself
        if (find.open) return true
        setNote(undefined)
        if (label && drafts.length > 1 && press.is(keys.find)) find.start()
        else if (label && drafts.length > 1 && press.is(keys.sort)) sortRows(label)
        else if (press.is(keys.up)) cursor.move(-1)
        else if (press.is(keys.down)) cursor.move(1)
        else if (press.is(keys.back)) guard.leave(nav.pop)
        else if (press.is(keys.remove) || press.is(keys.undo) || press.is(keys.save)) {
            if (locked) setNote(locked)
            else if (press.is(keys.save)) saveAll()
            else if (drafts.length > 0) {
                const i = cursor.index
                const saved = drafts.rows[i]?.saved
                if (press.is(keys.remove) && erase && saved !== undefined)
                    eraseRow(i, saved, erase)
                else setDrafts(press.is(keys.remove) ? drafts.remove(i) : drafts.undo(i))
            }
        } else return false
        return true
    }

    const current = drafts.value(cursor.index)
    const removed = drafts.rows[cursor.index]?.removed ?? false
    return {
        drafts,
        rows: [...drafts.rows],
        cursor,
        pageSize,
        width,
        current,
        canEdit: current !== undefined && !removed && !locked,
        canAdd: drafts.hasRoom && !locked,
        locked: locked !== undefined,
        frameNote: guard.note ?? removal.note ?? note?.text,
        frameNoteIsError:
            guard.question === undefined &&
            removal.question === undefined &&
            (note?.error ?? false),
        setNote,
        legendFull,
        legend: (adds, editLabel) => {
            const asked = guard.question ?? removal.question
            if (asked !== undefined) return questionLegend(asked)
            if (find.open) return find.legend
            const row = drafts.rows[cursor.index]
            const several = label !== undefined && drafts.length > 1
            const more = legendOf([
                ...(current !== undefined && !removed && !locked
                    ? (options.rowKeys ?? [])
                    : []),
                several && legendFor("find", keys.find),
                several && !drafts.isSorted(label) && legendFor("sort", keys.sort),
            ])
            return tableLegend(
                {
                    rows: drafts.length,
                    cursor: cursor.index,
                    canEdit: current !== undefined && !removed && !locked,
                    canAdd: drafts.hasRoom && !locked,
                    locked: locked !== undefined,
                    canRemove: row !== undefined && !removed,
                    removeLabel: erase ? "delete" : options.removeLabel,
                    canUndo: row !== undefined && rowMark(row) !== undefined,
                    dirty: drafts.dirty || extraChanges > 0,
                },
                [...adds],
                editLabel,
                more,
            )
        },
        mark: (row) => rowMark(row) ?? " ",
        replaceAt,
        append,
        adopt,
        handleKey,
        finder: find.element,
    }
}
