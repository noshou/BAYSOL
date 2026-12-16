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
the 7-Zip program (the run archive), each taken from the npm package of the system being
built on (`modules` is the `node_modules` folder). The program unpacks them into its cache
on first use (`tui/src/core/native-assets.ts`), because an executable cannot run a program
or load an addon from its own bytes. A missing file is an error naming it.
"""
function native_assets(modules; os = system_names()[1], arch = system_names()[2])
    node_os = os == "win" ? "win32" : os
    abi = os == "linux" ? "-gnu" : os == "win" ? "-msvc" : ""
    target = "$node_os-$arch$abi"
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
    ]
    for (key, file) in files
        isfile(file) || error("the native file for $key is missing: $file")
    end
    return Dict{String,String}(files)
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
    esbuild = node_tool("esbuild")
    aliases = [
        "--alias:$m=$stub" for
        m in ("react-devtools-core", "7zip-bin")
    ]
    ok = rc(
        `$esbuild $(joinpath(tui, "src", "main.tsx")) --bundle --platform=node
        --main-fields=module,main --format=esm --target=node24 --minify
        --log-level=warning --outfile=$bundle --banner:js=$banner
        $aliases`,
    )
    need(ok, "esbuild failed")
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
