# Schedule of an overnight swap (spec 03, RollsAndStubs): annual dates generated backwards
# from maturity, a front stub from effective, then every date adjusted Following on the
# payment calendar. Each period ends on its payment date (no payment lag).

"""
    unadjusted_dates(effective::Date, maturity::Date)::Vector{Date}

Effective date, then the annual dates after it generated backwards from maturity. The
first period after effective is the front stub.
"""
function unadjusted_dates(effective::Date, maturity::Date)::Vector{Date}
    back = Date[maturity]
    k = 1
    while true
        d = maturity - Year(k)
        d <= effective && break
        push!(back, d)
        k += 1
    end
    return vcat(effective, reverse(back))
end

"""
    schedule(effective::Date, maturity::Date, calendar::Calendar)::Vector{Tuple{Date,Date}}

Accrual periods (start, end) of the swap. The end of each period is its payment date.
Adjusted dates must strictly increase, otherwise the schedule is rejected.
"""
function schedule(effective::Date, maturity::Date, calendar::Calendar)::Vector{Tuple{Date,Date}}
    adjusted = [adjust_following(d, calendar) for d in unadjusted_dates(effective, maturity)]
    for i in 1:(length(adjusted) - 1)
        adjusted[i] < adjusted[i + 1] || throw(ArgumentError(
            "schedule from $effective to $maturity does not strictly increase after adjustment on $(calendar.name)"))
    end
    return [(adjusted[i], adjusted[i + 1]) for i in 1:(length(adjusted) - 1)]
end
