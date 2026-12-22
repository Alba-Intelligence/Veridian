# The valuation calendars that the CSA terms can name (valuation_calendar, spec 32). Only the demo
# calendar exists: "US_GOV" (demo.jl, A-14). A name that is not known, or an absent name, is nothing,
# and collateral_call rejects the collateral call by name (missing_input "valuation_calendar"). No calendar is
# invented, and no default is taken.

"""
    calendar_named(name)

The business-day predicate (Date -> Bool) of the valuation calendar `name` as the terms write it,
or `nothing` when `name` is absent or is not a calendar of this package.
"""
calendar_named(::Nothing) = nothing
calendar_named(name::AbstractString) = name == "US_GOV" ? demo_business_day : nothing
