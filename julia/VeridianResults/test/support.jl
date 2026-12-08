# Shared helpers for the codec tests: the frozen fixtures, a round trip through
# write_result and read_result, and byte-level builders for Arrow files that the
# writer never produces (used to test the reader's refusals).

include("fixture_json.jl")

const FIXTURE_DIR = joinpath(@__DIR__, "..", "..", "VeridianCanonical", "test", "fixtures")

"The fixture document `name` (canonical or content vectors), parsed."
fixture_document(name::AbstractString) = parse_fixture_json(read(joinpath(FIXTURE_DIR, name), String))

"A canonical value from one fixture entry. The same mapping as VeridianCanonical's tests."
function fixture_value(d)
    t = d["t"]
    t == "bool" && return d["v"]::Bool
    t == "int" && return parse(Int64, d["v"])
    t == "string" && return String(d["v"])
    t == "date" && return Date(d["y"], d["m"], d["d"])
    t == "ts" && return Timestamp(parse(Int64, d["v"]))
    t == "money" && return Money(fixture_number(d), d["cur"])
    t == "rate" && return Rate(fixture_number(d))
    t == "df" && return DiscountFactor(fixture_number(d))
    t == "yf" && return YearFraction(parse(BigInt, d["num"]) // parse(BigInt, d["den"]))
    t == "list" && return Any[fixture_value(x) for x in d["v"]]
    if t == "record"
        names = Tuple(Symbol(k) for k in sort(collect(keys(d["v"]))))
        return NamedTuple{names}(Tuple(fixture_value(d["v"][String(k)]) for k in names))
    end
    error("unknown fixture type $t")
end

function fixture_number(d)
    if haskey(d, "f64bits")
        return reinterpret(Float64, parse(UInt64, d["f64bits"][3:end]; base = 16))
    end
    return parse(BigInt, d["num"]) // parse(BigInt, d["den"])
end

"The Arrow file bytes the writer produces for `value`."
function to_bytes(value)
    io = IOBuffer()
    write_result(io, value)
    return take!(io)
end

"The value read back from the writer's bytes."
roundtrip(value) = read_result(to_bytes(value))

"True when two values have the same canonical bytes (the codec's invariant)."
same_canonical(a, b) = canonical_bytes(a) == canonical_bytes(b)

"The exception `f` throws, or `nothing` when it returns."
function refusal(f)
    try
        f()
    catch e
        return e
    end
    return nothing
end

"Writes `columns` as an Arrow file with `metadata` and returns its bytes."
function arrow_bytes(columns; metadata = nothing)
    io = IOBuffer()
    Arrow.write(io, columns; metadata = metadata)
    return take!(io)
end

"Schema metadata the reader accepts, carrying the hash of `value`."
function good_metadata(value)
    return Dict(
        "veridian.layout" => "veridian_arrow_v1",
        "veridian.scheme" => SCHEME,
        "veridian.result_hash" => bytes2hex(result_hash(value)),
    )
end
