# The two-way variation margin rule (32b steps 1 to 5, D-141) on a grid of exact inputs.
# The spec invariants are written out here in the test's own arithmetic (transfer_violations),
# from the spec's R and B, never from the code under test. The four cases of step 4 are
# named explicitly. Included before negative_controls.jl, which mutates the same grid.

const GRID_EXPOSURES = [
    dec("-3000000.00"), dec("-1000000.00"), dec("-500000.00"), dec("-100000.00"), dec("0.00"),
    dec("499999.99"), dec("500000.00"), dec("1000000.00"), dec("1499999.99"), dec("2000000.00"),
    dec("3456789.12"),
]
const GRID_HELD = [dec("0.00"), dec("1000000.00"), dec("3000000.00"), dec("4000000.00")]
const GRID_POSTED = [dec("0.00"), dec("1000000.00"), dec("3000000.00")]
const GRID_MTA = [dec("0.00"), dec("250000.00"), dec("500000.00"), dec("505000.00")]
const GRID_UNIT = [dec("1.00"), dec("10000.00"), dec("25000.00")]

# One grid input: exposure E, held value, posted value, MTA, rounding unit.
grid_cases() = [
    (e = e, h = h, p = p, m = m, u = u)
        for e in GRID_EXPOSURES, h in GRID_HELD, p in GRID_POSTED, m in GRID_MTA, u in GRID_UNIT
]

# R of 32b step 1 with T = 0 and IA = 0 on both sides: R = E (the sign is the bank's side).
spec_credit_support(e::Decimal)::Decimal = max(e, dec("0")) - max(-e, dec("0"))

# The collateral call of one grid input, through the code under test (USD cash, demo schedule).
function grid_margin(c)
    terms = usd_terms(minimum_transfer_amount = c.m, rounding_unit = c.u)
    held = CollateralInventory(
        holdings = c.h == 0 ? CollateralHolding[] :
            [cash_holding("USD-HELD", "USD", VeridianCollateral.format_amount(c.h))]
    )
    posted = c.p == 0 ? EMPTY_POSTED :
        CollateralInventory(holdings = [cash_holding("USD-POSTED", "USD", VeridianCollateral.format_amount(c.p))])
    return variation_margin_result(
        c.e, terms, demo_schedule(), NettingSetMembership(trade_ids = Set(["T-1"])), held,
        Dict{String, Decimal}(), DEMO_FX, VALUATION_DATE; inventory_posted = posted
    )
end

# The spec invariants of 32b over one result, as the names of the ones it breaks. r and b
# are the spec's own R and B (B = V held - V posted); outcome, amount and payer are the
# result under test.
function transfer_violations(r::Decimal, b::Decimal, mta::Decimal, unit::Decimal, outcome::Symbol, amount, payer)::Vector{String}
    v = String[]
    d = r - b
    size = abs(d)
    same_sign = (d > 0 && r > 0) || (d < 0 && r < 0)
    if outcome == :no_collateral_call
        # NoCollateralCallBelowMinimumTransferAmount: no collateral call only when D = 0, |D| < MTA, or a return that rounds to 0
        (d == 0 || size < mta || (!same_sign && size < unit)) || push!(v, "NoCollateralCallBelowMinimumTransferAmount")
        amount === nothing || push!(v, "CollateralCallAmountIsPositive")
        payer === nothing || push!(v, "PayerFollowsDifference")
        return v
    end
    if !(outcome in (:delivery, :return)) || amount === nothing
        push!(v, "CollateralCallAmountIsPositive")
        return v
    end
    amount > 0 || push!(v, "CollateralCallAmountIsPositive")
    size >= mta || push!(v, "NoCollateralCallBelowMinimumTransferAmount")
    is_multiple_of(amount, unit) || push!(v, "AmountIsMultipleOfRoundingUnit")
    if outcome == :delivery
        (amount >= size && amount < size + unit) || push!(v, "DeliveryRoundsUp")
        same_sign || push!(v, "DeliveryOrReturnBySign")
    else
        (amount <= size && amount > size - unit) || push!(v, "ReturnRoundsDown")
        (!same_sign && d != 0) || push!(v, "DeliveryOrReturnBySign")
    end
    expected_payer = d > 0 ? :counterparty : :bank
    payer == expected_payer || push!(v, "PayerFollowsDifference")
    after_counterparty_pays = b + amount
    after_bank_pays = b - amount
    covers = if outcome == :delivery
        payer == :counterparty ? after_counterparty_pays >= r : after_bank_pays <= r
    else
        payer == :counterparty ? after_counterparty_pays <= r : after_bank_pays >= r
    end
    covers || push!(v, "TransferCoversRequirement")
    return v
end

@testset "two-way rule on a grid: every spec invariant of 32b holds (D-141)" begin
    # spec: 32b NoCollateralCallBelowMinimumTransferAmount, CollateralCallAmountIsPositive, AmountIsMultipleOfRoundingUnit,
    #       DeliveryRoundsUp, ReturnRoundsDown, DeliveryOrReturnBySign, PayerFollowsDifference,
    #       TransferCoversRequirement, CreditSupportAmountFormula, CollateralPositionFormula, DifferenceFormula
    failures = String[]
    seen = Set{Symbol}()
    for c in grid_cases()
        res = grid_margin(c)
        r = spec_credit_support(c.e)
        b = c.h - c.p
        push!(seen, res.outcome)
        res.credit_support_amount == r || push!(failures, "R $c")
        res.collateral_position == b || push!(failures, "B $c")
        res.difference == r - b || push!(failures, "D $c")
        for name in transfer_violations(r, b, c.m, c.u, res.outcome, res.amount, res.payer)
            push!(failures, "$name $c")
        end
    end
    @test isempty(failures)
    for o in (:delivery, :return, :no_collateral_call)
        @test o in seen
    end
end

@testset "the four cases of step 4: counterparty delivers, bank returns, bank delivers, counterparty returns" begin
    # spec: 32b ComputeVariationMargin step 4 (R and D signs), DeliveryOrReturnBySign, PayerFollowsDifference
    # (1) R > 0, D > 0: the counterparty delivers to the bank.
    a = grid_margin((e = dec("1000000.00"), h = dec("0.00"), p = dec("0.00"), m = dec("500000.00"), u = dec("10000.00")))
    @test (a.outcome, a.payer, a.amount) == (:delivery, :counterparty, dec("1000000.00"))
    # (2) R >= 0, D < 0: the bank returns held collateral it does not need (G-05 shape).
    b = grid_margin((e = dec("2000000.00"), h = dec("3456789.12"), p = dec("0.00"), m = dec("500000.00"), u = dec("10000.00")))
    @test (b.outcome, b.payer, b.amount) == (:return, :bank, dec("1450000.00"))
    # (3) R < 0, D < 0: the bank delivers (posts) to the counterparty (G-32 shape).
    c = grid_margin((e = dec("-2456789.12"), h = dec("0.00"), p = dec("0.00"), m = dec("500000.00"), u = dec("10000.00")))
    @test (c.outcome, c.payer, c.amount) == (:delivery, :bank, dec("2460000.00"))
    # (4) R <= 0, D > 0: the counterparty returns collateral the bank over-posted (G-33 shape).
    d = grid_margin((e = dec("-1000000.00"), h = dec("0.00"), p = dec("3000000.00"), m = dec("500000.00"), u = dec("10000.00")))
    @test (d.outcome, d.payer, d.amount) == (:return, :counterparty, dec("2000000.00"))
end

@testset "an empty netting set has exposure 0; a missing member present value is absent (step 5 input)" begin
    # spec: 32b VariationMargin netting_set_exposure_of (an empty set is a real zero), ExposureFromTheBanksSide
    empty_membership = NettingSetMembership(trade_ids = Set{String}())
    empty = netting_set_exposure(
        Dict{String, Decimal}(), empty_membership, demo_trade_refs(),
        NETTING_SET_REF, COUNTERPARTY, KNOWN_NETTING_SETS
    )
    @test empty.exposure == dec("0")
    @test isempty(empty.trades)
    @test isempty(empty.missing)
    membership = NettingSetMembership(trade_ids = Set(["T-1"]))
    missing = netting_set_exposure(
        Dict{String, Decimal}(), membership, demo_trade_refs(),
        NETTING_SET_REF, COUNTERPARTY, KNOWN_NETTING_SETS
    )
    @test missing.exposure === nothing
    @test missing.missing == ["T-1"]
end

@testset "a return that rounds below the MTA is still made (Q-03, D-142)" begin
    # spec: 32b NoCollateralCallBelowMinimumTransferAmount (MTA tested on D before rounding, Q-03 confirmed by the owner).
    # R = 1,000,000.00 > 0, B = 1,505,000.00, D = -505,000.00 = -|MTA|: |D| is not below the MTA, so the collateral call is
    # made; the return rounds DOWN to 500,000.00, which is below the MTA, and the collateral call is still made at 500,000.00.
    res = grid_margin((e = dec("1000000.00"), h = dec("1505000.00"), p = dec("0.00"), m = dec("505000.00"), u = dec("10000.00")))
    @test res.difference == dec("-505000.00")
    @test res.outcome == :return
    @test res.amount == dec("500000.00")
    @test res.amount < dec("505000.00")
    @test res.payer == :bank
end
