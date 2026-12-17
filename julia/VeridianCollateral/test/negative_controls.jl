# Negative controls: deliberately wrong copies of the rule must fail the golden
# cases. The copies below are the decision step of 32b (steps 1 to 4) and the pool
# value (32b section 4.1), each with one mutation; :none is the rule as written.
# M6: the copy with :none must equal the source on every golden case and every
# random case, so the copy cannot drift from the code under test.

# The rounding of the source, named here for the copies.
const round_half_even_to_minor_unit = VeridianCollateral.round_half_even_to_minor_unit

# The decision of 32b steps 1 to 4, with one mutation applied to the CSA amounts or
# the rounding. Returns (outcome, amount), as margin_call records them.
function decide_mutant(mutation::Symbol, exposure::Decimal, terms::CsaTerms, pool_value::Decimal)
    ia_cp = mutation == :drop_ia_counterparty ? dec("0") : terms.independent_amount_counterparty
    t_cp = mutation == :drop_threshold_counterparty ? dec("0") : terms.csa_threshold_counterparty
    ia_bk = mutation == :drop_ia_bank ? dec("0") : terms.independent_amount_bank
    t_bk = mutation == :drop_threshold_bank ? dec("0") : terms.csa_threshold_bank
    owed_cp = exposure + ia_cp - t_cp
    owed_bk = -exposure + ia_bk - t_bk
    r = max(owed_cp, dec("0")) - max(owed_bk, dec("0"))
    d = r - pool_value
    size = abs(d)
    unit = terms.rounding_unit
    mta = terms.minimum_transfer_amount
    rounded = if d > 0 && mutation == :delivery_rounds_down
        round_down_to_multiple(d, unit)
    elseif d > 0
        round_up_to_multiple(d, unit)
    else
        round_down_to_multiple(size, unit)
    end
    no_call = if mutation == :mta_after_rounding
        d == 0 || rounded < mta || rounded == 0
    else
        d == 0 || size < mta || rounded == 0
    end
    no_call && return (:no_call, nothing)
    r < 0 && return (:rejected, nothing)
    return (d > 0 ? :delivery : :return, rounded)
end

# The pool value of a golden case under one mutation of the haircuts or the rounding.
# :none is the rule as written (haircuts added, FX haircut on foreign cash only,
# total rounded once). Returns nothing when a holding has no line.
function pool_mutant(mutation::Symbol, c::GoldenCase)
    schedule = demo_schedule(lines = c.lines === nothing ? demo_lines() : c.lines)
    values = Decimal[]
    for h in c.holdings
        line = eligible_line_for(schedule, h, VALUATION_DATE, "USD")
        line === nothing && return nothing
        base = h.currency == "USD"
        market = line.form == :cash ? h.quantity : h.quantity * c.prices[h.asset_ref] / 100
        fx_rate = base ? dec("1") : DEMO_FX[h.currency]
        foreign_cash = line.form == :cash && !base
        fx_haircut = if mutation == :fx_on_securities
            line.form == :security ? schedule.fx_haircut : (foreign_cash ? schedule.fx_haircut : dec("0"))
        elseif mutation == :fx_on_base_cash
            line.form == :cash ? schedule.fx_haircut : dec("0")
        else
            foreign_cash ? schedule.fx_haircut : dec("0")
        end
        value = if mutation == :multiplied
            market * (1 - line.haircut) * (1 - fx_haircut) * fx_rate
        else
            market * (1 - line.haircut - fx_haircut) * fx_rate
        end
        push!(values, value)
    end
    before = sum(values; init = dec("0"))
    ig = sum(
        (
            v for (v, h) in zip(values, c.holdings)
                if h.asset_class == "investment-grade corporate bond"
        ); init = dec("0")
    )
    excess = max(ig - dec("0.25") * before, dec("0"))
    if mutation == :per_line_rounding
        rounded_lines = sum((round_half_even_to_minor_unit(v, "USD") for v in values); init = dec("0"))
        return rounded_lines - round_half_even_to_minor_unit(excess, "USD")
    end
    return round_half_even_to_minor_unit(before - excess, "USD")
end

# Golden cases whose decision (outcome, amount) differs under the mutation.
function golden_mismatches_decide(mutation::Symbol)
    ids = String[]
    for c in GOLDEN_CASES
        c.pool_value === nothing && continue
        terms = usd_terms(; c.terms...)
        decide_mutant(mutation, c.exposure, terms, c.pool_value) == (c.outcome, c.amount) || push!(ids, c.id)
    end
    return ids
end

# Golden cases whose pool value differs under the mutation.
function golden_mismatches_pool(mutation::Symbol)
    ids = String[]
    for c in GOLDEN_CASES
        c.pool_value === nothing && continue
        pool_mutant(mutation, c) == c.pool_value || push!(ids, c.id)
    end
    return ids
end

@testset "M6: the copy of the rule as written equals the source on the golden cases" begin
    # spec: 32b ComputeVariationMargin (the copy is a control for the mutants, so it must not drift)
    for c in GOLDEN_CASES
        c.pool_value === nothing && continue
        res = run_golden(c)
        res.pool === nothing && continue
        res.pool.is_complete || continue
        @test decide_mutant(:none, c.exposure, usd_terms(; c.terms...), res.pool.pool_value) == (res.outcome, res.amount)
        @test pool_mutant(:none, c) == res.pool.pool_value
    end
end

@testset "M6: the copy of the rule as written equals the source on random cases" begin
    # spec: 32b ComputeVariationMargin (the same check as above, on 400 seeded cases)
    g = Lcg(SEED)
    for _ in 1:RANDOM_CASES
        c = run_random(g)
        res = c.res
        res.pool === nothing && continue
        res.pool.is_complete || continue
        @test decide_mutant(:none, c.exposure, c.terms, res.pool.pool_value) == (res.outcome, res.amount)
    end
end

@testset "negative control: delivery rounded down fails golden cases" begin
    # spec: 32b DeliveryRoundsUp (G-03 must fail)
    ids = golden_mismatches_decide(:delivery_rounds_down)
    @test "G-03" in ids
end

@testset "negative control: MTA tested after rounding fails golden cases" begin
    # spec: 32b NoCallBelowMinimumTransferAmount (MTA on the net D, before rounding, Q-02)
    ids = golden_mismatches_decide(:mta_after_rounding)
    @test "G-01" in ids
end

@testset "negative controls: dropping a CSA amount from R fails a golden case (M7)" begin
    # spec: 32b CreditSupportAmountFormula (all four CSA amounts enter R)
    # G-28 has all four amounts nonzero and both sides of R; G-29 the counterparty side.
    for m in (:drop_ia_counterparty, :drop_threshold_counterparty, :drop_ia_bank, :drop_threshold_bank)
        @test "G-28" in golden_mismatches_decide(m)
    end
    @test "G-29" in golden_mismatches_decide(:drop_ia_counterparty)
    @test "G-29" in golden_mismatches_decide(:drop_threshold_counterparty)
end

@testset "negative controls: the pool rules fail a golden case (M7)" begin
    # spec: 32b PoolLine.value_after_haircut (haircuts added), FxHaircutOnlyOnForeignCash,
    #       PoolValueRoundedOnce (the total rounded once)
    @test "G-31" in golden_mismatches_pool(:multiplied)       # 8.92% instead of 9%
    @test "G-30" in golden_mismatches_pool(:per_line_rounding) # each line rounded first
    @test "G-14" in golden_mismatches_pool(:fx_on_securities)  # FX haircut on a Treasury
    @test "G-13" in golden_mismatches_pool(:fx_on_base_cash)   # FX haircut on the base currency
end

@testset "the rule as written passes every pool control (M7)" begin
    # spec: 32b PoolValueFormula (the controls above are not failing on the rule as written)
    @test isempty(golden_mismatches_pool(:none))
    @test isempty(golden_mismatches_decide(:none))
end
