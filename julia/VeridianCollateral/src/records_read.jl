# The inverse of records.jl: a record read back from VeridianResults gives the exact values
# again (Money to a Rational by units / 10^4, Rate by units / 10^6). A key that is absent is
# nothing, never 0. The result is a NamedTuple of exact values, enough for the statement
# renderer; the display figures (the names ending in _rounded, records.jl) are returned as stored.

money_value(m::VC.Money)::Decimal = big(m.units) // big(10)^4
rate_value(r::VC.Rate)::Decimal = big(r.units) // big(10)^6

# The value of key `k` of record `rec` through `f`, or nothing when the key is absent.
opt(rec::NamedTuple, k::Symbol, f) = haskey(rec, k) ? f(rec[k]) : nothing

function line_from_record(rec::NamedTuple)::NamedTuple
    return (
        asset_ref = rec.asset_ref,
        description = rec.description,
        form = Symbol(rec.form),
        currency = rec.currency,
        quantity = money_value(rec.quantity),
        maturity_date = opt(rec, :maturity_date, identity),
        eligible_line = opt(rec, :eligible_line, identity),
        price = opt(rec, :price, rate_value),
        haircut = opt(rec, :haircut, rate_value),
        fx_haircut = opt(rec, :fx_haircut, rate_value),
        fx_rate = opt(rec, :fx_rate, rate_value),
        value_after_haircut_rounded = opt(rec, :value_after_haircut_rounded, money_value),
    )
end

function check_from_record(rec::NamedTuple)::NamedTuple
    return (
        concentration_group = rec.concentration_group,
        max_share = rate_value(rec.max_share),
        group_value_rounded = money_value(rec.group_value_rounded),
        cap_rounded = money_value(rec.cap_rounded),
        excess_rounded = money_value(rec.excess_rounded),
    )
end

function pool_from_record(rec::NamedTuple)::NamedTuple
    return (
        lines = [line_from_record(l) for l in rec.lines],
        concentration_checks = [check_from_record(c) for c in rec.concentration_checks],
        value_before_limit_rounded = opt(rec, :value_before_limit_rounded, money_value),
        concentration_excess_rounded = opt(rec, :concentration_excess_rounded, money_value),
        pool_value = opt(rec, :pool_value, money_value),
    )
end

rejection_from_record(rec::NamedTuple)::RejectionItem = RejectionItem(
    Symbol(rec.reason), rec.item, opt(rec, :asset_ref, identity);
    sub_reason = opt(rec, :sub_reason, Symbol),
)

excluded_from_record(rec::NamedTuple)::ExcludedTrade = ExcludedTrade(rec.trade_id, Set(Symbol.(rec.reasons)))

"""
    result_from_record(record)::NamedTuple

The exact values of a record read back (see result_record). Absent keys are nothing.
`excluded_trades` is nothing for a rejected result (not computed), a vector otherwise.
"""
function result_from_record(rec::NamedTuple)::NamedTuple
    return (
        outcome = Symbol(rec.outcome),
        payer = opt(rec, :payer, Symbol),
        trades = opt(rec, :trades, identity),
        netting_set_exposure = opt(rec, :netting_set_exposure, money_value),
        credit_support_amount = opt(rec, :credit_support_amount, money_value),
        pool_held = opt(rec, :pool_held, pool_from_record),
        pool_posted = opt(rec, :pool_posted, pool_from_record),
        collateral_position = opt(rec, :collateral_position, money_value),
        difference = opt(rec, :difference, money_value),
        amount = opt(rec, :amount, money_value),
        rejections = RejectionItem[rejection_from_record(i) for i in rec.rejections],
        excluded_trades = opt(rec, :excluded_trades, l -> ExcludedTrade[excluded_from_record(e) for e in l]),
    )
end
