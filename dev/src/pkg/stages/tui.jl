# SPDX-License-Identifier: GPL-3.0-or-later

# The tui stage: the Node single executable, its sea config and native assets.

"""
    sea_config(assets) -> String

The Node single-executable configuration (JSON): the bundle `baysol-tui.mjs` as the main
script, and every file below `assets` as an asset keyed by its path below `assets` with
`/` separators, which is how `readAssetText` of the interface asks for it. The files go
into the executable, so the bundle has no `assets` folder.
"""
function sea_config(assets; extra = Dict{String,String}())
    files = Dict{String,String}(extra)
    for (dir, _, names) in walkdir(assets), n in names
        path = joinpath(dir, n)
        files[join(splitpath(relpath(path, assets)), "/")] = path
    end
    entries = join(
        ["$(repr(k)): $(repr(files[k]))" for k in sort!(collect(keys(files)))],
        ", ",
    )
    return """{"main": "baysol-tui.mjs", "output": "sea.blob", "mainFormat": "module", """ *
           """"disableExperimentalSEAWarning": true, "assets": {$entries}}"""
end

"""
    native_assets(modules; os, arch) -> Dict{String,String}

The native files the interface needs, as `asset key => file` for the SEA configuration: the
resvg addon (SVG figures), the pdf-raster addon and its PDFium library (PDF figures) and
the 7-Zip program (the run archive) and the WebAssembly file of `frizbee` (fuzzy matching;
it is the same on every system), each taken from the npm package of the system being
built on (`modules` is the `node_modules` folder). The program unpacks them into its cache
on first use (`tui/src/core/native-assets.ts`), because an executable cannot run a program
or load an addon from its own bytes. A missing file is an error naming it.
"""
function native_assets(modules; os = system_names()[1], arch = system_names()[2])
    target = native_target(os, arch)
    pdfium =
        os == "win" ? "pdfium.dll" : os == "darwin" ? "libpdfium.dylib" : "libpdfium.so"
    zip_os = os == "darwin" ? "mac" : os
    zip = os == "win" ? "7za.exe" : "7za"
    files = [
        "native/resvg.node" =>
            joinpath(modules, "@resvg", "resvg-js-$target", "resvgjs.$target.node"),
        "native/pdf-raster.node" =>
            joinpath(modules, "pdf-raster-$target", "pdf-raster.$target.node"),
        "native/pdfium" => joinpath(modules, "pdf-raster-$target", pdfium),
        "native/$zip" => joinpath(modules, "7zip-bin", zip_os, arch, zip),
        "native/frizbee.wasm" =>
            joinpath(modules, "frizbee", "pkg", "frizbee_wasm_bg.wasm"),
    ]
    for (key, file) in files
        isfile(file) || error("the native file for $key is missing: $file")
    end
    return Dict{String,String}(files)
end

"The platform part of the npm package names of the natives, e.g. `linux-x64-gnu`."
function native_target(os, arch)
    node_os = os == "win" ? "win32" : os
    abi = os == "linux" ? "-gnu" : os == "win" ? "-msvc" : ""
    return "$node_os-$arch$abi"
end

"""
    native_packages(modules; os, arch) -> Vector{Pair{String,String}}

The npm packages that hold the natives of [`native_assets`](@ref), as
`name => folder`: resvg, pdf-raster, the platform package of PDFium and `7zip-bin`.
Their license files go into the licenses of the bundle. The folders may be absent;
[`write_tui_licenses`](@ref) then refuses the build.
"""
function native_packages(modules; os = system_names()[1], arch = system_names()[2])
    target = native_target(os, arch)
    return [
        "resvg-js" => joinpath(modules, "@resvg", "resvg-js"),
        "pdf-raster" => joinpath(modules, "pdf-raster"),
        "pdfium" => joinpath(modules, "pdf-raster-$target"),
        "7zip-bin" => joinpath(modules, "7zip-bin"),
    ]
end

"""
    compress_natives(node, files, dir) -> Dict{String,String}

Brotli-compresses each native file of `files` (`asset key => file`, as
[`native_assets`](@ref) returns it) into `dir` with `tui/dev/compress-native.ts`, run
by `node`, and returns the same keys with the compressed files. The program inflates them
on first use (`unpackNative` in `tui/src/core/native-assets.ts`).
"""
function compress_natives(node, files, dir)
    script = joinpath(Common.root(), "tui", "dev", "compress-native.ts")
    out = Dict{String,String}()
    for (key, file) in files
        target = joinpath(dir, replace(key, "/" => "_"))
        need(rc(`$node $script $file $target`), "compressing $key")
        out[key] = target
    end
    return out
end

"""
    npm_package_folders(metafile, modules) -> Vector{String}

The folders of the npm packages (below `modules`, the
`node_modules` folder) that the esbuild `metafile` lists as inputs
of the bundle: `modules/NAME` or `modules/@SCOPE/NAME`, sorted.
"""
function npm_package_folders(metafile, modules)::Vector{String}
    found = Set{String}()
    for input in keys(JSON3.read(read(metafile, String)).inputs)
        parts = split("/" * replace(String(input), '\\' => '/'), "/node_modules/")
        length(parts) >= 2 || continue
        folder = modules
        for (i, part) in enumerate(parts[2:end])    # a package inside a package too
            names = split(part, '/')
            count = startswith(names[1], "@") ? 2 : 1
            length(names) >= count || break
            i > 1 && (folder = joinpath(folder, "node_modules"))
            folder = joinpath(folder, names[1:count]...)
            i == length(parts) - 1 && push!(found, folder)
        end
    end
    return sort!(collect(found))
end

"""
    license_files(folder) -> Vector{String}

The license files below `folder`, as paths relative to it, sorted. A file counts when
its name or the name of a folder above it starts with `LICENSE`, `LICENCE`, `COPYING`
or `NOTICE` (the `LICENSES/` folder of the REUSE standard). A `node_modules` folder is
skipped: a package inside a package has its own license files.
"""
function license_files(folder)::Vector{String}
    found = String[]
    for (dir, dirs, names) in walkdir(folder)
        filter!(!=("node_modules"), dirs)
        for name in names
            path = joinpath(dir, name)
            rel = relpath(path, folder)
            any(p -> occursin(r"^(licen[cs]e|copying|notice)"i, p), splitpath(rel)) &&
                isfile(path) &&
                push!(found, rel)
        end
    end
    return sort!(found)
end

"""
    copy_license_files(source, target) -> Int

Copies the files of [`license_files`](@ref) of `source` into `target`, with the same
relative names, and returns how many were copied.
"""
function copy_license_files(source, target)::Int
    files = license_files(source)
    for rel in files
        mkpath(dirname(joinpath(target, rel)))
        cp(joinpath(source, rel), joinpath(target, rel); force = true)
    end
    return length(files)
end

"""
    write_tui_licenses(dir, node_dir, metafile, modules; natives) -> String

Writes the license files of Node, of the npm packages in the bundle of the terminal
interface and of the natives into `<dir>/licenses`: `node/LICENSE`, `npm/NAME/` with
the license files of each package ([`license_files`](@ref)), or, when a package has
none, a file that names the license of its `package.json`, and `native/NAME/` for each
pair of `natives` ([`native_packages`](@ref)). The bundle stage copies the folder to
`lib/licenses`.

# Returns
The folder.

# Exceptions
`ToolError` when Node has no `LICENSE` file, the bundle lists no package, or the folder of
a native package is missing.
"""
function write_tui_licenses(
    dir,
    node_dir,
    metafile,
    modules;
    natives = native_packages(modules),
)::String
    folder = joinpath(dir, "licenses")
    rm(folder; recursive = true, force = true)
    node_license = joinpath(node_dir, "LICENSE")
    need(isfile(node_license), "the license of Node is missing: $node_license")
    mkpath(joinpath(folder, "node"))
    cp(node_license, joinpath(folder, "node", "LICENSE"))
    packages = npm_package_folders(metafile, modules)
    need(!isempty(packages), "the bundle of the terminal interface lists no npm package")
    for package in packages
        target = mkpath(joinpath(folder, "npm", relpath(package, modules)))
        if copy_license_files(package, target) == 0
            info = JSON3.read(read(joinpath(package, "package.json"), String))
            text =
                "$(get(info, :name, basename(package))): license " *
                "$(get(info, :license, "not stated"))\n" *
                "(the package holds no license file)\n"
            write(joinpath(target, "LICENSE"), text)
        end
    end
    for (name, package) in natives
        target = mkpath(joinpath(folder, "native", name))
        need(isdir(package), "the native package $name is missing: $package")
        pdfium = joinpath(Common.root(), "tui", "third-party", "pdfium-LICENSE.txt")
        if name == "pdfium"
            # the package holds the PDFium library but not its license: the text
            # of the PDFium project
            # (pdfium.googlesource.com/pdfium/+/main/LICENSE) is in the repository
            need(isfile(pdfium), "the license text of PDFium is missing: $pdfium")
            cp(pdfium, joinpath(target, "LICENSE"); force = true)
        end
        copy_license_files(package, target)
        if isempty(readdir(target))
            # pdf-raster holds no license file: the name, the license and the source
            # that its package.json states take its place
            info = JSON3.read(read(joinpath(package, "package.json"), String))
            source = get(info, :repository, "not stated")
            source = source isa AbstractString ? source : get(source, :url, "not stated")
            write(
                joinpath(target, "LICENSE"),
                "$(get(info, :name, name)): license " *
                "$(get(info, :license, "not stated"))\nsource: $source\n" *
                "(the package holds no license file)\n",
            )
        end
    end
    return folder
end

"Stage `tui`: the esbuild bundle in the Node single executable (the natives are assets)."
function stage_tui(work)
    tui = joinpath(Common.root(), "tui")
    dir = mkpath(joinpath(work, "tui"))
    url, name, ext = node_download()
    node_dir = joinpath(dir, name)
    if !isdir(node_dir)
        archive = joinpath(dir, "node." * ext)
        isfile(archive) || need(rc(`curl -fL -o $archive $url`), "download of Node")
        unpack = unpack_command(archive, dir)
        need(unpack !== nothing && rc(unpack), "unpacking Node (a zip needs 7-Zip)")
    end
    node = node_program(node_dir)
    stub = joinpath(dir, "stub.mjs")
    write(
        stub,
        "export default {}; export const path7za = \"\"\n",
    )
    banner =
        "import{createRequire as __cr}from'node:module';" *
        "const require=__cr(import.meta.url);"
    bundle = joinpath(dir, "baysol-tui.mjs")
    metafile = joinpath(dir, "esbuild-meta.json")
    esbuild = node_tool("esbuild")
    aliases = [
        "--alias:$m=$stub" for
        m in ("react-devtools-core", "7zip-bin")
    ]
    ok = rc(
        `$esbuild $(joinpath(tui, "src", "main.tsx")) --bundle --platform=node
        --main-fields=module,main --format=esm --target=node24 --minify
        --log-level=warning --outfile=$bundle --banner:js=$banner
        --metafile=$metafile
        $aliases`,
    )
    need(ok, "esbuild failed")
    write_tui_licenses(dir, node_dir, metafile, joinpath(Common.root(), "node_modules"))
    version_file = joinpath(dir, "VERSION")
    write(version_file, version_line() * "\n")
    notice_file = joinpath(dir, "NOTICE")
    write(notice_file, notice_line() * "\n")
    write(
        joinpath(dir, "sea.json"),
        sea_config(
            joinpath(tui, "assets");
            extra = merge(
                Dict("VERSION" => version_file, "NOTICE" => notice_file,
                    "LICENSE" => joinpath(Common.root(), "LICENSE")),
                compress_natives(
                    node,
                    native_assets(joinpath(Common.root(), "node_modules")),
                    mkpath(joinpath(dir, "native-br")),
                ),
            ),
        ),
    )
    cd(dir) do
        need(rc(`$node --experimental-sea-config sea.json`), "SEA blob")
        out = exe("baysol-tui")
        cp(node, out; force = true)
        # Strip before the blob goes in, never after. Not on Windows: the official
        # node.exe is built with MSVC (its symbols are in a PDB, so there is nothing
        # to strip) and has an Authenticode signature that a strip tool may refuse.
        Platform.iswindows() || strip_binary(out)
        # postject must not leave a stale signature behind the injected segment
        Platform.ismacos() && need(rc(`codesign --remove-signature $out`),
            "codesign --remove-signature failed")
        postject = node_tool("postject")
        fuse = "NODE_SEA_FUSE_fce680ab2cc467b6e072b8b5df1996b2"
        extra = Platform.ismacos() ? ["--macho-segment-name", "NODE_SEA"] : String[]
        need(rc(`$postject $out NODE_SEA_BLOB sea.blob --sentinel-fuse $fuse $extra`),
            "postject (is it installed? npm i -D postject at the repository root)")
        Platform.ismacos() && sign_macos([joinpath(dir, out)])
    end
    finish(work, "tui")
end
