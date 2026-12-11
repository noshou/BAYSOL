# SPDX-License-Identifier: LGPL-3.0-or-later

# The clean-room install tests (`bysl cleanroom`). The SHIPPED installer is installed on a
# cold system that never had BAYSOL: a fresh WSL distribution per Linux target (`wsl
# --import`, Windows host), a Windows Sandbox (Windows x64 host with the feature on), or
# a root file system entered in a rootless user namespace (Linux host, x86-64 or arm64), or,
# on macOS, a sandbox on the host itself (macos.jl).
# There BAYSOL starts, runs a short fit and uninstalls. The plan, the commands and their
# checks are pure functions of the system and the architecture, so the unit tests
# (dev/test/test-cleanroom.jl) run on any machine; a live run needs the machine it names.
module Cleanroom

using ..Common
using ..Platform: Platform
using ..PkgTool: SMOKE_CRASH, fresh_user
using Downloads
using SHA

include("targets.jl")
include("plan.jl")
include("guest.jl")
include("windows.jl")
include("wsl.jl")
include("userns.jl")
include("macos.jl")
include("runner.jl")
include("run.jl")

end # module Cleanroom
