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
- *BAYSOL*: download and unpack the source as in Step 3 of the [script guide](script-guide.md), or `git clone` it, **from a
  version that contains the `tui/` folder**. In the commands below the folder is `BAYSOL`.
- *Your data*: a 3D model of your molecule (a `.cif` or `.pdb` file), your curve as a text file or
  a spreadsheet (`.xlsx`) with the columns q, I(q) and its error, and your buffer recipe (what is
  in the buffer, in mM, and its pH). You also need the X-ray energy in eV and the buffer
  temperature in °C (kept in the buffer). Your measured molecule is **never** listed in the buffer;
  list only what is in the blank.

## Install and start (once, then every time)

In a terminal, in the BAYSOL folder:

```
cd BAYSOL
npm install                                                 # once: the interface's libraries
julia --project=. -e 'using Pkg; Pkg.instantiate(); using BAYSOL'   # once: the fitting code
cd tui
npm start                                                   # every time: starts the interface
```

Run `npm install` **once, in the BAYSOL folder** (not in `tui/`). The repository has one
`node_modules`, shared by `tui/`. The `julia` line downloads and compiles BAYSOL. It takes several
minutes, so that your first fit does not have to wait. The first fit still downloads the helper
programs PROPKA and pdb2pqr (they add hydrogen atoms), so it needs internet.

The interface needs a real terminal. Started with its output redirected, it prints
`BAYSOL: this program needs a terminal` and stops. If the terminal is smaller than 80 x 24, it
shows a message. Make the window bigger and the screen comes back as it was.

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

**Checking a download.** Each release has a `SHA256SUMS` file next to the packages. Put it in the
folder of the download and run `sha256sum -c --ignore-missing SHA256SUMS` (Linux), `shasum -a 256 -c
--ignore-missing SHA256SUMS` (macOS) or `Get-FileHash FILE` in PowerShell and compare the hash by
eye (Windows). The packages are not signed, so this is the only check that the file is whole.

### Installing the packaged app on Linux

**What the system must provide** (the table `MIN_VERSIONS` of `platform/`, which the `.run`
header and the build read):

| Dependency | Minimum | How it was measured |
|------------|---------|---------------------|
| glibc | 2.34 | the newest `GLIBC_` symbol version of any file of the bundle (the program `baysol`) |
| libfuse | 3 (`libfuse3.so.3` or `.so.4`) | the squashfuse programs of the bundle, built against both |

A system with an older glibc is refused by the `.run` before it unpacks anything, with a line
that names the needed and the found version. Dependencies that are not in the table (libatomic,
the kernel, LaTeX, poppler) have no measured minimum yet.

The `.run` also stops, before it unpacks anything, on another processor than the package was
built for, on musl (Alpine) and where the standard glibc loader is missing or does not work
(NixOS). It also says so when the folder you unpack into does not allow running programs
(a file system mounted `noexec`).

When `fuse3` is missing, the `.run` prints the install command of the package manager of the
machine. At a terminal it asks whether to run that command. The launcher of the installed
`baysol` does not ask. When the mount fails and `fusermount3` is missing, it prints the same
command and exits with status 1. It never runs a command. If no package manager is found, both
print the name of the package only.

The package is a single self-extracting file, `baysol-<version>-linux-<arch>.run`. Run it in a
folder you can write to; it unpacks the folder `baysol` there and, once that worked, **deletes
itself**:

```
sh baysol-0.6.0-linux-arm64.run
./baysol/baysol
```

`sh FILE [--keep] [--no-setup] [DIR]` (or `./FILE` after `chmod +x`): `DIR` is where `baysol` goes
(default: the current folder). After the unpack the file runs `DIR/baysol/baysol setup --installer`
(the setup wizard) in the same terminal and waits for it; the file removes itself only when the
wizard exits with status 0 (setup accepted). `--no-setup` skips the wizard and removes the file at
once; `--keep` never removes it; `--help` prints the usage. If unpacking fails (a damaged
download, a full disk) the file stays, no wizard starts, and the error is printed. The file also
stays when the wizard ends with 23 (cancelled or quit, nothing saved), 22 (uninstalled), 130
(Ctrl+C) or 1 (an error, or no terminal), when it crashes or is killed, or when the terminal is
closed. It needs only `sh`, `tail` and `tar`.
To unpack by hand, the archive starts after the shell script at the byte that `--help`
shows (`tail -c +N`):

```
tail -c +N baysol-0.6.0-linux-arm64.run | tar -xz
```

**Double-click.** A file manager can start the `.run` too, but a downloaded file has no executable
permission yet. Once, right-click it, choose *Properties*, *Permissions*, and tick *Allow executing
file as program* (or `chmod +x FILE`); after that a double-click works. (`sh FILE` in a terminal
needs no permission.) Started without a terminal in a graphical session, the file opens your
system's default terminal itself (`$TERMINAL`, else `xdg-terminal-exec`, else
`x-terminal-emulator`, else `gio launch` of a temporary launcher) and unpacks there, into the folder
the file manager started it in (usually the file's folder, else your home folder). The window stays open
until you press Enter, so you can read where `baysol` went. If no terminal can be opened, the file
stays and one line is written to `~/baysol-install.log`; run it with `sh FILE` instead.

**Disk space.** The installed folder is the read-only SquashFS image (`baysol.sqsh`, zstd) plus
two small helpers, so it takes about as much as the download: 205 MiB on linux-arm64 (measured
from the 0.6.0 `.run`), about 215 MiB on linux-x64 (the `.run` is 215 MiB there; the image itself
was not read). It is mounted through FUSE while `baysol` runs and is never unpacked to disk.

### Installing the packaged app on Windows

The package is a single installer program, `baysol-<version>-windows-<arch>.exe` (there is no zip).
Double-click it: the folder page offers the folder the `.exe` is in; press *Install* and it creates
the `baysol` folder there and runs the setup wizard (`baysol.exe setup --installer`, a console
window of its own); the `.exe` removes itself, without a question, when the wizard exits with
status 0 (setup accepted). If the wizard ends otherwise (23 cancelled, 22 uninstalled, 130, 1, a
crash, a closed window) the `.exe` stays. The installer adds no uninstaller program and no
shortcut. It writes one entry for the current user in Settings > Apps (no administrator rights):
it shows BAYSOL, its version, its size on disk, and *Uninstall* starts the setup wizard, where
you choose *Uninstall*. The wizard removes the entry when it uninstalls. The wizard makes the
Start menu entry; Windows has no interface to pin to the
taskbar: right-click the Start menu entry, *Pin to taskbar*). The removal is a hidden helper that
retries `del` on the `.exe` until it is gone (a running file cannot be deleted, so it succeeds
once the installer has ended). To install without a window into
another folder, run `baysol-<version>-windows-<arch>.exe /S /D=C:\path\to\folder` from a terminal
(`/D=` must be the last argument, without quotes, also when the path has spaces). `/S` starts no
wizard and removes the `.exe` after the install. `/NOSETUP` (any position) skips the wizard in the
windowed install and removes the `.exe` at once. Add `--keep` (or `/KEEP`) anywhere to keep the
`.exe` in every case. If the install fails (for example the folder cannot be
written) the `.exe` stays and the exit status is 2. Start `baysol.exe` from the `baysol` folder.
The program is **not signed**, so Windows SmartScreen warns that it is from an
unknown publisher: choose *More info*, then *Run anyway*, and only for a file you got from the BAYSOL
releases page. **Disk space:** the installer compresses the folder with NTFS (`compact /EXE:LZX`);
it takes about 257 MB on disk (Explorer's "Size on disk"), while Explorer's "Size" still shows the
1.0 GB it would take uncompressed (NTFS compression cannot change that). Settings > Apps shows
the size on disk, from the same entry. The installer's last
lines and the setup wizard's install step print both figures, and the folder's tooltip
(`desktop.ini`) shows them too; about 1 GB must be free while the installer runs. The
installed `baysol` folder holds ordinary files. NTFS compresses each file in place, so you can
open every file, and each file reports its full size under "Size". The folder's Properties
window shows the small figure under "Size on disk". (On Linux the program is one SquashFS image
file, mounted at each run, so a file manager shows one small file.)
Before it writes anything the installer checks that free space: the unpacked folder plus 64 MB. When the
volume has less, a silent install stops with exit status 5 and writes nothing else. It prints
how much is needed and how much is free on standard output. The directory page's Next shows the
same text in a message box, and does not go on. Free more space on that volume, or install to another
NTFS volume (`/D=`, or the directory page).

### Installing the packaged app on macOS (Apple Silicon)

The app is signed ad hoc, not with a paid Apple Developer ID, so macOS blocks a copy that was
downloaded with a browser or came by AirDrop, e-mail or a chat program. The sections below show
how to get past this.

The package is a disk image, `baysol-<version>-macos-<arch>.dmg` (LZMA-compressed, macOS 10.15 or
later). Open it and double-click **Install BAYSOL.command**: it copies the folder `baysol` to
`~/Applications/baysol` (set `BAYSOL_INSTALL_DIR` for another place; a folder that exists is never
overwritten), stores the copy compressed on disk (`ditto --hfsCompression`, APFS reads it in place),
clears the download mark of the copy and runs the setup wizard (`BAYSOL.command setup --installer`)
in the same window, waiting for it. When the wizard exits with status 0 (setup accepted) the image
is ejected and its `.dmg` file deleted; with 23 (cancelled, nothing saved), 22, 130, 1, a crash or
a signal both stay. `--no-setup` skips the wizard and ejects at once; `--keep` never ejects or
deletes. If macOS refuses the script, right-click it and choose Open once. Do not run BAYSOL from the open image: every read is decompressed and it goes away
when the image is ejected.

**Package managers.** The installer offers `applesauce` (a better compression, GPL-3.0, installed
from Homebrew only) and iTerm2 (shows the figures inside the terminal). With no Homebrew it offers
to install Homebrew for `applesauce`; say no and `ditto --hfsCompression` is used. iTerm2 is
installed with the package manager you prefer: set `BAYSOL_PACKAGE_MANAGER=brew` or `=port` (MacPorts),
else Homebrew if it is installed, else MacPorts. The command is shown first; MacPorts runs it with
`sudo` and asks for your password. If that command fails, the other manager is tried. With neither
installed the setup wizard offers iTerm2 later. Nothing is removed except what the installer itself
installed and you agree to remove.

**Disk space.** The installer's copy is stored with APFS compression, which saves less than the
download image. With `applesauce` the install takes about 200 MB (owner's figure, 2026-12-08). The
default `ditto --hfsCompression` size is not measured. In the 0.6.0 builds `ditto` left `baysol`
(about 635 MiB) uncompressed: the installer then compresses the files that are still plain with
`applesauce` when it is installed, and otherwise prints a `warning:` line with the command to
run later. This still has to be checked on a Mac. BAYSOL never writes inside this folder.
Making it smaller still is an open item, see [Known bugs](known-bugs.md), macOS.

**With curl** (a file it downloads is not marked, so nothing is blocked), once the package is
attached to the release:

```
curl -fLO https://github.com/noshou/BAYSOL/releases/download/v0.6.0/baysol-0.6.0-macos-arm64.dmg
hdiutil attach baysol-0.6.0-macos-arm64.dmg
"/Volumes/BAYSOL/Install BAYSOL.command"
hdiutil detach /Volumes/BAYSOL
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

## Update

The setup wizard (`baysol setup`, or Shift+A in the terminal interface) shows an item
`Update to vX.Y.Z` only when a newer release has an installer for your system. Offline, or
when no newer release exists, the item does not appear. Choose it and answer Yes to start the
update. The wizard checks the download against `SHA256SUMS`, then exits. A detached helper
replaces the program folder and runs the new installer. Your projects, settings, caches and
menu entries stay. If the installer fails, the old folder comes back, and the line in
`update.log` (in the temp folder) says why. Downgrades are not offered: install an older
installer by hand, as above.
