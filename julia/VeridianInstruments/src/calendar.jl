# Business-day calendars. A calendar is data: its weekend days and holidays come from the
# calendar version the caller supplies (spec 03, WeekendIsData). Nothing here embeds a
# holiday list or assumes a weekend.

"""
    check_calendar(calendar::Calendar)

Raises an `ArgumentError` when the calendar data cannot be used: no name, a validity period
that ends before it starts, a weekend day outside 0 (Monday) to 6 (Sunday), or a weekend
day given twice.
"""
function check_calendar(calendar::Calendar)
    isempty(calendar.name) && throw(ArgumentError("calendar has no name"))
    calendar.valid_from <= calendar.valid_to || throw(ArgumentError(
        "calendar $(calendar.name) valid_from $(calendar.valid_from) is after valid_to $(calendar.valid_to)"))
    all(d -> 0 <= d <= 6, calendar.weekend_days) || throw(ArgumentError(
        "calendar $(calendar.name) has a weekend day outside 0 (Monday) to 6 (Sunday)"))
    allunique(calendar.weekend_days) || throw(ArgumentError("calendar $(calendar.name) repeats a weekend day"))
    return nothing
end

"""
    is_business_day(date::Date, calendar::Calendar)::Bool

True when `date` is neither a weekend day of the calendar nor one of its holidays. A date
outside the calendar's validity period is an error, never assumed to be open.
"""
function is_business_day(date::Date, calendar::Calendar)::Bool
    calendar.valid_from <= date <= calendar.valid_to || throw(ArgumentError(
        "date $date is outside the validity [$(calendar.valid_from), $(calendar.valid_to)] of calendar $(calendar.name)"))
    (dayofweek(date) - 1) in calendar.weekend_days && return false
    return !(date in calendar.holidays)
end

# First business day strictly after date.
function next_business_day(date::Date, calendar::Calendar)::Date
    d = date + Day(1)
    while !is_business_day(d, calendar)
        d += Day(1)
    end
    return d
end

# Last business day strictly before date.
function previous_business_day(date::Date, calendar::Calendar)::Date
    d = date - Day(1)
    while !is_business_day(d, calendar)
        d -= Day(1)
    end
    return d
end

# Following adjustment: the first business day on or after date.
function adjust_following(date::Date, calendar::Calendar)::Date
    d = date
    while !is_business_day(d, calendar)
        d += Day(1)
    end
    return d
end

# The calendar the trade names. A name that no supplied calendar carries is an error.
function find_calendar(calendars::Vector{Calendar}, name::AbstractString)::Calendar
    matches = filter(c -> c.name == name, calendars)
    isempty(matches) && throw(ArgumentError("calendar $name is not supplied"))
    length(matches) > 1 && throw(ArgumentError("calendar $name is supplied more than once"))
    return only(matches)
end
