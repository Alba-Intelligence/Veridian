# Golden cases G-01 to G-31 (scenarios section 5 and the ASSUMED additions G-28
# to G-31): exact outcome, amount, pool value, concentration excess, R, D and the
# named rejections, all in Decimal. Tags name the rule or invariant of spec 32b /
# 32d that each case reproduces. G-25 to G-27 are PROPOSED (pending the owner);
# G-28 to G-31 are ASSUMED additions of this audit.

const GOLDEN_RULE = Dict(
    "G-01" => "32b NoCallBelowMinimumTransferAmount",
    "G-02" => "32b DeliveryRoundsUp, NoCallBelowMinimumTransferAmount (edge)",
    "G-03" => "32b DeliveryRoundsUp",
    "G-04" => "32b DeliveryRoundsUp, PoolValueFormula",
    "G-05" => "32b ReturnRoundsDown",
    "G-06" => "32b ReturnRoundsDown, PoolValueFormula",
    "G-07" => "32d RejectBankWouldPost, NegativeRequirementRejected",
    "G-08" => "32b NoCallBelowMinimumTransferAmount (D = 0)",
    "G-09" => "32b NoCallBelowMinimumTransferAmount (return below MTA)",
    "G-10" => "32b DeliveryRoundsUp (large exposure)",
    "G-11" => "32b CreditSupportAmountFormula (CSA threshold), DeliveryRoundsUp",
    "G-12" => "32b ReturnRoundsDown (full return, remainder held)",
    "G-13" => "32b PoolValueFormula (cash only)",
    "G-14" => "32b PoolLine.value_after_haircut, DeliveryRoundsUp",
    "G-15" => "32b ConcentrationLimitApplied (no excess), ReturnRoundsDown",
    "G-16" => "32b FxHaircutOnlyOnForeignCash, DeliveryRoundsUp",
    "G-17" => "32b FxHaircutOnlyOnForeignCash, ReturnRoundsDown (four assets)",
    "G-18" => "32b PoolLine.value_after_haircut, DeliveryRoundsUp",
    "G-19" => "32b NoCallBelowMinimumTransferAmount (haircut, just below MTA)",
    "G-20" => "32d RejectIncompleteInputs, LineRejectionsNameTheAsset (ineligible)",
    "G-21" => "32d LineRejectionsNameTheAsset (missing FX rate)",
    "G-22" => "32d LineRejectionsNameTheAsset (missing price)",
    "G-23" => "32b PoolValueRoundedOnce (half-even), DeliveryRoundsUp",
    "G-24" => "32b ConcentrationLimitApplied (excess listed), DeliveryRoundsUp",
    "G-25" => "PROPOSED: 32d NegativeRequirementRejected; 32b NoCallBelowMinimumTransferAmount",
    "G-26" => "PROPOSED: 32b CallAmountIsPositive (return rounds to 0)",
    "G-27a" => "PROPOSED: 32d InputRejectionsNameEveryTerm (rounding unit missing)",
    "G-27b" => "PROPOSED: 32d InputRejectionsNameEveryTerm (rounding unit not above zero)",
    "G-28" => "ASSUMED: 32b CreditSupportAmountFormula (all four CSA amounts nonzero, both sides)",
    "G-29" => "ASSUMED: 32b CreditSupportAmountFormula (negative exposure, counterparty side)",
    "G-30" => "ASSUMED: 32b PoolValueRoundedOnce (total rounded once, not per line)",
    "G-31" => "ASSUMED: 32b PoolLine.value_after_haircut (haircuts added, not multiplied)",
)

# The inputs of one golden case, run through the rule.
function run_golden(c::GoldenCase)
    terms = usd_terms(; c.terms...)
    inventory = CollateralInventory(holdings = c.holdings)
    membership = NettingSetMembership(trade_ids = Set(["T-1"]))
    schedule = demo_schedule(lines = c.lines === nothing ? demo_lines() : c.lines)
    return call_margin(c.exposure, terms, schedule, membership, inventory, c.prices, DEMO_FX, VALUATION_DATE)
end

@testset "golden cases G-01 to G-31" begin
    for c in GOLDEN_CASES
        # spec tag per case: GOLDEN_RULE[id] names the rule, the testset name carries it
        @testset "spec: $(GOLDEN_RULE[c.id]), $(c.id)" begin
            res = run_golden(c)
            @test res.outcome == c.outcome
            @test res.amount == c.amount
            if c.pool_value !== nothing
                @test res.pool !== nothing
                @test res.pool.pool_value == c.pool_value
            end
            if c.excess !== nothing
                @test res.pool.concentration_excess == c.excess
            end
            if c.credit_support !== nothing
                @test res.credit_support_amount == c.credit_support
            end
            if c.difference !== nothing
                @test res.difference == c.difference
            end
            expected = Set(RejectionItem(r, i, a) for (r, i, a) in c.rejections)
            @test res.rejections == expected
        end
    end
end

@testset "golden case G-07 names R in the rejection item" begin
    # spec: 32d RejectBankWouldPost, G-07
    res = run_golden(only(filter(c -> c.id == "G-07", GOLDEN_CASES)))
    item = only(res.rejections)
    @test item.reason == :bank_would_post
    @test item.item == "R = -750000.00"
    @test item.asset_ref === nothing
end
