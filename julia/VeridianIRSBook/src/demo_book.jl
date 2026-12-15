# The deterministic demo book. Every draw comes from one Lcg, in a fixed order per trade.

const DEMO_AS_OF = Date(2026, 12, 15)

# The first business day on or after date that every calendar accepts.
function following_all(date::Date, calendars)::Date
    d = date
    while !all(c -> is_business_day(d, c), calendars)
        d += Day(1)
    end
    return d
end

# The last business day on or before date that every calendar accepts.
function preceding_all(date::Date, calendars)::Date
    d = date
    while !all(c -> is_business_day(d, c), calendars)
        d -= Day(1)
    end
    return d
end

# One trade. Residual maturity 1 to 30 years after as_of. Kind by draw: 20% seasoned (effective
# 1 to 18 months before as_of), 10% forward starting (effective 1 to 730 days after as_of, moved to
# spot when it would leave less than a year of life), 70% spot (effective as_of). Notional
# 1e6 to 5e7 (whole dollars), fixed rate 2.50% to 4.50% in 1 bp steps, direction 50/50, and 10%
# carry a spread of 0 to 30 bp (0 bp is possible inside the 10%).
function demo_trade(i::Integer, rng::Lcg, as_of::Date, calendars)::OisSwap
    maturity = following_all(as_of + Year(1 + below!(rng, 30)), calendars)
    spot = following_all(as_of, calendars)
    kind = below!(rng, 100)
    effective = if kind < 20
        preceding_all(as_of - Month(1 + below!(rng, 18)), calendars)
    elseif kind < 30
        forward = following_all(as_of + Day(1 + below!(rng, 730)), calendars)
        forward + Year(1) <= maturity ? forward : spot
    else
        spot
    end
    direction = below!(rng, 2) == 0 ? pay_fixed : receive_fixed
    notional = Float64(1_000_000 + below!(rng, 49_000_001))
    rate = (250 + below!(rng, 201)) / 10_000
    spread = below!(rng, 100) < 10 ? below!(rng, 31) / 10_000 : 0.0
    return ois_swap(trade_id = "T" * lpad(string(i), 4, '0'), effective = effective, maturity = maturity,
        direction = direction, notional = notional, rate = rate, spread = spread)
end

"""
    demo_book(n; as_of = Date(2026, 12, 15), seed = 1)::Vector{OisSwap}

`n` USD overnight swaps, trade ids "T0001", "T0002", ... Same arguments give the same book on
any Julia version (own integer generator). Calendars are `demo_calendars(as_of)`.
"""
function demo_book(n::Integer; as_of::Date = DEMO_AS_OF, seed::Integer = 1)::Vector{OisSwap}
    n >= 0 || throw(ArgumentError("demo_book: n must be zero or more, got $n"))
    calendars = demo_calendars(as_of)
    rng = Lcg(seed)
    return OisSwap[demo_trade(i, rng, as_of, calendars) for i in 1:n]
end
