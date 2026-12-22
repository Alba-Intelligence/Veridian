# The stored record of one variation margin result (TASK J5): the exact VariationMarginResult
# as a canonical record that VeridianResults writes and reads back. Rules (owner decisions,
# written down in the code, never rounded silently):
# - an amount (Money) is stored in the agreement base currency only when it is exact at
#   4 decimals (VeridianCanonical's Money unit); otherwise StorageBoundaryError names the field;
# - a rate (Rate) is stored only when exact at 6 decimals; otherwise StorageBoundaryError;
# - the value after haircut of a line is a display figure: it is rounded half-even to the minor
#   unit of the base currency under value_after_haircut_rounded. The pool total is computed
#   exactly from the unrounded lines and rounded once (pool_valuation), so the rounded figure
#   never feeds a total;
# - known_at and recorded_at are not stored (the record is a pure function of the inputs);
# - an absent value is a missing field, never 0 (a record key is present only when the value is);
# - a rejected result holds no amounts and no pools (no exposure, no pool valuation, no payer,
#   no excluded trades: the arithmetic of 32b did not run); its rejections are always listed.

import VeridianCanonical as VC

"""
    StorageBoundaryError(field, value)

A value that is not exact at the storage boundary of VeridianCanonical (4 decimals for a
Money, 6 for a Rate). `field` names the field of the record; the value is never rounded.
"""
struct StorageBoundaryError <: Exception
    field::String
    value::Any
end

function Base.showerror(io::IO, e::StorageBoundaryError)
    return print(io, "StorageBoundaryError: $(e.field) is not exact at the storage boundary: $(e.value)")
end

const STORED_MONEY_DIGITS = 4  # VeridianCanonical Money: units of 10^-4
const STORED_RATE_DIGITS = 6   # VeridianCanonical Rate: units of 10^-6

exact_at(x::Rational, digits::Int)::Bool = denominator(x * big(10)^digits) == 1

"A Money in `currency`, when `x` is exact at 4 decimals; StorageBoundaryError(field, x) otherwise."
function stored_money(field::AbstractString, x::Rational, currency::AbstractString)::VC.Money
    exact_at(x, STORED_MONEY_DIGITS) || throw(StorageBoundaryError(String(field), x))
    return VC.Money(x, currency)
end

"A Rate, when `x` is exact at 6 decimals; StorageBoundaryError(field, x) otherwise."
function stored_rate(field::AbstractString, x::Rational)::VC.Rate
    exact_at(x, STORED_RATE_DIGITS) || throw(StorageBoundaryError(String(field), x))
    return VC.Rate(x)
end

# A NamedTuple of the pairs whose value is present (a nothing value is a missing field).
function record_of(pairs::Pair...)::NamedTuple
    present = [p for p in pairs if p.second !== nothing]
    names = Tuple(first(p) for p in present)
    return NamedTuple{names}(Tuple(last(p) for p in present))
end

# Pool lines and concentration checks ------------------------------------------------------

# The cap is a derived figure (max_share x the value before the limit), not an input. The exact
# cap is used in the pool arithmetic; the stored cap_rounded is a display figure, rounded
# half-even to the minor unit of the base currency (the same rule as value_after_haircut_rounded)
# and never feeds a total. The group value and the excess are stored exactly (StorageBoundaryError).
function check_record(c::ConcentrationCheck, base::AbstractString, prefix::String)::NamedTuple
    money(name, x) = stored_money("$prefix.$name", x, base)
    return (
        concentration_group = c.concentration_group,
        max_share = stored_rate("$prefix.max_share", c.max_share),
        group_value = money("group_value", c.group_value),
        cap_rounded = stored_money(
            "$prefix.cap_rounded", round_half_even_to_minor_unit(c.cap, base), base,
        ),
        excess = money("excess", c.excess),
    )
end

function line_record(l::PoolLine, base::AbstractString, prefix::String)::NamedTuple
    field(name) = "$prefix.lines[$(l.asset_ref)].$name"
    value = value_after_haircut(l)
    rounded = value === nothing ? nothing :
        stored_money(field("value_after_haircut_rounded"), round_half_even_to_minor_unit(value, base), base)
    el = l.eligible_line
    return record_of(
        :asset_ref => l.asset_ref,
        :description => l.description,
        :form => String(l.holding_form),
        :currency => l.currency,
        :quantity => stored_money(field("quantity"), l.quantity, l.currency),
        :maturity_date => l.maturity_date,
        :eligible_line => el === nothing ? nothing : el.line_ref,
        :price => l.price === nothing ? nothing : stored_rate(field("price"), l.price),
        :haircut => el === nothing ? nothing : stored_rate(field("haircut"), el.haircut),
        :fx_haircut => l.fx_haircut === nothing ? nothing : stored_rate(field("fx_haircut"), l.fx_haircut),
        :fx_rate => l.fx_rate === nothing ? nothing : stored_rate(field("fx_rate"), l.fx_rate),
        :value_after_haircut_rounded => rounded,
    )
end

function pool_record(p::PoolValuation, base::AbstractString, prefix::String)::NamedTuple
    money(name, x) = x === nothing ? nothing : stored_money("$prefix.$name", x, base)
    return record_of(
        :lines => [line_record(l, base, prefix) for l in p.lines],
        :concentration_checks => [check_record(c, base, "$prefix.concentration[$(c.concentration_group)]") for c in p.concentration_checks],
        :value_before_limit => money("value_before_limit", p.value_before_limit),
        :concentration_excess => money("concentration_excess", p.concentration_excess),
        :pool_value => money("pool_value", p.pool_value),
    )
end

# Excluded trades and rejections -----------------------------------------------------------

excluded_record(e::ExcludedTrade)::NamedTuple = (
    trade_id = e.trade_id,
    reasons = sort!(String.(collect(e.reasons))),
)

rejection_record(i::RejectionItem)::NamedTuple = record_of(
    :reason => String(i.reason),
    :item => i.item,
    :asset_ref => i.asset_ref,
    :sub_reason => i.sub_reason === nothing ? nothing : String(i.sub_reason),
)

# The results -------------------------------------------------------------------------------

"""
    result_record(result::VariationMarginResult)::NamedTuple

The stored record of one check (see the rules at the top of records.jl). Keys:
- always: `outcome` (String), `rejections` (list, sorted as sorted_rejections; empty when none);
- computed results (delivery, return, no_collateral_call): `trades` (Int64, the members not excluded),
  `netting_set_exposure`, `credit_support_amount`, `collateral_position`, `difference` (Money),
  `pool_held`, `pool_posted` (records, see pool_record), `excluded_trades` (list, sorted by id);
- `amount` (Money) and `payer` (String: counterparty or bank) for delivery and return only.
"""
function result_record(r::VariationMarginResult)::NamedTuple
    computed = r.outcome !== :rejected
    base = computed ? r.terms.base_currency : nothing
    money(field, x) = (computed && x !== nothing) ? stored_money(field, x, base) : nothing
    pool(p, field) = (computed && p !== nothing) ? pool_record(p, base, field) : nothing
    excluded_ids = Set(e.trade_id for e in r.excluded_trades)
    trades = (computed && r.membership !== nothing) ?
        Int64(count(id -> !(id in excluded_ids), r.membership.trade_ids)) : nothing
    return record_of(
        :outcome => String(r.outcome),
        :payer => (computed && r.payer !== nothing) ? String(r.payer) : nothing,
        :trades => trades,
        :netting_set_exposure => money("netting_set_exposure", r.netting_set_exposure),
        :credit_support_amount => money("credit_support_amount", r.credit_support_amount),
        :pool_held => pool(r.pool_held, "pool_held"),
        :pool_posted => pool(r.pool_posted, "pool_posted"),
        :collateral_position => money("collateral_position", r.collateral_position),
        :difference => money("difference", r.difference),
        :amount => money("amount", r.amount),
        :rejections => [rejection_record(i) for i in sorted_rejections(r)],
        :excluded_trades => computed ? [excluded_record(e) for e in r.excluded_trades] : nothing,
    )
end

"""
    exposure_record(exposure; base_currency)

The record of the netting set exposure node, from the NamedTuple that `netting_set_exposure`
returns: `(trades::Int64, netting_set_exposure::Money)`, or, when a present value is missing,
`(missing_present_values::list of String)` (a missing present value is never read as zero).
"""
function exposure_record(e::NamedTuple; base_currency::AbstractString)::NamedTuple
    e.exposure === nothing && return (missing_present_values = String.(e.missing),)
    return (
        trades = Int64(length(e.trades)),
        netting_set_exposure = stored_money("netting_set_exposure", e.exposure, base_currency),
    )
end
