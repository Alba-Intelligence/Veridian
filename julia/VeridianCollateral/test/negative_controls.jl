# Negative controls: deliberately wrong copies of the two-way rule must fail the golden
# cases and the grid of transfer invariants (two_way_tests.jl). The copies below are
# the decision step of 32b (steps 1 to 5, two pools) and the pool value (32e), each
# with one mutation; :none is the rule as written.
# M6: the copy with :none must equal the source on every golden case and every
# random case, so the copy cannot drift from the code under test.

# The rounding of the source, named here for the copies.
const round_half_even_to_minor_unit = VeridianCollateral.round_half_even_to_minor_unit

# Mutations of the decision (32b steps 1 to 5):
#   :none                    the rule as written
#   :round_wrong_way         a delivery rounded DOWN, a return rounded UP
#   :mta_after_rounding      the MTA tested on the rounded amount (Q-02 broken)
#   :b_held_plus_posted      B = V held + V posted (the posted side added, not netted)
#   :ignore_posted           B = V held (the posted inventory ignored)
#   :drop_*                  one CSA threshold or independent amount left out of R
# Returns (outcome, amount, payer), as collateral_call records them.
function decide_mutant(
        mutation::Symbol, exposure::Decimal, terms::CsaTerms, value_held::Decimal, value_posted::Decimal
    )
    ia_cp = mutation == :drop_ia_counterparty ? dec("0") : terms.independent_amount_counterparty
    t_cp = mutation == :drop_threshold_counterparty ? dec("0") : terms.csa_threshold_counterparty
    ia_bk = mutation == :drop_ia_bank ? dec("0") : terms.independent_amount_bank
    t_bk = mutation == :drop_threshold_bank ? dec("0") : terms.csa_threshold_bank
    owed_cp = exposure + ia_cp - t_cp
    owed_bk = -exposure + ia_bk - t_bk
    r = max(owed_cp, dec("0")) - max(owed_bk, dec("0"))
    b = if mutation == :b_held_plus_posted
        value_held + value_posted
    elseif mutation == :ignore_posted
        value_held
    else
        value_held - value_posted
    end
    d = r - b
    size = abs(d)
    unit = terms.rounding_unit
    mta = terms.minimum_transfer_amount
    same_sign = (d > 0 && r > 0) || (d < 0 && r < 0)
    rounded = if mutation == :round_wrong_way
        same_sign ? round_down_to_multiple(size, unit) : round_up_to_multiple(size, unit)
    else
        same_sign ? round_up_to_multiple(size, unit) : round_down_to_multiple(size, unit)
    end
    no_collateral_call = if mutation == :mta_after_rounding
        d == 0 || rounded < mta || rounded == 0
    else
        d == 0 || size < mta || rounded == 0
    end
    no_collateral_call && return (:no_collateral_call, nothing, nothing)
    payer = d > 0 ? :counterparty : :bank
    return (same_sign ? :delivery : :return, rounded, payer)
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

# The posted-side value of a golden case: 0 for an empty posted inventory (the default).
golden_value_posted(c::GoldenCase) = c.posted_value === nothing ? dec("0") : c.posted_value

# Golden cases whose decision (outcome, amount, and payer when the note gives one)
# differs under the mutation. Cases without a held pool value are not decided here.
function golden_mismatches_decide(mutation::Symbol)
    ids = String[]
    for c in GOLDEN_CASES
        (c.pool_value === nothing || c.posted_absent) && continue
        terms = usd_terms(; c.terms...)
        outcome, amount, payer = decide_mutant(mutation, c.exposure, terms, c.pool_value, golden_value_posted(c))
        ok = (outcome, amount) == (c.outcome, c.amount) && (c.payer === nothing || payer == c.payer)
        ok || push!(ids, c.id)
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
        c.posted_absent && continue
        res = run_golden(c)
        res.pool_held === nothing && continue
        res.pool_held.is_complete || continue
        @test decide_mutant(:none, c.exposure, usd_terms(; c.terms...), res.pool_held.pool_value, res.pool_posted.pool_value) ==
            (res.outcome, res.amount, res.payer)
        @test pool_mutant(:none, c) == res.pool_held.pool_value
    end
end

@testset "M6: the copy of the rule as written equals the source on random cases" begin
    # spec: 32b ComputeVariationMargin (the same check as above, on seeded random cases)
    g = Lcg(SEED)
    for _ in 1:RANDOM_CASES
        c = run_random(g)
        res = c.res
        (res.pool_held === nothing || res.pool_posted === nothing) && continue
        (res.pool_held.is_complete && res.pool_posted.is_complete) || continue
        @test decide_mutant(:none, c.exposure, c.terms, res.pool_held.pool_value, res.pool_posted.pool_value) ==
            (res.outcome, res.amount, res.payer)
    end
end

@testset "negative control: a delivery rounded down, a return rounded up, fails golden cases" begin
    # spec: 32b DeliveryRoundsUp, ReturnRoundsDown (G-03 and G-05 must fail)
    ids = golden_mismatches_decide(:round_wrong_way)
    @test "G-03" in ids
    @test "G-05" in ids
end

@testset "negative control: MTA tested after rounding fails golden cases" begin
    # spec: 32b NoCollateralCallBelowMinimumTransferAmount (MTA on the net D, before rounding, Q-02)
    ids = golden_mismatches_decide(:mta_after_rounding)
    @test "G-01" in ids
end

@testset "negative control: B = V held + V posted fails the two-way golden cases" begin
    # spec: 32b CollateralPositionFormula (B = V held - V posted, G-33 and G-34 must fail)
    ids = golden_mismatches_decide(:b_held_plus_posted)
    @test "G-33" in ids
    @test "G-35" in ids
end

@testset "negative control: ignoring the posted inventory fails the two-way golden cases" begin
    # spec: 32b CollateralPositionFormula, 32d AbsentInventoryNeverZero (G-33, G-36 must fail)
    ids = golden_mismatches_decide(:ignore_posted)
    @test "G-33" in ids
    @test "G-36" in ids
end

@testset "negative controls: dropping a CSA amount from R fails a golden case (M7)" begin
    # spec: 32b CreditSupportAmountFormula (all four CSA amounts enter R)
    # G-28 has all four amounts nonzero and both sides of R; G-29 the counterparty side.
    for m in (:drop_ia_counterparty, :drop_threshold_counterparty, :drop_ia_bank, :drop_threshold_bank)
        @test "G-28" in golden_mismatches_decide(m)
    end
    @test "G-29" in golden_mismatches_decide(:drop_ia_counterparty)
    @test "G-29" in golden_mismatches_decide(:drop_threshold_counterparty)
    @test "G-37" in golden_mismatches_decide(:drop_ia_bank)
end

@testset "negative controls: the pool rules fail a golden case (M7)" begin
    # spec: 32e PoolLine.value_after_haircut (haircuts added), FxHaircutOnlyOnForeignCash,
    #       PoolValueRoundedOnce (the total rounded once)
    @test "G-31" in golden_mismatches_pool(:multiplied)       # 8.92% instead of 9%
    @test "G-30" in golden_mismatches_pool(:per_line_rounding) # each line rounded first
    @test "G-14" in golden_mismatches_pool(:fx_on_securities)  # FX haircut on a Treasury
    @test "G-13" in golden_mismatches_pool(:fx_on_base_cash)   # FX haircut on the base currency
end

@testset "the rule as written passes every control (M7)" begin
    # spec: 32b, 32e (the controls above are not failing on the rule as written)
    @test isempty(golden_mismatches_pool(:none))
    @test isempty(golden_mismatches_decide(:none))
end

# The grid of two_way_tests.jl, run through the copy of the rule with one mutation: the
# spec invariants (written from the spec's R and B) must break for each wrong copy.
function grid_mutant_violations(mutation::Symbol)::Vector{String}
    out = String[]
    for c in grid_cases()
        terms = usd_terms(minimum_transfer_amount = c.m, rounding_unit = c.u)
        outcome, amount, payer = decide_mutant(mutation, c.e, terms, c.h, c.p)
        append!(out, transfer_violations(spec_credit_support(c.e), c.h - c.p, c.m, c.u, outcome, amount, payer))
    end
    return out
end

@testset "negative controls on the grid: each wrong copy breaks a spec invariant" begin
    # spec: 32b DeliveryRoundsUp, ReturnRoundsDown, CollateralPositionFormula, TransferCoversRequirement,
    #       NoCollateralCallBelowMinimumTransferAmount (the copies, not the rule as written, must break)
    @test isempty(grid_mutant_violations(:none))
    for m in (:round_wrong_way, :mta_after_rounding, :b_held_plus_posted, :ignore_posted)
        @test !isempty(grid_mutant_violations(m))
    end
end
