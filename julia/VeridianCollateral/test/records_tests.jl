# Stored records of the variation margin result (TASK J5): the record of every golden case and
# of the demo sides, checked value by value. The default suite runs the record checks on ALL
# cases (no Arrow), and a representative set of Arrow write/read round trips (one per outcome
# and one demo side): each distinct record shape costs Arrow.jl a cold compile (about 10 to 40 s
# per shape in a fresh process). The full round trip of every case, and the cross-process check,
# are in records_roundtrip_full.jl (run with VERIDIAN_FULL_ROUNDTRIP=1).
import VeridianResults as VR

# A copy of a struct with some fields replaced (positional constructor, field order kept).
function with_struct(x; kw...)
    names = fieldnames(typeof(x))
    values = [haskey(kw, n) ? kw[n] : getfield(x, n) for n in names]
    return typeof(x)(values...)
end

# A copy of a schedule line with another haircut (EligibleCollateralLine has keyword constructors only).
function line_with_haircut(el::EligibleCollateralLine, haircut)
    return EligibleCollateralLine(
        line_ref = el.line_ref, asset_class = el.asset_class, form = el.form, currency = el.currency,
        maturity_from_years = el.maturity_from_years, maturity_to_years = el.maturity_to_years,
        haircut = haircut, concentration_group = el.concentration_group,
    )
end

# Stores `value` as the Arrow file of write_result and returns its bytes.
function arrow_bytes(value)::Vector{UInt8}
    io = IOBuffer()
    VR.write_result(io, value)
    return take!(io)
end

# Whether `f()` throws a StorageBoundaryError naming `field`.
function throws_naming(f, field::String)::Bool
    try
        f()
    catch e
        return e isa StorageBoundaryError && e.field == field
    end
    return false
end

# Every key of a nested record or list, at any depth.
function keys_deep(x)::Vector{Symbol}
    x isa NamedTuple && return vcat(collect(keys(x)), reduce(vcat, (keys_deep(v) for v in values(x)); init = Symbol[]))
    x isa AbstractVector && return reduce(vcat, (keys_deep(v) for v in x); init = Symbol[])
    return Symbol[]
end

# The demo results: the netting set exposure from the priced book, then collateral_call.
function demo_result(side::Symbol)
    inp = demo_inputs(side)
    pvs = priced_demo_book(VeridianCollateral.DEMO_TRADE_COUNT)
    exposure = netting_set_exposure(
        Dict{String, Decimal}(zip(pvs.ids, pvs.decs)), inp.membership, inp.trade_references,
        inp.netting_set_ref, inp.counterparty, inp.known_netting_sets
    ).exposure
    return collateral_call(
        exposure, inp.terms, inp.schedule, inp.membership, inp.inventory_held, inp.inventory_posted,
        inp.prices, inp.fx_rates, inp.valuation_date; agreement_ref = inp.agreement_ref,
        known_at = inp.known_at, recorded_at = inp.recorded_at, business_day = inp.business_day,
        trade_references = inp.trade_references, netting_set_ref = inp.netting_set_ref,
        counterparty = inp.counterparty, known_netting_sets = inp.known_netting_sets
    )
end

golden(id::String) = only(c for c in GOLDEN_CASES if c.id == id)

# The exact expected values of a result, as the record must give them back.
expected_amount(r::VariationMarginResult, field::Symbol) = r.outcome === :rejected ? nothing : getfield(r, field)

function expected_trades(r::VariationMarginResult)
    (r.outcome === :rejected || r.membership === nothing) && return nothing
    excluded = Set(e.trade_id for e in r.excluded_trades)
    return Int64(count(id -> !(id in excluded), r.membership.trade_ids))
end

# Every exact value of a stored and read-back result equals the original (computed results
# carry the amounts and the pools; a rejected result carries no amounts and no pools).
function check_values(r::VariationMarginResult, back::NamedTuple)
    @test back.outcome == r.outcome
    @test back.payer == (r.outcome === :rejected ? nothing : r.payer)
    @test back.trades == expected_trades(r)
    for field in (:netting_set_exposure, :credit_support_amount, :collateral_position, :difference, :amount)
        @test getproperty(back, field) == expected_amount(r, field)
    end
    @test back.rejections == sorted_rejections(r)
    @test back.excluded_trades == (r.outcome === :rejected ? nothing : r.excluded_trades)
    r.outcome === :rejected && return
    base = r.terms.base_currency
    for (side, pool) in ((:pool_held, r.pool_held), (:pool_posted, r.pool_posted))
        p, b = pool, getproperty(back, side)
        @test b.pool_value == p.pool_value
        @test b.value_before_limit == p.value_before_limit
        @test b.concentration_excess == p.concentration_excess
        @test length(b.lines) == length(p.lines)
        for (l, bl) in zip(p.lines, b.lines)
            @test bl.asset_ref == l.asset_ref
            @test bl.quantity == l.quantity
            @test bl.price == l.price
            @test bl.haircut == (l.eligible_line === nothing ? nothing : l.eligible_line.haircut)
            @test bl.fx_haircut == l.fx_haircut
            @test bl.fx_rate == l.fx_rate
            @test bl.value_after_haircut_rounded == round_half_even_to_minor_unit(value_after_haircut(l), base)
        end
        @test length(b.concentration_checks) == length(p.concentration_checks)
        for (c, bc) in zip(p.concentration_checks, b.concentration_checks)
            @test bc.concentration_group == c.concentration_group
            @test bc.max_share == c.max_share
            @test bc.group_value == c.group_value
            @test bc.cap_rounded == round_half_even_to_minor_unit(c.cap, base)
            @test bc.excess == c.excess
        end
    end
    return
end

# Stores r, reads it back through VeridianResults and checks every value; `again` is the same
# check run a second time, whose record and bytes must be identical (the hash is stable).
function check_round_trip(r::VariationMarginResult, again::VariationMarginResult)
    rec = result_record(r)
    bytes = arrow_bytes(rec)
    check_values(r, result_from_record(VR.read_result(bytes)))
    @test VC.result_hash(result_record(again)) == VC.result_hash(rec)
    @test arrow_bytes(result_record(again)) == bytes
    return bytes
end

# The record without Arrow: the values of the record, read back as the record gives them.
function check_record_values(r::VariationMarginResult, again::VariationMarginResult)
    rec = result_record(r)
    check_values(r, result_from_record(rec))
    @test VC.result_hash(result_record(again)) == VC.result_hash(rec)
    return rec
end

@testset "every golden case: the record gives back its exact values, the hash is stable" begin
    boundary = Dict{String, Tuple{String, Any}}()
    for c in GOLDEN_CASES
        r = run_golden(c)
        try
            check_record_values(r, run_golden(c))
        catch e
            e isa StorageBoundaryError || rethrow()
            boundary[c.id] = (e.field, e.value)
        end
    end
    # No golden case throws: the concentration cap of G-23 (61641541/800 = 77051.92625) is a
    # derived display figure, stored as cap_rounded (minor unit, half-even), and the exact cap
    # stays in the arithmetic.
    @test isempty(boundary)
    g23 = run_golden(golden("G-23"))
    exact_cap = only(g23.pool_held.concentration_checks).cap
    @test exact_cap == dec("61641541") / 800
    back23 = result_from_record(result_record(g23))
    @test back23.pool_held.concentration_checks[1].cap_rounded == round_half_even_to_minor_unit(exact_cap, "USD")
    @test back23.pool_held.concentration_checks[1].cap_rounded == dec("77051.93")
end

# The representative Arrow round trips (default suite): one case per outcome. G-14 is a delivery
# by the counterparty with pools; G-17 a return (same record shape as G-14, so it adds no compile);
# G-01 a no_collateral_call; G-42 a rejection with a sub-reason. Bank deliveries (G-35) and the demo sides
# are Arrow-checked in records_roundtrip_full.jl; their records are checked here without Arrow.
# Cold, each new record shape costs Arrow.jl a compile (G-14 about 95 s, G-01 about 43 s, G-42
# about 8 s in one fresh process), so this set is the fewest shapes that cover every outcome.
const REPRESENTATIVE_CASES = ("G-14", "G-17", "G-01", "G-42")

@testset "representative Arrow round trips: one case per outcome" begin
    outcomes = Set{Symbol}()
    for id in REPRESENTATIVE_CASES
        c = golden(id)
        r = run_golden(c)
        push!(outcomes, r.outcome)
        check_round_trip(r, run_golden(c))
    end
    @test outcomes == Set([:delivery, :return, :no_collateral_call, :rejected])
end

@testset "the demo side that posts: record values, without Arrow" begin
    r = demo_result(:post)
    check_record_values(r, demo_result(:post))
    @test r.outcome in (:delivery, :return, :no_collateral_call, :rejected)
end

@testset "the exposure node: trades and exposure, or the missing present values" begin
    inp = demo_inputs(:post)
    pvs = priced_demo_book(VeridianCollateral.DEMO_TRADE_COUNT)
    dict = Dict{String, Decimal}(zip(pvs.ids, pvs.decs))
    e = netting_set_exposure(dict, inp.membership, inp.trade_references, "NS-1", "CP-1", Set(["NS-1"]))
    rec = exposure_record(e; base_currency = "USD")
    @test rec.trades == Int64(VeridianCollateral.DEMO_TRADE_COUNT)
    @test rec.netting_set_exposure == VC.Money(e.exposure, "USD")
    @test !haskey(rec, :missing_present_values)

    partial = copy(dict)
    delete!(partial, "T0007")
    e2 = netting_set_exposure(partial, inp.membership, inp.trade_references, "NS-1", "CP-1", Set(["NS-1"]))
    rec2 = exposure_record(e2; base_currency = "USD")
    @test keys(rec2) == (:missing_present_values,)
    @test rec2.missing_present_values == ["T0007"]
end

@testset "an inexact amount throws StorageBoundaryError naming the field" begin
    r = run_golden(golden("G-03"))
    @test r.outcome == :delivery
    bad = dec(1) / 3
    @test throws_naming(() -> result_record(with_struct(r; netting_set_exposure = bad)), "netting_set_exposure")
    @test throws_naming(() -> result_record(with_struct(r; credit_support_amount = bad)), "credit_support_amount")
    @test throws_naming(() -> result_record(with_struct(r; collateral_position = bad)), "collateral_position")
    @test throws_naming(() -> result_record(with_struct(r; difference = bad)), "difference")
    @test throws_naming(() -> result_record(with_struct(r; amount = bad)), "amount")
    @test throws_naming(
        () -> exposure_record(
            (exposure = bad, trades = [1], missing = String[]); base_currency = "USD"
        ), "netting_set_exposure"
    )
    @test throws_naming(() -> result_record(with_struct(r; difference = dec("0.00001"))), "difference")
    @test result_record(with_struct(r; difference = dec("0.0001"))).difference == VC.Money(dec("0.0001"), "USD")
end

@testset "an inexact pool amount throws, naming the pool and the field" begin
    r = run_golden(golden("G-17"))
    p = r.pool_held
    bad = dec(1) / 3
    pool(; kw...) = with_struct(p; kw...)
    @test throws_naming(() -> result_record(with_struct(r; pool_held = pool(pool_value = bad))), "pool_held.pool_value")
    @test throws_naming(() -> result_record(with_struct(r; pool_held = pool(value_before_limit = bad))), "pool_held.value_before_limit")
    @test throws_naming(() -> result_record(with_struct(r; pool_held = pool(concentration_excess = bad))), "pool_held.concentration_excess")
    check = p.concentration_checks[1]
    with_check(; kw...) = pool(concentration_checks = [with_struct(check; kw...)])
    field(name) = "pool_held.concentration[$(check.concentration_group)].$name"
    @test throws_naming(() -> result_record(with_struct(r; pool_held = with_check(group_value = bad))), field("group_value"))
    @test throws_naming(() -> result_record(with_struct(r; pool_held = with_check(excess = bad))), field("excess"))
    line = p.lines[1]
    with_line(; kw...) = pool(lines = [with_struct(line; kw...); p.lines[2:end]])
    @test throws_naming(
        () -> result_record(with_struct(r; pool_held = with_line(quantity = bad))),
        "pool_held.lines[$(line.asset_ref)].quantity"
    )
end

@testset "an inexact rate throws; a rate exact at 6 decimals is stored" begin
    r = run_golden(golden("G-17"))
    line = first(l for l in r.pool_held.lines if l.eligible_line !== nothing && l.eligible_line.form == :security)
    function with_haircut(h)
        lines = [l === line ? with_struct(l; eligible_line = line_with_haircut(l.eligible_line, h)) : l for l in r.pool_held.lines]
        return with_struct(r; pool_held = with_struct(r.pool_held; lines = lines))
    end
    field = "pool_held.lines[$(line.asset_ref)].haircut"
    @test throws_naming(() -> result_record(with_haircut(dec("0.1234567"))), field)
    # A rate with 5 decimals is exact at 6 decimals: stored as units of 10^-6, never rounded.
    @test VeridianCollateral.stored_rate("x", dec("0.12345")).units == 123450
    @test_throws StorageBoundaryError VeridianCollateral.stored_rate("x", dec("0.1234567"))
end

@testset "a no_collateral_call has no amount and no payer" begin
    no_collateral_calls = [c for c in GOLDEN_CASES if c.outcome == :no_collateral_call]
    @test !isempty(no_collateral_calls)
    for c in no_collateral_calls
        rec = result_record(run_golden(c))
        @test !haskey(rec, :amount)
        @test !haskey(rec, :payer)
        @test rec.outcome == "no_collateral_call"
    end
end

@testset "a rejected result has no amounts and no pools" begin
    rejected = [c for c in GOLDEN_CASES if c.outcome == :rejected]
    @test !isempty(rejected)
    amounts = (
        :amount, :payer, :netting_set_exposure, :credit_support_amount, :collateral_position,
        :difference, :pool_held, :pool_posted, :excluded_trades,
    )
    for c in rejected
        rec = result_record(run_golden(c))
        @test rec.outcome == "rejected"
        @test !any(k -> haskey(rec, k), amounts)
        @test !isempty(rec.rejections)
    end
end

@testset "no known_at or recorded_at key, and collateral calls at different known_at give the same record" begin
    for c in GOLDEN_CASES
        rec = result_record(run_golden(c))
        @test !any(k -> k in (:known_at, :recorded_at), keys_deep(rec))
    end
    c = golden("G-03")
    r1 = run_golden(c)
    # The same collateral call with another known_at and recorded_at: the record must not change.
    terms = usd_terms(; c.terms...)
    r2 = collateral_call(
        c.exposure, terms, demo_schedule(lines = demo_lines()), NettingSetMembership(trade_ids = Set(["T-1"])),
        CollateralInventory(holdings = c.holdings), CollateralInventory(holdings = c.posted), c.prices,
        DEMO_FX, VALUATION_DATE; agreement_ref = AGREEMENT_REF, known_at = DateTime(2030, 1, 1, 9, 0),
        recorded_at = DateTime(2030, 1, 1, 9, 1), business_day = us_gov_business_day,
        trade_references = demo_trade_refs(), netting_set_ref = NETTING_SET_REF, counterparty = COUNTERPARTY,
        known_netting_sets = KNOWN_NETTING_SETS
    )
    @test r2.known_at != r1.known_at
    @test result_record(r1) == result_record(r2)
    @test VC.result_hash(result_record(r1)) == VC.result_hash(result_record(r2))
end
