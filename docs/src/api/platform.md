# Platform

The one place that detects the operating system (`platform/` at the root of the
repository, the module `BAYSOL.Platform`). Every package of the repository includes the file
by its relative path, so each has its own copy under its own name (`Dev.Platform`,
`SetupWizard.Platform`, `BAYSOLRun.Platform`). The [Platform guide](../guides/platform.md)
says what it provides and gives the rule for contributors (no `Sys.iswindows`,
`Sys.isapple`, `Sys.islinux` or `Sys.which` elsewhere); the cache layout is in the
[development guide](../testing/dev.md#The-operating-system-module); the TypeScript twin is
`tui/src/core/environment.ts`.

```@autodocs
Modules = [BAYSOL.Platform]
```
