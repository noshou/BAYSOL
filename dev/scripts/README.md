# dev/scripts

Programs that run in a **Julia process of their own**. They are not part of the `Dev` package in [`../src`](../src).

## Why they are separate

`Dev` is one package with one environment (`dev/Project.toml`), loaded once and kept compiled by the `bysl` background process. These programs cannot live in it, because each one needs something that process does not have:

- **another environment**: the packages of the unit tests, of the fitting tests, of the
  formatter or of BAYSOL itself, which `Dev` does not depend on;
- **a fresh process**: a benchmark or a profile must not start with code already compiled.

So a tool in `src/` starts them with `julia --project=... dev/scripts/<name>.jl`.


| Script                  | Started by                                | Environment                     |
| ------------------------- | ------------------------------------------- | --------------------------------- |
| `unittests.jl`          | `bysl unit`, `bysl precommit`, or by hand | `test/`                         |
| `diagnose.jl`           | `bysl fits diagnose`                      | `test/fitting_tests/`           |
| `profile-seed.jl`       | `bysl fits profile`                       | `test/fitting_tests/`           |
| `radius.jl`             | `bysl fits radius`                        | `test/fitting_tests/`           |
| `child.jl`              | `bysl fits bench`                         | the repository being measured   |
| `format.jl`             | `bysl fmt`                                | `test/format/` (JuliaFormatter) |
| `harvest-defaults.jl`   | `bysl harvest`                            | the root package                |
| `extract-formfactor.jl` | `bysl extract formfactor`                 | the root package (SQLite.jl)    |
| `assets-preview.jl`     | `bysl assets`                             | none                            |

A new file belongs here when it is run as a program. Code that a tool `include`s belongs in `src/`.
