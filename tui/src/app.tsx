// SPDX-License-Identifier: GPL-3.0-or-later

import { Box, Text, useApp, useWindowSize } from "ink"
import { type ReactNode, useMemo, useRef, useState } from "react"
import { CLOCK_MAX_CELLS, useClock } from "./core/clock.js"
import { appDir } from "./core/environment.js"
import { runSetupWizard, setupWizardProblem } from "./core/file-system.js"
import { displayWidth } from "./core/terminal.js"
import { MainMenu, navigateEntries } from "./screens/menus/menus.js"
import { SheetViewerScreen } from "./screens/viewer/viewer.js"
import { readThemeName, writeThemeName } from "./store/colour/colour.js"
import { hasActiveRuns, quitAll } from "./store/run/run.js"
import { useNoticeTimeout } from "./ui/grid.js"
import { answerOf, ThemePicker, unsavedChanges } from "./ui/input.js"
import {
    keys,
    minColumns,
    minRows,
    type Nav,
    NavProvider,
    useKeys,
} from "./ui/interaction.js"
import { Navigate } from "./ui/navigate.js"
import {
    defaultTheme,
    ErrorText,
    logoText,
    Panel,
    type Theme,
    ThemeContext,
    themeByName,
    themes,
} from "./ui/theme.js"

/**
 * The theme the user left the program in last time: the saved name looked up in the
 * registry, the default theme on a first start or when that theme no longer exists.
 *
 * @returns the theme to start with.
 */
function savedTheme(): Theme {
    const known = themes.map((theme) => theme.nm)
    const name = readThemeName(appDir(), known, defaultTheme.nm)
    return themeByName(name) ?? defaultTheme
}

/** The clock text in its own component: only this re-renders each second. */
function ClockText({ theme }: { theme: Theme }): ReactNode {
    return <Text color={theme.mt}>{useClock()}</Text>
}

/** The question before setup, when screens hold unsaved changes (setup can end the app). */
function setupQuestion(changes: number): string {
    const plural = changes === 1 ? "" : "s"
    return (
        `setup can end the program: ${changes} unsaved change${plural} would be lost. ` +
        `${keys.enter.label} go on   ${keys.escape.label} keep`
    )
}

/** The emoji after the setup item and after navigate item (two cells each). */
const SETUP_EMOJI = "⚙️"
const WAYFINDER_EMOJI = "🧭"

/** The small bar between two items of the last row (one cell). */
const DIVIDER = "▏"

/** The small bar between two items of the last row. */
function Bar({ theme }: { theme: Theme }): ReactNode {
    return <Text color={theme.mt}>{DIVIDER}</Text>
}

/** The columns between two items of the last row. */
const ITEM_GAP = 3

/**
 * The last row of the screen. At the left, the three things that work on every screen:
 * `setup (^])`, `navigate (^/)` and `theme (^t): <name>`, in this order, with a small bar
 * (`DIVIDER`) between two of them and `ITEM_GAP` columns from one to the next. At the
 * right end, the logo and the live clock ([[CLOCK_MAX_CELLS]] cells, fixed width, one
 * space of gap). The clock is dropped, never the three items, when the
 * row is too narrow. The row ends one column short (`paddingRight`), so no glyph, a
 * two-cell emoji above all, ever sits in the bottom-right cell of the terminal (a wide
 * glyph there is a weak spot of some terminals); that cell stays a plain space in the
 * theme background.
 *
 * @param props.theme - the theme in use.
 * @param props.columns - the terminal width, to decide whether the clock fits; no clock
 *     when absent.
 * @returns the row.
 */
export function ThemeLine({
    theme,
    columns,
}: {
    theme: Theme
    columns?: number
}): ReactNode {
    // the theme comes last: its name changes in width, and nothing may move after it
    const items = [
        `setup (${keys.setup.label}) ${SETUP_EMOJI}`,
        `navigate (${keys.navigate.label}) ${WAYFINDER_EMOJI}`,
        `theme (${keys.theme.label}) ${logoText(theme.lg)} ${theme.nm}`,
    ]
    const texts = items.reduce((n, t) => n + displayWidth(t), 0)
    const left = texts + ITEM_GAP * (items.length - 1)
    // paddings 2, the items, a gap, the clock
    const needed = 2 + left + 1 + CLOCK_MAX_CELLS
    const clock = columns !== undefined && columns >= needed
    return (
        <Box flexGrow={1} justifyContent="space-between" paddingLeft={1} paddingRight={1}>
            <Box columnGap={(ITEM_GAP - displayWidth(DIVIDER)) / 2}>
                {items.flatMap((t, i) => [
                    ...(i === 0 ? [] : [<Bar key={`bar${t}`} theme={theme} />]),
                    <Text key={t} color={theme.mt}>
                        {t}
                    </Text>,
                ])}
            </Box>
            {clock ? <ClockText theme={theme} /> : null}
        </Box>
    )
}

/**
 * The program: the theme, the size check, and the navigation with the main menu as
 * its first screen. The terminal is filled with the background colour whatever its
 * size; a terminal below the minimum gets a message in place of the screens, which
 * stay mounted (hidden, taking no keys), so growing the terminal again returns to the
 * screen the user was on. `^t`, on any screen, opens the theme picker over it; the
 * theme picked is remembered for the next start.
 *
 * @param props.viewFile - a workbook or table file to open in the viewer at once instead
 *     of the main menu (`--view FILE`, a developer's way to look at a file).
 * @returns the app.
 */
export function App({ viewFile }: { viewFile?: string }): ReactNode {
    const [theme, setTheme] = useState<Theme>(savedTheme)
    const [picking, setPicking] = useState(false)
    const [finding, setFinding] = useState(false)
    // the navigation lives inside `NavProvider`; navigate reaches it through this ref
    const nav = useRef<Nav>(null)
    const places = useMemo(() => (finding ? navigateEntries() : []), [finding])
    // setup: the question about unsaved changes, and the problem the wizard could not start
    const [settingUp, setSettingUp] = useState<{ changes: number }>()
    const [setupProblem, setSetupProblem] = useState<string>()
    useNoticeTimeout(setupProblem, true, () => setSetupProblem(undefined))
    const { exit, suspendTerminal } = useApp()
    const { columns, rows } = useWindowSize()
    const tooSmall = columns < minColumns || rows < minRows

    // the setup wizard of the packaged app takes the terminal until the user leaves it; it
    // may end this program (an uninstall, an update), so unsaved changes are asked about
    const runSetup = () => {
        setSettingUp(undefined)
        void suspendTerminal(async () => {
            const { problem, uninstalled, updating } = runSetupWizard(process.env)
            // the app is gone, or it is replaced after this program ends: quit
            if (uninstalled || updating) nav.current?.quit()
            else if (problem !== undefined) setSetupProblem(problem)
        })
    }

    // `^t` opens the picker, `^/` navigate, `^]` the setup wizard; while one of the
    // popups is open it is the only thing that listens. A setup notice goes with the
    // next key, as the licenses notice of the main menu does.
    const asking = settingUp !== undefined
    const popup = picking || finding || asking
    useKeys((press) => {
        if (setupProblem !== undefined) setSetupProblem(undefined)
        if (press.is(keys.theme)) setPicking(true)
        else if (press.is(keys.navigate) && !hasActiveRuns()) setFinding(true)
        else if (press.is(keys.setup) && !hasActiveRuns()) {
            // the check comes first: a missing wizard is a notice, never a suspend
            const problem = setupWizardProblem(process.env)
            if (problem !== undefined) setSetupProblem(problem)
            else {
                const changes = unsavedChanges()
                if (changes === 0) runSetup()
                else setSettingUp({ changes })
            }
        }
    }, !popup)

    // the question about unsaved changes before setup
    useKeys((press) => {
        const answer = answerOf(press, false)
        if (answer === "yes") runSetup()
        else if (answer === "no") setSettingUp(undefined)
    }, asking)

    // ^c and ^d (with `q` in the main menu the only exits; Esc never quits). While
    // a run is going the first press only stops the run (its Julia stopped, its status
    // written, its logs packed) and the screen stays; the next press, while that happens
    // or once the run is over, ends the program.
    const stopping = useRef(false)
    useKeys((press) => {
        if (!(press.is(keys.interrupt) || press.is(keys.eof))) return
        if (hasActiveRuns() && !stopping.current) {
            stopping.current = true
            void quitAll(press.label)
                .catch(() => {})
                .finally(() => {
                    stopping.current = false
                })
            return
        }
        void quitAll(press.label)
            .catch(() => {})
            .finally(exit)
    })

    /** Uses a theme from now on, and remembers it. */
    const pick = (picked: Theme) => {
        setTheme(picked)
        writeThemeName(appDir(), picked.nm)
        setPicking(false)
    }

    return (
        <ThemeContext.Provider value={theme}>
            <Box
                width={columns}
                height={rows}
                backgroundColor={theme.bg}
                flexDirection="column"
            >
                {tooSmall ? (
                    <Text color={theme.fg}>
                        the terminal is {columns} x {rows}; BAYSOL needs at least
                        {" "}{minColumns} x {minRows}
                    </Text>
                ) : null}
                <Box flexGrow={1} display={tooSmall ? "none" : "flex"}>
                    <NavProvider
                        root={
                            viewFile === undefined ? (
                                <MainMenu />
                            ) : (
                                <SheetViewerScreen workbookPath={viewFile} />
                            )
                        }
                        suspended={tooSmall || popup}
                        navRef={nav}
                    />
                </Box>
                <Box display={tooSmall ? "none" : "flex"}>
                    <ThemeLine theme={theme} columns={columns} />
                </Box>
                {finding && !tooSmall ? (
                    <Box
                        position="absolute"
                        width={columns}
                        height={rows}
                        alignItems="center"
                        justifyContent="center"
                    >
                        <Navigate
                            entries={places}
                            onGo={(screens) => {
                                nav.current?.goTo(screens)
                                setFinding(false)
                            }}
                            onClose={() => setFinding(false)}
                        />
                    </Box>
                ) : null}
                {asking && settingUp !== undefined && !tooSmall ? (
                    <Box
                        position="absolute"
                        width={columns}
                        height={rows}
                        alignItems="center"
                        justifyContent="center"
                    >
                        <Panel paddingX={1}>
                            <Text color={theme.fg}>{setupQuestion(settingUp.changes)}</Text>
                        </Panel>
                    </Box>
                ) : null}
                {setupProblem !== undefined && !tooSmall ? (
                    <Box
                        position="absolute"
                        bottom={1}
                        width={columns}
                        height={1}
                        backgroundColor={theme.bg}
                    >
                        <ErrorText>{setupProblem}</ErrorText>
                    </Box>
                ) : null}
                {picking && !tooSmall ? (
                    <Box
                        position="absolute"
                        width={columns}
                        height={rows}
                        alignItems="center"
                        justifyContent="center"
                    >
                        <ThemePicker
                            current={theme}
                            onPick={pick}
                            onClose={() => setPicking(false)}
                        />
                    </Box>
                ) : null}
            </Box>
        </ThemeContext.Provider>
    )
}
