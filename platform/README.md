# Platform

`Platform` is the one module that knows which operating system BAYSOL runs on. It detects the system and the processor, finds programs, names the folders BAYSOL keeps its files in, reads free memory, and knows the package managers of each system and the install commands and installer texts built from them. It has no dependencies of its own (the Julia standard library only).

## Where it lives

`platform/` is at the root of the repository and is not a package. Every package that needs it includes `platform/platform.jl` by its relative path, so each has its own copy under its own name: `BAYSOL.Platform`, `Dev.Platform`, `SetupWizard.Platform` and `BAYSOLRun.Platform` (the launcher of `tui/julia`). The TypeScript side has a twin, `tui/src/core/environment.ts`, and both tests pin the same folder paths.

| File | What it holds |
|---|---|
| `platform.jl` | the module, `MIN_VERSIONS` and the includes |
| `system.jl` | the system and processor predicates, WSL, `which` and the program search, the data, cache, config and runtime folders, the shell, free memory and swap |
| `packages.jl` | the package managers, which one the system uses, the table of package names and the install commands |
| `installers.jl` | the shell text of the installers (the `.run` header and the macOS installer) made from the tables above |

## What it provides

- **The system.** `os()`, `arch()`, `iswindows`, `ismacos`, `isx64`, `isrosetta` (an x86_64 program translated by Rosetta 2 on Apple Silicon), `iswsl` and `wsl_x64`.
- **Programs.** `which` also sees the app-execution aliases of Windows. `find_tool` and `posix_tool` search the usual tool folders as well as the `PATH`, and `posix_path` and `native_path` convert between the two path styles.
- **Folders.** `data_home`, `cache_home`, `config_home` and `runtime_home` follow the conventions of each system. `cache_dir` is the one BAYSOL cache folder: `baysol` in the cache home, except where that would lie inside the projects folder (Windows), where it is the sibling `baysol-cache`. `structure_cache` is the folder a fit reads as `BAYSOL_CACHE`.
- **Machine state.** `free_memory`, `swap_usage`, `shell`, `utc_offset` and `tmp_dir` (the one temporary-file root, `baysol` in the system's temporary folder).
- **Package managers.** `package_managers`, `package_manager` and `preference` pick the manager of the system, `admin_prefix` gives the words that put a command before administrator rights (`sudo`, `doas`, or none), and `install_command` and `install_commands` give the command for a tool.
- **`MIN_VERSIONS`.** The one table of minimum versions of the Linux packaged app (glibc, libfuse), read by the `.run` header, the build checks and the docs.

The exact signatures and what each function returns are in the Platform page of the API reference.

## The rule for contributors

Nothing outside `platform/` asks the system directly: no `Sys.iswindows`, `Sys.isapple`, `Sys.islinux` or `Sys.which`. Code that needs a fact about the system calls `Platform`. The functions take their inputs as keyword arguments (`env`, `home`, `system`, `which`), so a test can pass another system's values and check them on any machine. What a program does differently per platform stays with the caller, as `Platform` only states the facts.

The cache layout and the temporary-file rule are described in the [development guide](../dev/README.md#the-operating-system-module).
