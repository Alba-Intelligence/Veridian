# Single-curve pricing of the OIS swap, seasoned or not, its accrued interest and its GIRR
# delta (hand-written).
#
# Conventions (prototype):
# - Zero rates are continuously compounded; a discount factor is exp(-r(t) * t).
# - Curve time t is Actual/365 days from curve.as_of.
# - r(t) is linear in tenor_years, flat outside the tenor range.
# - Schedule and calendars: see schedule.jl. Each period ends on its payment date.
# - Overnight leg compounds in arrears. A fixing day d in [start, end) counts the days from d
#   to the next business day of the fixing calendar, capped at the period end. Fixing days
#   before as_of take the published fixing; from the first later day, the factor is
#   df(first) / df(end). Compounded rate = (factor - 1) / alpha, plus the spread (simple).
# - Fixed PV = N * rate * alpha * df(payment). Overnight PV is the same with the compounded rate.
# - pay_fixed PV = overnight - fixed; receive_fixed PV is the negative.
# - GIRR delta (MAR21.19) is one-sided: (V(r_t + 0.0001) - V(r_t)) / 0.0001 for each node
#   of the MAR21.8 tenors, bumping that node of the curve only.

const MAR21_TENORS = [0.25, 0.5, 1.0, 2.0, 3.0, 5.0, 10.0, 15.0, 20.0, 30.0]
const GIRR_SHIFT = 1.0e-4
const CURVE_BASIS = 365

# Continuously compounded zero rate at time t (years): linear in tenor, flat outside.
function zero_rate(curve::ZeroCurve, t::Real)
    ts = curve.tenor_years
    rs = curve.zero_rates
    t <= ts[1] && return rs[1]
    t >= ts[end] && return rs[end]
    i = searchsortedlast(ts, t)
    w = (t - ts[i]) / (ts[i + 1] - ts[i])
    return (1 - w) * rs[i] + w * rs[i + 1]
end

function discount_factor(curve::ZeroCurve, date::Date)
    t = Dates.value(date - curve.as_of) / CURVE_BASIS
    return exp(-zero_rate(curve, t) * t)
end

day_basis(day_count::DayCount) = day_count == ACT_360 ? 360 : 365

accrual(day_count::DayCount, from::Date, to::Date) = Dates.value(to - from) / day_basis(day_count)

"""
    check_fixings(fixings::FixingSeries)

Raises an `ArgumentError` for a series whose dates and rates differ in length, whose rates are
not finite, or whose dates are duplicated or not strictly increasing.
"""
function check_fixings(fixings::FixingSeries)
    n = length(fixings.dates)
    n == length(fixings.rates) || throw(ArgumentError(
        "fixing dates and rates of $(fixings.index_name) have different length ($n vs $(length(fixings.rates)))"))
    for i in eachindex(fixings.rates)
        isfinite(fixings.rates[i]) || throw(ArgumentError(
            "fixing rate of $(fixings.index_name) on $(fixings.dates[i]) must be finite"))
        i == 1 && continue
        prev, cur = fixings.dates[i - 1], fixings.dates[i]
        if cur == prev
            throw(ArgumentError("duplicate fixing date $cur for $(fixings.index_name)"))
        elseif cur < prev
            throw(ArgumentError("fixing dates of $(fixings.index_name) must be strictly increasing (entry $i)"))
        end
    end
    return nothing
end

# The published fixing of an index on a date. A missing one is an error, never a curve value.
function published_fixing(fixings::FixingSeries, index::AbstractString, date::Date)
    i = searchsortedfirst(fixings.dates, date)
    if i <= length(fixings.dates) && fixings.dates[i] == date
        return fixings.rates[i]
    end
    throw(ArgumentError("missing past fixing for index $index on $date"))
end

"""
    check_inputs(swap::OisSwap, curve::ZeroCurve, fixings::FixingSeries, calendars::Vector{Calendar})

Raises an `ArgumentError` naming the first problem with the inputs of pricing: a currency
mismatch, a curve that is not a valid strictly increasing table, a non-finite number, a
maturity not after the curve date, a swap that fails `validate`, a calendar the trade names
that is not supplied or not usable, or a fixing series that is malformed or for another index.
Accepts `ForwardDiff.Dual` numbers.
"""
function check_inputs(swap::OisSwap, curve::ZeroCurve, fixings::FixingSeries, calendars::Vector{Calendar})
    swap.fixed.notional.currency == curve.currency ||
        throw(ArgumentError("curve currency $(curve.currency) differs from swap currency $(swap.fixed.notional.currency)"))
    ts = curve.tenor_years
    rs = curve.zero_rates
    length(ts) == length(rs) ||
        throw(ArgumentError("tenor_years and zero_rates have different length ($(length(ts)) vs $(length(rs)))"))
    isempty(ts) && throw(ArgumentError("curve has no tenors"))
    all(isfinite, ts) && all(isfinite, rs) ||
        throw(ArgumentError("curve tenor_years and zero_rates must be finite"))
    for i in 2:length(ts)
        ts[i] > ts[i - 1] || throw(ArgumentError("curve tenor_years must be strictly increasing (entry $i)"))
    end
    for (label, x) in (
        ("fixed notional", swap.fixed.notional.amount),
        ("floating notional", swap.floating.notional.amount),
        ("fixed rate", swap.fixed.rate),
        ("spread", swap.floating.spread),
    )
        isfinite(x) || throw(ArgumentError("$label must be finite, got $x"))
    end
    violated = validate(swap)
    isempty(violated) || throw(ArgumentError("swap fails validation: " * join(violated, ", ")))
    foreach(check_calendar, calendars)
    last_payment = adjust_following(swap.maturity_date, find_calendar(calendars, swap.payment_calendar))
    last_payment >= curve.as_of || throw(ArgumentError(
        "maturity_date $(swap.maturity_date) (paid $last_payment) is before curve as_of $(curve.as_of)"))
    find_calendar(calendars, swap.floating.fixing_calendar)
    fixings.index_name == swap.floating.index_name || throw(ArgumentError(
        "fixing series is for index $(fixings.index_name), not the swap's index $(swap.floating.index_name)"))
    check_fixings(fixings)
    return nothing
end

# Compounded factor of the overnight leg over [start, stop), in arrears. Each day takes the
# fixing of the latest fixing-calendar business day on or before it (2021 ISDA Definitions),
# so a period that starts on a fixing holiday loses no days. Fixings dated before as_of are
# published ones; from the first day that needs a later fixing, the factor is
# df(day) / df(stop) when `project` (stop is the period end).
function compounded_factor(curve::ZeroCurve, fixings::FixingSeries, leg::OvernightLeg, calendar::Calendar,
        start::Date, stop::Date, as_of::Date, basis::Int; project::Bool)
    factor = 1.0
    d = start
    while d < stop
        fixing_date = is_business_day(d, calendar) ? d : previous_business_day(d, calendar)
        next = min(next_business_day(d, calendar), stop)
        if fixing_date < as_of
            factor *= 1 + published_fixing(fixings, leg.index_name, fixing_date) * Dates.value(next - d) / basis
        else
            project && (factor *= discount_factor(curve, d) / discount_factor(curve, stop))
            break
        end
        d = next
    end
    return factor
end

"""
    cashflows(swap::OisSwap, curve::ZeroCurve, fixings::FixingSeries, calendars::Vector{Calendar})

Cashflow rows of both legs, for the periods that pay on or after `curve.as_of`. A payment on
as_of is included, one the day before is paid and excluded. Each row holds the accrual start
and end, the payment date (the accrual end), the year fraction, the rate, the amount, the
discount factor and the PV, all unsigned by direction (the leg's own value).
"""
function cashflows(swap::OisSwap, curve::ZeroCurve, fixings::FixingSeries, calendars::Vector{Calendar})
    check_inputs(swap, curve, fixings, calendars)
    periods = schedule(swap.effective_date, swap.maturity_date, find_calendar(calendars, swap.payment_calendar))
    fixing_calendar = find_calendar(calendars, swap.floating.fixing_calendar)
    fixed_rows = NamedTuple[]
    overnight_rows = NamedTuple[]
    for (start, finish) in periods
        finish >= curve.as_of || continue
        df = discount_factor(curve, finish)
        alpha = accrual(swap.fixed.day_count, start, finish)
        amount = swap.fixed.notional.amount * swap.fixed.rate * alpha
        push!(fixed_rows, (accrual_start = start, accrual_end = finish, payment_date = finish,
            year_fraction = alpha, rate = swap.fixed.rate, amount = amount, discount_factor = df, pv = amount * df))
        alpha_o = accrual(swap.floating.day_count, start, finish)
        factor = compounded_factor(curve, fixings, swap.floating, fixing_calendar, start, finish,
            curve.as_of, day_basis(swap.floating.day_count); project = true)
        rate = (factor - 1) / alpha_o + swap.floating.spread
        amount_o = swap.floating.notional.amount * rate * alpha_o
        push!(overnight_rows, (accrual_start = start, accrual_end = finish, payment_date = finish,
            year_fraction = alpha_o, rate = rate, amount = amount_o, discount_factor = df, pv = amount_o * df))
    end
    return (fixed = fixed_rows, overnight = overnight_rows)
end

"""
    present_value(swap::OisSwap, curve::ZeroCurve, fixings::FixingSeries, calendars::Vector{Calendar})::Money

Dirty present value of the swap from the holder's side: pay_fixed is overnight minus fixed.
Coupons before as_of are paid and excluded; a past fixing that is missing is an error.
"""
function present_value(swap::OisSwap, curve::ZeroCurve{T}, fixings::FixingSeries, calendars::Vector{Calendar}) where {T}
    rows = cashflows(swap, curve, fixings, calendars)
    fixed_pv = sum(r.pv for r in rows.fixed; init = zero(T))
    overnight_pv = sum(r.pv for r in rows.overnight; init = zero(T))
    pv = swap.direction == pay_fixed ? overnight_pv - fixed_pv : fixed_pv - overnight_pv
    return Money{T}(pv, swap.fixed.notional.currency)
end

"""
    accrued_interest(swap::OisSwap, curve::ZeroCurve, fixings::FixingSeries, calendars::Vector{Calendar})::Money

Interest accrued from the start of the period containing as_of to as_of, signed like
present_value. The overnight leg is its realised compounding plus the simple spread, with no
projection, so that present_value minus accrued_interest is the clean value.
Zero when no period contains as_of (a swap not yet started or already ended).
"""
function accrued_interest(swap::OisSwap, curve::ZeroCurve{T}, fixings::FixingSeries, calendars::Vector{Calendar}) where {T}
    check_inputs(swap, curve, fixings, calendars)
    periods = schedule(swap.effective_date, swap.maturity_date, find_calendar(calendars, swap.payment_calendar))
    i = findfirst(p -> p[1] <= curve.as_of < p[2], periods)
    i === nothing && return Money{T}(zero(T), swap.fixed.notional.currency)
    start = periods[i][1]
    fixed_accrued = swap.fixed.notional.amount * swap.fixed.rate * accrual(swap.fixed.day_count, start, curve.as_of)
    factor = compounded_factor(curve, fixings, swap.floating, find_calendar(calendars, swap.floating.fixing_calendar),
        start, curve.as_of, curve.as_of, day_basis(swap.floating.day_count); project = false)
    spread_accrued = swap.floating.spread * accrual(swap.floating.day_count, start, curve.as_of)
    overnight_accrued = swap.floating.notional.amount * (factor - 1 + spread_accrued)
    acc = swap.direction == pay_fixed ? overnight_accrued - fixed_accrued : fixed_accrued - overnight_accrued
    return Money{T}(acc, swap.fixed.notional.currency)
end

"""
    girr_delta(swap::OisSwap, curve::ZeroCurve, fixings::FixingSeries, calendars::Vector{Calendar})::Vector{TenorSensitivity}

One-sided GIRR delta per MAR21.19 at the MAR21.8 tenors. The curve must have exactly
those tenors. Each sensitivity bumps one node of the zero curve by 1 basis point.
"""
function girr_delta(swap::OisSwap, curve::ZeroCurve{T}, fixings::FixingSeries, calendars::Vector{Calendar}) where {T}
    curve.tenor_years == MAR21_TENORS ||
        error("girr_delta needs curve.tenor_years equal to the MAR21.8 tenors $(MAR21_TENORS)")
    base = present_value(swap, curve, fixings, calendars).amount
    currency = swap.fixed.notional.currency
    sensitivities = TenorSensitivity{T}[]
    for k in eachindex(MAR21_TENORS)
        rates = copy(curve.zero_rates)
        rates[k] += GIRR_SHIFT
        bumped = ZeroCurve(curve.as_of, curve.currency, curve.tenor_years, rates)
        delta = (present_value(swap, bumped, fixings, calendars).amount - base) / GIRR_SHIFT
        push!(sensitivities, TenorSensitivity{T}(curve.tenor_years[k], Money{T}(delta, currency)))
    end
    return sensitivities
end
