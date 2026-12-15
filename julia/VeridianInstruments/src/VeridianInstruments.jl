"""
    VeridianInstruments

Julia types, validation and pricing for the single-currency overnight index swap
(specification: `specs/instruments/ois-swap.allium`).

`generated/instruments.jl` is produced by `tools/instrument_gen` and must not be
edited. The hand-written parts are the calendars (`calendar.jl`, calendars are data),
the schedule (`schedule.jl`) and the single-curve pricing with accrued interest and
GIRR delta (`ois.jl`). Methods required by the contracts are checked with
`missing_implementations()`.
"""
module VeridianInstruments

using Dates

include("generated/instruments.jl")
include("calendar.jl")
include("schedule.jl")
include("ois.jl")

export Instrument, RatesInstrument, OisSwap, Leg, FixedLeg, OvernightLeg
export Money, ZeroCurve, TenorSensitivity, Calendar, FixingSeries
export Currency, EUR, USD, GBP
export DayCount, ACT_360, ACT_365F
export Direction, pay_fixed, receive_fixed
export validate, missing_implementations
export present_value, accrued_interest, girr_delta, is_business_day

end # module
