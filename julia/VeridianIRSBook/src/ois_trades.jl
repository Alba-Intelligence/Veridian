# Constructor for one overnight swap on the book's conventions.

"""
    ois_swap(; trade_id, effective, maturity, direction, notional, rate, spread = 0.0, currency = USD)

An overnight index swap with both legs on ACT/360 and the payment calendar TARGET. USD trades
float on SOFR with the fixing calendar US_GOV; EUR trades float on ESTR with TARGET. The
notional is the same on both legs. No validation here: `OisSwap` is checked by the pricer.
"""
function ois_swap(; trade_id::AbstractString, effective::Date, maturity::Date, direction::Direction,
        notional::Real, rate::Real, spread::Real = 0.0, currency::Currency = USD)
    index, fixing_calendar = currency == USD ? ("SOFR", "US_GOV") : ("ESTR", "TARGET")
    amount = Money{Float64}(Float64(notional), currency)
    fixed = FixedLeg(amount, ACT_360, Float64(rate))
    floating = OvernightLeg(amount, ACT_360, index, Float64(spread), fixing_calendar)
    return OisSwap(String(trade_id), effective, maturity, direction, "TARGET", fixed, floating)
end
