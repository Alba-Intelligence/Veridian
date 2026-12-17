# Wire types: one Julia type per Arrow layout, each tagged with its extension
# name `veridian.<kind>` (ArrowTypes.arrowname). The reader never converts
# these back (it reads the raw Arrow vectors), so only the write side is here.

"Money: struct{currency utf8, amount decimal128(38,4)}. `units` is amount * 10^4."
struct MoneyWire
    currency::String
    units::Int128
end

"Rate: decimal128(38,6). `units` is value * 10^6."
struct RateWire
    units::Int128
end

"Discount factor: struct{mantissa int32, exponent int32}."
struct DiscountWire
    mantissa::Int32
    exponent::Int32
end

"Year fraction: struct{num int64, den int64}, in lowest terms."
struct YearWire
    num::Int64
    den::Int64
end

"Date: date32, days since 1970-01-01."
struct DateWire
    days::Int32
end

"Timestamp: timestamp(microsecond, UTC)."
struct TimestampWire
    micros::Int64
end

"Record: a struct whose fields are the wire values of the record, in name order."
struct RecordWire{NT <: NamedTuple}
    fields::NT
end

const DECIMAL_38_4 = Arrow.Decimal{38, 4, Int128}
const DECIMAL_38_6 = Arrow.Decimal{38, 6, Int128}
const ARROW_DATE = Arrow.Date{Arrow.Meta.DateUnit.DAY, Int32}
const ARROW_TIMESTAMP = Arrow.Timestamp{Arrow.Meta.TimeUnit.MICROSECOND, :UTC}
const MONEY_STRUCT = NamedTuple{(:currency, :amount), Tuple{String, DECIMAL_38_4}}
const DISCOUNT_STRUCT = NamedTuple{(:mantissa, :exponent), Tuple{Int32, Int32}}
const YEAR_STRUCT = NamedTuple{(:num, :den), Tuple{Int64, Int64}}

ArrowTypes.arrowname(::Type{MoneyWire}) = Symbol("veridian.money")
ArrowTypes.ArrowType(::Type{MoneyWire}) = MONEY_STRUCT
ArrowTypes.toarrow(m::MoneyWire) = (currency = m.currency, amount = DECIMAL_38_4(m.units))

ArrowTypes.arrowname(::Type{RateWire}) = Symbol("veridian.rate")
ArrowTypes.ArrowType(::Type{RateWire}) = DECIMAL_38_6
ArrowTypes.toarrow(r::RateWire) = DECIMAL_38_6(r.units)

ArrowTypes.arrowname(::Type{DiscountWire}) = Symbol("veridian.discount_factor")
ArrowTypes.ArrowType(::Type{DiscountWire}) = DISCOUNT_STRUCT
ArrowTypes.toarrow(d::DiscountWire) = (mantissa = d.mantissa, exponent = d.exponent)

ArrowTypes.arrowname(::Type{YearWire}) = Symbol("veridian.year_fraction")
ArrowTypes.ArrowType(::Type{YearWire}) = YEAR_STRUCT
ArrowTypes.toarrow(y::YearWire) = (num = y.num, den = y.den)

ArrowTypes.arrowname(::Type{DateWire}) = Symbol("veridian.date")
ArrowTypes.ArrowType(::Type{DateWire}) = ARROW_DATE
ArrowTypes.toarrow(d::DateWire) = ARROW_DATE(d.days)

ArrowTypes.arrowname(::Type{TimestampWire}) = Symbol("veridian.timestamp")
ArrowTypes.ArrowType(::Type{TimestampWire}) = ARROW_TIMESTAMP
ArrowTypes.toarrow(t::TimestampWire) = ARROW_TIMESTAMP(t.micros)

# The record's Arrow type is its own field type: the fields are wire types, and
# Arrow applies their ArrowTypes conversions to each child column (so each child
# keeps its veridian.* extension name).
ArrowTypes.arrowname(::Type{<:RecordWire}) = Symbol("veridian.record")
ArrowTypes.ArrowType(::Type{RecordWire{NT}}) where {NT <: NamedTuple} = NT
ArrowTypes.toarrow(r::RecordWire) = r.fields

# With JSON loaded, JSON's ArrowTypes extension rebuilds each record element
# by converting every field's Arrow form back to the field's type, with
# `convert(FieldType, arrow_form)`. These methods are that inverse, one per wire
# type: they convert the Arrow form of a wire value back to the wire value. They
# are used only by that conversion, and change no bytes.
Base.convert(::Type{MoneyWire}, x::NamedTuple{(:currency, :amount)}) = MoneyWire(x.currency, x.amount.value)
Base.convert(::Type{RateWire}, x::Arrow.Decimal{38, 6, Int128}) = RateWire(x.value)
Base.convert(::Type{DiscountWire}, x::NamedTuple{(:mantissa, :exponent)}) = DiscountWire(x.mantissa, x.exponent)
Base.convert(::Type{YearWire}, x::NamedTuple{(:num, :den)}) = YearWire(x.num, x.den)
Base.convert(::Type{DateWire}, x::ARROW_DATE) = DateWire(x.x)
Base.convert(::Type{TimestampWire}, x::ARROW_TIMESTAMP) = TimestampWire(x.x)
Base.convert(::Type{RecordWire{NT}}, x::NamedTuple) where {NT <: NamedTuple} = RecordWire{NT}(convert(NT, x))
