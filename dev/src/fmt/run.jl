# SPDX-License-Identifier: GPL-3.0-or-later

# The main program: the options, the language flags, the paths, run.

# --- the main program

const LANGUAGE_FLAGS =
    Dict("--julia" => :julia, "--ts" => :ts, "--scss" => :scss)

"""
    run(argv) -> Int

The tool's main program: the options and the paths.
"""
function run(argv::Vector{String})::Int
    if any(a -> a in ("--help", "-h"), argv)
        usage(USAGE)
        return 0
    end
    check = "--check" in argv
    lines = "--lines" in argv
    check && lines && fail(WHO, "give --check or --lines, not both")
    rest_args = filter(a -> a != "--check" && a != "--lines", argv)
    # a typo must not reach the formatters as a path
    bad = findfirst(a -> startswith(a, "--") && !haskey(LANGUAGE_FLAGS, a), rest_args)
    bad === nothing || fail(
        WHO,
        "unknown option $(rest_args[bad]) (options: --check, --lines, " *
        "--julia, --ts, --scss)",
    )
    if lines
        any(haskey(LANGUAGE_FLAGS, a) for a in rest_args) &&
            fail(WHO, "--lines checks every code file; no language option")
        paths = rest_args
        return check_lines(isempty(paths) ? [root()] : paths) ? 0 : 1
    end
    apply = !check
    languages = Set(LANGUAGE_FLAGS[a] for a in rest_args if haskey(LANGUAGE_FLAGS, a))
    every = isempty(languages)  # no language flag: all
    wanted(l) = every || l in languages
    paths = filter(a -> !haskey(LANGUAGE_FLAGS, a), rest_args)
    isempty(paths) && (paths = [root()])
    # the formatter first, then the prose; both run even if one fails
    both_ok(language, format_fn) = (formatted = format_fn(apply, paths);
        prose = reflow_prose(apply, language, paths); formatted && prose)
    header_ok = format_headers(apply, every ? LANGUAGES : filter(wanted, LANGUAGES), paths)
    # the whole repository, whatever the paths; only a git checkout can list its files
    tracked = Common.git_files()
    license_ok = tracked === nothing || format_license(apply, tracked)
    julia_ok = !wanted(:julia) || both_ok(:julia, format_julia)
    ts_ok = !wanted(:ts) || both_ok(:ts, format_ts)
    scss_ok = !wanted(:scss) || both_ok(:scss, format_scss)
    # whatever the mode and the language: the release name and the names of the settings
    # stay within their length caps
    version_ok = check_version_name()
    names_ok = check_parameter_names() & check_path_names()
    ok = all((header_ok, license_ok, julia_ok, ts_ok, scss_ok, version_ok, names_ok))
    # how many files of each wanted language were looked at (the formatters count none)
    files = unique(reduce(vcat, code_files.(paths); init = String[]))
    per = [
        string(
            count(f -> splitext(f)[2] in LANGUAGE_EXTENSIONS[l], files),
            " ",
            LANGUAGE_LABELS[l],
        )
        for l in LANGUAGES if wanted(l)
    ]
    println(length(files), " files ", apply ? "formatted" : "checked", " (",
        join(per, ", "), ")",
        ok ? "" : ", problems found")
    return ok ? 0 : 1
end
