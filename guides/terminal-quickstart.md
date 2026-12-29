# The terminal interface: a first project

The terminal interface (TUI) is the first way to use BAYSOL: a full-screen program that runs in
a terminal window, with menus, forms and tables, and no code to write. You make a *project*, put
a 3D model, your curve and your buffer into it, press one key to fit, and read the results in the
same window. It runs on **Linux, macOS and Windows**. The second way, for scripts and batches, is
the [script guide](script-guide.md). Install first: [Install BAYSOL](install.md). The full
reference of every screen, key and file is the [terminal interface guide](../tui/README.md).

> **Status.** The developers have run the interface on **Linux (ARM)** and on **Windows 11**.
> **macOS has not been tested.** Its parts (opening a folder or a file chooser from the interface,
> stopping a run) are written from the system's documentation. Everything inside the interface
> (menus, forms, tables, viewers) works the same on every system.

## The main menu

The first screen is the main menu with the logo, the release name and six options: **new
project**, **load project**, **open** (the data folder in your file manager, with a shell in it
until you leave it), **settings** (the global ones), **help** (a page about the projects, the keys, the setup
wizard and uninstalling) and **quit**.

- Move with the arrow keys and press **Enter**, or press the option's letter: `n`, `l`, `o`, `s`,
  `h`, `q`. The box at the bottom lists only the keys that work where the cursor is.
- **`q`** in the main menu quits. **^c** and **^d** quit from anywhere (they also stop a
  run that is going). **Esc never quits**: it only closes what is open (a prompt, a list, a
  viewer). **^x** goes back one screen.
- **^/** opens navigate, on any screen but a run that is going: type part of a name and
  press Enter to go there. The cursor goes to the chosen row. A small typo is fine. See
  "Navigate" below.
- The last row of every screen shows, at the left: `setup (^]) ⚙️`, `navigate (^/) 🧭` and
  `theme (^t) <emoji> <name>`, with a small bar `▏` between them. They never move.
- **^t** opens the theme list, on any screen: 20 themes (10 light, 10 dark), each with an
  emoji and its colours. Arrows move, Enter picks, Esc leaves. The theme you leave in is used at
  the next start.

## Make a project

A project is a folder that holds one analysis: models, data, buffer, settings and the runs.

1. Press `n` (**new project**), type a name and press Enter. A name has letters, digits, `.`,
   `_` and `-`, starts with a letter or digit, has at most 40 characters, and is unique
   (capital letters do not count).
2. The **project menu** opens: `models`, `data`, `buffer`, `logs`, `settings`, `open...` (hotkeys
   `m`, `d`, `b`, `g`, `s`, `o`). `^x` goes back to the main menu; later, `l` (**load project**) in the main menu
   lists your projects (`^r` there deletes one, after a question).

A new project gets a copy of the global settings; its own can then differ.

## 1. Add the 3D model

Open **models** (`m`). Type or paste the **full path** of a `.cif` or `.pdb` file and press Enter
(Tab completes a name; on an empty field, `^v` opens your system's file chooser, and `shift+h` lists the
models already in the project). The file is **copied** into the project's `models/` folder; your
original is never touched. You can add several models: each is fitted in turn, in one run.
`^r` on the model list deletes a model from the project (after a question). `^o` on the list opens the
**settings of that model**: the project's sheets, showing which settings the model overrides (`overridden`)
and which it takes from the project (`inherited`, muted); `^r` there gives a group the project's values
again. Only the differences are saved, in `model-settings.json` of the project. Settings of the whole run
(the figures' look, `TABLE_SIGFIGS`, `FIGURES_*`) are not offered for a model.

If you only have a sequence, make a 3D model with another program first: BAYSOL fits a
structure, not a sequence.

## 2. Import the curve

Open **data** (`d`) and choose **load a file**. Give the full path of your curve. It is any delimited
text file (`.dat`, `.fit`, `.csv`, `.tsv`, `.txt`, or anything else, with tabs, commas, semicolons,
`|` or aligned columns), or an `.xlsx` workbook (its first sheet). The path suggestions and the
file picker list these files and the usual curve names. The **import screen** opens: on the left the
options, on the right a live preview of how the file is read, with the file's own line numbers.

```
 data · demo · SASDMJ9.dat

 ╭────────────────────────────────╮ ╭─────────────────────────────────────────╮
 │ > separator auto (whitespace)  │ │     line │ col:1  │ col:2  │ col:3      │
 │   comments  on                 │ │ ─────────┼────────┼────────┼────────    │
 │   skip rows 0                  │ │        6 │ 0.671… │ 0.226… │ 0.174…     │
 │   header    auto (no)          │ │        7 │ 0.698… │ 0.222… │ 0.142…     │
 │   I(q)      col:2              │ │        8 │ 0.725… │ 0.180… │ 0.121…     │
 │   q         col:1              │ │        9 │ 0.753… │ 0.226… │ 0.103…     │
 │   sigma     col:3              │ │       10 │ 0.780… │ 0.174… │ 0.908…     │
 ╰────────────────────────────────╯ ╰─────────────────────────────────────────╯
```

- **Header text is found for you.** The data start at the first line that splits into at least two
  numbers, and end at the first line that is not data (a footer); the text above it (such as the
  five header lines of a SASBDB `.dat` file, shown above as "line 6" onward) is skipped.
  Use `skip rows` only if a header has numbers in it.
- `separator` (auto, tab, comma, semicolon, whitespace), `comments` (lines starting with `#`,
  `;`, `%` or `!`) and `header` (auto, yes, no: is there a row of column names?) turn with
  **Enter** or the left and right arrows. `skip rows` takes a number. Up and down, or **Tab** and
  **shift+tab**, move between the options.
- **The three columns** `I(q)`, `q` and `sigma` start as a guess. Enter on one opens a prompt:
  type a **column number** (`2` or `col:2`) or a **header name** (any capitals; Tab completes).
  Sigma, the error of each point, is required.
- Press **`^w`** to import. The first problem stops the import, names the line and column
  (`line 7, column err: "abc" is no number`) and writes nothing. A row whose q or sigma is not above 0, and a row
  repeated exactly, is dropped and counted (`dropped 2 rows (q or sigma <= 0, or repeated)`). At least 3
  points are needed, and q must not go back (a repeated q is fine).

The import writes a clean `data.tsv` in the project (q, I, sigma; no header); your file is never
changed. Back on the data screen, two more things are required:

```
 data · demo

 ╭────────────────────────────────────────────────────────────────────────────╮
 │ points   2048                                                              │
 │ q range  0.067102 to 5.6685 nm⁻¹                                           │
 │ source   …/files/SASDMJ9.dat                                               │
 │ columns  I(q)=col:2, q=col:1, sigma=col:3                                  │
 │ read as  auto, skip 0, comments on, header auto                            │
 │ energy   12000 eV                                                          │
 ╰────────────────────────────────────────────────────────────────────────────╯

   load a file
   change the columns
   units
 > energy
```

- **`q units`**: Enter or `^k` turns `nm⁻¹` and `Å⁻¹` and saves it at once (`^k` is the unit key of q, energy and concentrations). A new
  curve starts as `Å⁻¹`, so **set it right**: a curve in nm⁻¹ read as Å⁻¹ gives absurd fits.
- **`energy`**: the X-ray energy, read as a wavelength in nm by default. It must be above 0. `^k`
  relabels the unit as nm, Å, eV or keV. The number is kept, and Julia converts it at run time.
  There is no default.
- **`change the columns`** reopens the import with the choices you made, so you can correct them.
- **`reference fit`** lists the **reference curves** of the project (the depositor's CRYSOL or FoXS fit, for
  the comparison figure of a run). `shift+a` adds one from any table, through the same import screen with
  only `q` and `I(q)` (and an optional `sigma`, `none` by default); the curve must be in the same units as
  the data. It is saved as a clean `<name>.tsv` in the project's `reference-fit/` folder (a taken name gets
  `-2`, `-3`; nothing is overwritten) and `^r` deletes the highlighted one, after a question. Adding needs the
  data first. On macOS the file chooser of this option is untested like the others.

## 3. Set up the buffer

Open **buffer** (`b`). It has the rows `buffer (N solutes)`, `custom solutes (N)`, `load a recipe`,
`new recipe` and, once the buffer has solutes, `save current recipe globally`. Open the first for the table of
solutes. A **recipe** is a named buffer saved for every project (with its pH and σ): save the current buffer as
one, or load one into this project's table (the list narrows as you type; nothing changes on disk until `^w`; a buffer that has solutes asks
`replace N solutes with recipe "NAME"?`). `^e` in the global settings menu opens the recipes and the custom
solutes. The recipes table saves every edit by itself; `^r` marks a recipe and `^w` (shown only then) deletes the marked ones. The project, the buffer and each recipe can carry titled **notes**. Press `shift+n` in the project
menu, on the buffer table or on the recipes table. The notes use a small built-in editor with no
length limit. `^w` saves. Leaving with an unsaved edit asks `discard 1 change?` (Enter drops it).
Buffer notes are written at once, while solutes and pH wait for `^w`. The project's notes travel in
every run's archive.

**Buffer templates (`shift+b` on the table):** pick a standard buffer (Tris, HEPES, MES, phosphate, citrate, PBS, ...), type the concentration and the pH, and the rows of the buffer and of the counter-ion that titrating it to that pH adds are filled in, with uncertainties, from sourced constants (pK at the temperature of the pH, Davies activity, self-consistent ionic strength; assumptions: pH set at the buffer's temperature unless you choose 22 °C or another, HCl for amine bases, NaOH otherwise). The rows follow the pH row (and the temperature, when set at the buffer's) until you edit one by hand; pick the template again to change it. Two rows of the same solute (`cl-`, `chloride`) are refused.

```
 buffer · demo

     pH         │ σ          │ T °C
 ───────────────┼────────────┼────────────
     7.4        │ 0.1        │ 25

     solute                │ params                       │    [mM] │   ±[mM]
 ──────────────────────────┼──────────────────────────────┼─────────┼─────────
 >   nacl                  │ n/a                          │     200 │      10
```

- **`^g`** sets the **pH and its uncertainty σ** in one prompt (`7.4 0.1`; σ is optional and
  defaults to 0.1), then the **temperature** in °C in a second prompt (0 to 100; it starts at the
  buffer's, else your last run's, else 25). Without a pH and a temperature the buffer is not ready.
- **`^n`** adds a small molecule (salt, buffer, sugar, ...): type a name, pick a suggestion with
  Enter (Tab completes), then the concentration (**in mM**, until you turn the unit) and its **uncertainty ±**.
  **`^p`** adds a polymer by grade or family (for example `PEG 3350`: type the molar mass in g/mol from the bottle label; the second choice, number of repeat units, gives `PEG n=22`), **`^f`** a protein, and
  **`^e`** DNA or RNA, from a FASTA or FASTQ file (the full path; every record of the file becomes a
  row, all with the same concentration and uncertainty, which you can then edit) or from the sequence
  itself, typed or pasted (a whole FASTA is fine). A PDB or mmCIF file works as a source too (its `SEQRES` chains or `_entity_poly` entities of that kind; chains with the same sequence are one row; a file with none of the kind names the key that adds the kind it has; a PDB without `SEQRES`, as most SASBDB models, gives its chains from the ATOM records of the first MODEL). Spaces, line breaks, the `>` line and the numbers of a
  GenBank-style listing are dropped and letters made upper-case; any other wrong character is an error
  that names it and its place (`invalid residue '-' at 12`), and nothing is repaired silently. These are things *in the buffer*, not your measured molecule.
- **`^k`** turns the unit of the concentrations and their ± (mM, then M, then µM, then mM again). It
  changes only what is shown and typed: the file keeps mM. Small or large numbers show as `3e-7`. The unit
  is kept per buffer (`conc-unit` in its `buffer.json`, saved at once) and the table opens in it again.
- **`⏎`** edits the row under the cursor, **`^r`** marks it for removal, **`^u`** undoes, and
  **`^w`** saves every change (a `*` marks what is not saved yet).
- A name BAYSOL does not know shows `no match (custom: buffer>custom solutes)`. Open
  **custom solutes** on the buffer page, press `^n`, and type its name, its **formula** (it gives the
  **Z**, the number of electrons, and a preview shows how it adds up; an unknown element is told), its
  partial molar volume (PMV, cm³/mol) and optionally its uncertainty; press `^w` to add it to the table and
  `^w` again to save. It is then offered by `^n` in every project. For a polymer of your own, press `^p`
  instead: a name, up to four kinds of repeat unit (label, formula, Z, PMV per unit, ±), the end groups,
  and a preview of the chain's Z and PMV; it is offered by `^p` in the buffer, which then asks how many
  of each unit there are.

## 4. Settings (usually leave them)

`settings` in the project menu opens four sheets: `output`, `model`, `sampler` and `plots`
(hotkeys `u`, `m`, `a`, `p`). Each is a list of settings in groups (left and right arrows switch
group), with a description of the highlighted one under it. The defaults are sound. The sampler
default is 300 warm-up and 700 kept draws on each of 8 chains.

- **Enter** edits: yes/no turns over, a colour is picked from a list (or typed as `#rrggbb`),
  a font from the fonts installed on this machine (the math font only from fonts with a `MATH` table),
  anything else is typed on one line. Every value is checked as you type it.
- `*` marks a change not saved yet, `!` a setting that cannot be saved (its message stays until
  the next key). **`^w`** saves, **`^u`** undoes the one under the cursor, **`^r`** resets the
  group to its default (in a project: to the global value).
- Every setting is on a sheet. A run that does not converge at the first pass is rerun once longer
  (`RETRY_N_ADAPT`, `RETRY_N_DRAWS`), so a small sampler can end as a longer run. The ones you may want: `N_ADAPT` and `N_DRAWS` (the
  sampler's length), `RNG_SEED` (the same seed gives the same result), `N_CHAINS`,
  `INTERVAL_SIGMA` (the half-width of the reported interval in standard deviations; 2 is about 95 %),
  `FIGURES_FORMATS` (PDF/PNG/SVG figures; needs LaTeX), `FIGURES_DIR` (the plot folder),
  `TABLE_DIR` (the data folder) and `FIGURES_COMPILER` (the LaTeX compiler) and the colours,
  line widths and fonts of the `plots` sheet.
- The comparison figure's colours, markers and sizes of the terminal plots are lists typed on one line:
  `#D55E00, #0072B2, red`, `o, square, triangle` and `76x5, 100x9` (a wrong line is refused and stays).
- The `model` sheet also selects data and structure: `Q_MIN`/`Q_MAX` (q limits in Å⁻¹, `none` for no limit),
  `SIGMA_SCALE`, `EXCLUDE_Q` (ranges typed `0.1-0.2, 0.5-0.6`), `STRUCTURE_CHAINS` (`A B`, empty for all chains),
  `STRUCTURE_MODEL` and `ADD_HYDROGENS`.
- The main menu's `settings` edits the **global** settings, which new projects copy.

## 5. Run

When the project has a model, a buffer (with at least one solute, a pH and a temperature) and data (with its
energy), the project menu shows **`run: shift+r`** at the bottom. Press **shift+r**.

1. The run starts at once, at the buffer's temperature (set with `^g` after the pH and σ; the
   prompt starts at your last run's temperature, so Enter does it).
2. The **run screen** shows Julia's output live. The keys are locked; the footer says
   `abort and quit: ^c`. A fit takes from minutes to much longer, and the first one is slower because
   of the compile.
3. At the end the counter says `done`, `failed` or `aborted` and **Enter** goes back to the project
   menu. A failed run shows the first line of its error.

**A fit that takes far longer than similar ones.** When the first attempt is borderline (the
chains nearly agree, `R̂` just above 1.01), the retry ladder runs longer warm-ups and longer
chains, and each rung costs more than the one before; the ladder does not guarantee that the
fit ends in convergence. The number of attempts also depends on the seed and on the computer:
the same fit can take 3 attempts on one machine and 10 on another. If a fit is much slower than
usual, stop it with **^c**. Then try another **RNG seed** (Settings, sampler, sampling) or a
shorter **retry ladder** (Settings, sampler, retry ladder), rather than letting it run more
attempts. A different seed costs one normal attempt. Do not shop for a seed that passes: report
the one you used. A failed run still writes its log, with the class of the failure.

**^c (or ^d) stops the run and quits the program**: Julia is asked to finish its log, then
stopped. Only one run per project can be live at once: another start says
`a run is in progress (pid N)`. While it runs, you cannot edit anything it uses. It works on a
copy of your project files, made at the start.

## 6. Read the results

`open...` (`o`) in the project menu. With no run yet it opens the project folder in your file
manager. Once a run exists it offers `open project folder` and **`open runs`**.

```
 open · runs                                                      project: demo

 > 10:15:00:000 EST -05:00 · 2026-11-07 lyz  done


 ╭╮ ╭╮╷ ╷╭╮╭╮╷
 ├┴╮├┤╰┬╯╰╮│││    open: ⏎    ┃ delete run: ^r
 ╰─╯╵╵ ╵ ╰╯╰╯╰─   run.LOG: ^l ┃ back: ^x
```

- The list shows each run (named by its UTC start time, newest first) and, under it, one row per
  model with its state: `done`, `failed`, `aborted`, `interrupted`. A model that did not finish
  says why in the note row.
- **Enter** on a `done` model opens the **results workbook** (`<model>.xlsx`) in a viewer, one
  tab per sheet: **Tab** and **shift+tab** change sheet, the arrows move the cursor.
  **`shift+p`** switches to the **plots** of that model (the same text plots a script prints; one tab per
  plot), and back; **`shift+t`** switches a plot between the text plot and the rendered figure where the
  terminal can draw it.
  The plots are written at several sizes; the viewer shows the largest that fits its window and picks
  again when you resize it.
- A run that made the **comparison** (the measured curve, every model and the references on one plot) has one
  more row, `comparison`, after its models: Enter opens its table (no plots). A model that has settings of
  its own is marked `*`, and the note row says which.
- **`^l`** on a run reads its `run.LOG` (the full log, including the sampler's output and the
  errors) in a pager, the same screen as `logs > view run.LOG`: **`shift+↓`** or PgDn a page down,
  **`shift+↑`** or PgUp a page up, `/` find, `shift+j` go to a line, Space mark, `shift+y` copy. Esc closes it.
- **`shift+d`**, **`shift+l`**, **`shift+o`** and **`shift+c`** take files out of a run. **`shift+d`** *moves the data*
  (every model's workbook and the comparison table `.tsv`) to your data folder and **`shift+l`** *moves the tex
  plots* (every `.tex` figure of every model and the comparison) to your plot folder, and **`shift+o`** *moves the models* (every file of the project's `models.7z`,
  hydrogenated structures included) to `models` in the BAYSOL data folder: each opens a dropdown,
  **`move all`** (the whole run) or **`move by model: NAME`** (one model, or the `comparison`; for models, one file). **`shift+c`**
  *compiles* the highlighted row's figures with LaTeX into PDFs in the plot folder. The folders are the
  settings `plot dir` and `data dir` (`output` settings), by default the `plots` and `data` folders of the
  BAYSOL data folder, one folder for all projects. The files go into `<project>/<run>` inside it
  (`<plot folder>/<project>/<run>/`, `<data folder>/<project>/<run>/`, `<model folder>/<project>/<run>/`), named for the model (`<model>.tex`, `<model>.xlsx`,
  `<project>-compare.tsv`); when a name is taken the files of that model get `-2`, `-3`, ... and nothing is
  ever replaced. Compiling needs a LaTeX compiler: with
  `latex compiler path` empty it looks for `lualatex`, then `xelatex`, on the `PATH`, and if there is none it says so
  (set the path in the output settings; a path you set is never replaced by another compiler).
- **`^r`** deletes the whole run, after a question (never one that is still running).

When a run ends, the program **packs** it (the run screen says `packing`). All of the run (`run.json`,
the workbooks, the logs, the inputs, the plots) goes into ONE 7z archive, `runs/<stamp>.7z`. The
archive is tested before the run folder is removed. If packing fails, the folder stays as it was
and the note says why. Runs, logs and plots read
the archive, or the plain folder of a run that is still going, alike.

## Logs: read and restore what a run used

`logs` (`g`) in the project menu lists the runs of the project, newest first, with how each ended
(`*` live, `!` interrupted), its models and its size. **Enter** opens a run's options: view its
`run.LOG`, settings, buffer, units and energy, the conditions (temperature, pH, σ, energy as the
log records them), solutes and models; and **restore** its settings, buffer (with pH and σ) or units and
energy into the project. A restore asks one short question (`replace buffer (pH 7.4, σ 0.1)?`) and is
refused while a run is live. Nothing is ever written into a run, and nothing is deleted from here.
(`open...` > `open runs` is for the results workbook and plots, and is where a run is deleted.)

The same files are on disk, for your spreadsheet program, your LaTeX and your records: see below.

## Where everything is on disk

```
<data folder>/
    settings.json            the global settings (only what you changed)
    theme.json               your theme
    custom-solutes.json      your custom solutes
    recipes.json             your saved recipes
    projects/<name>/
        project.json   settings.json   buffer.json
        data.tsv       data.json
        models/                  your .cif / .pdb copies
        runs/<local time, zone, offset, date>.7z  (23-35-29-123_EST_-0500_2026-11-07.7z; the zone is its
                                         abbreviation or, without one, its city: SãoPaulo), ONE file per run
                                         with everything of the run in it, flat:
            run.json run.LOG plots.txt   status, versions, models, timings; the log; the unicode plots
            settings.json buffer.json data.tsv data.json project.json ...   the inputs the run used
                                         (project.json holds the project's notes)
            <model>.xlsx <model>.LOG <model>*.tex <model>-plots.txt   per model
            compare.tsv compare.tex      the comparison
```

Open the project's folder with `open...` > `open project folder` (the main menu's `open` opens
the data folder). Everything is plain JSON, TSV or text, and the interface writes every file
through a temporary file, so a crash never leaves half a file.

## Navigate

Press `^/` on any screen (not while a run goes). A popup opens. Type part of a name. The list
narrows to the places that match. Enter goes there and puts the cursor on the row you chose.

- Type a project name to list everything of that project: its models, buffer, settings, data,
  runs and the results and plots of the runs.
- Type a setting name to open its sheet with the cursor on that setting.
- The search ignores case and accents. A small typo is fine.
- A Greek letter is its name, its look-alike or the symbol: `kappa`, `k` and `κ` find κ;
  `rho`, `p` and `ρ` find ρ.
- A subscript is a literal, glued, with an underscore or with a space: `ρₑ`, `rhoe`,
  `rho_e` and `rho e` find the same row.
- A screen with unsaved changes asks before Navigate leaves it.

`^]` opens the setup wizard from any screen, with the same question about unsaved changes. In a checkout that is not the packaged app, `^]` shows a red notice on the row above the footer instead; the next key clears it.

## The keys at a glance

| Key | Does |
|-----|------|
| arrows, `⏎` | move, select, edit (a letter on a menu picks its option) |
| `Esc` | closes the open prompt, list, question or viewer; never quits |
| `^x` | back one screen; never quits |
| `q` (main menu), `^c`, `^d` | quit (`^c`/`^d` also stop a run) |
| `^t` | theme list |
| `^/` | navigate: go to a project, a screen, a setting, a model, a run, a plot |
| `^]` | the setup wizard of the packaged app (any screen; off while a run goes) |
| `^w` | save every change on the screen |
| `^u` | undo |
| `^r` | remove or delete the highlighted item (asks first); reset a group of settings |
| `^n`, `^p`, `^f`, `^e` | buffer: add a small molecule, a polymer, a protein, DNA/RNA |
| `^g` | buffer: edit pH, σ and temperature |
| `^k` | buffer: turn the unit of the concentrations (mM, M, µM) |
| `^v`, `shift+h` (empty path field) | open the file chooser; list the models |
| `shift+z` (on an unusable file) | reset it |
| `shift+r` | run (project menu, when ready) |
| `Tab`, `shift+tab`, `shift+p`, `shift+t`, `shift+=` `shift+-` | viewer: next/previous sheet or plot; sheets or plots; plot type; plots zoom |
| `/`, `shift+k`, `shift+i`, `shift+j` | viewer and pager: find, next/previous match, go to a cell (`B7`, `7`, `B`) or a line |
| `Space`, `shift+y`, `shift+u` | viewer and pager: mark, copy to the clipboard; viewer: show formulas |
| `shift+↑` PgUp, `shift+↓` PgDn | viewer and pager: a page up, a page down |
| `^l` | `open runs`: read `run.LOG` |
| `shift+d`, `shift+l`, `shift+c` | `open runs`: move the data, move the tex plots (a dropdown: all, or one model), compile the highlighted row's plots |

## If something goes wrong in the terminal interface

| What you see | What to do |
|---|---|
| `BAYSOL: this program needs a terminal` | Run it from a terminal window, not from a pipe. A launcher with no terminal opens one (on Linux your `$TERMINAL`, the desktop's terminal, or the first known one) that runs the program again. |
| A message instead of the screen | The window is under 80 x 24. Enlarge it. |
| `buffer.json unusable!` (or `data`, `settings`, ...) with `shift+z: reset` | The file was changed outside the interface or is damaged. `shift+z` and Enter **reset** it to empty and keep the old one beside it as `<name>.corrupt`, so nothing is lost. |
| `changed on disk: another copy of BAYSOL saved it; reopen it` | A second copy of the program saved this file meanwhile. Leave the screen and reopen it. |
| `missing components: ...` where `run: shift+r` should be | The box names what is missing (`models`, `solutes`, `pH`, `temperature`, `data`, `energy`); `run: shift+r` replaces it once the list is empty. |
| `a run is in progress (pid N)` | The project already has a live run (maybe in another window). Wait for it, or stop it. A crashed run is marked `interrupted` after a minute and stops blocking. |
| `could not start julia: ...` | `julia` is not on the PATH. Install it, or set the environment variable `JULIA` to its full path. |
| A fit runs far longer than similar ones | The retry ladder is working through a borderline fit and may not converge. Stop it (`^c`), then try another RNG seed or a shorter retry ladder (see "5. Run"). |
| A model is `failed`; its first error line is on the run screen | Read the `ERRORS` section at the end of `run.LOG` (`^l` in `open runs`). Other models in the run are still fitted. |
| `WLSError` in the log | The fit had too few points (fewer than 3) or the model curve is flat across your q range. Check the curve, the q units and the energy. |
| `a number, please` / `from 0 to 100 °C` | The temperature prompt of `^g` in the buffer wants a number in that range. |
| An unknown residue or element error | The model has a residue BAYSOL does not know. It looks names up online: reconnect and retry. |
| Anything else | Send the developers `run.LOG` of the run and the error text. |

---
