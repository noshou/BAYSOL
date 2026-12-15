# SPDX-License-Identifier: GPL-3.0-or-later

# Per-language formatting: text helpers, license headers, Julia, SCSS, TypeScript.

const WHO = "bysl fmt"

const USAGE = """
Formats the code and checks its layout.

    bysl fmt [--julia|--ts|--scss] [PATH ...]
    bysl fmt --check [--julia|--ts|--scss] [PATH ...]
    bysl fmt --lines [PATH ...]

    (none)      rewrite Julia (JuliaFormatter), TypeScript (Biome) and SCSS
                files;
                re-wrap long comments; add license headers
    --check     change nothing; list what a rewrite would change; exit 1 if any
    --lines     list lines over 92 characters and tabs in code files, and Julia files of
                dev/ over 1000 lines; exit 1 if any
    --julia     only Julia files (likewise --ts, --scss)

The license identifier is the `license` string of the root Project.toml. All SPDX header
lines and the license fields of the npm files get that string.

Also checked: the release name in Project.toml (35 characters at most), the names in
src/*/Params.jl (23 at most), and the line under the logo of the main menu of the
terminal interface (76 at most).
"""

# The line-comment syntax of each code extension (see `Common.CODE_EXTENSIONS`).
const TS_EXTENSIONS = (".ts", ".tsx", ".mts", ".cts")

const COMMENT_PREFIXES = merge(Dict(".jl" => "#", ".scss" => "//"),
    Dict(e => "//" for e in TS_EXTENSIONS))

# The extensions each language flag of the tool covers.
const LANGUAGE_EXTENSIONS =
    Dict(:julia => (".jl",), :ts => TS_EXTENSIONS, :scss => (".scss",))

const LANGUAGES = (:julia, :ts, :scss)

# The words the file count of `bysl fmt` uses for each language.
const LANGUAGE_LABELS = Dict(:julia => "Julia", :ts => "TypeScript", :scss => "SCSS")

# --- text helpers

"""
    trim_eof(text) -> String

`text` without the blank lines before the end of the file: it ends with exactly one
newline (a text of nothing but white space becomes empty).
"""
function trim_eof(text::AbstractString)::String
    body = replace(text, r"\s+\z" => "")
    return isempty(body) ? "" : body * "\n"
end

"`text` with the spaces and tabs at the end of each line removed."
trim_trailing_space(text::AbstractString) = replace(text, r"[ \t]+(?=\n|\z)" => "")

# --- license headers

"""
    with_header(text, ext, id = project_license()) -> String

`text` of a file with extension `ext` (with its dot) with the license header in place:
`<comment> SPDX-License-Identifier: <id>` as the first line, or as the second when
the first is a shebang, and a blank line after it.
"""
function with_header(
    text::AbstractString,
    ext::AbstractString,
    id::AbstractString = project_license(),
)::String
    prefix = get(COMMENT_PREFIXES, ext, nothing)
    prefix === nothing && return String(text)
    header = "$prefix SPDX-License-Identifier: $id"
    lines = String.(split(text, '\n'; keepempty = true))
    shebang = startswith(lines[1], "#!")
    top, rest = shebang ? (lines[1:1], lines[2:end]) : (String[], lines)
    isspdx(l) = occursin(r"^\s*(#|;+|//)\s*SPDX-License-Identifier:", l)
    # the lines after the header: a stale one is dropped
    body = (!isempty(rest) && isspdx(first(rest))) ? rest[2:end] : rest
    # an empty file is the one empty line `split` gives: no body at all
    body == [""] && (body = String[])
    spacer = (isempty(body) || isblank(first(body))) ? String[] : [""]
    return join(vcat(top, [header], spacer, body, isempty(body) ? [""] : String[]), "\n")
end

"The extension of `path` with its dot, `\"\"` if it has none."
header_ext(path) = splitext(path)[2]

# Adds (`apply`) or checks the license header of `files` (paths relative to the root)
# whose extension is in `exts`; returns the files that were (or would be) changed.
function header_files(apply::Bool, files, exts)
    changed = String[]
    id = project_license()
    for f in files
        header_ext(f) in exts || continue
        old = slurp8(in_root(f))
        fresh = with_header(old, header_ext(f), id)
        old == fresh && continue
        apply && spit8(in_root(f), fresh)
        push!(changed, f)
    end
    return changed
end

# Adds (`apply`) or checks the license headers of the code files under `paths` of the
# `languages`; true on success.
function format_headers(apply::Bool, languages, paths)
    exts = Tuple(reduce(vcat, [collect(LANGUAGE_EXTENSIONS[l]) for l in languages]))
    files = unique(reduce(vcat, code_files.(paths); init = String[]))
    changed = header_files(apply, files, exts)
    for f in changed
        println(apply ? "license header added:" : "license header missing:", " ", f)
    end
    return apply || isempty(changed)
end

# --- Julia (the external formatter) and TypeScript

"The Julia files under `paths`, formatted (`apply`) or checked with JuliaFormatter."
format_julia(apply::Bool, paths) = run_cmd(
    vcat(
        [find_julia(), "--startup-file=no",
            "--project=" * joinpath(Common.REPO, "test", "format"),
            joinpath(Common.REPO, "dev", "scripts", "format.jl"),
            apply ? "--apply" : "--check"],
        # the script lists the files through git when the root is a git checkout
        Common.git_files() === nothing ? String[] : ["--git"], paths),
)

# The Biome command: `BIOME` if set, else `node_modules/.bin/biome` in the root or in a
# folder just below it, else `biome` on the PATH; `nothing` if there is none.
function biome_command()
    haskey(ENV, "BIOME") && return ENV["BIOME"]
    # on Windows `.bin/biome` is a shell script that cannot be spawned; `biome.cmd` can
    # (the name is only there on Windows, so no check of the system is needed)
    for name in ("biome.cmd", "biome")
        for dir in vcat([root()], filter(isdir, readdir(root(); join = true)))
            path = joinpath(dir, "node_modules", ".bin", name)
            isfile(path) && return path
        end
    end
    return Platform.which("biome")
end

# Formats (`apply`) or checks the TypeScript files under `paths`: trailing white
# space and the final newline here, then Biome (`biome.json`, formatter off) for the
# lint. A missing Biome with TypeScript files present is a failure.
function format_ts(apply::Bool, paths)
    files = [
        f for f in unique(reduce(vcat, code_files.(paths); init = String[]))
        if splitext(f)[2] in TS_EXTENSIONS
    ]
    isempty(files) && return true
    changed = String[]
    for f in files
        old = slurp8(in_root(f))
        fresh = trim_eof(trim_trailing_space(old))
        old == fresh && continue
        apply && spit8(in_root(f), fresh)
        push!(changed, f)
    end
    for f in changed
        println(apply ? "formatted" : "not formatted:", " ", f)
    end
    biome = biome_command()
    if biome === nothing
        println(WHO, ": Biome is not installed (npm install --save-dev @biomejs/biome), ",
            "so TypeScript layout and lint could not be checked")
        return false
    end
    # a Windows `.cmd` shim runs through cmd.exe, whose command line is at most 8191
    # characters ("The syntax of the command is incorrect"): the files go in batches
    paths = [in_root(f) for f in files]
    batches = Vector{String}[]
    batch, size = String[], 0
    for path in paths
        if !isempty(batch) && size + length(path) + 1 > 6000
            push!(batches, batch)
            batch, size = String[], 0
        end
        push!(batch, path)
        size += length(path) + 1
    end
    isempty(batch) || push!(batches, batch)
    checked = true
    for b in batches
        run_cmd([biome, "check", apply ? ["--write"] : [], "--config-path=" * root(), b]) ||
            (checked = false)
    end
    return (apply || isempty(changed)) && checked
end

# --- SCSS indentation
#
# 4 spaces a level and no trailing white space; nothing else is rewritten.
#     - a line is indented by the brackets still open, less its leading closers;
#     - a continued declaration (`name: value`) is one level deeper;
#     - `//` comments take the indentation of the code around them, `/* */` bodies stay;
#     - strings, comments, `url(...)` and `#{...}` are read, so their brackets do not count.

"The spaces of one level of nesting."
const SCSS_INDENT_UNIT = 4

const SCSS_OPENERS = ('{', '(', '[')
const SCSS_CLOSERS = ('}', ')', ']')

"""
Reads `line` from the start.
"""
function scan_scss(line::AbstractString, in_block::Bool)
    cs = collect(line)
    n = length(cs)
    at(i) = i <= n ? cs[i] : nothing
    i = 1
    open_quote = nothing
    delta = 0
    lead = 0
    leading = true
    code_end = n
    while i <= n
        ch = cs[i]
        if in_block
            if ch == '*' && at(i + 1) == '/'
                in_block = false
                i += 2
            else
                i += 1
            end
        elseif open_quote !== nothing
            leading = false
            if ch == '\\'
                i += 2
            elseif ch == open_quote
                open_quote = nothing
                i += 1
            else
                i += 1
            end
        elseif ch == '"' || ch == '\''
            open_quote = ch
            leading = false
            i += 1
        elseif ch == '/' && at(i + 1) == '/'
            code_end = i - 1
            leading = false
            i = n + 1
        elseif ch == '/' && at(i + 1) == '*'
            in_block = true
            leading = false
            i += 2
        elseif ch == '(' && i > 1 && endswith(String(cs[1:(i-1)]), "url") &&
               !(at(i + 1) in ('"', '\''))
            # unquoted url(...) may hold // and quotes: skip to its closing bracket
            close = findnext(==(')'), cs, i)
            leading = false
            i = close === nothing ? n + 1 : close + 1
        elseif ch in SCSS_OPENERS
            delta += 1
            leading = false
            i += 1
        elseif ch in SCSS_CLOSERS
            delta -= 1
            leading && (lead += 1)
            i += 1
        elseif java_whitespace(ch)
            i += 1
        else
            leading = false
            i += 1
        end
    end
    return (delta = delta, lead = lead, code = String(cs[1:code_end]), in_block = in_block)
end


# The first line of `name: value`, `$var: value` or `--custom: value`; a selector such as
# `a:hover` has no space after its colon.
const SCSS_DECLARATION_START = r"^[$@A-Za-z_-][\w-]*:\s"

"""
    reindent_scss(text) -> String

`text` of a .scss file with every line indented by the nesting rules above and without
trailing whitespace.
"""
function reindent_scss(text::AbstractString)::String
    out = String[]
    depth = 0
    in_block = false
    decl = nothing  # the open declaration: the depth it started at
    for line in split(text, '\n'; keepempty = true)
        trimmed = strip(line)
        if in_block
            s = scan_scss(line, true)
            push!(out, rstrip(line))
            depth += s.delta
            in_block = s.in_block
            continue
        elseif isempty(trimmed)
            push!(out, "")
            in_block = false
            continue
        end
        s = scan_scss(trimmed, false)
        comment = startswith(trimmed, "//") || startswith(trimmed, "/*")
        level = max(0, depth - s.lead)
        continued = decl !== nothing && decl == depth && s.lead == 0 && !comment
        indent = SCSS_INDENT_UNIT * (level + (continued ? 1 : 0))
        depth2 = max(0, depth + s.delta)
        c = rstrip(s.code)
        ended = isempty(c) || last(c) in (';', '{', '}') || s.lead > 0 || s.delta > 0
        decl2 = if comment
            decl
        elseif decl === nothing && occursin(SCSS_DECLARATION_START, trimmed) && !ended
            depth2
        elseif ended
            nothing
        else
            decl
        end
        push!(out, " "^indent * trimmed)
        depth = depth2
        in_block = s.in_block
        decl = decl2
    end
    return join(out, "\n")
end

# Formats (`apply`) or checks the indentation of the .scss files under `paths`; true on
# success.
function format_scss(apply::Bool, paths)
    changed = String[]
    for f in unique(reduce(vcat, code_files.(paths); init = String[]))
        endswith(f, ".scss") || continue
        old = slurp8(in_root(f))
        fresh = trim_eof(reindent_scss(old))
        old == fresh && continue
        apply && spit8(in_root(f), fresh)
        push!(changed, f)
    end
    for f in changed
        println(apply ? "formatted" : "not formatted:", " ", f)
    end
    return apply || isempty(changed)
end

# Re-wraps (`apply`) or checks the prose of the `language` files under `paths`; true on
# success.
function reflow_prose(apply::Bool, language::Symbol, paths)
    changed = reflow_files(apply, language, paths)
    for f in changed
        println(apply ? "re-wrapped" : "prose to re-wrap:", " ", f)
    end
    return apply || isempty(changed)
end
