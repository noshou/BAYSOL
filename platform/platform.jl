# SPDX-License-Identifier: LGPL-3.0-or-later

"""
    Platform

Operating-system detection and the helpers that depend on it: `os`/`arch` and the
`is...` predicates, the executable name, the `PATH` separator, a `which` that sees
Windows app-execution aliases, the data, cache, config and runtime folders, the shell,
the library search variable, the user id and the package managers (detection, the
package-name table, install commands).
"""
module Platform

"""
    MIN_VERSIONS

The one table of minimum versions of the Linux packaged app, for every dependency whose
minimum is measured. Everything reads it: the `.run` header refuses an older glibc before
it unpacks anything (`linux_run_header` in `dev/src/pkg/`), the build fails when a file
of the bundle needs more (`bundle_glibc_problems`), `SQUASH_GLIBC_FLOOR` is bounded by it,
and the docs quote it (`guides/install.md`, `dev/README.md`). A dependency with no measured
minimum (libatomic, the kernel, LaTeX, poppler) is not in the table.

Two groups. `system` is what a user's system must provide:

- `glibc`: the newest `GLIBC_` symbol version any file of the Linux bundle needs, measured
  on the arm64 bundle (the program `baysol` needs 2.34, the highest).
- `fuse`: the major version of libfuse. The squashfuse programs of the bundle load
  `libfuse3.so.3` or `libfuse3.so.4`, so libfuse 3 is the minimum.

`build` is what the build uses, and is not a requirement of the user's system: the glibc of
the image the build runs its programs in (`PYTOOLS_ROOTFS` and the squashfuse recipe, an
Ubuntu 20.04 base image). Any image with a glibc at or below `system.glibc` would do; this
image is one that does, and nothing in the product depends on it.

# Returns
A `NamedTuple` with the groups `system` and `build`, each a `NamedTuple` of the minimums.
"""
const MIN_VERSIONS = (
    system = (glibc = v"2.34", fuse = 3),
    build = (glibc = v"2.31",),
)

# By topic: the machine, its package managers, the installer texts made from them.
include("system.jl")
include("packages.jl")
include("installers.jl")

end # module Platform
