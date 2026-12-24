# The valuation calendar of a collateral call (audit of plan step 10: M-3, L-2). The calendar is the full
# calendar version the caller passes (here the pricer's US_GOV of VeridianIRSBook.demo_calendars), never a
# short list of holidays; a date outside its validity is named; an absent, unknown or other calendar is named
# once.

function calendar_call(; valuation_date = VALUATION_DATE, terms = usd_terms(), valuation_calendar = US_GOV)
    return variation_margin_result(
        dec("3600000.00"), terms, demo_schedule(), NettingSetMembership(trade_ids = Set(["T-1"])),
        CollateralInventory(holdings = [cash_holding("USD-CASH", "USD", "3000000.00")]), Dict{String, Decimal}(),
        DEMO_FX, valuation_date; valuation_calendar = valuation_calendar
    )
end

@testset "the holidays of the full US_GOV calendar are not valuation dates (M-3)" begin
    # spec: 32d not_a_valuation_date; 32 CsaTerms.valuation_calendar (the calendar of 03, by name)
    for d in (Date(2027, 1, 18), Date(2026, 11, 26))   # Martin Luther King Jr. Day, Thanksgiving
        res = calendar_call(valuation_date = d)
        @test res.outcome == :rejected
        @test Set(res.rejections) == Set([RejectionItem(:not_a_valuation_date, "not a business day: $d")])
    end
    # the calendar is the pricer's, day by day over two years (negative control: Christmas and a weekday)
    pricer = only(c for c in DEMO_CALENDARS if c.name == "US_GOV")
    days = Date(2026, 1, 1):Day(1):Date(2027, 12, 31)
    @test all(d -> VeridianCollateral.is_business_day(US_GOV, d) == VeridianInstruments.is_business_day(d, pricer), days)
    @test !VeridianCollateral.is_business_day(US_GOV, Date(2026, 12, 25))
    @test calendar_call().outcome == :delivery
end

@testset "a date outside the validity of the calendar is named, never taken as open (M-3)" begin
    # spec: 32d not_a_valuation_date (03: a calendar version has a validity period)
    short = ValuationCalendar("US_GOV", Date(2026, 1, 1), Date(2026, 12, 31), [5, 6], Date[])
    d = Date(2027, 1, 4)   # a Monday
    res = calendar_call(valuation_date = d, valuation_calendar = short)
    @test Set(res.rejections) == Set([RejectionItem(:not_a_valuation_date, "outside the valuation calendar US_GOV: $d")])
    @test_throws ArgumentError VeridianCollateral.is_business_day(short, d)
    @test calendar_call(valuation_calendar = short).outcome == :delivery   # negative control: inside the validity
end

@testset "an absent, unknown or other valuation calendar is named once (L-2)" begin
    # spec: 32d InputRejectionsNameEveryTerm (valuation_calendar), invalid_term
    res = calendar_call(terms = usd_terms(valuation_calendar = nothing), valuation_calendar = nothing)
    @test Set(res.rejections) == Set([RejectionItem(:missing_term, "valuation_calendar")])
    res = calendar_call(valuation_calendar = nothing)   # the terms name US_GOV, no such calendar is given
    @test Set(res.rejections) == Set([RejectionItem(:invalid_term, "valuation_calendar")])
    res = calendar_call(terms = usd_terms(valuation_calendar = "NOWHERE"))
    @test Set(res.rejections) == Set([RejectionItem(:invalid_term, "valuation_calendar")])
    @test calendar_named("NOWHERE", DEMO_CALENDARS) === nothing
    @test calendar_named(nothing, DEMO_CALENDARS) === nothing
    twice = [US_GOV, US_GOV]
    @test_throws ArgumentError calendar_named("US_GOV", twice)
end
