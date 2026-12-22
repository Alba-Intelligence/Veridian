# Money and rates: exact rationals, never Float64.
#
# Representation: a Decimal is a Rational{BigInt}. VeridianCanonical's Money holds
# integer units at 10^4 and rounds on construction, so an intermediate with more
# than four places (for example 0.92 x 1.0850 x 2,000,000) would be cut; a rational
# is exact at every step, and the only rounding is the one the rule names.

const Decimal = Rational{BigInt}

"""
    dec(x)

An exact Decimal from an integer, a rational, or decimal text such as "-750000.00".
A Float64 is refused: money and rates are never floating point.
"""
dec(x::Integer)::Decimal = big(x) // 1
dec(x::Rational)::Decimal = big(numerator(x)) // big(denominator(x))

function dec(s::AbstractString)::Decimal
    m = match(r"^(-?)(\d+)(?:\.(\d+))?$", s)
    m === nothing && throw(ArgumentError("not a decimal: $(repr(s))"))
    frac = m.captures[3] === nothing ? "" : m.captures[3]
    value = parse(BigInt, m.captures[2] * frac) // big(10)^length(frac)
    return m.captures[1] == "-" ? -value : value
end

dec(x::AbstractFloat) = throw(ArgumentError("money and rates are exact decimals, a Float64 is refused: $x"))

# Places after the decimal point of the minor unit of each currency the package
# knows (A-23). A currency not in this table is a named rejection in collateral_call
# (invalid_term), never a guess. The table is short by design: extend it with the
# ISO 4217 entry, not with a default.
const MINOR_UNIT_DIGITS = Dict(
    "USD" => 2, "EUR" => 2, "GBP" => 2, "CHF" => 2, "AUD" => 2, "CAD" => 2,
    "SEK" => 2, "NOK" => 2, "DKK" => 2, "SGD" => 2, "HKD" => 2, "NZD" => 2,
    "CNY" => 2, "JPY" => 0, "KRW" => 0,
)

has_minor_unit(currency::AbstractString)::Bool = haskey(MINOR_UNIT_DIGITS, currency)

"Places after the decimal point of the minor unit of `currency`; throws when unknown."
function minor_unit_digits(currency::AbstractString)::Int
    has_minor_unit(currency) || throw(ArgumentError("no minor unit known for currency $(repr(currency))"))
    return MINOR_UNIT_DIGITS[currency]
end

function check_unit(unit::Rational)
    unit > 0 || throw(ArgumentError("rounding unit must be above zero, got $unit"))
    return unit
end

"The smallest multiple of `unit` at or above `x` (delivery, 32b DeliveryRoundsUp)."
function round_up_to_multiple(x::Rational, unit::Rational)::Decimal
    check_unit(unit)
    return ceil(BigInt, x / unit) * unit
end

"The largest multiple of `unit` at or below `x` (return, 32b ReturnRoundsDown)."
function round_down_to_multiple(x::Rational, unit::Rational)::Decimal
    check_unit(unit)
    return floor(BigInt, x / unit) * unit
end

"Whether `x` is an exact multiple of `unit` (32b AmountIsMultipleOfRoundingUnit)."
function is_multiple_of(x::Rational, unit::Rational)::Bool
    check_unit(unit)
    return denominator(x / unit) == 1
end

"""
    round_half_even_to_minor_unit(x, currency)

`x` rounded once to the minor unit of `currency`, ties to the even digit (A-23,
PoolValueRoundedOnce). Exact: no floating point.
"""
function round_half_even_to_minor_unit(x::Rational, currency::AbstractString)::Decimal
    scale = big(10)^minor_unit_digits(currency)
    y = x * scale
    f = floor(BigInt, y)
    frac = y - f
    n = if frac > 1 // 2
        f + 1
    elseif frac < 1 // 2
        f
    else
        iseven(f) ? f : f + 1
    end
    return n // scale
end

"An amount as text with two decimals, rounded half-even to the cent (for messages)."
function format_amount(x::Rational)::String
    cents = numerator(round_half_even_to_minor_unit(x, "USD") * 100)
    sign = cents < 0 ? "-" : ""
    a = abs(cents)
    return string(sign, a ÷ 100, ".", lpad(a % 100, 2, '0'))
end
