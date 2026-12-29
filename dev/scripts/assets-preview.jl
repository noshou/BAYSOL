# SPDX-License-Identifier: GPL-3.0-or-later

# The previews of `bysl assets`: the text and pixel assets in the terminal, read from their
# files at each run. No window and no project packages are needed.

const ROOT = normpath(joinpath(@__DIR__, "..", ".."))
const WIZARD_LOGO = joinpath(ROOT, "setup-wizard", "assets", "wizard-logo.txt")
const WIZARD_LOGO_PLAIN =
    joinpath(ROOT, "setup-wizard", "assets", "wizard-logo-plain.txt")
const TUI_DIRS = ("logo", "menu-options", "menu-arrows")

"Every asset: name (the file without `.txt`) => path, the wizard icons first."
function assetFiles()
    files = Pair{String,String}[
        "wizard-logo"=>WIZARD_LOGO,
        "wizard-logo-plain"=>WIZARD_LOGO_PLAIN,
    ]
    for dir in TUI_DIRS
        folder = joinpath(ROOT, "tui", "assets", dir)
        for file in sort(readdir(folder))
            endswith(file, ".txt") &&
                push!(files, file[1:(end-4)] => joinpath(folder, file))
        end
    end
    return files
end

"The list of the assets: name and folder."
function listAssets()
    println("assets (bysl assets NAME shows one, --all shows every one):")
    for (name, path) in assetFiles()
        println("  ", rpad(name, 24), relpath(dirname(path), ROOT))
    end
    return nothing
end

"The setup wizard icon as the wizard draws it: in colour, then plain."
function showWizardLogo()
    include(joinpath(ROOT, "setup-wizard", "src", "setup-wizard.jl"))
    # defined after this call began
    wizard = Base.invokelatest(getfield, Main, :SetupWizard)
    draw = Base.invokelatest(getfield, wizard, :drawIcon)
    truecolor = get(ENV, "COLORTERM", "") in ("truecolor", "24bit")
    println(
        "(",
        truecolor ? "truecolor" : "256 colours; COLORTERM=truecolor for truecolor",
        ")",
    )
    Base.invokelatest(draw, stdout; color = true, truecolor)
    println("\nwithout colour:")
    Base.invokelatest(draw, stdout; color = false)
    return nothing
end

"""
Shows the asset `name`, the file name without `.txt`; spaces count as hyphens, so
`"logo small blocky"` is `logo-small-blocky`. `"--all"` shows every asset.
"""
function showAsset(name::AbstractString)
    files = assetFiles()
    key = lowercase(replace(strip(name), r"\s+" => "-"))
    chosen = key == "--all" ? files : filter(p -> lowercase(first(p)) == key, files)
    if isempty(chosen)
        println(stderr, "no asset named: ", name, " (bysl assets lists them)")
        exit(2)
    end
    for (n, path) in chosen
        println("--- ", relpath(path, ROOT))
        n == "wizard-logo" ? showWizardLogo() : print(read(path, String))
        println()
    end
    return nothing
end
