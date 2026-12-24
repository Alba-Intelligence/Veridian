# The record of a result at the storage boundary (audit of plan step 10: H-1, L-5). The intermediate pool
# figures (value before the limit, concentration excess, group value, excess) are display figures, rounded
# half-even to the minor unit of the base currency under a *_rounded name; the decision amounts are stored
# exactly. A rejected result keeps the exposure and the pools it computed.

usd(x) = VC.Money(x, "USD")
shown(x) = usd(VeridianCollateral.round_half_even_to_minor_unit(x, "USD"))

storage_call(holdings; exposure = dec("3000000.00"), prices = Dict{String, Decimal}(), terms = usd_terms()) = variation_margin_result(
    exposure, terms, demo_schedule(), NettingSetMembership(trade_ids = Set(["T-1"])),
    CollateralInventory(holdings = holdings), prices, DEMO_FX, VALUATION_DATE
)

@testset "a collateral call whose pool figures are not exact at 4 places is stored, rounded for display (H-1)" begin
    # spec: 32e PoolValuation (one rounding of the pool value, A-23); 32b VariationMarginResult
    # EUR cash 1,234,567.89 at 1.0850 with the FX haircut 8%: 1,232,345.667798 before the limit.
    res = storage_call([cash_holding("EUR-CASH", "EUR", "1234567.89")])
    @test res.outcome == :delivery
    @test res.pool_held.value_before_limit == dec("1232345.667798")
    @test !VeridianCollateral.exact_at(res.pool_held.value_before_limit, 4)   # the case the fix is for
    rec = result_record(res)
    @test rec.pool_held.value_before_limit_rounded == usd(dec("1232345.67"))
    @test rec.pool_held.concentration_excess_rounded == usd(dec("0"))
    @test rec.pool_held.pool_value == usd(dec("1232345.67"))
    @test rec.amount == usd(dec("1770000.00"))          # R 3,000,000.00 - B 1,232,345.67, rounded up to 10,000
    @test rec.difference == usd(res.difference)          # the decision amounts are exact
    @test !haskey(rec.pool_held, :value_before_limit)    # never an exact name on a rounded figure

    # An IG bond, face 1,234,567 at 99.123457, over its concentration limit of 25%.
    ig = security_holding("IG-1", "IG bond", "investment-grade corporate bond", "1234567", MAT_IG)
    res = storage_call([ig]; prices = Dict("IG-1" => dec("99.123457")))
    @test res.outcome == :delivery
    check = only(res.pool_held.concentration_checks)
    @test !VeridianCollateral.exact_at(check.group_value, 4)
    rec = result_record(res)
    c = only(rec.pool_held.concentration_checks)
    @test c.group_value_rounded == shown(check.group_value)
    @test c.excess_rounded == shown(check.excess)
    @test c.cap_rounded == shown(check.cap)
    @test !haskey(c, :group_value) && !haskey(c, :excess)
    @test rec.pool_held.value_before_limit_rounded == shown(res.pool_held.value_before_limit)
    @test rec.pool_held.concentration_excess_rounded == shown(res.pool_held.concentration_excess)
    @test rec.pool_held.pool_value == usd(res.pool_held.pool_value)
    @test rec.amount == usd(res.amount)
    back = result_from_record(rec)
    @test back.pool_held.value_before_limit_rounded == VeridianCollateral.round_half_even_to_minor_unit(res.pool_held.value_before_limit, "USD")
    @test only(back.pool_held.concentration_checks).excess_rounded == VeridianCollateral.round_half_even_to_minor_unit(check.excess, "USD")
end

@testset "a rejected result keeps the exposure and the pools it computed (L-5)" begin
    # spec: 32d RejectIncompleteInputs (ensures netting_set_exposure: e, pool_held, pool_posted)
    res = storage_call([cash_holding("USD-CASH", "USD", "1000000.00")]; terms = usd_terms(rounding_unit = nothing))
    @test res.outcome == :rejected
    rec = result_record(res)
    @test rec.netting_set_exposure == usd(dec("3000000.00"))
    @test rec.pool_held.pool_value == usd(dec("1000000.00"))
    @test haskey(rec, :pool_posted) && isempty(rec.pool_posted.lines)
    @test !haskey(rec, :amount) && !haskey(rec, :payer) && !haskey(rec, :credit_support_amount)
    back = result_from_record(rec)
    @test back.netting_set_exposure == dec("3000000.00")
    @test back.pool_held.pool_value == dec("1000000.00")
    # an incomplete pool keeps its lines and has no totals
    ust = security_holding("UST-F", "UST F", "US Treasury", "1000000.00", MAT_UST_1_5Y)
    rec = result_record(storage_call([ust]))
    @test rec.outcome == "rejected"
    @test only(rec.pool_held.lines).asset_ref == "UST-F"
    @test !haskey(rec.pool_held, :pool_value)
    # no amount is stored in a base currency with no minor unit (negative control of the rule above)
    rec = result_record(storage_call([cash_holding("USD-CASH", "USD", "1000000.00")]; terms = usd_terms(base_currency = "XYZ")))
    @test rec.outcome == "rejected"
    @test !haskey(rec, :netting_set_exposure) && !haskey(rec, :pool_held) && !haskey(rec, :pool_posted)
end
