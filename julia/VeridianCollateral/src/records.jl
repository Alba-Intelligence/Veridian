# The stored record of one variation margin result (TASK J5): the exact VariationMarginResult
# as a canonical record that VeridianResults writes and reads back. Rules (owner decisions,
# written down in the code, never rounded silently):
# - an amount (Money) is stored in the agreement base currency only when it is exact at
#   4 decimals (VeridianCanonical's Money unit); otherwise StorageBoundaryError names the field;
# - a rate (Rate) is stored only when exact at 6 decimals; otherwise StorageBoundaryError;
# - the figures that only explain the pool value are display figures, rounded half-even to the
#   minor unit of the base currency under a name ending in _rounded: per line
#   value_after_haircut_rounded; per concentration check group_value_rounded, cap_rounded and
#   excess_rounded; per pool value_before_limit_rounded and concentration_excess_rounded. The pool
#   value is computed exactly from the unrounded figures and rounded once (pool_valuation), so no
#   rounded figure feeds a total, and a correct collateral call is never refused because one of
#   them is not exact at 4 decimals (audit H-1). The decision amounts (netting_set_exposure,
#   credit_support_amount, pool_value, collateral_position, difference, amount) are stored exactly;
# - known_at and recorded_at are not stored (the record is a pure function of the inputs);
# - an absent value is a missing field, never 0 (a record key is present only when the value is);
# - a rejected result holds no computed amount (no credit support amount, position, difference,
#   amount or payer, no excluded trades: the arithmetic of 32b did not run). It keeps the netting
#   set exposure and the pools it computed (32d RejectIncompleteInputs), when the base currency
#   has a minor unit (no amount is stored in a currency that has none); its rejections are always
#   listed.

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

"""
A Money in `currency`, when `x` is exact at 4 decimals and `currency` is a code VeridianCanonical
stores (3 capital letters); StorageBoundaryError(field, value) otherwise.
"""
function stored_money(field::AbstractString, x::Rational, currency::AbstractString)::VC.Money
    exact_at(x, STORED_MONEY_DIGITS) || throw(StorageBoundaryError(String(field), x))
    occursin(r"\A[A-Z]{3}\z", currency) || throw(StorageBoundaryError(String(field), currency))
    return VC.Money(x, currency)
end

"A display figure: `x` rounded half-even to the minor unit of `base`, as a Money (see the rules above)."
rounded_money(field::AbstractString, x::Rational, base::AbstractString)::VC.Money =
    stored_money(field, round_half_even_to_minor_unit(x, base), base)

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

# The group value, the cap (max_share x the value before the limit) and the excess explain the pool
# value; the exact figures are used in the pool arithmetic, and the stored ones are display figures
# (rounded_money), never fed into a total.
function check_record(c::ConcentrationCheck, base::AbstractString, prefix::String)::NamedTuple
    shown(name, x) = rounded_money("$prefix.$name", x, base)
    return (
        concentration_group = c.concentration_group,
        max_share = stored_rate("$prefix.max_share", c.max_share),
        group_value_rounded = shown("group_value_rounded", c.group_value),
        cap_rounded = shown("cap_rounded", c.cap),
        excess_rounded = shown("excess_rounded", c.excess),
    )
end

function line_record(l::PoolLine, base::AbstractString, prefix::String)::NamedTuple
    field(name) = "$prefix.lines[$(l.asset_ref)].$name"
    value = value_after_haircut(l)
    rounded = value === nothing ? nothing : rounded_money(field("value_after_haircut_rounded"), value, base)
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

# value_before_limit and concentration_excess explain the pool value (display figures, rounded);
# pool_value is the decision amount, already rounded once by pool_valuation, stored exactly.
function pool_record(p::PoolValuation, base::AbstractString, prefix::String)::NamedTuple
    shown(name, x) = x === nothing ? nothing : rounded_money("$prefix.$name", x, base)
    return record_of(
        :lines => [line_record(l, base, prefix) for l in p.lines],
        :concentration_checks => [check_record(c, base, "$prefix.concentration[$(c.concentration_group)]") for c in p.concentration_checks],
        :value_before_limit_rounded => shown("value_before_limit_rounded", p.value_before_limit),
        :concentration_excess_rounded => shown("concentration_excess_rounded", p.concentration_excess),
        :pool_value => p.pool_value === nothing ? nothing : stored_money("$prefix.pool_value", p.pool_value, base),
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
- rejected results: `netting_set_exposure`, `pool_held` and `pool_posted` when they were computed
  and the base currency has a minor unit (32d RejectIncompleteInputs); no other amount;
- `amount` (Money) and `payer` (String: counterparty or bank) for delivery and return only.
"""
function result_record(r::VariationMarginResult)::NamedTuple
    computed = r.outcome !== :rejected
    code = r.terms === nothing ? nothing : r.terms.base_currency
    # A computed result always has a base currency with a minor unit (the gates).
    base = (code !== nothing && has_minor_unit(code)) ? code : nothing
    money(field, x) = (base !== nothing && x !== nothing) ? stored_money(field, x, base) : nothing
    pool(p, field) = (base !== nothing && p !== nothing) ? pool_record(p, base, field) : nothing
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
returns: `(trades::Int64, netting_set_exposure::Money)` in `base_currency`, the currency of the
present values; when a present value is missing, `(missing_present_values::list of String)` (a
missing present value is never read as zero). A netting set with no trade in force (every member
terminated or excluded) has the real exposure zero (32b ExposureFromTheBanksSide), in the base
currency of the CSA terms, which the exposure node does not read: its record is `(trades = 0,)`,
and the collateral call reads it as 0 in the terms' base currency. `base_currency` is nothing only
when there is no present value to take it from; it is then never read.
"""
function exposure_record(e::NamedTuple; base_currency::Union{Nothing, AbstractString})::NamedTuple
    e.exposure === nothing && return (missing_present_values = String.(e.missing),)
    isempty(e.trades) && return (trades = Int64(0),)
    base_currency === nothing &&
        throw(ArgumentError("a netting set exposure of $(length(e.trades)) trades has no currency"))
    return (
        trades = Int64(length(e.trades)),
        netting_set_exposure = stored_money("netting_set_exposure", e.exposure, base_currency),
    )
end
