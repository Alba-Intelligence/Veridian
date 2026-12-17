# Residual maturity of a rates instrument and the vega bucket key of a swaption
# (design: docs/design/composed-instruments.md, sections 4.2 and 6 point 3). Pricing of the
# swaption is not here.

"""
    residual_maturity_at(swap::OisSwap, date::Date)::Float64

Actual/365 Fixed years from `date` to the swap's maturity_date. Raises an `ArgumentError`
naming both dates when `date` is after maturity_date.
"""
function residual_maturity_at(swap::OisSwap, date::Date)::Float64
    date <= swap.maturity_date || throw(
        ArgumentError(
            "date $date is after maturity_date $(swap.maturity_date) of swap $(swap.trade_id)"
        )
    )
    return accrual(ACT_365F, date, swap.maturity_date)
end

"""
    vega_key(s::Swaption, as_of::Date)::NamedTuple

Bucket key of the swaption's GIRR vega: `option_maturity_years` is Actual/365 Fixed years from
`as_of` to expiry_date, and `residual_maturity_years` is `residual_maturity_at` of the
underlying on the expiry date. The underlying's function is required: a rates instrument
without it raises a MethodError. Raises an `ArgumentError` naming both dates when `as_of` is
after expiry_date.
"""
function vega_key(s::Swaption, as_of::Date)
    as_of <= s.expiry_date || throw(
        ArgumentError(
            "as_of $as_of is after expiry_date $(s.expiry_date) of swaption $(s.trade_id)"
        )
    )
    option_maturity = accrual(ACT_365F, as_of, s.expiry_date)
    residual_maturity = residual_maturity_at(s.underlying, s.expiry_date)
    return (option_maturity_years = option_maturity, residual_maturity_years = residual_maturity)
end

"""
    exercise(swaption::Swaption{U}, date::Date)::U

Physical settlement: the result is the underlying swap itself, unchanged. A European swaption
has one exercise date, so `date` must equal the swaption's expiry_date; before or after expiry
raises an `ArgumentError` naming both dates. Cash settlement is refused (not built) with an
`ArgumentError` naming the trade.
"""
function exercise(swaption::Swaption{U}, date::Date)::U where {U <: RatesInstrument}
    swaption.settlement == cash && throw(
        ArgumentError("cash settlement is not built, swaption $(swaption.trade_id)")
    )
    date == swaption.expiry_date || throw(
        ArgumentError(
            "exercise date $date is not the expiry_date $(swaption.expiry_date) of swaption " *
                "$(swaption.trade_id); a European swaption is exercised on its expiry date only"
        )
    )
    return swaption.underlying
end
