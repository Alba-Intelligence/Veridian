# The valuation calendar that the CSA terms name (valuation_calendar, spec 32). A calendar is data (spec 03,
# WeekendIsData): its weekend days, its holidays and its validity period come from the calendar version the
# caller passes. This package holds no holiday list and invents no calendar: the caller gives the calendars it
# has (the worker: the calendars of its market data), and calendar_named picks the one the terms name. A name
# that is absent is missing_term, a name with no calendar is invalid_term, and a date outside the validity of
# the calendar is never taken as a business day (collateral_call, calendar_rejections).

"""
    ValuationCalendar(name, valid_from, valid_to, weekend_days, holidays)
    ValuationCalendar(calendar)

One business-day calendar version: its name, its validity period [valid_from, valid_to] (both included), its
weekend days (0-based from Monday: Saturday is 5, Sunday 6) and its holidays. The one-argument form copies any
calendar record with the fields `name`, `valid_from`, `valid_to`, `weekend_days` and `holidays` (for example
VeridianInstruments.Calendar), so this package needs no dependency on the pricer. Unusable data (no name, a
validity that ends before it starts, a weekend day outside 0 to 6) is an ArgumentError.
"""
struct ValuationCalendar
    name::String
    valid_from::Date
    valid_to::Date
    weekend_days::Set{Int}
    holidays::Set{Date}

    function ValuationCalendar(name::AbstractString, valid_from::Date, valid_to::Date, weekend_days, holidays)
        isempty(name) && throw(ArgumentError("a valuation calendar has a name"))
        valid_from <= valid_to ||
            throw(ArgumentError("calendar $name: valid_from $valid_from is after valid_to $valid_to"))
        days = Set{Int}(weekend_days)
        all(d -> 0 <= d <= 6, days) ||
            throw(ArgumentError("calendar $name: a weekend day is outside 0 (Monday) to 6 (Sunday): $(sort!(collect(days)))"))
        return new(String(name), valid_from, valid_to, days, Set{Date}(holidays))
    end
end

ValuationCalendar(c) = ValuationCalendar(c.name, c.valid_from, c.valid_to, c.weekend_days, c.holidays)

Base.:(==)(a::ValuationCalendar, b::ValuationCalendar) = value_equal(a, b)
Base.hash(a::ValuationCalendar, h::UInt) = value_hash(a, h)

"Whether `date` is inside the validity period of `calendar` (both ends included)."
covers(calendar::ValuationCalendar, date::Date)::Bool = calendar.valid_from <= date <= calendar.valid_to

"""
    is_business_day(calendar, date)

True when `date` is neither a weekend day nor a holiday of `calendar`. A date outside the validity period is
an ArgumentError, never taken as open (collateral_call tests `covers` first and names the date).
"""
function is_business_day(calendar::ValuationCalendar, date::Date)::Bool
    covers(calendar, date) ||
        throw(ArgumentError("date $date is outside the validity [$(calendar.valid_from), $(calendar.valid_to)] of calendar $(calendar.name)"))
    (dayofweek(date) - 1) in calendar.weekend_days && return false
    return !(date in calendar.holidays)
end

"""
    calendar_named(name, calendars)

The ValuationCalendar of the calendar named `name` among `calendars` (records with the fields of
ValuationCalendar), or `nothing` when `name` is absent or no calendar has that name. Two calendars of one name
are an ArgumentError (no choice is made between them).
"""
calendar_named(::Nothing, calendars) = nothing
function calendar_named(name::AbstractString, calendars)::Union{Nothing, ValuationCalendar}
    found = [c for c in calendars if c.name == name]
    length(found) > 1 && throw(ArgumentError("$(length(found)) calendars are named $(repr(name))"))
    isempty(found) && return nothing
    return ValuationCalendar(only(found))
end
