# Canonical form, content hash and JSON of the instruments (hand-written; design:
# docs/design/composed-instruments.md, section 4.3 and section 6 point 4; decision D-132).
#
# A canonical value is a tagged record: `variant` names the spec variant in snake case, and every
# field is a kinded value of VeridianCanonical (Money, Rate, Date, String). No Julia type name
# occurs in it, so renaming code does not change a stored hash. The encoding and the hash are
# VeridianCanonical's (`content_hash`, scheme sha256_v1); this file maps fields onto kinds and
# encodes nothing itself. The mapping is written by hand until the spec gives its decimals a kind.

import JSON
import VeridianCanonical as VC

# Spec tags of the enumerations (their Julia names differ, ACT/365F is not a Julia identifier).
const DAY_COUNT_TAG = Dict(ACT_360 => "ACT/360", ACT_365F => "ACT/365F")
const DIRECTION_TAG = Dict(pay_fixed => "pay_fixed", receive_fixed => "receive_fixed")
const SETTLEMENT_TAG = Dict(physical => "physical", cash => "cash")
const CURRENCY_TAG = Dict(EUR => "EUR", USD => "USD", GBP => "GBP")

const DAY_COUNT_FROM_TAG = Dict(v => k for (k, v) in DAY_COUNT_TAG)
const DIRECTION_FROM_TAG = Dict(v => k for (k, v) in DIRECTION_TAG)
const SETTLEMENT_FROM_TAG = Dict(v => k for (k, v) in SETTLEMENT_TAG)
const CURRENCY_FROM_TAG = Dict(v => k for (k, v) in CURRENCY_TAG)

"""
    canonical_value(x)::NamedTuple

The instrument as a canonical tagged record. An OIS swap is `variant = "ois_swap"`, a swaption
`variant = "swaption"` with its underlying swap nested. Money and rates are VeridianCanonical's
`Money` and `Rate` kinds, dates its `Date` kind, enumerations plain strings.
"""
canonical_value(s::OisSwap) = (
    variant = "ois_swap",
    trade_id = s.trade_id,
    effective_date = s.effective_date,
    maturity_date = s.maturity_date,
    direction = DIRECTION_TAG[s.direction],
    payment_calendar = s.payment_calendar,
    fixed = canonical_value(s.fixed),
    floating = canonical_value(s.floating),
)

canonical_value(s::Swaption) = (
    variant = "swaption",
    trade_id = s.trade_id,
    effective_date = s.effective_date,
    maturity_date = s.maturity_date,
    underlying = canonical_value(s.underlying),
    expiry_date = s.expiry_date,
    settlement = SETTLEMENT_TAG[s.settlement],
)

canonical_value(l::FixedLeg) = (
    variant = "fixed_leg",
    notional = canonical_money(l.notional),
    day_count = DAY_COUNT_TAG[l.day_count],
    rate = VC.Rate(l.rate),
)

canonical_value(l::OvernightLeg) = (
    variant = "overnight_leg",
    notional = canonical_money(l.notional),
    day_count = DAY_COUNT_TAG[l.day_count],
    index_name = l.index_name,
    spread = VC.Rate(l.spread),
    fixing_calendar = l.fixing_calendar,
)

canonical_money(m::Money) = VC.Money(m.amount, CURRENCY_TAG[m.currency])

"""
    content_hash(x)::Vector{UInt8}

The 32-byte content hash of the instrument: VeridianCanonical's `content_hash` of
`canonical_value(x)`, scheme `sha256_v1`, domain `veridian/content/sha256_v1`. Raises an
`ArgumentError` when the canonical form would lose digits (see `to_json`): two instruments that
differ below the canonical precision must not hash equal.
"""
function content_hash(x::Instrument)::Vector{UInt8}
    lossless_json(x)
    return VC.content_hash(canonical_value(x))
end

"""
    to_json(x)::String

The canonical tree as JSON: objects with sorted keys, dates as ISO 8601 text, and each Money or
Rate as its exact integer `units` in decimal text. Raises an `ArgumentError` when the text would
not read back as the same instrument (a value with more digits than its canonical kind keeps).
"""
to_json(x::Instrument)::String = lossless_json(x)

# The JSON text of x, checked to read back as x. Shared by to_json and content_hash, so both
# refuse a value that the canonical kinds cannot keep, and none hashes as its neighbour.
function lossless_json(x::Instrument)::String
    text = JSON.json(json_tree(canonical_value(x)))
    from_json(text) == x || throw(
        ArgumentError(
            "instrument $(x.trade_id) cannot be written in canonical form without loss: " *
                "a value has more digits than its canonical kind keeps",
        ),
    )
    return text
end

"""
    from_json(text)::Instrument

The instrument written by `to_json`. Dispatches on the `variant` tag; an unknown tag raises an
`ArgumentError` naming it.
"""
from_json(text::AbstractString)::Instrument = instrument_from_tree(JSON.parse(text))

# JSON writing ---------------------------------------------------------------------

# Keys sorted by name, so the text is the same on every run.
function json_tree(r::NamedTuple)
    names = sort!(collect(keys(r)))
    return NamedTuple{Tuple(names)}(Tuple(json_tree(getfield(r, n)) for n in names))
end
json_tree(x::String) = x
json_tree(x::Date) = string(x)
json_tree(x::VC.Money) = (currency = x.currency, units = string(x.units))
json_tree(x::VC.Rate) = (units = string(x.units),)
json_tree(x) = throw(ArgumentError("no JSON form for $(typeof(x)) in the canonical tree"))

# JSON reading ---------------------------------------------------------------------

function instrument_from_tree(t)
    variant = get(t, "variant", nothing)
    variant == "ois_swap" && return ois_from_tree(t)
    variant == "swaption" && return swaption_from_tree(t)
    throw(ArgumentError("unknown instrument variant tag $(repr(variant))"))
end

function ois_from_tree(t)
    return OisSwap(
        t["trade_id"],
        Date(t["effective_date"]),
        Date(t["maturity_date"]),
        from_tag(DIRECTION_FROM_TAG, t["direction"], "direction"),
        t["payment_calendar"],
        fixed_leg_from_tree(t["fixed"]),
        overnight_leg_from_tree(t["floating"]),
    )
end

function swaption_from_tree(t)
    underlying = instrument_from_tree(t["underlying"])
    underlying isa RatesInstrument || throw(
        ArgumentError("the underlying of a swaption must be a rates instrument, got variant $(repr(get(t["underlying"], "variant", nothing)))"),
    )
    return Swaption(
        t["trade_id"],
        Date(t["effective_date"]),
        Date(t["maturity_date"]),
        underlying,
        Date(t["expiry_date"]),
        from_tag(SETTLEMENT_FROM_TAG, t["settlement"], "settlement"),
    )
end

function fixed_leg_from_tree(t)
    return FixedLeg(
        money_from_tree(t["notional"]),
        from_tag(DAY_COUNT_FROM_TAG, t["day_count"], "day count"),
        decimal_value(t["rate"]["units"], 6),
    )
end

function overnight_leg_from_tree(t)
    return OvernightLeg(
        money_from_tree(t["notional"]),
        from_tag(DAY_COUNT_FROM_TAG, t["day_count"], "day count"),
        t["index_name"],
        decimal_value(t["spread"]["units"], 6),
        t["fixing_calendar"],
    )
end

money_from_tree(t) = Money{Float64}(
    decimal_value(t["units"], 4),
    from_tag(CURRENCY_FROM_TAG, t["currency"], "currency"),
)

from_tag(table::Dict, tag, what::AbstractString) = haskey(table, tag) ? table[tag] :
    throw(ArgumentError("unknown $what tag $(repr(tag))"))

# The Float64 nearest to the decimal `units * 10^-scale`, so a value kept at its canonical
# precision reads back as the same literal (parsing decimal text is correctly rounded).
function decimal_value(units::AbstractString, scale::Int)::Float64
    sign = startswith(units, "-") ? "-" : ""
    digits = lpad(lstrip(units, '-'), scale + 1, '0')
    cut = length(digits) - scale
    return parse(Float64, sign * digits[1:cut] * "." * digits[(cut + 1):end])
end
