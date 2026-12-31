# BAYSOL setup wizard

`SetupWizard` is the small program behind `baysol setup`. It decides where BAYSOL keeps its data, what the launcher starts and which shortcuts exist. It also repairs, inspects and removes an installation. It does not depend on the terminal interface or the fitting code. It uses only the Julia standard library (`REPL.TerminalMenus`), so it starts at once.

## When it runs

- Automatically on the first start of `baysol`, when there is no `install.json` yet and
  standard input is a terminal.
- By hand with `baysol setup` (`baysol setup --advanced` opens the Advanced menu first), or from the main menu of the terminal interface (Shift+A).

It needs a terminal for its questions. Without one it exits with status 1.

## Questions

Every question is **Yes** or **No** (`Yes/No`, the default in brackets, Enter takes it; `y` and `n` work, anything else is asked again). The only other inputs are the folders, the number of threads and the error message time (a printed default that Enter takes or that you edit; `never` or a number of 3 or more) and one checklist of shortcuts (Enter ticks, `d` finishes). There are no "Not now", "Never ask again" or "Install now" variants. What the wizard cannot install (it needs administrator rights, for example TeX Live) is a printed note, not a question.

### First run

A short linear flow:

1. The settings as plain lines (projects folder, cache folder, threads, error messages, what the icon opens, the shortcuts that are on).
2. `Change any of these? (Yes/No)` [No]. Yes asks for the projects folder, the cache folder, the threads, the error messages and the shortcut checklist; No takes the defaults.
3. `Apply? (Yes/No)` [Yes]. Nothing is written before it.
4. `Start BAYSOL now? (Yes/No)` [Yes]: starts what the icon opens (the terminal interface by default).

The dependency check does not run at the first setup (the interface says at its start what is missing). The terminal of macOS and what the icon opens take their defaults (`auto`, `tui`) and are changed in Advanced.

Defaults: menu entry and PATH link on, Desktop icon and taskbar pin off, no PATH link on Windows (`defaultInstall`).

### The menu

Later visits (`baysol setup`, or Shift+A in the interface) show a menu of four (five when an update exists) that returns after every step:

| Entry               | What it does                                                                                                                                                                                  |
| ------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Set up (Change)     | The same flow as the first run, on the current settings. Writes nothing until you answer Yes to Apply.                                                                                        |
| Advanced            | Repair, Check dependencies, Folders, and What the icon opens and the terminal (see below). `baysol setup --advanced` starts here.                                                              |
| Uninstall           | Removes the app and all of its caches; only the projects folder stays (without the empty `settings.json` the interface makes in it) after a Yes. The second scope also removes the projects, and then you must type `delete`. Anything else cancels. Afterwards nothing of the app is left: not the cache folder (`<cache home>/baysol`), the configuration folder, an empty `<tmp>/baysol`, or on macOS the Dock entry of `org.baysol.app`. On Windows the uninstall entry of Settings > Apps (`HKCU\...\Uninstall\BAYSOL`) goes too, when it leads to the app's folder. Started from the interface, the wizard ends with status 22 and the interface quits. |
| Update to v0.7.0    | Shown only when a newer release can be installed (see Update below). Asks once, default No; a Yes stages the update and the wizard ends with status 24. |
| Quit                | Leaves the wizard.                                                                                                                                                                            |

### Advanced

| Entry | What it does |
| ----- | ------------ |
| Repair | Finds a missing or wrong menu entry, Desktop icon, PATH link or `install.json` and rewrites them from the bundle (after a Yes). A missing bundle file is reported, because only a reinstall brings it back. |
| Check dependencies | Looks for the optional things outside the bundle (a LaTeX engine, a sixel terminal, the Terminal font and spacing on macOS) and offers to install what is missing (see below). |
| Folders | Opens or clears the folders (see below). |
| What the icon opens and the terminal | Yes/No: the terminal interface when BAYSOL starts (No: a shell with the command line ready). On macOS, when iTerm2 or WezTerm is installed, a list to pick the terminal of the icon. |

### What the settings are

- **Projects folder** (the BAYSOL folder). An existing one is detected and used; only one can exist.
- **Cache folder**: the one cache of BAYSOL, which the launcher exports as `BAYSOL_CACHE`. It holds only what must last: the structures that later runs reuse, the font list and the native files of the app. The temporary files of the terminal interface are not in it (they are in the temporary folder of the system, `<tmp>/baysol`, and are cleared when the interface starts and quits). Nothing clears the cache but this wizard (**Clear cache**, **Uninstall**); the terminal interface and the app never do.
- **Threads per fit** (default: the machine's, at most 8, one per chain).
- **Error messages** (default 5 s): how long an error message of the terminal interface stays on screen. `never` is the behaviour without a timeout. The minimum is 1.5 s; fractions count to the millisecond.
- **What the launcher opens** (Advanced): the terminal interface (`tui`) or a shell with the command line ready (`cli`). `baysol` and the icon both start whichever you chose here.
- **The terminal of the icon** (macOS, Advanced; stored as `terminal`): automatic (the first of them that is installed when the icon is opened, else Terminal), one of them, or Terminal.
- **Shortcuts** (the checklist; macOS offers `~/Applications/BAYSOL.app`, a Desktop icon that links to it, and the PATH link; the Dock pin below): the entry in the application menu, an icon on the Desktop, a taskbar pin (only on a desktop of the table `PIN_DESKTOPS`: GNOME; KDE Plasma, XFCE, MATE and LXQt have none, because their panel needs a reload, and a reload of Plasma breaks the panel until a logout; there the item is not offered and the entry can be pinned by hand: open the menu entry, right click, pin it) or the Dock (macOS; Windows has no interface to pin: the wizard says so and the Start menu entry can be pinned by hand). Only GNOME among the Linux desktops has a method, and it is not tested on a real GNOME session either; the Dock, Windows and every other desktop are untested and a link on the `PATH` (Linux and macOS only: on Windows the item is not offered, because a link there needs a privilege and editing the user `PATH` in the registry from here (`setx` cuts it at 1024 characters and flattens `%VARS%`) could damage the whole variable; the Start Menu shortcut starts BAYSOL instead).

Apply keeps an undo journal. An error or Ctrl+C undoes everything it did.

### Folders

- **Open projects**, **Open cache**: the wizard leaves, starts the file manager on the folder if one is installed (Dolphin, Nautilus, Finder, Explorer and so on) and then opens a shell in that folder, the way the terminal interface does.
- **Clear cache**: empties the cache folder after a Yes to `Clear the cache?` [No] (only if it holds BAYSOL's `CACHEDIR.TAG` marker or is empty).
- The **projects folder cannot be cleared** here. It holds your work, so it can only be opened.

### Check dependencies

The packaged app carries its own Julia, Node, 7-Zip and Python tools, so the check never looks for them. It only looks at what is outside the bundle, and everything on the list is optional. It runs when you pick **Check dependencies** in Advanced (not at the first setup). It first scans and prints a report (present, missing, optional, not applicable on this system), then offers to install each missing item with a prompt of its own, always Yes or No. Nothing is installed without a Yes. Where the wizard cannot install the item (the command needs administrator rights, `sudo`, there is no package manager, or it is a manual step), there is no question. The command or the instruction is shown as a note for you to follow. The wizard never runs it.

| Item                  | Kind     | Detection                                                         | Install route                                                                                                                              |
| --------------------- | -------- | ----------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| Package manager | optional | one of `winget`, `choco`, `scoop` (Windows), `brew`, `port` (macOS), the distribution's manager (Linux) on the `PATH` or, on macOS, in its own folders | none installed: macOS offers Homebrew's official installer (it asks for the password itself), Windows offers Scoop's official PowerShell line (winget comes with Windows: update App Installer), both after a **Yes** only; Linux: text only (the manager comes with the distribution) |
| LaTeX engine (TeX Live) | optional | `lualatex`, `xelatex` or `pdflatex` on the `PATH`                 | Windows: text only (install-tl, or MiKTeX). macOS: `brew install --cask mactex-no-gui`. Linux: the `texlive` packages of the distribution's manager |
| Sixel terminal        | optional | a hint from `TERM_PROGRAM`, `WT_SESSION`, `TERM`, `KONSOLE_VERSION`   | Windows: Windows Terminal, else WezTerm. macOS: iTerm2, else WezTerm; without a manager the question (Yes or No) runs Homebrew's official installer (which asks for the password itself) and then installs iTerm2; the download page of iTerm2 is named in the text. An installed iTerm2 or WezTerm counts as present. Linux: `foot`, else WezTerm (flatpak). Else text                              |
| Truecolor             | info     | `COLORTERM` is `truecolor` or `24bit` (or Windows Terminal)       | none                                                                                                                                       |
| Terminal of 80 x 24   | info     | the size of the window                                            | none                                                                                                                                       |
| Terminal font (macOS) | optional | Terminal.app only: the profile of the front window uses SF Mono | `osascript` gives that profile Menlo 14 pt, after a **Yes** only. An unreadable font and other terminals are left alone. Undo: Terminal > Settings > Profiles > Text |
| Terminal character and line spacing (macOS) | optional | Terminal.app only: the saved spacing of the front window's profile is not 1.0 | Terminal has no command for it: the question (Yes or No) shows the steps (Settings > Profiles > Text) after a Yes, and nothing is changed by the wizard |

The LaTeX engine only renders plots to PDF (the `.tex` files are written without it; the minimum a machine needs for rendering, engine, packages, fonts and `pdftocairo`, is listed by `bysl deps`). It is large (gigabytes), and BAYSOL works without it. The terminal interface draws rendered figures with sixel graphics where the terminal supports them and falls back to Unicode plots otherwise. The interface asks the terminal itself when it starts; the wizard cannot do that, so its sixel line is a hint from the environment and from terminals installed on the machine, not a test. A machine without any package manager gives the manual instructions instead.

**Package managers.** The routes come from the package table of `platform/` (`Platform.install_command(tool, manager)`), the same one `bysl deps` and the Linux `.run` file use. Linux: the manager of the distribution, read from `ID` and `ID_LIKE` of `/etc/os-release` (`apt`, `dnf`, `yum`, `pacman`, `zypper`, `apk`, `xbps`, `emerge`, `guix`, `nix`; `brew` only when no other exists), then `flatpak` and `snap` when installed; never another distribution's manager. macOS: `brew`, `port`. Windows: `winget`, `choco`, `scoop`. The preferred manager is the first installed one, unless you chose another: when several are installed (macOS, Windows) the check asks once, as Yes or No questions ("Use choco rather than winget to install things?"), and remembers the answer as `packageManager` in `install.json`; `BAYSOL_PACKAGE_MANAGER` is used when `install.json` has none. An unknown or uninstalled value is ignored with a one-line note. The first route is the one shown and asked; when it is run and fails, the next routes are tried (a command that needs administrator rights is shown, never run, and when it is the first nothing else runs). A Linux app that exists on flatpak or snap but whose manager is missing gets a note with the command that installs it. A command that needs rights (`sudo`/`doas`; `choco` needs an elevated shell) is shown. Names for managers other than apt were read from the package indexes on 2026-12-01 and are not verified on real machines (see `dev/README.md`, **Package managers**); RHEL-likes have no `foot`.

Every question is **Yes** or **No**. The answers are remembered in `install.json` as `dep.pkgmgr`, `dep.latex`, `dep.sixel`, `dep.font` and `dep.spacing` (`yes`, `no`, `later`). The questions are typed Yes/No with No as the default. A cancelled question, a failed install and a note are asked again at the next check. Answers are stored once `install.json` exists (after the first setup); an `install.json` without them is read as no answers.

### The welcome icon

A small BAYSOL icon (10 x 5 cells) is drawn on the welcome page with coloured spaces only (truecolor where `COLORTERM` says so, else 256 colours), so no font or glyph matters. Without a terminal, with `NO_COLOR` set or with `TERM=dumb` it is a plain ASCII box with the name and no escape codes.

### The clock

On a terminal of at least 10 rows and 60 columns (and not `TERM=dumb`) a live clock ticks once a second in the last row, right-aligned, in the same text as the interface's clock: `Fri, 27 Nov 2026, 14:03:22-CET (UTC+01:00)` (24-hour time; the weekday, the zone abbreviation and the offset from UTC). The offset is computed from the C library's local time (`localOffsetMinutes`, no time-zone database), the abbreviation is the C library's `%Z`; where that is not a short name (Windows gives `Central European Standard Time`) the clock shows the offset only (`Fri, 27 Nov 2026, 14:03:22 (UTC+01:00)`). Each tick is one write (save cursor, move, text, restore cursor), so it does not move the cursor of a menu or a half-typed line. The clock shows in the main menu (`Choose:`) only. It is paused (and its line cleared) on every other screen: the setup questions, the Advanced menu, the dependency check, opening a folder (a file manager and a shell), the update and the uninstall questions. It ticks again when the wizard returns to the main menu. A nested pause does not wake it early. It is stopped and cleared on every exit path (Ctrl+C, an error, an uninstall, a normal end). `runWizard(...; clock = false)` turns it off (a function `io -> clock` replaces it in tests); without a terminal it never starts. A resize below the minimum clears it.

## What it writes

`install.json`, in the per-user configuration folder, written last and atomically:

A damaged `install.json` (not JSON, not an object, a key of the wrong type or value) is
never overwritten. The wizard shows the file and the reason as an error line and stops with
status 1. A missing file is a first run.


| System  | Folder                                             |
| --------- | ---------------------------------------------------- |
| Linux   | `$XDG_CONFIG_HOME/baysol`, else `~/.config/baysol` |
| macOS   | `~/Library/Application Support/baysol`             |
| Windows | `%APPDATA%\baysol`                                 |

The wizard proposes these folders for the projects and the cache (an existing `install.json` is never changed by this). They are the one default of the whole project (`Platform.cache_dir` in `platform/`; the terminal interface and the dev tools use the same folders, `cacheFolder` in `tui/src/core/environment.ts` mirrors it and both tests pin the same paths). `_structures` is the cache folder: downloaded and generated structures and components that later runs reuse (plus the interface's font list and native files), what the launcher exports as `BAYSOL_CACHE`, so the fit and the interface use it, also without the wizard. (`_cache` beside it is only the dev tools' place for unpacked test fixtures, `_cache/fixtures/<set>`; the wizard neither makes nor shows it.)

| System  | Projects                                              | Cache folder                                                 |
| ------- | ------------------------------------- |
| Linux   | `$XDG_DATA_HOME/baysol`, else `~/.local/share/baysol` | `$XDG_CACHE_HOME/baysol/_structures`, else `~/.cache/baysol/_structures`  |
| macOS   | `~/Library/Application Support/baysol`                | `~/Library/Caches/baysol/_structures`                            |
| Windows | `%LOCALAPPDATA%\baysol`                               | `%LOCALAPPDATA%\baysol-cache\_structures` (a sibling: Windows has one folder for both, and a cache inside the projects folder would be swept up with the work) |

Uninstall deletes the bundle folder only if it is an absolute folder holding `baysol`/`baysol.exe`, and it does not contain the home, projects, cache or configuration folder. Otherwise the folder is kept, and the log says why. On Windows a bundle that is in use is removed by a detached PowerShell after BAYSOL exits (the path is passed in an environment variable, never in the script text).

It records `home`, `structureCache` (the cache folder), `desktop`, `desktopIcon`, `taskbarPin`,  `pathLink`, `threads`, `noticeSeconds` (`0` for never; absent or invalid reads as 5), `opens`, `packageManager` (the preferred package manager, absent when none was chosen) and the answers about the optional dependencies (`dep.<name>`). The launcher turns it into `BAYSOL_HOME`, `BAYSOL_CACHE` and `BAYSOL_THREADS`, unless those are already set (a variable you set wins). A change takes effect the next time BAYSOL starts. The wizard also puts the shortcuts in place from the files of the bundle: the icon of this system (`baysol.icns`, or `baysol.ico` on Windows) and the launcher script (`baysol.sh`, `BAYSOL.command` or `baysol.cmd`).

### The icon

The one icon file at the root of the bundle is, on macOS, the hand-made `icons/icon.icns` copied as it is (pending a check on macOS); on Windows `bysl pkg` packs the hand-made PNG sizes of `icons/` (`icon_NxN.png`, `icon_NxN@2x.png`; nothing is resized or generated) into `baysol.ico`; on Linux it copies those PNGs as they are into the folder `icons/hicolor/<N>x<N>/baysol.png` of the bundle (1024 px as `512x512@2`). On Linux the wizard copies each size into `$XDG_DATA_HOME/icons/hicolor/<N>x<N>/apps/baysol.png` (1024 px as `512x512@2`) and the desktop entries say `Icon=baysol`, so the desktop picks the size that fits the place (menu, dock, Desktop) and scales the nearest one for a size that is missing. Without PNG sizes in the bundle the entries use a generic icon. Repair restores missing sizes, and uninstall removes them again. After the files are written the wizard runs `gtk-update-icon-cache` (only where the user theme already has a cache) and `update-desktop-database`, each only if installed.

| System  | What the wizard installs for the icon |
| ------- | ------------------------------------- |
| Linux   | the hicolor PNGs above and `~/.local/share/applications/baysol.desktop` (`Icon=baysol`, `Exec` the bundle's `baysol`) |
| macOS   | `~/Applications/BAYSOL.app`: `Contents/Info.plist` (names the icon), `Contents/Resources/baysol.icns`, a script in `Contents/MacOS` that opens `BAYSOL.command` in Terminal |
| Windows | `baysol.ico` copied beside `install.json` and a Start Menu shortcut `BAYSOL.lnk` to `baysol.exe` (made through PowerShell `WScript.Shell`) |

### The install manifest

Every file and folder the wizard makes for the icons, entries and the PATH link is listed in `install-manifest.txt`, beside `install.json` (`file<TAB>path`, `dir<TAB>path`; folders only the levels that were new). Uninstall removes exactly what the manifest names (folders only when they are empty; a file only when it leads into the bundle being uninstalled: the target of a link, the `Exec` line of a `.desktop` file, the script of a `BAYSOL.app` and the Desktop link to one, the target of a Windows shortcut; an entry that leads into another folder belongs to another install and is kept, one whose pointer cannot be read is kept, the log says which, and the icons stay while an entry of another install stays) and then the manifest. Without a manifest it removes no icons or entries.

## Exit status


| Status | Meaning                                                           |
| -------- | ------------------------------------------------------------------- |
| 0      | Normal exit                                                       |
| 20     | After a setup or repair you answered Yes to starting, and the icon opens the terminal interface |
| 21     | The same, and the icon opens the command line                     |
| 22     | The app was uninstalled; the caller must not carry on             |
| 23     | `--installer` only: cancelled or quit, nothing was saved          |
| 24     | An update was staged; the finisher replaces the app after this program ends. The caller must quit, as after 22 |
| 130    | Ctrl+C                                                            |
| 1      | No terminal, or an error                                          |

`baysol setup --installer` is what an installer runs after it unpacked: it never starts the interface (no "Start BAYSOL now?"), runs the wizard as at the first run and returns 0 only when this run wrote `install.json`, 23 when it was cancelled or quit with nothing saved (a No to the apply, Quit, a failed apply), 22 after an uninstall, 130 after Ctrl+C and 1 on an error or without a terminal. The statuses 20 and 21 do not occur.

Setting `BAYSOL_NO_LAUNCH=1` skips the "Start BAYSOL now?" question, which is what the terminal interface does when it starts the wizard.

## Update (`src/update.jl`, `src/update-apply.jl`)

The main menu shows `Update to v0.7.0` only when a newer release can be installed. Offline, a same or older release, or any error: no item and no message. Downgrades are never offered; download the installer by hand for that. The check runs once per menu start, waits at most `UPDATE_CHECK_WAIT` seconds, and runs only when the wizard gets `current` (the plain `baysol setup`, also from the terminal interface).

Choosing the item asks `Update BAYSOL to v0.7.0 now?` (default No). On Yes:

1. `stageUpdate` downloads the installer and `SHA256SUMS` into a new temp folder and checks the SHA-256. A failure prints one line. The install is not changed.
2. The wizard writes `update-plan.txt`, starts a detached finisher, prints one line and exits with 24 (`UPDATING`).
3. The finisher waits until the wizard has ended. It moves the install folder to `<folder>.old`, runs the installer with `--no-setup`, then removes `.old` and the temp folder.
4. If the installer fails, the finisher removes the partial new folder, moves `.old` back and writes one line to `update.log`. The installer file stays, so the user can start it by hand.

Projects, `install.json`, caches, icons and menu entries are not touched. The full uninstall is not called. The finisher is `update-finish.sh` on Linux and macOS (paths are arguments) and a PowerShell `-Command` on Windows (paths are environment variables). Refused folders (`_bundleRefusal`) are never moved.

**Untested:** the macOS and Windows commands are checked as data only (`test/test-update-apply.jl`). The real installers and the finisher run have not been tried on those systems.

The logic of the update step. Every network and file access is a keyword argument.

- `parseVersion(text)`: reads `v0.7.0` or `0.7.0` as `(0, 7, 0)`. Other text throws `ArgumentError`.
- `isNewer(latest, current)`: `true` only when `latest` is higher. Downgrades are never offered.
- `latestRelease(; fetch)`: reads the newest release of the GitHub API. Returns a `Release` or `nothing`.
- `installerAsset(release; os, arch)`: finds the installer of the system and `SHA256SUMS`. The name is `baysol-<version>-<os>-<arch>.<ext>`, with `arm64` or `x64`.
- `parseChecksums(text)`: reads `sha256sum` lines into a dictionary.
- `downloadVerified(release, dir; download, os, arch)`: downloads the installer and the checksum file, then checks the SHA-256. It throws `UpdateError` and removes its own files on a failure.
- `updateAvailable(current; fetch, os, arch)`: returns the newer `Release` or `nothing`. It never throws and never prints, so an offline check shows nothing.

## Development

The package uses only the standard library: `REPL`, `Downloads` and `SHA`.

```bash
# the tests
julia --project=setup-wizard setup-wizard/test/runtests.jl

# try the wizard in a sandbox: a temporary HOME and a stand-in bundle, nothing real is touched
julia --startup-file=no setup-wizard/try.jl
```
