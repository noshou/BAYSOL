# SPDX-License-Identifier: LGPL-3.0-or-later

# Previews the text and pixel assets in the terminal.
module Assets

using ..Common

const WHO = "bysl assets"

const USAGE = """
Lists the assets, or shows one in the terminal. A file is read again at every run, so an
edit shows at the next one. Needs no window.

    bysl assets [NAME ...] [--all] [--dry-run]

    (no argument)   list every asset
    NAME            show one asset: its file name without .txt, in words if you like
                    (logo small blocky, logo large, buffer, wizard logo)
    --all           show every asset
    --dry-run       print the command, run nothing
"""

"The Julia command line of the call `call` in `scripts/assets-preview.jl`."
command(julia, call) = [julia, "--startup-file=no", "-e",
    "include(\"" * in_root("dev", "scripts", "assets-preview.jl") * "\"); " * call]

"The tool's main program for the argument list `argv`; returns the exit status."
function run(argv::Vector{String})::Int
    if any(a -> a in ("--help", "-h"), argv)
        usage(USAGE)
        return 0
    end
    (; flags, specs) = split_args(WHO, String[], ["--all", "--dry-run"], argv;
        word = "one of")
    # the words are one name: `logo small blocky` is `logo-small-blocky`
    call = if "--all" in flags
        "showAsset(\"--all\")"
    elseif isempty(specs)
        "listAssets()"
    else
        "showAsset($(repr(join(specs, "-"))))"
    end
    return sh("--dry-run" in flags, command(find_julia(), call)) ? 0 : 1
end

end
