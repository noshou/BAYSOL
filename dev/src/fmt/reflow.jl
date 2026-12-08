# SPDX-License-Identifier: LGPL-3.0-or-later

# Prose re-wrapping of Markdown and comments.

# --- prose re-wrapping
#
# Comment blocks and docstring paragraphs of Julia, TypeScript and SCSS files are filled
# again when a line is over the limit. The lines come out balanced, about equally long,
# with no stray last word. Code, lists, tables, code blocks and indented text stay as they
# are. A block that fits is kept, so a second pass changes nothing. The formatters do not
# wrap prose; `bysl fmt` runs this after them.

const LIMIT = LINE_LIMIT

len(s) = char_count(s)

# Whether `c` separates words: white space, but not the no-break spaces (unlike
# `isspace`).
java_whitespace(c::Char) =
    isspace(c) && !(c in (' ', ' ', ' ', '\u0085')) ||
    c in ('\u001c', '\u001d', '\u001e', '\u001f')

"""
    words(text) -> Vector{String}

The words of a paragraph.
"""
function words(text::AbstractString)::Vector{String}
    if isodd(count('`', text))
        return String[m.match for m in eachmatch(r"\S+", text)]
    end
    out = String[]
    cur = IOBuffer()
    code = false
    link = false
    prev = nothing
    for ch in text
        ch == '`' && (code = !code)
        if code
            # inside a code span the link state is unchanged
        elseif ch == '(' && prev == ']'
            link = true
        elseif ch == ')' && link
            link = false
        end
        brk = java_whitespace(ch) && !code && !link
        if brk
            if position(cur) > 0
                push!(out, String(take!(cur)))
            end
        else
            print(cur, ch)
        end
        prev = ch
    end
    position(cur) > 0 && push!(out, String(take!(cur)))
    return out
end

"Greedy wrap of `ws` to lines of at most `w` characters."
function greedy(ws, w)
    lines = String[]
    cur = nothing
    for word in ws
        if cur === nothing
            cur = word
        elseif len(cur) + 1 + len(word) <= w
            cur = cur * " " * word
        else
            push!(lines, cur)
            cur = word
        end
    end
    cur === nothing || push!(lines, cur)
    return lines
end

"Would Markdown read the line as a list, heading, quote or table?"
bad_start(line) = occursin(r"^(?:[-*+#>|=]|\d+[.)])(?:\s|$)|^```", line)

"""
    balanced(ws, width)

`ws` wrapped balanced into lines of at most `width` characters: as few lines as greedy
needs, at the smallest width that still gives that many lines (and no continuation line
that Markdown would read as structure).
"""
function balanced(ws, width)
    k = length(greedy(ws, width))
    k <= 1 && return greedy(ws, width)
    longest = maximum(len, ws)
    lo = max(longest, len(join(ws, " ")) ÷ k)
    for w in lo:width
        wrapped = greedy(ws, w)
        length(wrapped) <= k && !any(bad_start, wrapped[2:end]) && return wrapped
    end
    return greedy(ws, width)
end

# Is this comment text the start of a list item, a table row, an aligned column or other
# structure?
structured(text) =
    occursin(r"^(?:[-*+]\s|\d+[.)]\s|\||```|[A-Za-z_0-9`]+\s*(?:=|:)\s*$)", text)

# Is this comment text a section banner (`--- name` or `=== name`)?
banner(ext, text) = occursin(ext == "jl" ? r"^#+\s*[-=─]{3}" : r"^[-=─]{3}", text)

# The comment prefix of a file type: `#` for Julia, `//` for TypeScript and SCSS.
function comment_re(ext)
    ext in ("ts", "tsx", "mts", "cts", "scss") && return r"^(\s*//) (\S.*)$"
    return r"^(\s*#) (\S.*)$"
end

struct Ctx
    lines::Vector{String}
    ext::String
    in_doc::Bool
end

# Each rule looks at the line at index `i` and returns `(out, next, toggle)` (the lines it
# writes, the index to continue at, whether it opens or closes a docstring), or `nothing`
# when it does not apply; the first rule that applies wins.

# A line that opens a plain triple-quoted string (`const X = """`, text before the quotes,
# none after) starts a stretch of text that is not a docstring: its lines are copied as
# they are up to the line that holds the closing quotes.
function raw_string(c::Ctx, i)
    (c.ext == "jl" && !c.in_doc) || return nothing
    line = c.lines[i]
    (
        endswith(rstrip(line), "\"\"\"") && strip(line) != "\"\"\"" &&
        isodd(length(collect(eachmatch(r"\"\"\"", line))))
    ) || return nothing
    j = i + 1
    while j <= length(c.lines) && !occursin("\"\"\"", c.lines[j])
        j += 1
    end
    j = min(j, length(c.lines))
    return (out = c.lines[i:j], next = j + 1, toggle = false)
end

# A line that is exactly three quotes opens or closes a Julia docstring.
function docstring_fence(c::Ctx, i)
    (c.ext == "jl" && strip(c.lines[i]) == "\"\"\"") || return nothing
    return (out = [c.lines[i]], next = i + 1, toggle = true)
end

# A one-line Julia docstring that is too long becomes a block docstring.
function one_line_docstring(c::Ctx, i)
    line = c.lines[i]
    (
        c.ext == "jl" && !c.in_doc && startswith(line, "\"") &&
        occursin(r"^\"[^\"]*\"$", line) && len(line) > LIMIT
    ) || return nothing
    inner = chop(line; head = 1, tail = 1)
    return (out = vcat(["\"\"\""], balanced(words(inner), LIMIT), ["\"\"\""]),
        next = i + 1, toggle = false)
end

# The indented lines after index `i` that continue a docstring list item: `(hang, parts,
# next)`, `hang` being the indent of the first one.
function continuation(lines, i)
    cont = Tuple{String,String}[]
    for j in (i+1):length(lines)
        l = lines[j]
        (isblank(l) || occursin(r"^\s*([-*]\s|\d+[.)]\s|```|#|@|\||\")", l)) && break
        m = match(r"^(\s+)(\S.*)$", l)
        m === nothing && break
        push!(cont, (m[1], m[2]))
    end
    hang = isempty(cont) ? "" : first(cont)[1]
    return hang, [p[2] for p in cont], i + 1 + length(cont)
end

isblank(s) = all(java_whitespace, s)

# A too long list item of a Julia docstring (`- text` with its indented continuation
# lines) is re-wrapped under its marker, with a hanging indent.
function docstring_list_item(c::Ctx, i)
    (c.ext == "jl" && c.in_doc) || return nothing
    m = match(r"^(\s*)([-*]\s+|\d+[.)]\s+)(\S.*)$", c.lines[i])
    m === nothing && return nothing
    ind, mark, text = m[1], m[2], m[3]
    hang, more, j = continuation(c.lines, i)
    parts = vcat([text], more)
    long = len(c.lines[i]) > LIMIT || any(p -> len(hang * p) > LIMIT, more)
    if !long
        return (out = c.lines[i:(j-1)], next = j, toggle = false)
    end
    hang = isempty(hang) ? " "^max(len(ind * mark), 4) : hang
    first_part = ind * mark
    width = LIMIT - max(len(first_part), len(hang))
    wrapped = balanced(words(join(parts, " ")), width)
    out = vcat([first_part * wrapped[1]], [hang * w for w in wrapped[2:end]])
    return (out = out, next = j, toggle = false)
end

# A trailing comment that makes a Julia code line too long moves above the line.
function trailing_comment(c::Ctx, i)
    line = c.lines[i]
    (c.ext == "jl" && !c.in_doc && len(line) > LIMIT) || return nothing
    m = match(r"^(\s*)([^#\s][^#]*?)\s+# (\S.*)$", line)
    m === nothing && return nothing
    ind, code, cmt = m[1], m[2], m[3]
    (iseven(count('"', code)) && !occursin(r"^\s*\"", code)) || return nothing
    out = vcat(["$(ind)# $w" for w in balanced(words(cmt), LIMIT - len(ind) - 2)],
        [ind * code])
    return (out = out, next = i + 1, toggle = false)
end

# The consecutive lines from `i` that form one paragraph, and the prefix they share:
# `(prefix, texts)`, or `nothing` when line `i` starts none.
function paragraph_lines(c::Ctx, i)
    line = c.lines[i]
    rx = comment_re(c.ext)
    m = match(rx, line)
    if m !== nothing
        pre = m[1]
        texts = String[]
        for j in i:length(c.lines)
            mj = match(rx, c.lines[j])
            (
                mj !== nothing && mj[1] == pre && !structured(mj[2]) &&
                !banner(c.ext, mj[2])
            ) || break
            push!(texts, mj[2])
        end
        return pre * " ", texts
    elseif c.ext == "jl" && c.in_doc && occursin(r"^\S", line) && !structured(line) &&
           !occursin(r"^[@#!]", line)
        texts = String[]
        for j in i:length(c.lines)
            l = c.lines[j]
            (occursin(r"^\S", l) && !structured(l) && !occursin(r"^[@#!\"]", l)) || break
            push!(texts, l)
        end
        return "", texts
    end
    return nothing
end

# A paragraph with a line over the limit is re-wrapped balanced under its prefix; one that
# fits is kept.
function paragraph(c::Ctx, i)
    found = paragraph_lines(c, i)
    found === nothing && return nothing
    prefix, texts = found
    isempty(texts) && return nothing
    out = if any(t -> len(prefix * t) > LIMIT, texts)
        [prefix * w for w in balanced(words(join(texts, " ")), LIMIT - len(prefix))]
    else
        [prefix * t for t in texts]
    end
    return (out = out, next = i + length(texts), toggle = false)
end

const RULES =
    (raw_string, docstring_fence, one_line_docstring, docstring_list_item, trailing_comment,
        paragraph)

"""
    reflow_lines(lines, ext) -> Vector{String}

The `lines` of a file of type `ext` (`"jl"`, `"ts"`, `"tsx"`, `"mts"`, `"cts"` or
`"scss"`) with the paragraphs that contain a long line re-wrapped.
"""
function reflow_lines(lines::Vector{String}, ext::AbstractString)::Vector{String}
    out = String[]
    i = 1
    in_doc = false
    while i <= length(lines)
        ctx = Ctx(lines, String(ext), in_doc)
        hit = nothing
        for rule in RULES
            hit = rule(ctx, i)
            hit === nothing || break
        end
        if hit === nothing
            push!(out, lines[i])
            i += 1
        else
            append!(out, hit.out)
            hit.toggle && (in_doc = !in_doc)
            i = hit.next
        end
    end
    return out
end

"The file types the engine knows, by language flag."
const EXTENSIONS =
    Dict(:julia => ("jl",), :ts => ("ts", "tsx", "mts", "cts"), :scss => ("scss",))

"""
    reflow_files(apply, language, paths) -> Vector{String}

Re-wraps the files of `language` (`:julia`, `:ts` or `:scss`) under `paths`.
"""
function reflow_files(apply::Bool, language::Symbol, paths)::Vector{String}
    changed = String[]
    for f in unique(reduce(vcat, code_files.(paths); init = String[]))
        ext = lstrip(splitext(f)[2], '.')
        ext in EXTENSIONS[language] || continue
        old = String.(split(slurp8(in_root(f)), '\n'; keepempty = true))
        fresh = reflow_lines(old, ext)
        fresh == old && continue
        apply && spit8(in_root(f), join(fresh, "\n"))
        push!(changed, f)
    end
    return changed
end
