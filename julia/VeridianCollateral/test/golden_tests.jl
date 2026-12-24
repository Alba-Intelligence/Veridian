# Golden cases G-01 to G-42 (scenarios section 5): exact outcome, payer, amount, held
# and posted pool values, the collateral position B, concentration excess, R, D and
# the named rejections, all in Decimal. Tags name the rule or invariant of spec 32b /
# 32d / 32e that each case reproduces. G-07 changed under D-141 (a delivery by the
# bank, was a rejection); G-25 to G-27 and G-32 to G-41 are PROPOSED (pending the
# owner); G-28 to G-31 are ASSUMED additions of this audit.

const GOLDEN_RULE = Dict(
    "G-01" => "32b NoCollateralCallBelowMinimumTransferAmount",
    "G-02" => "32b DeliveryRoundsUp, NoCollateralCallBelowMinimumTransferAmount (edge)",
    "G-03" => "32b DeliveryRoundsUp",
    "G-04" => "32b DeliveryRoundsUp, PoolValueFormula",
    "G-05" => "32b ReturnRoundsDown",
    "G-06" => "32b ReturnRoundsDown, PoolValueFormula",
    "G-07" => "32b DeliveryOrReturnBySign, PayerFollowsDifference (D-141: the bank posts)",
    "G-08" => "32b NoCollateralCallBelowMinimumTransferAmount (D = 0)",
    "G-09" => "32b NoCollateralCallBelowMinimumTransferAmount (return below MTA)",
    "G-10" => "32b DeliveryRoundsUp (large exposure)",
    "G-11" => "32b CreditSupportAmountFormula (CSA threshold), DeliveryRoundsUp",
    "G-12" => "32b ReturnRoundsDown (full return, remainder held)",
    "G-13" => "32b PoolValueFormula (cash only)",
    "G-14" => "32b PoolLine.value_after_haircut, DeliveryRoundsUp",
    "G-15" => "32b ConcentrationLimitApplied (no excess), ReturnRoundsDown",
    "G-16" => "32b FxHaircutOnlyOnForeignCash, DeliveryRoundsUp",
    "G-17" => "32b FxHaircutOnlyOnForeignCash, ReturnRoundsDown (four assets)",
    "G-18" => "32b PoolLine.value_after_haircut, DeliveryRoundsUp",
    "G-19" => "32b NoCollateralCallBelowMinimumTransferAmount (haircut, just below MTA)",
    "G-20" => "32d RejectIncompleteInputs, LineRejectionsNameTheAsset (ineligible)",
    "G-21" => "32d LineRejectionsNameTheAsset (missing FX rate)",
    "G-22" => "32d LineRejectionsNameTheAsset (missing price)",
    "G-23" => "32e PoolValueRoundedOnce (half-even), DeliveryRoundsUp",
    "G-24" => "32e ConcentrationLimitApplied (excess listed), DeliveryRoundsUp",
    "G-25" => "PROPOSED: 32b NoCollateralCallBelowMinimumTransferAmount (negative R below the MTA)",
    "G-26" => "PROPOSED: 32b CollateralCallAmountIsPositive (return rounds to 0)",
    "G-27a" => "PROPOSED: 32d InputRejectionsNameEveryTerm (rounding unit missing)",
    "G-27b" => "PROPOSED: 32d InputRejectionsNameEveryTerm (rounding unit not above zero)",
    "G-28" => "ASSUMED: 32b CreditSupportAmountFormula (all four CSA amounts nonzero, both sides)",
    "G-29" => "ASSUMED: 32b CreditSupportAmountFormula (negative exposure, counterparty side)",
    "G-30" => "ASSUMED: 32e PoolValueRoundedOnce (total rounded once, not per line)",
    "G-31" => "ASSUMED: 32e PoolLine.value_after_haircut (haircuts added, not multiplied)",
    "G-32" => "PROPOSED: 32b DeliveryRoundsUp, PayerFollowsDifference (bank posts from nothing)",
    "G-33" => "PROPOSED: 32b ReturnRoundsDown, CollateralPositionFormula (counterparty returns)",
    "G-34" => "PROPOSED: 32b DeliveryOrReturnBySign (one net transfer)",
    "G-35" => "PROPOSED: 32e SameRulesBothSides (both pools, foreign cash on the posted side)",
    "G-36" => "PROPOSED: 32b NoCollateralCallBelowMinimumTransferAmount (bank side, D below MTA)",
    "G-37" => "PROPOSED: 32b CreditSupportAmountFormula (bank threshold and IA with R < 0)",
    "G-38" => "PROPOSED: 32d AbsentInventoryNeverZero (absent posted inventory)",
    "G-39" => "PROPOSED: 32b CollateralPositionFormula (empty posted inventory is 0)",
    "G-40" => "PROPOSED: 32e BaseCurrencyNeedsNoRate (USD needs no FX rate)",
    "G-41" => "ACCEPTED D-142: 32d LineRejectionsNameTheAsset (no maturity date: ineligible_asset, never missing_input)",
    "G-42" => "ACCEPTED D-142: 32d UnknownCurrencyNamed (base currency with no minor unit: invalid_term, unknown_currency)",
    "G-42b" => "ACCEPTED D-142: 32d UnknownCurrencyNamed (eligible collateral line in a currency with no minor unit)",
)

# A golden rejection: (reason, item, asset_ref) or, for invalid_term, (reason, item, asset_ref, sub_reason).
golden_item(t) = length(t) == 4 ? RejectionItem(t[1], t[2], t[3]; sub_reason = t[4]) : RejectionItem(t[1], t[2], t[3])

# The inputs of one golden case, run through the rule. An absent posted inventory
# (G-38) is passed as nothing.
function run_golden(c::GoldenCase)
    terms = usd_terms(; c.terms...)
    inventory_held = CollateralInventory(holdings = c.holdings)
    inventory_posted = c.posted_absent ? nothing : CollateralInventory(holdings = c.posted)
    membership = NettingSetMembership(trade_ids = Set(["T-1"]))
    schedule = demo_schedule(lines = c.lines === nothing ? demo_lines() : c.lines)
    return variation_margin_result(
        c.exposure, terms, schedule, membership, inventory_held, c.prices, DEMO_FX, VALUATION_DATE;
        inventory_posted = inventory_posted
    )
end

@testset "golden cases G-01 to G-42" begin
    for c in GOLDEN_CASES
        # spec tag per case: GOLDEN_RULE[id] names the rule, the testset name carries it
        @testset "spec: $(GOLDEN_RULE[c.id]), $(c.id)" begin
            res = run_golden(c)
            @test res.outcome == c.outcome
            @test res.amount == c.amount
            # the payer is given by the note for some cases; a collateral call has one, a no collateral call or rejection none
            c.payer !== nothing && @test res.payer == c.payer
            if c.outcome in (:delivery, :return)
                @test res.payer in (:counterparty, :bank)
            else
                @test res.payer === nothing
            end
            if c.pool_value !== nothing
                @test res.pool_held !== nothing
                @test res.pool_held.pool_value == c.pool_value
            end
            if c.posted_value !== nothing
                @test res.pool_posted !== nothing
                @test res.pool_posted.pool_value == c.posted_value
            end
            if c.position !== nothing
                @test res.collateral_position == c.position
            end
            if c.excess !== nothing
                @test res.pool_held.concentration_excess == c.excess
            end
            if c.credit_support !== nothing
                @test res.credit_support_amount == c.credit_support
            end
            if c.difference !== nothing
                @test res.difference == c.difference
            end
            expected = Set(golden_item(t) for t in c.rejections)
            @test res.rejections == expected
        end
    end
end

@testset "golden case G-07: the bank posts, rejection retired (D-141)" begin
    # spec: 32b DeliveryOrReturnBySign, 32d (bank_would_post retired), G-07
    res = run_golden(only(filter(c -> c.id == "G-07", GOLDEN_CASES)))
    @test res.outcome == :delivery
    @test res.payer == :bank
    @test isempty(res.rejections)
    @test !(:bank_would_post in VeridianCollateral.REJECTION_REASONS)
end

@testset "golden case G-38: the rejection names the absent posted inventory" begin
    # spec: 32d AbsentInventoryNeverZero, G-38
    res = run_golden(only(filter(c -> c.id == "G-38", GOLDEN_CASES)))
    @test res.pool_posted === nothing
    @test res.collateral_position === nothing
    @test res.payer === nothing
    @test res.amount === nothing
end

@testset "golden case G-40: a USD row in the rate table is ignored (no rate needed)" begin
    # spec: 32e BaseCurrencyNeedsNoRate (a rate row for the base currency is ignored), G-40
    c = only(filter(c -> c.id == "G-40", GOLDEN_CASES))
    terms = usd_terms(; c.terms...)
    membership = NettingSetMembership(trade_ids = Set(["T-1"]))
    schedule = demo_schedule()
    inventory = CollateralInventory(holdings = c.holdings)
    no_usd = variation_margin_result(c.exposure, terms, schedule, membership, inventory, c.prices, DEMO_FX, VALUATION_DATE)
    with_usd = variation_margin_result(
        c.exposure, terms, schedule, membership, inventory, c.prices,
        merge(DEMO_FX, Dict("USD" => dec("1.2000"))), VALUATION_DATE
    )
    @test no_usd.amount == dec("600000.00")
    # the result is compared field by field: VariationMarginResult has no value equality
    @test with_usd.outcome == no_usd.outcome
    @test with_usd.amount == no_usd.amount
    @test with_usd.payer == no_usd.payer
    @test with_usd.pool_held.pool_value == no_usd.pool_held.pool_value
    @test isempty(no_usd.rejections)
end

@testset "golden case G-41: the maturity date, once given, values the security (no collateral call)" begin
    # spec: 32d LineRejectionsNameTheAsset, 32e PoolLine.maturity_known; G-41 (with maturity 2029-12-15)
    holding = security_holding("UST-NOMAT", "UST no maturity", "US Treasury", "1000000.00", MAT_UST_1_5Y)
    res = variation_margin_result(
        dec("1000000.00"), usd_terms(), demo_schedule(), NettingSetMembership(trade_ids = Set(["T-1"])),
        CollateralInventory(holdings = [holding]), Dict("UST-NOMAT" => dec("99.00")), DEMO_FX, VALUATION_DATE
    )
    @test res.outcome == :no_collateral_call
    @test res.pool_held.pool_value == dec("970200.00")
    @test res.difference == dec("29800.00")
    @test isempty(res.rejections)
end

@testset "golden case G-41: no maturity date is never a missing_input (negative control, D-142)" begin
    # spec: 32d PlacedOnlyWithMaturity, LineRejectionsNameTheAsset
    res = run_golden(only(filter(c -> c.id == "G-41", GOLDEN_CASES)))
    @test res.outcome == :rejected
    @test !any(i -> i.reason == :missing_input, res.rejections)
    @test !any(i -> startswith(i.item, "maturity_date"), res.rejections)
end

@testset "golden cases G-42, G-42b: an unknown currency is invalid_term with sub-reason unknown_currency (D-142)" begin
    # spec: 32d UnknownCurrencyNamed, RejectionItem.sub_reason (only for invalid_term)
    for id in ("G-42", "G-42b")
        res = run_golden(only(filter(c -> c.id == id, GOLDEN_CASES)))
        @test res.outcome == :rejected
        @test res.amount === nothing
        @test res.payer === nothing
        @test res.rejections == Set([RejectionItem(:invalid_term, "currency XYZ", sub_reason = :unknown_currency)])
    end
end
