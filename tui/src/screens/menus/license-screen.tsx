// SPDX-License-Identifier: GPL-3.0-or-later

// The warranty and the conditions (pages of the license text), and the list of the
// third-party programs, opened from the main menu. A program opens its page; a group
// opens the list of its programs.

import { type ReactNode, useMemo } from "react"
import { appDir } from "../../core/environment.js"
import {
    type LicenseRow,
    type LicenseTopic,
    licenseRows,
    licenseText,
    programText,
} from "../../core/license.js"
import { Frame } from "../../ui/frame.js"
import { legendFor, legendOf, moveLegend } from "../../ui/grid.js"
import {
    CursorList,
    keys,
    ListText,
    useBodyRows,
    useKeys,
    useListCursor,
    useNav,
} from "../../ui/interaction.js"
import { Panel } from "../../ui/theme.js"
import { TextPager } from "../runs/runs.js"

/**
 * @param props.topic - the text to show.
 * @returns the screen.
 */
export function LicenseScreen({ topic }: { topic: LicenseTopic }): ReactNode {
    return (
        <TextPager
            design="blocky"
            brief
            title={topic}
            corner="GPL-3.0"
            runDir={appDir()}
            load={() => licenseText(topic)}
        />
    )
}

/**
 * The third-party programs, or the programs of one group: a plain list. Enter opens a
 * program (its license and copyright) or a group; Esc or ^x goes back.
 *
 * @param props.group - the group to list; the top list when left out.
 * @returns the screen.
 */
export function LicenseList({ group }: { group?: string }): ReactNode {
    const nav = useNav()
    const rows = useMemo(() => licenseRows(group), [group])
    const pageSize = useBodyRows(2)
    const cursor = useListCursor(rows.length, pageSize)

    const open = (row: LicenseRow): void => {
        const program = row.component
        if (program !== undefined)
            nav.push(
                <TextPager
                    design="blocky"
                    brief
                    title={program.name}
                    corner={program.license}
                    runDir={appDir()}
                    load={() => programText(program)}
                />,
            )
        else if (row.group !== undefined) nav.push(<LicenseList group={row.group} />)
    }

    useKeys((press) => {
        if (press.is(keys.escape) || press.is(keys.back)) nav.pop()
        else if (press.is(keys.enter) && rows[cursor.index]) open(rows[cursor.index])
        else if (press.is(keys.up)) cursor.move(-1)
        else if (press.is(keys.down)) cursor.move(1)
    })

    return (
        <Frame
            design="blocky"
            title="licenses"
            subtitle={group}
            corner={group ?? "third party"}
            legend={legendOf([
                moveLegend({ up: true, down: true }),
                legendFor("open", keys.enter),
                legendFor("back", keys.escape, keys.back),
            ])}
        >
            <Panel style="double" paddingX={1} flexDirection="column" flexGrow={1}>
                <CursorList
                    items={rows}
                    index={cursor.index}
                    offset={cursor.offset}
                    lines={pageSize}
                    row={(row, on) => <ListText on={on}>{row.label}</ListText>}
                />
            </Panel>
        </Frame>
    )
}
