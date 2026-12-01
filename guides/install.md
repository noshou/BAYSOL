# Install BAYSOL

## What you need

| What | Version | Check it with |
|------|---------|---------------|
| **Julia** | 1.12 | `julia --version` |
| **Node.js** (runs the interface) | 24 or newer | `node --version` |
| **BAYSOL** itself | a folder with `tui/` in it | |
| A terminal at least **80 columns by 24 rows**, ideally with 24-bit colour | | |

- *Julia*: install it as in Step 2 of the [script guide](script-guide.md) (`juliaup`, `winget`).
- *Node.js*: from <https://nodejs.org> (the LTS download), or `winget install OpenJS.NodeJS` on
  Windows, or your package manager, or `nvm`. `npm` comes with it.
- *BAYSOL*: download and unzip it as in Step 3 of the [script guide](script-guide.md), or `git clone` it, **from a
  version that contains the `tui/` folder**. In the commands below the folder is `BAYSOL`.
- *Your data*: a 3D model of your molecule (a `.cif` or `.pdb` file), your curve as a text file or
  a spreadsheet (`.xlsx`) with the columns q, I(q) and its error, and your buffer recipe (what is
  in the buffer, in mM, and its pH). You also need the X-ray energy in eV and the buffer
  temperature in °C (kept in the buffer). Your measured molecule is **never** listed in the buffer; only what is in
  the blank is.

## Install and start (once, then every time)

In a terminal, in the BAYSOL folder:

```
cd BAYSOL
npm install                                                 # once: the interface's libraries
julia --project=. -e 'using Pkg; Pkg.instantiate(); using BAYSOL'   # once: the fitting code
cd tui
npm start                                                   # every time: starts the interface
```

`npm install` is run **once, at the BAYSOL folder** (not in `tui/`): the repository has one
`node_modules`, shared by the `tui` folder. The `julia` line downloads and compiles BAYSOL and
takes several minutes; it is only so that your first fit is not the one that waits. The first
fit still downloads the helper programs PROPKA and pdb2pqr (they add hydrogen atoms) and needs
internet.

The interface needs a real terminal: started with its output redirected it prints
`BAYSOL: this program needs a terminal` and stops. If the terminal is smaller than 80 x 24 it shows a message;
make the window bigger and the screen comes back as it was.

**Where BAYSOL keeps your work** (the *data folder*, made on first start):

| System | Data folder | Downloaded structures (a cache you may delete; the setup wizard's `_structures`) |
|--------|-------------|---------------------------------|
| Linux | `$XDG_DATA_HOME/baysol`, else `~/.local/share/baysol` | `$XDG_CACHE_HOME/baysol/_structures`, else `~/.cache/baysol/_structures` |
| macOS | `~/Library/Application Support/baysol` | `~/Library/Caches/baysol/_structures` |
| Windows | `%LOCALAPPDATA%\baysol` | `%LOCALAPPDATA%\baysol-cache\_structures` (a sibling of the data folder, so the cache is not swept up with your work; the same with or without the setup wizard) |

Set the environment variable `BAYSOL_HOME` (an absolute path) to use another folder, and
`BAYSOL_CACHE` for the cache; a relative path is ignored. To try the interface without touching
your real work: `BAYSOL_HOME=/tmp/baysol-try npm start`.

## The packaged app and its setup wizard

If you have the packaged app instead of the source, start it with `baysol`. The first start opens a
small **setup wizard** (projects folder, caches, threads per fit, menu entry, Desktop icon, taskbar pin (GNOME) and PATH link; nothing is
written until you choose Apply). It comes back with `baysol setup` or with **shift+a** on the main menu, and
also repairs the shortcuts and **uninstalls** (the app and caches, keeping your projects, or everything: type
`delete` to confirm). The launcher passes the app's folder to the program as `BAYSOL_BUNDLE`.

### Installing the packaged app on macOS (Apple Silicon)

The app is signed ad hoc, not with a paid Apple Developer ID, so macOS blocks a copy that was
downloaded with a browser or came by AirDrop, e-mail or a chat program. There are two ways.

The package is a disk image, `baysol-<version>-macos-<arch>.dmg` (LZMA-compressed, macOS 10.15 or
later). Open it, then **copy the folder `baysol` out of the image** (to your Applications folder, your
home folder or anywhere writable) and start it from the copy; do not run it from the open image, which
is slower (every read is decompressed) and goes away when the image is ejected.

**Disk space.** The image is compressed for the download only; the copied folder is not, and on a Mac it is large
(roughly 1 GB, not yet measured). BAYSOL never writes inside this folder. Making the installed folder smaller (APFS
compression at install time, or a mounted compressed image) is an open item, see
[Known bugs](known-bugs.md), macOS.

**With curl** (a file it downloads is not marked, so nothing is blocked), once the package is
attached to the release:

```
curl -fLO https://github.com/noshou/BAYSOL/releases/download/v0.5.2/baysol-0.5.2-macos-arm64.dmg
hdiutil attach baysol-0.5.2-macos-arm64.dmg
cp -R /Volumes/BAYSOL/baysol .
hdiutil detach /Volumes/BAYSOL
./baysol/baysol
```

**Downloaded in another way:** if macOS says that it cannot check the program, or that it is from
an unidentified developer, copy the folder out of the image, open Terminal in the folder you copied it to,
remove the mark and start it:

```
xattr -dr com.apple.quarantine baysol
./baysol/baysol
```

Do this only for a package you got from the BAYSOL releases page. A Mac that a school or company
manages can refuse it all the same.
