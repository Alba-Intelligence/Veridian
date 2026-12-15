# Development holiday rules for the test calendars. Production calendar data comes from
# a vendor feed (spec 03); these rules only generate test data and the package never
# calls them. They follow the QuantLib TARGET and UnitedStates GovernmentBond calendars
# as far as the golden vectors need (assumption: US government securities observance).

using Dates

# Gregorian Easter Sunday (anonymous algorithm, Meeus/Jones/Butcher).
function easter(year::Int)::Date
    a = mod(year, 19)
    b, c = divrem(year, 100)
    d, e = divrem(b, 4)
    f = div(b + 8, 25)
    g = div(b - f + 1, 3)
    h = mod(19a + b - d - g + 15, 30)
    i, k = divrem(c, 4)
    l = mod(32 + 2e + 2i - h - k, 7)
    m = div(a + 11h + 22l, 451)
    month = div(h + l - 7m + 114, 31)
    day = mod(h + l - 7m + 114, 31) + 1
    return Date(year, month, day)
end

function target_holidays(years)
    days = Date[]
    for y in years
        e = easter(y)
        append!(days, [Date(y, 1, 1), e - Day(2), e + Day(1), Date(y, 5, 1), Date(y, 12, 25), Date(y, 12, 26)])
    end
    return sort(days)
end

# n-th given weekday (Monday = 1) of a month.
nth_weekday(y, m, dow, n) = Date(y, m, 1) + Day(mod(dow - dayofweek(Date(y, m, 1)), 7) + 7 * (n - 1))

# Last given weekday of a month.
function last_weekday(y, m, dow)
    last = Date(y, m, 1) + Month(1) - Day(1)
    return last - Day(mod(dayofweek(last) - dow, 7))
end

# Federal observance: a Saturday holiday on the Friday before, a Sunday one on the Monday after.
function observed(d::Date)
    dow = dayofweek(d)
    dow == 6 && return d - Day(1)
    dow == 7 && return d + Day(1)
    return d
end

function us_gov_holidays(years)
    days = Date[]
    for y in years
        ny = Date(y, 1, 1)
        dow = dayofweek(ny)
        # New Year's: a Sunday holiday moves to Monday; a Saturday one is not observed.
        dow == 7 && push!(days, Date(y, 1, 2))
        dow == 6 || push!(days, ny)
        append!(days, [
            nth_weekday(y, 1, 1, 3),           # Martin Luther King Jr. Day
            nth_weekday(y, 2, 1, 3),           # Washington's Birthday
            last_weekday(y, 5, 1),             # Memorial Day
            observed(Date(y, 6, 19)),          # Juneteenth (from 2022)
            observed(Date(y, 7, 4)),           # Independence Day
            nth_weekday(y, 9, 1, 1),           # Labor Day
            nth_weekday(y, 10, 1, 2),          # Columbus Day
            observed(Date(y, 11, 11)),         # Veterans Day
            nth_weekday(y, 11, 4, 4),          # Thanksgiving
            observed(Date(y, 12, 25)),         # Christmas
        ])
    end
    return sort(days)
end

# Calendars are data: weekend days 0-based from Monday (Saturday 5, Sunday 6).
target_calendar(from_year::Int, to_year::Int) = Calendar("TARGET", Date(from_year, 1, 1),
    Date(to_year, 12, 31), [5, 6], target_holidays(from_year:to_year))

us_gov_calendar(from_year::Int, to_year::Int; holidays = us_gov_holidays(from_year:to_year)) =
    Calendar("US_GOV", Date(from_year, 1, 1), Date(to_year, 12, 31), [5, 6], holidays)

# Test-side business-day rule, independent of the package code under test.
rule_is_business_day(d::Date, cal::Calendar) = !(dayofweek(d) - 1 in cal.weekend_days) && !(d in cal.holidays)

# Following adjustment with the test-side rule.
function rule_following(d::Date, cal::Calendar)
    while !rule_is_business_day(d, cal)
        d += Day(1)
    end
    return d
end

# Constant fixings on every business day of cal in [from, to).
function constant_fixings(index::String, from::Date, to::Date, rate::Float64, cal::Calendar)
    days = [d for d in from:Day(1):(to - Day(1)) if rule_is_business_day(d, cal)]
    return FixingSeries(index, days, fill(rate, length(days)))
end
