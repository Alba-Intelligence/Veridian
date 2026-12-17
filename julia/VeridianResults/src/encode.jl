# The write side: a canonical value becomes a tree of wire values, then an Arrow
# file. A value with no exact layout is refused, never rounded or widened.

const LAYOUT = "veridian_arrow_v1"
const VALUE_COLUMN = :value
const DECIMAL_LIMIT = big(10)^38  # decimal128(38, s) holds |units| < 10^38
const EPOCH_DAY = Dates.value(Date(1970, 1, 1))

# Reading a discount factor computes 10^|exponent|: bounded, so that a corrupt file
# is refused at once. Writer and reader share the bound.
const DISCOUNT_EXPONENT_LIMIT = 10_000

check_exponent(e::Integer) = abs(big(e)) <= DISCOUNT_EXPONENT_LIMIT ||
    refuse("veridian.discount_factor exponent is out of range: $e")

"Checks that `x` fits the integer type `T`, and returns it as `T`."
function fit(::Type{T}, x::Integer, what::AbstractString) where {T <: Integer}
    typemin(T) <= x <= typemax(T) || refuse("$what does not fit $(T): $x")
    return T(x)
end

"The `Int128` units of a decimal128(38, s) value, refusing |units| >= 10^38."
function decimal_units(units::BigInt, what::AbstractString)
    abs(units) < DECIMAL_LIMIT || refuse("$what does not fit decimal128(38, s): $units units")
    return Int128(units)
end

# Scalars ----------------------------------------------------------------------

to_wire(x::Bool) = x
to_wire(x::Int64) = x

function to_wire(x::String)
    isvalid(x) || refuse("string is not valid UTF-8")
    return x
end

to_wire(x::Date) = DateWire(fit(Int32, Dates.value(x) - EPOCH_DAY, "Date $x (days since 1970-01-01)"))
to_wire(x::Timestamp) = TimestampWire(x.micros)
to_wire(x::Money) = MoneyWire(x.currency, decimal_units(x.units, "Money"))
to_wire(x::Rate) = RateWire(decimal_units(x.units, "Rate"))
function to_wire(x::DiscountFactor)
    check_exponent(x.exponent)
    return DiscountWire(fit(Int32, x.mantissa, "DiscountFactor mantissa"), Int32(x.exponent))
end

function to_wire(x::YearFraction)
    return YearWire(
        fit(Int64, numerator(x.value), "YearFraction numerator"),
        fit(Int64, denominator(x.value), "YearFraction denominator"),
    )
end

# Lists: homogeneous -> list<T>; heterogeneous -> list<dense union>; empty -> list<null>.
function to_wire(xs::AbstractVector)
    isempty(xs) && return Missing[]
    wires = [to_wire(x) for x in xs]
    types = unique(map(typeof, wires))
    T = length(types) == 1 ? only(types) : Core.apply_type(Union, types...)
    return convert(Vector{T}, wires)
end

# Records: a struct whose fields are sorted by name bytes.
function to_wire(r::NamedTuple)
    names = sort(collect(keys(r)); by = String)
    values = Tuple(to_wire(getfield(r, n)) for n in names)
    return RecordWire(NamedTuple{Tuple(names)}(values))
end

to_wire(x) = refuse(
    "cannot write $(typeof(x)): a result holds Bool, Int64, String, Date, Timestamp, " *
        "Money, Rate, DiscountFactor, YearFraction, vectors and named tuples of these " *
        "(a bare number has no rounding rule)",
)

# File shape --------------------------------------------------------------------

"Columns when `wire` is a non-empty list of records sharing one schema, else `nothing`."
function table_columns(wire)
    (wire isa AbstractVector && !isempty(wire)) || return nothing
    all(w -> w isa RecordWire, wire) || return nothing
    T = typeof(first(wire))
    all(w -> typeof(w) === T, wire) || return nothing
    names = keys(first(wire).fields)
    (isempty(names) || VALUE_COLUMN in names) && return nothing
    return NamedTuple{names}(Tuple([getfield(w.fields, n) for w in wire] for n in names))
end

"Writes the Arrow file for `value` to `io`. The schema metadata carries the layout, scheme and hash."
function write_result(io::IO, value)
    wire = to_wire(value)
    meta = Dict(
        "veridian.layout" => LAYOUT,
        "veridian.scheme" => SCHEME,
        "veridian.result_hash" => bytes2hex(result_hash(value)),
    )
    columns = table_columns(wire)
    if columns === nothing
        columns = NamedTuple{(VALUE_COLUMN,)}(([wire],))
    end
    Arrow.write(io, columns; metadata = meta)
    return nothing
end
