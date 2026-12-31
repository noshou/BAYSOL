// SPDX-License-Identifier: GPL-3.0-or-later

import { render } from "ink"
import { App } from "./app.js"
import { helpRequested, helpText, versionRequested } from "./core/cli-help.js"
import {
    appDir,
    projectsDir,
    readSystem,
    setCheckoutFolders,
    version,
} from "./core/environment.js"
import { startScratch } from "./core/scratch.js"
import {
    hasTerminal,
    programCommand,
    relaunchInTerminal,
    startAction,
} from "./core/terminal.js"
import { killAllNow, markAllStaleRuns, quitAll } from "./store/run/run.js"
import { detectSixel, setSixelSupport } from "./store/sixel/sixel.js"
import { installCellWatch } from "./ui/cell-size.js"
import { initMatcher } from "./ui/match.js"
import { installScreenRefresh } from "./ui/screen-refresh.js"

// The entry point: in a terminal the program runs here; with no terminal (started from a
// launcher) it opens a terminal emulator that runs the program again, and the copy that was
// opened for that never opens a second one.

// A source checkout (`npm start`) keeps its data and caches in the temporary folder, so it
// never touches those of an installed BAYSOL. `BAYSOL_HOME` and `BAYSOL_CACHE` still win.
setCheckoutFolders(import.meta.url)
const system = readSystem()
// `--view FILE`: open a workbook or table in the viewer instead of the main menu
const viewAt = process.argv.indexOf("--view")
const viewFile = viewAt < 0 ? undefined : process.argv[viewAt + 1]
if (viewAt >= 0 && viewFile === undefined) {
    console.error("BAYSOL: --view needs a file")
    process.exit(1)
}
const action = (() => {
    if (helpRequested(process.argv)) return "help"
    if (versionRequested(process.argv)) return "version"
    return startAction(hasTerminal(), system)
})()

if (action === "version") {
    // like `help`: before the terminal is looked at
    process.stdout.write(`${version}\n`)
} else if (action === "help") {
    // before the terminal is looked at: the text goes to a pipe or a file as well
    process.stdout.write(helpText(version))
    // the smoke test of a build reads this line: the packed program must load the
    // WebAssembly of the fuzzy matcher
    const matcher = await initMatcher().then(
        () => "ready",
        (e: unknown) => `not available (${e instanceof Error ? e.message : String(e)})`,
    )
    process.stdout.write(`\nfuzzy matcher: ${matcher}\n`)
} else if (action === "run") {
    // the temporary files (`<tmp>/baysol/<pid>`, core/scratch.ts): the folders dead
    // processes left are swept, and the exit hook that removes this process's folder is
    // registered NOW (every normal way out ends in the `exit` event: ^c and the main
    // menu's Quit end the program, SIGHUP/SIGTERM below call process.exit); it never throws
    startScratch()
    // the alternate screen (like vim): a frame as tall as the terminal would otherwise
    // make it scroll a line on every redraw, and the shell is restored on exit
    // ^c is a key like any other for Ink (`App` handles it with ^d), so the
    // run screen can take the abort over later
    // a `running` run that nobody runs any more (a killed Julia, a reboot) is `interrupted`
    try {
        appDir()
        markAllStaleRuns(projectsDir())
    } catch {
        // an unreadable data folder is told by the screens; the sweep is only housekeeping
    }
    // does the terminal draw sixel? asked ONCE, here, while nobody else reads stdin (Ink
    // has not started); unsupported (the usual answer) keeps every plot Unicode
    setSixelSupport(await detectSixel())
    // the WebAssembly of the fuzzy matcher; without it only the correct matches are found
    await initMatcher().catch(() => {})
    // the cell size is asked again after each resize (a zoom changes it)
    installCellWatch()
    // the screen refresh (a removable workaround, see ui/screen-refresh.ts): delete this
    // line to run without it; it goes in front of `render` to see Ink's first frame
    installScreenRefresh()
    const app = render(<App viewFile={viewFile} />, {
        alternateScreen: true,
        exitOnCtrlC: false,
    })
    // SIGHUP (the terminal went away) and SIGTERM do what ^c does: stop the run that
    // is going, restore the terminal, leave. Whatever else ends the
    // process, the last gasp kills the Julia child's group, so none is left over.
    for (const [signal, code] of [["SIGHUP", 129], ["SIGTERM", 143]] as const) {
        process.on(signal, () => {
            void quitAll(signal)
                .catch(() => {})
                .finally(() => {
                    app.unmount()
                    process.exit(code)
                })
        })
    }
    process.on("exit", killAllNow)
} else if (action === "relaunch") {
    const command = programCommand(process.execPath, process.execArgv, process.argv)
    const problem = await relaunchInTerminal(system, command)
    if (problem !== undefined) {
        console.error(`BAYSOL: ${problem}`)
        process.exitCode = 1
    }
} else {
    console.error("BAYSOL: this program needs a terminal")
    process.exitCode = 1
}
