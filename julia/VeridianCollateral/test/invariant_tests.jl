# The invariants of 32b and 32d checked over random but deterministic inputs
# (seeded generator, fixed seed). Each loop asserts one rule for every case. The
# pool and credit support invariants are re-derived here with the test's own
# arithmetic from the inputs, not by calling the code under test.

const MTA_CHOICES = [dec("0.00"), dec("250000.00"), dec("500000.00"), dec("505000.00")]
const UNIT_CHOICES = [dec("1.00"), dec("10000.00"), dec("25000.00")]
const AMOUNT_CHOICES = [dec("0"), dec("100000.00"), dec("1000000.00")]
const IA_CHOICES = [dec("0"), dec("100000.00"), dec("3000000.00")]

# One random margin call: exposure, terms (thresholds and independent amounts on
# both sides), holdings of four kinds, prices and FX rates. The EUR rate is withheld
# in one case in ten, so the rejections are exercised too.
function random_inputs(g::Lcg)
    exposure = rand_dec!(g, -300_000_000, 300_000_000)
    pick(choices) = choices[rand_int!(g, 1, length(choices))]
    terms = usd_terms(
        minimum_transfer_amount = pick(MTA_CHOICES),
        rounding_unit = pick(UNIT_CHOICES),
        csa_threshold_counterparty = pick(AMOUNT_CHOICES),
        csa_threshold_bank = pick(AMOUNT_CHOICES),
        independent_amount_counterparty = pick(IA_CHOICES),
        independent_amount_bank = pick(IA_CHOICES),
    )
    holdings = CollateralHolding[]
    prices = Dict{String, Decimal}()
    for k in 1:rand_int!(g, 0, 3)
        kind = rand_int!(g, 0, 3)
        amount = VeridianCollateral.format_amount(rand_dec!(g, 0, 300_000_000))
        if kind == 0
            push!(holdings, cash_holding("USD-$k", "USD", amount))
        elseif kind == 1
            push!(holdings, cash_holding("EUR-$k", "EUR", amount))
        elseif kind == 2
            push!(holdings, security_holding("UST-F-$k", "UST F", "US Treasury", amount, MAT_UST_1_5Y))
            prices["UST-F-$k"] = rand_dec!(g, 9000, 11000)
        else
            push!(holdings, security_holding("IG-$k", "IG corp", "investment-grade corporate bond", amount, MAT_IG))
            prices["IG-$k"] = rand_dec!(g, 9000, 11000)
        end
    end
    fx = rand_int!(g, 0, 9) == 0 ? Dict(k => v for (k, v) in DEMO_FX if k != "EUR") : DEMO_FX
    return exposure, terms, holdings, prices, fx
end

function run_random(g::Lcg)
    exposure, terms, holdings, prices, fx = random_inputs(g)
    membership = NettingSetMembership(trade_ids = Set(["T-1"]))
    inventory = CollateralInventory(holdings = holdings)
    res = call_margin(exposure, terms, demo_schedule(), membership, inventory, prices, fx, VALUATION_DATE)
    return (res = res, exposure = exposure, terms = terms, holdings = holdings, prices = prices, fx = fx)
end

# Re-derived value of one holding (A-17 to A-19, A-21), in the test's own arithmetic:
# cash is its amount, a security is face x price / 100; the haircut is 0 for cash,
# 2% for a Treasury, 10% for an investment-grade bond; the FX haircut 8% is added on
# cash not in USD; the FX rate is 1 for USD.
function rederived_value(h::CollateralHolding, price, fx_rate)
    market = h.asset_class == "cash" ? h.quantity : h.quantity * price / 100
    haircut = h.asset_class == "cash" ? dec("0") :
        h.asset_class == "US Treasury" ? dec("0.02") : dec("0.10")
    fx_haircut = h.asset_class == "cash" && h.currency != "USD" ? dec("0.08") : dec("0")
    return market * (1 - haircut - fx_haircut) * fx_rate
end

const RANDOM_CASES = 400
const SEED = UInt64(20261215)

@testset "invariants over $RANDOM_CASES seeded random cases" begin
    g = Lcg(SEED)
    seen = Dict{Symbol, Int}()
    for _ in 1:RANDOM_CASES
        c = run_random(g)
        res, terms, d = c.res, c.terms, nothing
        seen[res.outcome] = get(seen, res.outcome, 0) + 1
        unit = terms.rounding_unit
        mta = terms.minimum_transfer_amount
        d = res.difference

        # spec: 32b AmountIsMultipleOfRoundingUnit, CallAmountIsPositive
        if res.outcome in (:delivery, :return)
            @test res.amount !== nothing && res.amount > 0
            @test is_multiple_of(res.amount, unit)
        else
            @test res.amount === nothing
        end

        # spec: 32b DirectionFollowsDifference (delivery or return, never both)
        if res.outcome == :delivery
            @test d > 0
            # spec: 32b DeliveryRoundsUp
            @test res.amount >= d && res.amount < d + unit
        elseif res.outcome == :return
            @test d < 0
            # spec: 32b ReturnRoundsDown
            @test res.amount <= -d && res.amount > -d - unit
        end

        # spec: 32b NoCallBelowMinimumTransferAmount (MTA on the net D, before rounding)
        if res.outcome in (:delivery, :return)
            @test d >= mta || -d >= mta
        end
        if res.outcome == :no_call && d !== nothing
            @test d == 0 || abs(d) < mta || (d < 0 && -d < unit)
        end

        # spec: 32b TransferCoversRequirement (after the rounded transfer)
        if res.outcome == :delivery
            @test res.pool.pool_value + res.amount >= res.credit_support_amount
        elseif res.outcome == :return
            @test res.pool.pool_value - res.amount >= res.credit_support_amount
        end

        # spec: 32b DifferenceFormula, 32d NegativeRequirementRejected
        if d !== nothing
            @test d == res.credit_support_amount - res.pool.pool_value
        end
        if res.credit_support_amount !== nothing && res.credit_support_amount < 0
            @test !(res.outcome in (:delivery, :return))
        end

        # spec: 32d RejectionsNameTheItem, ComputedResultHasCompleteInputs
        if res.outcome == :rejected
            @test !isempty(res.rejections)
            @test all(i -> i.item != "", res.rejections)
        else
            @test isempty(res.rejections)
        end
    end
    # The generator reaches every outcome, so the loop is not vacuous.
    for o in (:delivery, :return, :no_call, :rejected)
        @test get(seen, o, 0) > 0
    end
end

@testset "independently re-derived: credit support, pool, rounding, concentration (32b)" begin
    # spec: 32b CreditSupportAmountFormula, PoolValueFormula, PoolValueRoundedOnce,
    #       ConcentrationLimitApplied, FxHaircutOnlyOnForeignCash (re-derived in the test)
    g = Lcg(SEED)
    checked = 0
    for _ in 1:RANDOM_CASES
        c = run_random(g)
        res, t, e = c.res, c.terms, c.exposure
        # CreditSupportAmountFormula, from the exposure and the terms alone.
        cp = e + t.independent_amount_counterparty - t.csa_threshold_counterparty
        bk = -e + t.independent_amount_bank - t.csa_threshold_bank
        r = max(cp, dec("0")) - max(bk, dec("0"))
        if res.credit_support_amount !== nothing
            @test res.credit_support_amount == r
        end
        res.pool === nothing && continue
        res.pool.is_complete || continue
        checked += 1
        # PoolValueFormula: the sum of the holdings' re-derived values.
        values = [rederived_value(h, get(c.prices, h.asset_ref, dec("0")), h.currency == "USD" ? dec("1") : c.fx[h.currency]) for h in c.holdings]
        before = sum(values; init = dec("0"))
        @test res.pool.value_before_limit == before
        # ConcentrationLimitApplied: the IG group against 25% of the value before the limit.
        ig = sum((v for (v, h) in zip(values, c.holdings) if h.asset_class == "investment-grade corporate bond"); init = dec("0"))
        excess = max(ig - dec("0.25") * before, dec("0"))
        @test res.pool.concentration_excess == excess
        # PoolValueRoundedOnce: the total rounded once to the cent, ties to even.
        @test res.pool.pool_value == round(BigInt, (before - excess) * 100, RoundNearest) // 100
        # FxHaircutOnlyOnForeignCash: the base currency and securities carry no FX haircut.
        for line in res.pool.lines
            if line.currency == "USD"
                @test line.fx_haircut == 0 && line.fx_rate == 1
            end
            if line.eligible_line !== nothing && line.eligible_line.form == :security
                @test line.fx_haircut == 0
            end
        end
    end
    @test checked > 100
end

@testset "ComputedResultHasCompleteInputs: a computed result had every input (32d)" begin
    # spec: 32d ComputedResultHasCompleteInputs, AbsentInventoryNeverZero
    g = Lcg(SEED)
    for _ in 1:RANDOM_CASES
        c = run_random(g)
        res = c.res
        if res.outcome != :rejected
            @test is_complete(c.terms)
            @test res.inventory !== nothing && res.membership !== nothing
            @test res.pool !== nothing && res.pool.is_complete
            @test res.netting_set_exposure !== nothing
        end
    end
end

@testset "the rule is a pure function of its inputs" begin
    # spec: 32b CheckIsAPureFunction
    for seed in (UInt64(1), UInt64(2), UInt64(3))
        a = run_random(Lcg(seed)).res
        b = run_random(Lcg(seed)).res
        @test a.outcome == b.outcome
        @test a.amount == b.amount
        @test a.difference == b.difference
        @test a.credit_support_amount == b.credit_support_amount
        @test a.rejections == b.rejections
        @test (a.pool === nothing) == (b.pool === nothing)
    end
end
