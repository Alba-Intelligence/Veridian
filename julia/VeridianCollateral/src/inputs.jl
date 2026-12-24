# JSON parsers for the inputs of one collateral call under variation margin (specs 32 and 16; the fixtures
# of demo/ and the golden cases). Each parser reads the text of one input and returns the
# package type of terms.jl, pool.jl or excluded.jl. Rules (CLAUDE.md: no silent fallback):
# - a decimal (an amount, a price, a rate, a haircut, a quantity) is a JSON string such as
#   "1000000.00"; a JSON number there is refused, naming the field;
# - a field outside the format is refused;
# - an absent or null optional term is nothing (absent, never zero): collateral_call names it;
# - an absent required field is refused; no parser supplies a default;
# - an InputError names the field by its JSON path, with 0-based list indexes.
# Dates are ISO 8601 strings ("2026-12-15"); form is "cash" or "security".

import JSON

"""
    InputError(field, reason)

An input the JSON parsers refuse. `field` is the JSON path of the offending field, such as
"csa_terms.minimum_transfer_amount" or "eligible_collateral_schedule.lines[5].haircut";
`reason` says why.
"""
struct InputError <: Exception
    field::String
    reason::String
end

Base.showerror(io::IO, e::InputError) = print(io, "InputError: ", e.field, ": ", e.reason)

# The text parsed as JSON. Malformed text is refused, naming the root of the input.
function json_read(text::AbstractString, root::AbstractString)
    try
        return JSON.parse(String(text))
    catch e
        throw(InputError(String(root), "not valid JSON: " * sprint(showerror, e)))
    end
end
json_read(bytes::AbstractVector{UInt8}, root::AbstractString) = json_read(String(copy(bytes)), root)

# A JSON object whose fields are all in `fields`; any other field is refused.
function json_object(value, path::AbstractString, fields)
    value isa AbstractDict || throw(InputError(String(path), "expected a JSON object"))
    for key in keys(value)
        key in fields || throw(InputError("$path.$key", "unknown field"))
    end
    return value
end

# A JSON object whose keys are the data themselves (asset refs, currencies).
function json_map(value, path::AbstractString)
    value isa AbstractDict || throw(InputError(String(path), "expected a JSON object"))
    return value
end

# A required field: absent (or null) is refused.
function json_required(object, key::AbstractString, path::AbstractString)
    value = get(object, key, nothing)
    value === nothing && throw(InputError("$path.$key", "missing required field"))
    return value
end

# The value of a required field, converted; the field path is named on error.
json_field(object, key::AbstractString, path::AbstractString, convert) =
    convert(json_required(object, key, path), "$path.$key")

# The value of an optional field, converted; absent (or null) is nothing.
function json_optional(object, key::AbstractString, path::AbstractString, convert)
    value = get(object, key, nothing)
    value === nothing && return nothing
    return convert(value, "$path.$key")
end

function json_text(value, field::AbstractString)::String
    value isa AbstractString || throw(InputError(String(field), "expected a JSON string"))
    return String(value)
end

function json_decimal(value, field::AbstractString)::Decimal
    if !(value isa AbstractString)
        reason = value isa Number && !(value isa Bool) ?
            "a decimal is a JSON string such as \"1000000.00\", not a JSON number" :
            "expected a decimal as a JSON string"
        throw(InputError(String(field), reason))
    end
    try
        return dec(value)
    catch
        throw(InputError(String(field), "not a decimal: $(repr(value))"))
    end
end

function json_date(value, field::AbstractString)::Date
    s = json_text(value, field)
    try
        return Date(s)
    catch
        throw(InputError(String(field), "not an ISO 8601 date (YYYY-MM-DD): $(repr(s))"))
    end
end

function json_form(value, field::AbstractString)::Symbol
    s = json_text(value, field)
    s in ("cash", "security") ||
        throw(InputError(String(field), "form must be \"cash\" or \"security\", got $(repr(s))"))
    return Symbol(s)
end

function json_list(value, field::AbstractString)::Vector
    value isa AbstractVector || throw(InputError(String(field), "expected a JSON array"))
    return value
end

# A list of texts, each distinct (a duplicate is refused, naming its index).
function json_unique_texts(value, field::AbstractString)::Vector{String}
    out = String[]
    for (i, item) in enumerate(json_list(value, field))
        path = "$field[$(i - 1)]"
        s = json_text(item, path)
        s in out && throw(InputError(path, "duplicate $(repr(s))"))
        push!(out, s)
    end
    return out
end

# A map from a key (asset ref, currency) to a decimal above zero (a price or an FX rate of zero or
# below is refused, naming the key: 32 PricesAndRatesNeverDefaulted).
function json_positive_map(value, path::AbstractString)::Dict{String, Decimal}
    json_map(value, path)
    out = Dict{String, Decimal}()
    for (k, v) in value
        d = json_decimal(v, "$path.$k")
        d > 0 || throw(InputError("$path.$k", "must be above zero, got $(repr(v))"))
        out[String(k)] = d
    end
    return out
end

const CSA_FIELDS = (
    "base_currency", "csa_threshold_counterparty", "csa_threshold_bank", "minimum_transfer_amount",
    "rounding_unit", "independent_amount_counterparty", "independent_amount_bank",
    "csa_collateral_rate", "valuation_calendar", "eligible_collateral_schedule",
)

"""
    parse_csa_terms(json)

The variation margin terms of one agreement version (CsaTerms, spec 32). Every term may
be absent: an absent term is nothing, and collateral_call rejects the collateral call naming it.
"""
function parse_csa_terms(json)::CsaTerms
    root = "csa_terms"
    d = json_object(json_read(json, root), root, CSA_FIELDS)
    return CsaTerms(
        base_currency = json_optional(d, "base_currency", root, json_text),
        csa_threshold_counterparty = json_optional(d, "csa_threshold_counterparty", root, json_decimal),
        csa_threshold_bank = json_optional(d, "csa_threshold_bank", root, json_decimal),
        minimum_transfer_amount = json_optional(d, "minimum_transfer_amount", root, json_decimal),
        rounding_unit = json_optional(d, "rounding_unit", root, json_decimal),
        independent_amount_counterparty = json_optional(d, "independent_amount_counterparty", root, json_decimal),
        independent_amount_bank = json_optional(d, "independent_amount_bank", root, json_decimal),
        csa_collateral_rate = json_optional(d, "csa_collateral_rate", root, json_decimal),
        valuation_calendar = json_optional(d, "valuation_calendar", root, json_text),
        eligible_collateral_schedule = json_optional(d, "eligible_collateral_schedule", root, json_text),
    )
end

const SCHEDULE_FIELDS = ("lines", "fx_haircut", "concentration_limits")
const LINE_FIELDS = (
    "line_ref", "asset_class", "form", "currency", "maturity_from_years", "maturity_to_years",
    "haircut", "concentration_group",
)
const LIMIT_FIELDS = ("concentration_group", "max_share")

function parse_line(value, path::AbstractString)::EligibleCollateralLine
    d = json_object(value, path, LINE_FIELDS)
    return EligibleCollateralLine(
        line_ref = json_field(d, "line_ref", path, json_text),
        asset_class = json_field(d, "asset_class", path, json_text),
        form = json_field(d, "form", path, json_form),
        currency = json_field(d, "currency", path, json_text),
        maturity_from_years = json_optional(d, "maturity_from_years", path, json_decimal),
        maturity_to_years = json_optional(d, "maturity_to_years", path, json_decimal),
        haircut = json_field(d, "haircut", path, json_decimal),
        concentration_group = json_optional(d, "concentration_group", path, json_text),
    )
end

function parse_limit(value, path::AbstractString)::ConcentrationLimit
    d = json_object(value, path, LIMIT_FIELDS)
    return ConcentrationLimit(
        json_field(d, "concentration_group", path, json_text),
        json_field(d, "max_share", path, json_decimal),
    )
end

"""
    parse_schedule(json)

The eligible collateral schedule of one agreement version (EligibleCollateralSchedule,
spec 32). The lines and the concentration limits are required lists (an empty list is
[]); the FX haircut is optional and collateral_call names it when absent.
"""
function parse_schedule(json)::EligibleCollateralSchedule
    root = "eligible_collateral_schedule"
    d = json_object(json_read(json, root), root, SCHEDULE_FIELDS)
    lines = EligibleCollateralLine[
        parse_line(v, "$root.lines[$(i - 1)]")
            for (i, v) in enumerate(json_list(json_required(d, "lines", root), "$root.lines"))
    ]
    limits = ConcentrationLimit[
        parse_limit(v, "$root.concentration_limits[$(i - 1)]")
            for (i, v) in enumerate(json_list(json_required(d, "concentration_limits", root), "$root.concentration_limits"))
    ]
    return EligibleCollateralSchedule(
        lines = lines,
        fx_haircut = json_optional(d, "fx_haircut", root, json_decimal),
        concentration_limits = limits,
    )
end

const INVENTORY_FIELDS = ("holdings",)
const HOLDING_FIELDS = (
    "asset_ref", "description", "asset_class", "form", "currency", "quantity", "maturity_date",
)

function parse_holding(value, path::AbstractString)::CollateralHolding
    d = json_object(value, path, HOLDING_FIELDS)
    return CollateralHolding(
        asset_ref = json_field(d, "asset_ref", path, json_text),
        description = json_field(d, "description", path, json_text),
        asset_class = json_field(d, "asset_class", path, json_text),
        form = json_field(d, "form", path, json_form),
        currency = json_field(d, "currency", path, json_text),
        quantity = json_field(d, "quantity", path, json_decimal),
        maturity_date = json_optional(d, "maturity_date", path, json_date),
    )
end

"""
    parse_inventory(json; name = "collateral_inventory")

One collateral inventory version, held or posted (CollateralInventory, spec 32). Pass
`name = "collateral_inventory_posted"` for the posted inventory, so that the field paths
name the series. An empty holdings list is a real zero. An asset_ref listed twice is refused,
naming the second (never counted twice).
"""
function parse_inventory(json; name::AbstractString = "collateral_inventory")::CollateralInventory
    root = String(name)
    d = json_object(json_read(json, root), root, INVENTORY_FIELDS)
    holdings = CollateralHolding[
        parse_holding(v, "$root.holdings[$(i - 1)]")
            for (i, v) in enumerate(json_list(json_required(d, "holdings", root), "$root.holdings"))
    ]
    seen = Set{String}()
    for (i, h) in enumerate(holdings)
        h.asset_ref in seen &&
            throw(InputError("$root.holdings[$(i - 1)].asset_ref", "duplicate asset_ref $(repr(h.asset_ref))"))
        push!(seen, h.asset_ref)
    end
    return CollateralInventory(holdings = holdings)
end

const PRICES_FIELDS = ("valuation_date", "prices")

"""
    parse_prices(json)

The prices of the securities at one valuation date, per 100 face, keyed by asset_ref:
`(valuation_date, prices)`. A security without an entry is missing_price in collateral_call; a price
of zero or below is refused (InputError naming it).
"""
function parse_prices(json)
    root = "prices"
    d = json_object(json_read(json, root), root, PRICES_FIELDS)
    return (
        valuation_date = json_field(d, "valuation_date", root, json_date),
        prices = json_positive_map(json_required(d, "prices", root), "$root.prices"),
    )
end

const FX_FIELDS = ("valuation_date", "base_currency", "rates")

"""
    parse_fx_rates(json)

The FX rates at one valuation date, units of the base currency per one unit, keyed by
currency: `(valuation_date, base_currency, rates)`. A currency without a rate is
missing_fx_rate in collateral_call; the base currency needs no rate. A rate of zero or below is
refused (InputError naming it).
"""
function parse_fx_rates(json)
    root = "fx_rates"
    d = json_object(json_read(json, root), root, FX_FIELDS)
    return (
        valuation_date = json_field(d, "valuation_date", root, json_date),
        base_currency = json_field(d, "base_currency", root, json_text),
        rates = json_positive_map(json_required(d, "rates", root), "$root.rates"),
    )
end

const MEMBERSHIP_FIELDS = ("trade_ids",)

"""
    parse_membership(json)

The trade ids of one netting set (NettingSetMembership, spec 32). Each id is distinct.
"""
function parse_membership(json)::NettingSetMembership
    root = "netting_set_membership"
    d = json_object(json_read(json, root), root, MEMBERSHIP_FIELDS)
    ids = json_unique_texts(json_required(d, "trade_ids", root), "$root.trade_ids")
    return NettingSetMembership(trade_ids = Set(ids))
end

const TRADES_FIELDS = ("trades",)
const TRADE_FIELDS = ("trade_id", "counterparty_ref", "netting_set_ref")

function parse_trade_reference(value, path::AbstractString)::TradeReferences
    d = json_object(value, path, TRADE_FIELDS)
    return TradeReferences(
        trade_id = json_field(d, "trade_id", path, json_text),
        counterparty_ref = json_field(d, "counterparty_ref", path, json_text),
        netting_set_ref = json_optional(d, "netting_set_ref", path, json_text),
    )
end

"""
    parse_trade_references(json)

The references of each trade (TradeReferences, spec 16), as `{"trades": [...]}`. A trade
with no netting_set_ref is nothing: it is excluded and listed (no_netting_set). Trade ids
are distinct.
"""
function parse_trade_references(json)::Vector{TradeReferences}
    root = "trade_references"
    d = json_object(json_read(json, root), root, TRADES_FIELDS)
    refs = TradeReferences[
        parse_trade_reference(v, "$root.trades[$(i - 1)]")
            for (i, v) in enumerate(json_list(json_required(d, "trades", root), "$root.trades"))
    ]
    seen = Set{String}()
    for (i, r) in enumerate(refs)
        r.trade_id in seen &&
            throw(InputError("$root.trades[$(i - 1)].trade_id", "duplicate trade id $(repr(r.trade_id))"))
        push!(seen, r.trade_id)
    end
    return refs
end

const AGREEMENT_FIELDS = ("agreement_ref", "netting_set_ref", "counterparty_ref", "known_netting_sets")

"""
    parse_agreement(json)

The identities of one collateral agreement (spec 32 CollateralAgreement):
`(agreement_ref, netting_set_ref, counterparty, known_netting_sets)`. The JSON field is
counterparty_ref (spec 32); the key is named counterparty, the keyword of collateral_call.
"""
function parse_agreement(json)
    root = "agreement"
    d = json_object(json_read(json, root), root, AGREEMENT_FIELDS)
    return (
        agreement_ref = json_field(d, "agreement_ref", root, json_text),
        netting_set_ref = json_field(d, "netting_set_ref", root, json_text),
        counterparty = json_field(d, "counterparty_ref", root, json_text),
        known_netting_sets = Set(json_unique_texts(json_required(d, "known_netting_sets", root), "$root.known_netting_sets")),
    )
end
