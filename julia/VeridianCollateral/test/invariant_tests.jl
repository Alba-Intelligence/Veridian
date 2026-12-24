# The invariants of 32b and 32d checked over random but deterministic inputs
# (seeded generator, fixed seed). Each loop asserts one rule for every case. The
# pool and credit support invariants are re-derived here with the test's own
# arithmetic from the inputs, not by calling the code under test. The two-way rule
# (D-141) is checked on the same cases with transfer_violations (two_way_tests.jl).

const MTA_CHOICES = [dec("0.00"), dec("250000.00"), dec("500000.00"), dec("505000.00")]
const UNIT_CHOICES = [dec("1.00"), dec("10000.00"), dec("25000.00")]
const AMOUNT_CHOICES = [dec("0"), dec("100000.00"), dec("1000000.00")]
const IA_CHOICES = [dec("0"), dec("100000.00"), dec("3000000.00")]

# Random holdings of one side: up to three, of four kinds (USD cash, EUR cash, a
# Treasury, an investment-grade bond). Returns the holdings and their prices.
function random_holdings!(g::Lcg, tag::String, prices::Dict{String, Decimal})
    holdings = CollateralHolding[]
    for k in 1:rand_int!(g, 0, 3)
        kind = rand_int!(g, 0, 3)
        amount = VeridianCollateral.format_amount(rand_dec!(g, 0, 300_000_000))
        if kind == 0
            push!(holdings, cash_holding("USD-$tag$k", "USD", amount))
        elseif kind == 1
            push!(holdings, cash_holding("EUR-$tag$k", "EUR", amount))
        elseif kind == 2
            push!(holdings, security_holding("UST-F-$tag$k", "UST F", "US Treasury", amount, MAT_UST_1_5Y))
            prices["UST-F-$tag$k"] = rand_dec!(g, 9000, 11000)
        else
            push!(holdings, security_holding("IG-$tag$k", "IG corp", "investment-grade corporate bond", amount, MAT_IG))
            prices["IG-$tag$k"] = rand_dec!(g, 9000, 11000)
        end
    end
    return holdings
end

# One random collateral call: exposure, terms (thresholds and independent amounts on
# both sides), holdings held and posted, prices and FX rates. The EUR rate is withheld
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
    prices = Dict{String, Decimal}()
    holdings = random_holdings!(g, "H", prices)
    posted = random_holdings!(g, "P", prices)
    fx = rand_int!(g, 0, 9) == 0 ? Dict(k => v for (k, v) in DEMO_FX if k != "EUR") : DEMO_FX
    return exposure, terms, holdings, posted, prices, fx
end

function run_random(g::Lcg)
    exposure, terms, holdings, posted, prices, fx = random_inputs(g)
    membership = NettingSetMembership(trade_ids = Set(["T-1"]))
    res = variation_margin_result(
        exposure, terms, demo_schedule(), membership, CollateralInventory(holdings = holdings),
        prices, fx, VALUATION_DATE; inventory_posted = CollateralInventory(holdings = posted)
    )
    return (
        res = res, exposure = exposure, terms = terms, holdings = holdings, posted = posted,
        prices = prices, fx = fx,
    )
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
        res, terms = c.res, c.terms
        seen[res.outcome] = get(seen, res.outcome, 0) + 1
        unit = terms.rounding_unit
        mta = terms.minimum_transfer_amount

        # spec: 32b AmountIsMultipleOfRoundingUnit, CollateralCallAmountIsPositive
        if res.outcome in (:delivery, :return)
            @test res.amount !== nothing && res.amount > 0
            @test is_multiple_of(res.amount, unit)
            @test res.payer in (:counterparty, :bank)
        else
            @test res.amount === nothing
            @test res.payer === nothing
        end

        if res.difference !== nothing
            d = res.difference
            r = res.credit_support_amount
            same_sign = (d > 0 && r > 0) || (d < 0 && r < 0)
            # spec: 32b DeliveryOrReturnBySign (delivery iff the signs of D and R agree)
            if res.outcome == :delivery
                @test same_sign
                # spec: 32b DeliveryRoundsUp
                @test res.amount >= abs(d) && res.amount < abs(d) + unit
            elseif res.outcome == :return
                @test !same_sign && d != 0
                # spec: 32b ReturnRoundsDown
                @test res.amount <= abs(d) && res.amount > abs(d) - unit
            end
            # spec: 32b PayerFollowsDifference
            if res.outcome in (:delivery, :return)
                @test res.payer == (d > 0 ? :counterparty : :bank)
            end
            # spec: 32b NoCollateralCallBelowMinimumTransferAmount (MTA on the net D, before rounding)
            if res.outcome in (:delivery, :return)
                @test abs(d) >= mta
            end
            if res.outcome == :no_collateral_call
                @test d == 0 || abs(d) < mta || (!same_sign && abs(d) < unit)
            end
        end

        # spec: 32b TransferCoversRequirement (after the rounded transfer)
        if res.outcome in (:delivery, :return) && res.collateral_position !== nothing
            b = res.collateral_position
            if res.payer == :counterparty
                @test (b + res.amount) >= res.credit_support_amount || res.outcome == :return
                @test (b + res.amount) <= res.credit_support_amount || res.outcome == :delivery
            else
                @test (b - res.amount) <= res.credit_support_amount || res.outcome == :return
                @test (b - res.amount) >= res.credit_support_amount || res.outcome == :delivery
            end
        end

        # spec: 32b DifferenceFormula, CollateralPositionFormula
        if res.difference !== nothing
            @test res.difference == res.credit_support_amount - res.collateral_position
        end

        # spec: 32d RejectionsNameTheItem
        if res.outcome == :rejected
            @test !isempty(res.rejections)
            @test all(i -> i.item != "", res.rejections)
        else
            @test isempty(res.rejections)
        end
    end
    # The generator reaches every outcome, so the loop is not vacuous.
    for o in (:delivery, :return, :no_collateral_call, :rejected)
        @test get(seen, o, 0) > 0
    end
end

@testset "independently re-derived: credit support, pools, rounding, concentration (32b, 32e)" begin
    # spec: 32b CreditSupportAmountFormula; 32e PoolValueFormula, PoolValueRoundedOnce,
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
        for (pool, holdings) in ((res.pool_held, c.holdings), (res.pool_posted, c.posted))
            (pool === nothing || !pool.is_complete) && continue
            checked += 1
            values = [
                rederived_value(h, get(c.prices, h.asset_ref, dec("0")), h.currency == "USD" ? dec("1") : c.fx[h.currency])
                    for h in holdings
            ]
            before = sum(values; init = dec("0"))
            @test pool.value_before_limit == before
            ig = sum((v for (v, h) in zip(values, holdings) if h.asset_class == "investment-grade corporate bond"); init = dec("0"))
            excess = max(ig - dec("0.25") * before, dec("0"))
            @test pool.concentration_excess == excess
            @test pool.pool_value == round(BigInt, (before - excess) * 100, RoundNearest) // 100
            for line in pool.lines
                if line.currency == "USD"
                    @test line.fx_haircut == 0 && line.fx_rate == 1
                end
                if line.eligible_line !== nothing && line.eligible_line.form == :security
                    @test line.fx_haircut == 0
                end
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
            @test res.inventory_held !== nothing && res.inventory_posted !== nothing
            @test res.membership !== nothing
            @test res.pool_held !== nothing && res.pool_held.is_complete
            @test res.pool_posted !== nothing && res.pool_posted.is_complete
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
        @test a.payer == b.payer
        @test a.difference == b.difference
        @test a.credit_support_amount == b.credit_support_amount
        @test a.rejections == b.rejections
        @test (a.pool_held === nothing) == (b.pool_held === nothing)
    end
end
