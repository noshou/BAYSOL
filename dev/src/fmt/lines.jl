# SPDX-License-Identifier: LGPL-3.0-or-later

# The line-length rule and the indentation check (bysl fmt --lines).

# --- the line-length rule
#
# Code lines are at most 92 characters, with no tab character. In TypeScript, Julia and
# SCSS each indent is a multiple of 4 spaces (`bysl fmt --lines`).

const LINES_WHO = "bysl fmt --lines"

# The lines of the file `rel` (relative to the root), split on newlines only: a carriage
# return stays at the end of its line.
linesOf(rel) = split(read(in_root(rel), String), '\n'; keepempty = true)

"(file, line number, length) of every line over the limit in `files`."
function long_lines(files)
    found = Tuple{String,Int,Int}[]
    for f in files, (i, line) in enumerate(linesOf(f))
        n = char_count(chopsuffix(line, "\r"))
        n > LINE_LIMIT && push!(found, (f, i, n))
    end
    return found
end

"(file, line number) of every line holding a tab character (indent with 4 spaces)."
function tab_lines(files)
    found = Tuple{String,Int}[]
    for f in files, (i, line) in enumerate(linesOf(f))
        occursin('\t', line) && push!(found, (f, i))
    end
    return found
end

"""
    skewed_indent(lines, lang = :ts) -> Vector{Tuple{Int,Int}}

`(line number, leading spaces)` of every line of code whose indentation is not a multiple
of 4 spaces, for `lang` one of `:ts`, `:julia` or `:scss`. Every level of nesting is
exactly 4 spaces, a continuation line included (a ternary arm, a wrapped argument): write
it one level deeper, never half a level.

Not counted, because their offset is part of the text and not a level of nesting: blank
lines; comments and the lines of a block or doc comment (TypeScript and SCSS: ` *` lines
and `/* ... */`; Julia: `#` lines); the lines of a multi-line string (TypeScript template
literals, Julia `\"\"\"` strings and docstrings). In Julia also a line that continues an
expression after a trailing operator (`a ==`, `x *`, `&&`, `=`, `?`, `,` is not one),
because JuliaFormatter aligns it under the operand it continues and the check must not
fight the formatter.
"""
function skewed_indent(lines, lang::Symbol = :ts)::Vector{Tuple{Int,Int}}
    found = Tuple{Int,Int}[]
    in_comment = false
    in_string = false
    depth = 0                       # open brackets, Julia only
    floor = nothing                 # the depth where a continued expression began
    for (i, raw) in enumerate(lines)
        line = chopsuffix(raw, "\r")
        body = lstrip(line, ' ')
        lead = length(line) - length(body)
        comment_line =
            lang === :julia ? startswith(body, "#") :
            (startswith(body, "*") || startswith(body, "//"))
        counted =
            !isempty(body) && !in_comment && !in_string && !comment_line &&
            floor === nothing
        counted && lead % 4 != 0 && push!(found, (i, lead))
        # what this line opens or closes, for the lines after it
        if lang !== :julia
            if in_comment
                occursin("*/", body) && (in_comment = false)
            elseif startswith(body, "/*") && !occursin("*/", body)
                in_comment = true
            end
        end
        if lang === :ts
            # an odd number of unescaped backticks toggles a multi-line template literal
            ticks = count(==('`'), replace(body, "\\`" => ""))
            isodd(ticks) && (in_string = !in_string)
        elseif lang === :julia
            # an odd number of triple quotes toggles a multi-line string or docstring
            isodd(length(collect(eachmatch(r"\"\"\"", body)))) && (in_string = !in_string)
            if !(isempty(body) || comment_line || in_string)
                code = julia_code(body)
                ends_open = occursin(JULIA_CONTINUES, code)
                # a line that ends in an operator starts (or goes on with) an expression
                # continued on the next lines: JuliaFormatter aligns those under the
                # operand, so they are exempt until the brackets are back where they were
                ends_open && floor === nothing && (floor = depth)
                depth += count(c -> c in "([{", code) - count(c -> c in ")]}", code)
                !ends_open && floor !== nothing && depth <= floor && (floor = nothing)
            end
        end
    end
    return found
end

# A Julia code line that ends in an operator: the next line continues the expression.
const JULIA_CONTINUES = Regex(
    "(==|!=|<=|>=|&&|\\|\\||\\+|-|\\*|/|=|\\?|:|->|\\|>|<|>|\\^|%|\\\\" *
    "|\\bisa|\\bin|\\bfor|[≈≤≥≠∈∉∪∩⊆⊂])\\s*\$",
)

# The code of a Julia line for counting brackets and operators: strings and the comment
# at the end are cut out.
julia_code(body) = replace(replace(body, r"\"([^\"\\]|\\.)*\"" => "\"\""), r"\s#.*$" => "")

"(file, line number, leading spaces) of every skewed line in `files`."
function skewed_lines(files)
    found = Tuple{String,Int,Int}[]
    for f in files
        lang =
            endswith(f, ".ts") || endswith(f, ".tsx") ? :ts :
            endswith(f, ".jl") ? :julia : endswith(f, ".scss") ? :scss : nothing
        lang === nothing && continue
        for (i, lead) in skewed_indent(linesOf(f), lang)
            push!(found, (f, i, lead))
        end
    end
    return found
end

"The most lines a Julia file of `dev/` may have; a bigger command gets a folder."
const MAX_DEV_FILE_LINES = 1000

"""
The Julia files of `files` inside the folder `dev` that have more lines than
`MAX_DEV_FILE_LINES`, as `(file, lines)`.
"""
function long_dev_files(files; dev = in_root("dev"))
    # absolute first: on Windows `relpath` of a relative path is not relative to `dev`
    function inside(f)
        from = relpath(abspath(in_root(f)), abspath(dev))
        return endswith(f, ".jl") && !startswith(from, "..") && !isabspath(from)
    end
    counts = [(f, length(readlines(in_root(f)))) for f in files if inside(f)]
    return filter(c -> last(c) > MAX_DEV_FILE_LINES, counts)
end

"""
Lists the lines over the limit, the tabs, the skewed indentation and the files of `dev/`
that are too long; true when none.
"""
function check_lines(paths)::Bool
    files = reduce(vcat, code_files.(isempty(paths) ? [root()] : paths))
    too_long = long_lines(files)
    tabs = tab_lines(files)
    skewed = skewed_lines(files)
    big = long_dev_files(files)
    for (f, n) in big
        println(f, ": ", n, " lines (at most ", MAX_DEV_FILE_LINES, " in dev/)")
    end
    isempty(big) ||
        println(stderr, LINES_WHO, ": ", length(big), " file(s) of dev/ are too long")
    for (f, i, n) in too_long
        println(f, ":", i, ": ", n, " characters")
    end
    for (f, i) in tabs
        println(f, ":", i, ": tab character (indent with 4 spaces)")
    end
    for (f, i, n) in skewed
        println(f, ":", i, ": indented by ", n, " spaces (a multiple of 4 is required)")
    end
    isempty(skewed) ||
        println(stderr, LINES_WHO, ": ", length(skewed), " line(s) whose indentation is ",
            "not a multiple of 4 spaces in ", length(unique(first.(skewed))), " file(s)")
    isempty(tabs) ||
        println(stderr, LINES_WHO, ": ", length(tabs), " line(s) with a tab character")
    isempty(too_long) ||
        println(stderr, LINES_WHO, ": ", length(too_long), " line(s) over ",
            LINE_LIMIT, " characters in ", length(unique(first.(too_long))),
            " file(s)")
    ok = isempty(too_long) && isempty(tabs) && isempty(skewed) && isempty(big)
    ok && println("layout: ", length(files), " code files, no line over ",
        LINE_LIMIT, " characters, no tab character, indented in 4s")
    return ok
end
