# SPDX-License-Identifier: GPL-3.0-or-later

# The one license of the repository (`project_license`) in the files that repeat it.

# An SPDX line that starts a line, in the comment syntax of any file type.
const SPDX_LINE =
    r"(?m)^([ \t]*(?:#|//|;+|<!--)[ \t]*SPDX-License-Identifier:[ \t]*)([^ \t\r\n]+)"

# `text` with the license `id` in the `license` field of each block that `field` matches.
set_field(text, field::Regex, id) =
    replace(text, field => s -> match(field, s)[1] * id)

"""
    with_license(path, text, id, workspaces) -> String

`text` of the file `path` with the license `id` in each SPDX line, in the `license` field
of a `package.json`, and in the entries of `package-lock.json` for our own `workspaces`
(`""` is the root). The licenses of the npm dependencies stay.
"""
function with_license(path, text, id, workspaces)
    name = basename(path)
    if name == "package.json"
        return set_field(text, r"(\"license\"\s*:\s*\")[^\"]*", id)
    elseif name == "package-lock.json"
        return foldl(workspaces; init = text) do done, key
            field = Regex("(\"\\Q$key\\E\": \\{[^{}]*?\"license\": \")[^\"]*")
            set_field(done, field, id)
        end
    end
    occursin("SPDX-License-Identifier", text) || return text
    return set_field(text, SPDX_LINE, id)
end

# Writes (`apply`) or checks the license in `files` (paths relative to the root); true on
# success.
function format_license(apply::Bool, files)
    id = project_license()
    workspaces = [dirname(f) for f in files if basename(f) == "package.json"]
    ok = true
    for f in sort!(collect(files))
        isfile(in_root(f)) || continue
        old = slurp8(in_root(f))
        if basename(f) == "package.json" && !occursin(r"\"license\"\s*:", old)
            println("no license field: ", f)
            ok = false
            continue
        end
        fresh = with_license(f, old, id, workspaces)
        old == fresh && continue
        apply && spit8(in_root(f), fresh)
        println(apply ? "license updated:" : "license differs:", " ", f)
        ok &= apply
    end
    return ok
end
