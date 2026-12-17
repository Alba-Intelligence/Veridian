# The read side. The file is read with convert=false, so Arrow hands over the raw
# vectors (a timestamp keeps its microseconds). Each value is decoded from its raw
# vector by its extension name; an untagged value that is not a string, a
# boolean, an integer or a list is refused, so no struct is ever taken for a
# year fraction or any other kind.

"Reads a result file written by `write_result`. Refuses anything else with an ArgumentError."
function read_result(bytes::AbstractVector{UInt8})
    try
        return decode_file(Vector{UInt8}(bytes))
    catch e
        # Interrupts and out of memory are not a verdict on the file.
        (e isa Union{ArgumentError, InterruptException, OutOfMemoryError}) && rethrow()
        throw(ArgumentError("not a readable result: $(sprint(showerror, e))"))
    end
end

function decode_file(bytes::Vector{UInt8})
    tbl = Arrow.Table(bytes; convert = false)
    check_metadata(Arrow.getmetadata(tbl))
    cols = collect(Arrow.names(tbl))
    isempty(cols) && refuse("the result file has no columns")
    value = if cols == [VALUE_COLUMN]
        column = getproperty(tbl, VALUE_COLUMN)
        length(column) == 1 || refuse("the value layout must hold exactly one row, not $(length(column))")
        decode_at(column, ordinal_to_index(0))
    else
        decode_rows(tbl, cols)
    end
    expected = Arrow.getmetadata(tbl)["veridian.result_hash"]
    bytes2hex(result_hash(value)) == expected || refuse("result hash does not match the decoded value")
    return value
end

function check_metadata(meta)
    meta === nothing && refuse("no veridian.layout in the schema metadata: not a result file")
    get(meta, "veridian.layout", nothing) == LAYOUT ||
        refuse("unknown layout $(get(meta, "veridian.layout", nothing)): expected $LAYOUT")
    get(meta, "veridian.scheme", nothing) == SCHEME ||
        refuse("unknown scheme $(get(meta, "veridian.scheme", nothing)): expected $SCHEME")
    haskey(meta, "veridian.result_hash") || refuse("no veridian.result_hash in the schema metadata")
    return nothing
end

"A list of records: one row per record, one column per field."
function decode_rows(tbl, cols)
    columns = [getproperty(tbl, c) for c in cols]
    n = length(first(columns))
    names = Tuple(cols)
    return Any[NamedTuple{names}(Tuple(decode_at(c, i) for c in columns)) for i in 1:n]
end

"The value at row `i` of a raw Arrow vector."
function decode_at(v, i::Integer)
    if v isa Arrow.DenseUnion
        child = v.data[ordinal_to_index(Int(v.typeIds[i]))]
        return decode_at(child, ordinal_to_index(Int(v.offsets[i])))
    end
    is_null(v, i) && refuse("null inside a result: nulls are refused")
    tag = extension_name(v)
    return tag === nothing ? decode_untagged(v, i) : decode_tagged(tag, v, i)
end

is_null(v::Arrow.NullVector, i) = true
is_null(v, i) = hasfield(typeof(v), :validity) && !getfield(v, :validity)[i]

function extension_name(v)
    meta = Arrow.getmetadata(v)
    meta === nothing && return nothing
    return get(meta, "ARROW:extension:name", nothing)
end

# Untagged values: only the types that need no kind. Union children are declared
# nullable by Arrow even when they hold none, so the element type is taken without
# Missing (the null check has already run on this element).
function decode_untagged(v, i)
    T = Base.nonmissingtype(eltype(v))
    if T === Bool || T === Int64
        return v[i]
    elseif T <: AbstractString
        s = String(v[i])
        isvalid(s) || refuse("string is not valid UTF-8")
        return s
    elseif v isa Arrow.List
        lo, hi = v.offsets[i]
        return Any[decode_at(v.data, k) for k in lo:hi]
    elseif v isa Arrow.Struct
        refuse("untagged struct: no veridian extension name, so it is not a result value")
    end
    return refuse("untagged $T is not a result value")
end

# Tagged values: the extension name decides the kind; the raw type must match it.
function decode_tagged(tag, v, i)
    tag == "veridian.date" && return decode_date(v, i)
    tag == "veridian.timestamp" && return decode_timestamp(v, i)
    tag == "veridian.rate" && return decode_rate(v, i)
    tag == "veridian.money" && return decode_money(v, i)
    tag == "veridian.discount_factor" && return decode_discount(v, i)
    tag == "veridian.year_fraction" && return decode_year_fraction(v, i)
    tag == "veridian.record" && return decode_record(v, i)
    return refuse("unknown extension name $tag")
end

function decode_date(v, i)
    x = v[i]
    x isa Arrow.Date{Arrow.Meta.DateUnit.DAY, Int32} || refuse("veridian.date must be a date32")
    return Date(1970, 1, 1) + Day(Int(x.x))
end

function decode_timestamp(v, i)
    x = v[i]
    x isa Arrow.Timestamp{Arrow.Meta.TimeUnit.MICROSECOND, :UTC} ||
        refuse("veridian.timestamp must be timestamp(microsecond, UTC)")
    return Timestamp(x.x)
end

function is_decimal(x, precision, scale)
    T = typeof(x)
    return T <: Arrow.Decimal && Int(T.parameters[1]) == precision && Int(T.parameters[2]) == scale
end

function decode_rate(v, i)
    x = v[i]
    is_decimal(x, 38, 6) || refuse("veridian.rate must be decimal128(38, 6)")
    return Rate(big(x.value) // big(10)^6)
end

"The fields of a struct vector, by name; refuses any other set of fields."
function struct_fields(v, expected, kind::AbstractString)
    v isa Arrow.Struct || refuse("$kind must be a struct, found $(typeof(v))")
    names = typeof(v).parameters[3]
    names == expected || refuse("$kind has struct fields $names, expected $expected")
    return NamedTuple{names}(v.data)
end

function decode_money(v, i)
    f = struct_fields(v, (:currency, :amount), "veridian.money")
    is_decimal(f.amount[i], 38, 4) || refuse("veridian.money amount must be decimal128(38, 4)")
    return Money(big(f.amount[i].value) // big(10)^4, f.currency[i])
end

function decode_discount(v, i)
    f = struct_fields(v, (:mantissa, :exponent), "veridian.discount_factor")
    m = big(f.mantissa[i])
    e = Int(f.exponent[i])
    check_exponent(e)
    value = e >= 0 ? m * big(10)^e : m // big(10)^(-e)
    d = DiscountFactor(value)
    (d.mantissa, d.exponent) == (m, big(e)) || refuse("veridian.discount_factor is not in canonical form")
    return d
end

function decode_year_fraction(v, i)
    f = struct_fields(v, (:num, :den), "veridian.year_fraction")
    num, den = big(f.num[i]), big(f.den[i])
    den > 0 || refuse("veridian.year_fraction denominator must be positive")
    r = num // den
    (numerator(r) == num && denominator(r) == den) || refuse("veridian.year_fraction is not in lowest terms")
    return YearFraction(r)
end

function decode_record(v, i)
    v isa Arrow.Struct || refuse("veridian.record must be a struct")
    names = typeof(v).parameters[3]
    return NamedTuple{names}(Tuple(decode_at(c, i) for c in v.data))
end
