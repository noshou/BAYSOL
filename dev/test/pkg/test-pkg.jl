# SPDX-License-Identifier: GPL-3.0-or-later

# The tests of `bysl pkg`, in the order they run.

# the loader the headers that a test RUNS look for: only Linux has one, so the check is
# left out elsewhere (the header itself refuses a system without it, tested as text)
const RUN_LOADER = Platform.islinux() ? Platform.glibc_loader() : nothing

"""
Damages the bytes of a `.run` file so that its unpack fails: a byte of the gzip CRC32,
which the GNU `tar` of Linux checks. The bsdtar of macOS does not check it, so there the
end of the file is cut off.
"""
function damage!(data::Vector{UInt8})
    Platform.ismacos() && return resize!(data, length(data) - 40)
    data[end-7] ⊻= 0xff
    return data
end

include("monitor-and-log.jl")
include("build-stages.jl")
include("build-licenses.jl")
include("runtime-layout.jl")
include("smoke-and-macos.jl")
include("windows-installer.jl")
include("linux-run.jl")
include("bundle-and-clean-room.jl")
