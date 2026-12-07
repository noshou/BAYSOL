# SPDX-License-Identifier: LGPL-3.0-or-later

# text helpers shared by every part: number formatting, JSON dumps and loads (Layout)

# --- text helpers shared by every part

module Layout

using Printf: Printf

export ff, ffs, pyfloat, dumps, loads

using OrderedCollections: OrderedDict

# `x` with `digits` decimals as Python's
# `f"{x:.{digits}f}"` prints it (nan, inf lower case).
function ff(digits::Integer, x::Real)::String
    s = Printf.format(Printf.Format("%.$(digits)f"), Float64(x))
    return replace(s, "NaN" => "nan", "Inf" => "inf")
end

# The same with a sign (`f"{x:+.{digits}f}"`).
function ffs(digits::Integer, x::Real)::String
    s = Printf.format(Printf.Format("%+.$(digits)f"), Float64(x))
    return replace(s, "NaN" => "nan", "Inf" => "inf")
end

"""
    pyfloat(x) -> String

The shortest round-trip text of `x` laid out as Python's `repr(float)` does (`1e-06`,
`1e+16`, `2.0`): the files the tools write keep the layout the Python tools gave them.
"""
function pyfloat(x::Real)::String
    v = Float64(x)
    isnan(v) && return "NaN"
    isinf(v) && return v > 0 ? "Infinity" : "-Infinity"
    v == 0 && return signbit(v) ? "-0.0" : "0.0"
    sign = v < 0 ? "-" : ""
    mant, ex =
        occursin('e', string(abs(v))) ? split(string(abs(v)), 'e') :
        (string(abs(v)), "0")
    ip, fp = occursin('.', mant) ? split(mant, '.') : (mant, "")
    digits = ip * fp
    decpt = length(ip) + parse(Int, ex)
    lead = length(digits) - length(lstrip(==('0'), digits))
    digits = digits[(lead+1):end]
    decpt -= lead
    digits = rstrip(==('0'), digits)
    isempty(digits) && (digits = "0")
    if -4 <= decpt - 1 < 16
        if decpt <= 0
            body = "0." * "0"^(-decpt) * digits
        elseif decpt >= length(digits)
            body = digits * "0"^(decpt - length(digits)) * ".0"
        else
            body = digits[1:decpt] * "." * digits[(decpt+1):end]
        end
        return sign * body
    end
    rest = digits[2:end]
    head = isempty(rest) ? digits[1:1] : digits[1:1] * "." * rest
    return sign * head * Printf.format(Printf.Format("e%+03d"), decpt - 1)
end

# A JSON string as Python's `json.dumps(..., ensure_ascii=False)` writes it.
function _jstring(s::AbstractString)::String
    io = IOBuffer()
    print(io, '"')
    for c in s
        if c == '"'
            print(io, "\\\"")
        elseif c == '\\'
            print(io, "\\\\")
        elseif c == '\n'
            print(io, "\\n")
        elseif c == '\r'
            print(io, "\\r")
        elseif c == '\t'
            print(io, "\\t")
        elseif c == '\b'
            print(io, "\\b")
        elseif c == '\f'
            print(io, "\\f")
        elseif c < ' '
            print(io, Printf.format(Printf.Format("\\u%04x"), Int(c)))
        else
            print(io, c)
        end
    end
    print(io, '"')
    return String(take!(io))
end

"""
    dumps(x; indent) -> String

`x` (dictionaries with string keys, vectors, strings, numbers, booleans, `nothing`) as
JSON text laid out as Python's `json.dumps(x, indent=indent, ensure_ascii=False)`.
"""
function dumps(x; indent::Int = 1, level::Int = 0)::String
    pad = " "^(indent * (level + 1))
    close = " "^(indent * level)
    if x isa AbstractDict
        isempty(x) && return "{}"
        items = [
            pad * _jstring(string(k)) * ": " * dumps(v; indent, level = level + 1)
            for (k, v) in x
        ]
        return "{\n" * join(items, ",\n") * "\n" * close * "}"
    elseif x isa AbstractVector || x isa Tuple
        isempty(x) && return "[]"
        items = [pad * dumps(v; indent, level = level + 1) for v in x]
        return "[\n" * join(items, ",\n") * "\n" * close * "]"
    elseif x isa AbstractString
        return _jstring(x)
    elseif x isa Bool
        return x ? "true" : "false"
    elseif x === nothing
        return "null"
    elseif x isa Integer
        return string(x)
    else
        return pyfloat(x)
    end
end

"""
    loads(text) -> Any

Parses JSON text into `OrderedDict{String,Any}` objects (file order), `Vector{Any}` arrays,
strings, `Int` (no fraction or exponent) or `Float64` numbers, booleans and `nothing`, so
that writing the value back with [`dumps`](@ref) reproduces a file `dumps` wrote. (JSON3
into a dictionary type loses both the key order and the `.0` of a whole float.)
"""
function loads(text::AbstractString)
    s = String(text)
    i = Ref(firstindex(s))
    ws() =
        while i[] <= lastindex(s) && s[i[]] in " \t\r\n"
            i[] = nextind(s, i[])
        end
    function str()
        i[] = nextind(s, i[])   # the opening quote
        io = IOBuffer()
        while s[i[]] != '"'
            c = s[i[]]
            if c == '\\'
                i[] = nextind(s, i[])
                e = s[i[]]
                if e == 'u'
                    cp = parse(UInt32, s[(i[]+1):(i[]+4)]; base = 16)
                    i[] += 4
                    if 0xd800 <= cp < 0xdc00 && s[(i[]+1):(i[]+2)] == "\\u"
                        lo = parse(UInt32, s[(i[]+3):(i[]+6)]; base = 16)
                        i[] += 6
                        cp = 0x10000 + ((cp - 0xd800) << 10) + (lo - 0xdc00)
                    end
                    print(io, Char(cp))
                else
                    print(
                        io,
                        get(
                            Dict('n' => '\n', 'r' => '\r', 't' => '\t', 'b' => '\b',
                                'f' => '\f'), e, e),
                    )
                end
            else
                print(io, c)
            end
            i[] = nextind(s, i[])
        end
        i[] = nextind(s, i[])
        return String(take!(io))
    end
    function value()
        ws()
        c = s[i[]]
        if c == '{'
            d = OrderedDict{String,Any}()
            i[] = nextind(s, i[])
            ws()
            s[i[]] == '}' && (i[] = nextind(s, i[]); return d)
            while true
                ws()
                k = str()
                ws()
                i[] = nextind(s, i[])   # the colon
                d[k] = value()
                ws()
                c = s[i[]]
                i[] = nextind(s, i[])
                c == '}' && return d
            end
        elseif c == '['
            v = Any[]
            i[] = nextind(s, i[])
            ws()
            s[i[]] == ']' && (i[] = nextind(s, i[]); return v)
            while true
                push!(v, value())
                ws()
                c = s[i[]]
                i[] = nextind(s, i[])
                c == ']' && return v
            end
        elseif c == '"'
            return str()
        end
        for (word, val) in ("true" => true, "false" => false, "null" => nothing,
            "NaN" => NaN, "Infinity" => Inf, "-Infinity" => -Inf)
            if startswith(SubString(s, i[]), word)
                i[] += ncodeunits(word)
                return val
            end
        end
        m = match(r"-?\d+(\.\d+)?([eE][-+]?\d+)?", s, i[])
        i[] += ncodeunits(m.match)
        return m[1] === nothing && m[2] === nothing ? parse(Int, m.match) :
               parse(Float64, m.match)
    end
    return value()
end

end

using .Layout
