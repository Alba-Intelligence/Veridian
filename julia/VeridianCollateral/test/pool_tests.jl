# Pool valuation (32b section 4.1 of the scenarios note): lines, haircuts added,
# FX haircut on foreign cash only, concentration excess before the limit,
# rounding of the total once, and completeness of every line.

const POOL_EMPTY_PRICES = Dict{String, Decimal}()

@testset "a base currency cash line is its amount, with no haircut" begin
    # spec: 32b PoolLine.value_after_haircut, FxHaircutOnlyOnForeignCash
    pool = pool_valuation(
        [cash_holding("USD-CASH", "USD", "3000000.00")],
        demo_schedule(), POOL_EMPTY_PRICES, DEMO_FX, "USD", VALUATION_DATE
    )
    line = only(pool.lines)
    @test line.fx_haircut == 0
    @test line.fx_rate == 1
    @test is_complete(line)
    @test value_after_haircut(line) == dec("3000000.00")
    @test pool.pool_value == dec("3000000.00")
    @test pool.is_complete
end

@testset "foreign cash: FX haircut ADDED, FX rate applied (G-16)" begin
    # spec: 32b PoolLine.value_after_haircut (haircuts added, Q-05), FxHaircutOnlyOnForeignCash
    pool = pool_valuation(
        [cash_holding("EUR-CASH", "EUR", "2000000.00")],
        demo_schedule(), POOL_EMPTY_PRICES, DEMO_FX, "USD", VALUATION_DATE
    )
    line = only(pool.lines)
    @test line.fx_haircut == dec("0.08")
    @test line.fx_rate == dec("1.0850")
    @test value_after_haircut(line) == dec("1996400.00")
    @test pool.pool_value == dec("1996400.00")
end

@testset "security: market value is face x price / 100, then haircut (G-14)" begin
    # spec: 32b PoolLine.market_value, PoolLine.value_after_haircut
    holding = security_holding("UST-F", "UST F", "US Treasury", "2000000.00", MAT_UST_1_5Y)
    pool = pool_valuation([holding], demo_schedule(), Dict("UST-F" => dec("98.50")), DEMO_FX, "USD", VALUATION_DATE)
    line = only(pool.lines)
    @test line.eligible_line.haircut == dec("0.02")
    @test market_value(line) == dec("1970000.00")
    @test value_after_haircut(line) == dec("1930600.00")
    @test pool.pool_value == dec("1930600.00")
end

@testset "concentration: the excess is measured before the limit and listed (G-24)" begin
    # spec: 32b ConcentrationLimitApplied, ConcentrationGroupValue
    holdings = [
        cash_holding("USD-CASH", "USD", "1000000.00"),
        security_holding("IG-CORP", "IG corp", "investment-grade corporate bond", "1000000.00", MAT_IG),
    ]
    pool = pool_valuation(holdings, demo_schedule(), Dict("IG-CORP" => dec("100.00")), DEMO_FX, "USD", VALUATION_DATE)
    @test pool.value_before_limit == dec("1900000.00")
    check = only(pool.concentration_checks)
    @test check.concentration_group == "IG corporate"
    @test check.max_share == dec("0.25")
    @test check.group_value == dec("900000.00")
    @test check.cap == dec("475000.00")
    @test check.excess == dec("425000.00")
    @test pool.concentration_excess == dec("425000.00")
    @test pool.pool_value == dec("1475000.00")
end

@testset "concentration: no excess when the group is under its cap (G-15)" begin
    # spec: 32b ConcentrationLimitApplied
    holdings = [
        security_holding("UST-5-10", "UST 5-10 y", "US Treasury", "5000000.00", MAT_UST_5_10Y),
        security_holding("IG-CORP", "IG corp", "investment-grade corporate bond", "1000000.00", MAT_IG),
    ]
    prices = Dict("UST-5-10" => dec("101.25"), "IG-CORP" => dec("99.00"))
    pool = pool_valuation(holdings, demo_schedule(), prices, DEMO_FX, "USD", VALUATION_DATE)
    @test pool.concentration_excess == 0
    @test pool.pool_value == dec("5751000.00")
end

@testset "the total is rounded once, half-even, and the lines are not (G-23)" begin
    # spec: 32b PoolValueRoundedOnce, PoolValueFormula
    pool = pool_valuation(
        [cash_holding("JPY-CASH", "JPY", "50001250.00")],
        demo_schedule(), POOL_EMPTY_PRICES, DEMO_FX, "USD", VALUATION_DATE
    )
    @test pool.value_before_limit == dec("308207.705")
    @test pool.pool_value == dec("308207.70")
end

@testset "an empty inventory is a real zero" begin
    # spec: 32d AbsentInventoryNeverZero (an empty inventory is a real zero)
    pool = pool_valuation(CollateralHolding[], demo_schedule(), POOL_EMPTY_PRICES, DEMO_FX, "USD", VALUATION_DATE)
    @test isempty(pool.lines)
    @test pool.is_complete
    @test pool.pool_value == 0
end

@testset "a security without a price is incomplete: no total is summed over it (G-22)" begin
    # spec: 32d LineRejectionsNameTheAsset, PoolValuation (totals absent unless complete)
    holding = security_holding("UST-F", "UST F", "US Treasury", "1000000.00", MAT_UST_1_5Y)
    pool = pool_valuation([holding], demo_schedule(), POOL_EMPTY_PRICES, DEMO_FX, "USD", VALUATION_DATE)
    line = only(pool.lines)
    @test !is_complete(line)
    @test line.price === nothing
    @test value_after_haircut(line) === nothing
    @test !pool.is_complete
    @test pool.value_before_limit === nothing
    @test pool.pool_value === nothing
end

@testset "a currency without an FX rate is incomplete, never zero (G-21)" begin
    # spec: 32d LineRejectionsNameTheAsset, A-22
    pool = pool_valuation(
        [cash_holding("CHF-CASH", "CHF", "1000000.00")],
        demo_schedule(), POOL_EMPTY_PRICES, DEMO_FX, "USD", VALUATION_DATE
    )
    line = only(pool.lines)
    @test line.fx_rate === nothing
    @test !is_complete(line)
    @test pool.pool_value === nothing
end

@testset "an asset no line covers is ineligible, named by its line (G-20)" begin
    # spec: 32 OnlyScheduledAssetsCount, 32d LineRejectionsNameTheAsset
    holding = security_holding("ACME", "ACME common stock", "common stock", "10000.00", MAT_IG)
    pool = pool_valuation([holding], demo_schedule(), Dict("ACME" => dec("50.00")), DEMO_FX, "USD", VALUATION_DATE)
    line = only(pool.lines)
    @test line.eligible_line === nothing
    @test !is_complete(line)
    @test !pool.is_complete
end

@testset "a security with no maturity date is not matched to a band, and its maturity is unknown (G-41)" begin
    # spec: 32e PoolLine.maturity_known (holding_form = cash or maturity_date != null), 32 OnlyScheduledAssetsCount
    holding = CollateralHolding(
        asset_ref = "UST-X", description = "UST X", asset_class = "US Treasury", form = :security,
        currency = "USD", quantity = dec("1000000.00"), maturity_date = nothing
    )
    pool = pool_valuation([holding], demo_schedule(), Dict("UST-X" => dec("100.00")), DEMO_FX, "USD", VALUATION_DATE)
    line = only(pool.lines)
    @test line.eligible_line === nothing
    @test !maturity_known(line)
    @test !pool.is_complete
end

@testset "a base-currency line needs no FX rate: the rate table may be empty (G-40)" begin
    # spec: 32e PoolLine.is_complete (in_base_currency or fx_rate), BaseCurrencyNeedsNoRate
    pool = pool_valuation(
        [cash_holding("USD-CASH", "USD", "3000000.00")], demo_schedule(), POOL_EMPTY_PRICES,
        Dict{String, Decimal}(), "USD", VALUATION_DATE
    )
    @test pool.is_complete
    @test pool.pool_value == dec("3000000.00")
end

@testset "overlapping eligible lines: no line is chosen, the pool is incomplete (M3)" begin
    # spec: 32 OneLinePerAsset; the overlap is a named rejection (rejection_tests), never a throw
    overlapping = vcat(
        demo_lines(), [
            EligibleCollateralLine(
                line_ref = "UST dup", asset_class = "US Treasury", form = :security, currency = "USD",
                maturity_from_years = dec("0"), maturity_to_years = nothing, haircut = dec("0.01"),
            ),
        ]
    )
    holding = security_holding("UST-F", "UST F", "US Treasury", "1000000.00", MAT_UST_1_5Y)
    pool = pool_valuation(
        [holding], demo_schedule(lines = overlapping),
        Dict("UST-F" => dec("100.00")), DEMO_FX, "USD", VALUATION_DATE
    )
    @test only(pool.lines).eligible_line === nothing
    @test !pool.is_complete
end

@testset "negative holdings are not gated: the current result is documented (M4)" begin
    # OPEN: negative holdings are not gated by the spec (owner decision). The current
    # behaviour is kept: a negative quantity gives a negative value and the pool follows it.
    # The literal ConcentrationLimitApplied formula (32b) then gives an excess on an
    # empty group: the cap is 25% of a negative value, and 0 > cap, so the excess is
    # 0 - cap = 250,000.00. This is part of the same OPEN point; it is not corrected here.
    pool = pool_valuation(
        [cash_holding("USD-CASH", "USD", "-1000000.00")], demo_schedule(),
        POOL_EMPTY_PRICES, DEMO_FX, "USD", VALUATION_DATE
    )
    @test pool.is_complete
    @test pool.value_before_limit == dec("-1000000.00")
    @test pool.concentration_excess == dec("250000.00")
    @test pool.pool_value == dec("-1250000.00")
end

@testset "an unknown base currency gives no pool total, never a throw (M2)" begin
    # spec: 32b PoolValueRoundedOnce (the minor unit of the base currency must exist)
    pool = pool_valuation(
        [cash_holding("USD-CASH", "USD", "1.00")], demo_schedule(),
        POOL_EMPTY_PRICES, DEMO_FX, "XYZ", VALUATION_DATE
    )
    @test pool.pool_value === nothing
    @test !pool.is_complete
end

@testset "the pool is a pure function of its inputs" begin
    # spec: 32b CheckIsAPureFunction
    holdings = [cash_holding("EUR-CASH", "EUR", "2000000.00"), cash_holding("USD-CASH", "USD", "1.00")]
    a = pool_valuation(holdings, demo_schedule(), POOL_EMPTY_PRICES, DEMO_FX, "USD", VALUATION_DATE)
    b = pool_valuation(holdings, demo_schedule(), POOL_EMPTY_PRICES, DEMO_FX, "USD", VALUATION_DATE)
    @test a.pool_value == b.pool_value
    @test a.value_before_limit == b.value_before_limit
    @test a.lines == b.lines
end
