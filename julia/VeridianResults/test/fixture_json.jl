# A minimal JSON reader for the frozen fixtures in VeridianCanonical. JSON.jl is
# in VeridianCanonical's test environment only; this environment is not changed
# to add it (that would change the manifest). Objects become Dict{String,Any},
# arrays Vector{Any}, integers Int, and the rest Bool or String.

const JSON_ESCAPES = Dict(
    '"' => '"',
    '\\' => '\\',
    '/' => '/',
    'b' => '\b',
    'f' => '\f',
    'n' => '\n',
    'r' => '\r',
    't' => '\t',
)

"Parses one JSON document held in `text`."
function parse_fixture_json(text::AbstractString)
    chars = collect(text)
    value, pos = read_value(chars, 1)
    pos = skip_space(chars, pos)
    pos > length(chars) || error("trailing text after the fixture document at $pos")
    return value
end

function skip_space(c, pos)
    while pos <= length(c) && c[pos] in (' ', '\t', '\n', '\r')
        pos += 1
    end
    return pos
end

function read_value(c, pos)
    pos = skip_space(c, pos)
    pos <= length(c) || error("unexpected end of fixture JSON")
    ch = c[pos]
    ch == '{' && return read_object(c, pos + 1)
    ch == '[' && return read_array(c, pos + 1)
    ch == '"' && return read_string(c, pos + 1)
    ch == 't' && return read_literal(c, pos, "true", true)
    ch == 'f' && return read_literal(c, pos, "false", false)
    return read_number(c, pos)
end

function read_literal(c, pos, word, value)
    stop = pos + length(word) - 1
    join(c[pos:stop]) == word || error("bad literal at $pos")
    return value, stop + 1
end

function read_number(c, pos)
    stop = pos
    while stop <= length(c) && c[stop] in "+-.0123456789eE"
        stop += 1
    end
    text = join(c[pos:(stop - 1)])
    value = tryparse(Int, text)
    value === nothing && (value = parse(Float64, text))
    return value, stop
end

# `pos` is the first character after the opening quote.
function read_string(c, pos)
    out = IOBuffer()
    while true
        pos <= length(c) || error("unterminated string in fixture JSON")
        ch = c[pos]
        if ch == '"'
            return String(take!(out)), pos + 1
        elseif ch == '\\'
            esc = c[pos + 1]
            if esc == 'u'
                print(out, Char(parse(UInt32, join(c[(pos + 2):(pos + 5)]); base = 16)))
                pos += 6
            else
                print(out, JSON_ESCAPES[esc])
                pos += 2
            end
        else
            print(out, ch)
            pos += 1
        end
    end
    return
end

function read_array(c, pos)
    out = Any[]
    pos = skip_space(c, pos)
    c[pos] == ']' && return out, pos + 1
    while true
        value, pos = read_value(c, pos)
        push!(out, value)
        pos = skip_space(c, pos)
        c[pos] == ',' && (pos += 1; continue)
        c[pos] == ']' && return out, pos + 1
        error("expected ',' or ']' at $pos in fixture JSON")
    end
    return
end

function read_object(c, pos)
    out = Dict{String, Any}()
    pos = skip_space(c, pos)
    c[pos] == '}' && return out, pos + 1
    while true
        pos = skip_space(c, pos)
        c[pos] == '"' || error("expected a key at $pos in fixture JSON")
        key, pos = read_string(c, pos + 1)
        pos = skip_space(c, pos)
        c[pos] == ':' || error("expected ':' at $pos in fixture JSON")
        value, pos = read_value(c, pos + 1)
        out[key] = value
        pos = skip_space(c, pos)
        c[pos] == ',' && (pos += 1; continue)
        c[pos] == '}' && return out, pos + 1
        error("expected ',' or '}' at $pos in fixture JSON")
    end
    return
end
