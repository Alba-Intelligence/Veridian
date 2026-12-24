# The ranges of the schedule terms and of the market inputs (audit of plan step 10: M-4, M-6, L-1, L-6).
# A haircut that leaves no value, a share outside [0, 1], a price or an FX rate not above zero, an asset listed
# twice: each is refused by name, never valued.

# One collateral call on the demo terms, with the schedule, the holdings and the prices given.
function range_call(; schedule = demo_schedule(), holdings = [cash_holding("USD-CASH", "USD", "1000000.00")], prices = Dict{String, Decimal}(), fx = DEMO_FX)
    return variation_margin_result(
        dec("3600000.00"), usd_terms(), schedule, NettingSetMembership(trade_ids = Set(["T-1"])),
        CollateralInventory(holdings = holdings), prices, fx, VALUATION_DATE
    )
end

# The demo lines with the line `ref` replaced by `f(line)`.
function lines_with(f, ref::AbstractString)
    return [l.line_ref == ref ? f(l) : l for l in demo_lines()]
end

function haircut_changed(l::EligibleCollateralLine, haircut::AbstractString)
    return EligibleCollateralLine(
        line_ref = l.line_ref, asset_class = l.asset_class, form = l.form, currency = l.currency,
        maturity_from_years = l.maturity_from_years, maturity_to_years = l.maturity_to_years,
        haircut = dec(haircut), concentration_group = l.concentration_group,
    )
end

@testset "a haircut outside [0, 1) is invalid_term naming the line (M-6)" begin
    # spec: 32 EligibleCollateralSchedule.is_complete (0 <= haircut, haircut + FX haircut < 1), 32d invalid_term
    for h in ("1", "1.5", "-0.01")
        res = range_call(schedule = demo_schedule(lines = lines_with(l -> haircut_changed(l, h), "UST 1 to 5 y")))
        @test res.outcome == :rejected
        @test RejectionItem(:invalid_term, "eligible_line.UST 1 to 5 y.haircut") in res.rejections
    end
    # a cash line whose haircut plus the FX haircut leaves no value
    res = range_call(schedule = demo_schedule(lines = lines_with(l -> haircut_changed(l, "0.95"), "EUR cash")))
    @test RejectionItem(:invalid_term, "eligible_line.EUR cash.haircut") in res.rejections
    # negative control: the bounds that leave a value are accepted (0, and just below 1 with the FX haircut)
    ok = range_call(schedule = demo_schedule(lines = lines_with(l -> haircut_changed(l, "0.91"), "EUR cash")))
    @test ok.outcome != :rejected
    ok = range_call(schedule = demo_schedule(lines = lines_with(l -> haircut_changed(l, "0.99"), "UST 1 to 5 y")))
    @test ok.outcome != :rejected
end

@testset "a negative FX haircut is invalid_term fx_haircut (M-6)" begin
    # spec: 32 EligibleCollateralSchedule.is_complete (fx_haircut >= 0), 32d invalid_term
    res = range_call(schedule = demo_schedule(fx_haircut = dec("-0.01")))
    @test res.outcome == :rejected
    @test RejectionItem(:invalid_term, "fx_haircut") in res.rejections
    @test range_call(schedule = demo_schedule(fx_haircut = dec("0"))).outcome != :rejected   # negative control
end

@testset "a concentration share outside [0, 1] is invalid_term naming the group (M-6)" begin
    # spec: 32 EligibleCollateralSchedule.is_complete (0 <= max_share <= 1), 32d invalid_term
    for s in ("1.5", "-0.1")
        res = range_call(schedule = demo_schedule(limits = [ConcentrationLimit("IG corporate", dec(s))]))
        @test res.outcome == :rejected
        @test RejectionItem(:invalid_term, "concentration_limit.IG corporate.max_share") in res.rejections
    end
    for s in ("0", "1")   # negative control: both ends are shares
        @test range_call(schedule = demo_schedule(limits = [ConcentrationLimit("IG corporate", dec(s))])).outcome != :rejected
    end
end

@testset "a price or an FX rate not above zero is refused by name (M-4)" begin
    # spec: 32 PricesAndRatesNeverDefaulted, 32d (a price or an FX rate not above zero is an input error)
    for v in ("0", "-98.50")
        e = try
            parse_prices("""{"valuation_date": "2026-12-15", "prices": {"UST-F": "$v"}}""")
        catch err
            err
        end
        @test e isa InputError && e.field == "prices.prices.UST-F"
        e = try
            parse_fx_rates("""{"valuation_date": "2026-12-15", "base_currency": "USD", "rates": {"EUR": "$v"}}""")
        catch err
            err
        end
        @test e isa InputError && e.field == "fx_rates.rates.EUR"
    end
    # the same rule when the dictionaries are passed directly
    ust = security_holding("UST-F", "UST F", "US Treasury", "1000000.00", MAT_UST_1_5Y)
    @test_throws ArgumentError range_call(holdings = [ust], prices = Dict("UST-F" => dec("0")))
    @test_throws ArgumentError range_call(fx = Dict("EUR" => dec("-1.0850")))
    # negative control: a positive price and rate are read
    @test parse_prices("""{"valuation_date": "2026-12-15", "prices": {"UST-F": "98.50"}}""").prices["UST-F"] == dec("98.50")
    @test range_call(holdings = [ust], prices = Dict("UST-F" => dec("98.50"))).outcome != :rejected
end

@testset "a cash line and a security line of one asset class and currency are a named overlap (L-1)" begin
    # spec: 32 OneLinePerAsset; 32d invalid_term "eligible_collateral_schedule.overlap.<line_ref>"
    cash = EligibleCollateralLine(line_ref = "cash A", asset_class = "A", form = :cash, currency = "USD", haircut = dec("0"))
    sec = EligibleCollateralLine(
        line_ref = "security A", asset_class = "A", form = :security, currency = "USD",
        maturity_from_years = dec("0"), maturity_to_years = dec("5"), haircut = dec("0.02"),
    )
    for lines in ([cash, sec], [sec, cash])
        @test validate_schedule(EligibleCollateralSchedule(lines = lines, fx_haircut = dec("0.08"))) == Set(
            [
                RejectionItem(:invalid_term, "eligible_collateral_schedule.overlap.cash A"),
                RejectionItem(:invalid_term, "eligible_collateral_schedule.overlap.security A"),
            ]
        )
    end
    # negative control: different asset classes do not overlap
    other = EligibleCollateralLine(line_ref = "cash B", asset_class = "B", form = :cash, currency = "USD", haircut = dec("0"))
    @test isempty(validate_schedule(EligibleCollateralSchedule(lines = [other, sec], fx_haircut = dec("0.08"))))
end

@testset "an asset listed twice in an inventory is refused, never counted twice (L-6)" begin
    # spec: 32 CollateralInventory (one holding per asset_ref)
    h = """{"asset_ref": "USD-CASH", "description": "USD cash", "asset_class": "cash", "form": "cash", "currency": "USD", "quantity": "100.00"}"""
    e = try
        parse_inventory("""{"holdings": [$h, $h]}"""; name = "collateral_inventory_posted")
    catch err
        err
    end
    @test e isa InputError && e.field == "collateral_inventory_posted.holdings[1].asset_ref"
    cash = cash_holding("USD-CASH", "USD", "100.00")
    @test_throws ArgumentError CollateralInventory(holdings = [cash, cash])
    @test length(parse_inventory("""{"holdings": [$h]}""").holdings) == 1   # negative control
end
