# The demo market: an upward-sloping USD zero curve at the MAR21.8 tenors, constant SOFR
# fixings, and the calendars.

const DEMO_CURVE_RATES = [0.0340, 0.0345, 0.0350, 0.0360, 0.0368, 0.0380, 0.0395, 0.0405, 0.0412, 0.0420]
const DEMO_FIXING_RATE = 0.031

# Fixings at 3.1% on every US_GOV business day from 18 months and 10 days before as_of up to
# (not including) as_of: enough for every seasoned start of `demo_book`.
"""
    demo_market(as_of)

`(curve, fixings, calendars)`: the USD zero curve on the MAR21.8 tenors (continuously
compounded, 3.40% at 3 months rising to 4.20% at 30 years), the SOFR fixings, and the
calendars TARGET and US_GOV from `demo_calendars(as_of)`.
"""
function demo_market(as_of::Date)
    calendars = demo_calendars(as_of)
    us_gov = only(filter(c -> c.name == "US_GOV", calendars))
    curve = ZeroCurve(as_of, USD, copy(MAR21_TENORS), copy(DEMO_CURVE_RATES))
    fixings = constant_fixings("SOFR", as_of - Month(18) - Day(10), as_of, DEMO_FIXING_RATE, us_gov)
    return (curve, fixings, calendars)
end

# Constant fixings on every business day of the calendar in [from, to).
function constant_fixings(index::AbstractString, from::Date, to::Date, rate::Real, calendar::Calendar)
    days = [d for d in from:Day(1):(to - Day(1)) if is_business_day(d, calendar)]
    return FixingSeries(String(index), days, fill(Float64(rate), length(days)))
end
