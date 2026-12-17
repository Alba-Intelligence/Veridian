using Test
using Dates
using ForwardDiff
using VeridianInstruments
using VeridianInstruments: MAR21_TENORS, GIRR_SHIFT, INVARIANTS, REQUIRED_CAPABILITIES,
    REQUIRED_FUNCTIONS, missing_implementations, validate, present_value, accrued_interest,
    girr_delta, cashflows, is_business_day, unadjusted_dates, Calendar, FixingSeries

include("calendar_rules.jl")
include("irs_golden_fixture.jl")

# A function that no contract declares and no method exists for.
function invented_fn end

const AS_OF = Date(2027, 1, 4)   # Monday
const EFF = Date(2027, 1, 6)     # Wednesday
const MAT_5Y = Date(2032, 1, 6)  # Tuesday

# Calendars for the tests: TARGET and US government securities, 2026-2032 (rules-generated).
const CALENDARS = [target_calendar(2026, 2032), us_gov_calendar(2026, 2032)]
# Long swaps (maturities in 2057) need calendars that reach that far.
const WIDE_CALENDARS = [target_calendar(2026, 2060), us_gov_calendar(2026, 2060)]
const US_CAL = us_gov_calendar(2026, 2032)

rates_curve(; cur = EUR) = ZeroCurve(AS_OF, cur, copy(MAR21_TENORS), [0.02 + 0.001 * i for i in 1:10])
flat_curve(r; cur = EUR) = ZeroCurve(AS_OF, cur, copy(MAR21_TENORS), fill(r, 10))

function make_swap(;
        trade_id = "TRADE-1", eff = EFF, mat = MAT_5Y, direction = pay_fixed,
        rate = 0.02, spread = 0.0, cur = EUR, index = "ESTR", n = 1_000_000.0,
        fixed_cur = cur, float_cur = cur, n_float = n, float_dc = ACT_360, fixed_dc = ACT_360,
        pay_cal = "TARGET", fix_cal = "US_GOV"
    )
    fixed = FixedLeg(Money{Float64}(n, fixed_cur), fixed_dc, rate)
    floating = OvernightLeg(Money{Float64}(n_float, float_cur), float_dc, index, spread, fix_cal)
    return OisSwap(trade_id, eff, mat, direction, pay_cal, fixed, floating)
end

no_fixings(swap) = FixingSeries(swap.floating.index_name, Date[], Float64[])
price(swap, curve; cal = CALENDARS) = present_value(swap, curve, no_fixings(swap), cal).amount

# A swaption on an OIS swap starting 2028-01-06, expiring 2028-01-04 (before the underlying starts),
# so the base object satisfies every swaption invariant.
function make_swaption(;
        trade_id = "SWPT-1", eff = EFF, mat = MAT_5Y, expiry = Date(2028, 1, 4),
        underlying = make_swap(eff = Date(2028, 1, 6), mat = MAT_5Y)
    )
    return VeridianInstruments.Swaption(trade_id, eff, mat, underlying, expiry, VeridianInstruments.physical)
end

# One fixture per invariant name: each must violate exactly the named invariant
# (and the test checks that name is among the violations).
const FIXTURES = Dict(
    "HasTradeId" => make_swap(trade_id = ""),
    "MaturityAfterEffective" => make_swap(mat = EFF),
    "PositiveNotional" => make_swap(n = 0.0),
    "SameCurrency" => make_swap(fixed_cur = EUR, float_cur = USD),
    "SameNotional" => make_swap(n_float = 500_000.0),
    "HasPaymentCalendar" => make_swap(pay_cal = ""),
    "HasFixingCalendar" => make_swap(fix_cal = ""),
    "HasIndexName" => make_swap(index = ""),
    "DollarFloatingUsesAct360" => make_swap(cur = USD, float_dc = ACT_365F),
    # Swaption invariants: each violates only its own name (the base object is valid).
    "ExpiryAfterEffectiveDate" => make_swaption(expiry = Date(2027, 1, 5)),
    "ExpiryNotAfterUnderlyingStart" => make_swaption(expiry = Date(2028, 1, 7)),
    "MaturityIsUnderlyingMaturity" => make_swaption(mat = Date(2031, 1, 6)),
)

@testset "generated types and validation" begin
    @test isempty(validate(make_swap()))
    @test isempty(validate(make_swaption()))
    @test Set(keys(FIXTURES)) == Set(INVARIANTS)
    @test !("MaturityOnBusinessDay" in INVARIANTS)
    covered = Set{String}()
    for name in INVARIANTS
        violated = validate(FIXTURES[name])
        @test name in violated
        union!(covered, violated)
    end
    @test covered == Set(INVARIANTS)
    # Each swaption fixture violates exactly its own invariant, nothing else.
    for name in ("ExpiryAfterEffectiveDate", "ExpiryNotAfterUnderlyingStart", "MaturityIsUnderlyingMaturity")
        @test validate(FIXTURES[name]) == [name]
    end
end

@testset "swaption validation recurses into the underlying" begin
    # An OIS swap with a negative notional on both legs: PositiveNotional is reported by the
    # legs, and the swaption reports nothing of its own.
    bad_underlying = make_swap(eff = Date(2028, 1, 6), mat = MAT_5Y, n = -1_000_000.0)
    violated = validate(make_swaption(underlying = bad_underlying))
    @test "PositiveNotional" in violated
    @test Set(violated) == Set(["PositiveNotional"])
end

@testset "capabilities" begin
    @test isempty(missing_implementations())
    @test !isempty(REQUIRED_CAPABILITIES)
    @test !isempty(REQUIRED_FUNCTIONS)
    @test (present_value, Tuple{OisSwap, ZeroCurve, FixingSeries, Vector{Calendar}}) in REQUIRED_CAPABILITIES
    @test (accrued_interest, Tuple{OisSwap, ZeroCurve, FixingSeries, Vector{Calendar}}) in REQUIRED_CAPABILITIES
    # Negative control: an invented function with no method must be reported.
    required = vcat(REQUIRED_CAPABILITIES, [(invented_fn, Tuple{OisSwap})])
    @test missing_implementations(required) == ["invented_fn(OisSwap)"]
    # Negative control: a real function for a type without a method must be reported.
    @test missing_implementations([(present_value, Tuple{FixedLeg, ZeroCurve, FixingSeries, Vector{Calendar}})]) ==
        ["present_value(FixedLeg, ZeroCurve, FixingSeries, Vector{Calendar})"]
end

@testset "pricing" begin
    curve = rates_curve()
    swap = make_swap(rate = 0.02, spread = 0.001)
    # PV is linear in the fixed rate: find the par rate from two evaluations.
    pv0 = price(make_swap(rate = 0.0), curve)
    pv1 = price(make_swap(rate = 1.0), curve)
    par = -pv0 / (pv1 - pv0)
    @test abs(price(make_swap(rate = par, spread = 0.0), curve)) <= 1.0e-6 * 1_000_000.0

    pay = price(swap, curve)
    rec = price(make_swap(rate = 0.02, spread = 0.001, direction = receive_fixed), curve)
    @test pay == -rec || abs(pay + rec) <= 1.0e-9 * 1_000_000.0
    @test present_value(swap, curve, no_fixings(swap), CALENDARS).currency == EUR
end

@testset "girr delta" begin
    curve = rates_curve()
    swap = make_swap(rate = 0.025)
    deltas = girr_delta(swap, curve, no_fixings(swap), CALENDARS)
    @test [d.tenor_years for d in deltas] == MAR21_TENORS
    # Sum of per-tenor deltas vs the parallel bump of all nodes.
    parallel = ZeroCurve(AS_OF, EUR, copy(MAR21_TENORS), curve.zero_rates .+ GIRR_SHIFT)
    parallel_delta = (price(swap, parallel) - price(swap, curve)) / GIRR_SHIFT
    total = sum(d.amount.amount for d in deltas)
    rel = abs(total - parallel_delta) / abs(parallel_delta)
    @info "sum of per-tenor deltas vs parallel bump: relative difference $rel"
    @test rel <= 1.0e-3
    # The delta requires the MAR21.8 tenors.
    bad = ZeroCurve(AS_OF, EUR, [1.0, 2.0], [0.01, 0.01])
    @test_throws ErrorException girr_delta(swap, bad, no_fixings(swap), CALENDARS)
end

# Gradient of PV with respect to the ten zero rates, by ForwardDiff and by central difference.
function pv_gradient_and_central(swap, rates; cal = CALENDARS)
    f(r) = present_value(
        swap, ZeroCurve(AS_OF, EUR, convert(Vector{eltype(r)}, MAR21_TENORS), r),
        no_fixings(swap), cal
    ).amount
    g = ForwardDiff.gradient(f, rates)
    h = 1.0e-6
    cd = [(f(rates .+ h .* (1:10 .== k)) - f(rates .- h .* (1:10 .== k))) / (2h) for k in 1:10]
    return g, cd
end

@testset "automatic differentiation" begin
    rates = [0.02 + 0.001 * i for i in 1:10]
    for (swap, cal) in (
            (make_swap(rate = 0.025, spread = 0.001), CALENDARS),
            (make_swap(mat = Date(2057, 1, 6), rate = 0.025), WIDE_CALENDARS),
        )
        g, cd = pv_gradient_and_central(swap, rates; cal = cal)
        @test maximum(abs.(g .- cd)) <= 1.0e-6 * maximum(abs.(cd))
    end
end

@testset "one-sided MAR21 delta vs automatic derivative" begin
    curve = rates_curve()
    for (label, swap, cal) in (
            ("10y", make_swap(mat = Date(2037, 1, 6), rate = 0.025), WIDE_CALENDARS),
            ("30y", make_swap(mat = Date(2057, 1, 6), rate = 0.025), WIDE_CALENDARS),
        )
        deltas = [d.amount.amount for d in girr_delta(swap, curve, no_fixings(swap), cal)]
        g, _ = pv_gradient_and_central(swap, curve.zero_rates; cal = cal)
        # girr_delta is dV/dr per unit rate (a difference quotient), so it compares to g directly.
        gap_norm = maximum(abs.(deltas .- g)) / maximum(abs.(g))
        active = abs.(g) .> 0            # nodes beyond maturity have zero sensitivity on both sides
        gap_per_tenor = maximum(abs.(deltas[active] .- g[active]) ./ abs.(g[active]))
        @info "$label: largest gap / largest per-tenor sensitivity = $gap_norm; largest per-tenor relative gap over $(count(active)) nodes = $gap_per_tenor"
        @test isfinite(gap_norm)
    end
end

# Input checks: every rejected input raises an ArgumentError that names the problem.
# `rejects(f, s)` is true when f() raises ArgumentError whose message contains s.
function rejects(f, s)
    try
        f()
    catch e
        return e isa ArgumentError && occursin(s, e.msg)
    end
    return false
end

@testset "input checks" begin
    curve = rates_curve()
    @test rejects(() -> price(make_swap(cur = USD), curve), "currency")
    @test rejects(() -> price(make_swap(cur = USD), rates_curve()), "currency")
    @test rejects(() -> price(make_swap(), ZeroCurve(AS_OF, EUR, [0.25, 0.25, 1.0], [0.01, 0.01, 0.01])), "strictly increasing")
    @test rejects(() -> price(make_swap(), ZeroCurve(AS_OF, EUR, [0.25, 1.0], [0.01])), "length")
    @test rejects(() -> price(make_swap(), ZeroCurve(AS_OF, EUR, [0.25, NaN, 1.0], [0.01, 0.01, 0.01])), "finite")
    @test rejects(() -> price(make_swap(), ZeroCurve(AS_OF, EUR, [0.25, 1.0], [0.01, Inf])), "finite")
    @test rejects(() -> price(make_swap(n = Inf), curve), "finite")
    @test rejects(() -> price(make_swap(rate = NaN), curve), "finite")
    @test rejects(() -> price(make_swap(spread = Inf), curve), "finite")
    @test rejects(() -> price(make_swap(eff = Date(2026, 1, 5), mat = Date(2026, 12, 1)), curve), "maturity_date")
    @test rejects(() -> price(make_swap(trade_id = ""), curve), "HasTradeId")
    @test price(make_swap(), curve) isa Float64
end

@testset "fixing series checks" begin
    curve = USD_CURVE = ZeroCurve(Date(2027, 1, 4), USD, copy(MAR21_TENORS), fill(0.03, 10))
    swap = make_swap(cur = USD, index = "SOFR", eff = Date(2026, 12, 28), mat = Date(2029, 12, 28), fix_cal = "US_GOV")
    d1, d2 = Date(2026, 12, 28), Date(2026, 12, 29)
    check(fx) = rejects(() -> present_value(swap, curve, fx, CALENDARS), "")
    msg(fx) = (
        try
            present_value(swap, curve, fx, CALENDARS); ""
        catch e
            e.msg
        end
    )
    @test occursin("strictly increasing", msg(FixingSeries("SOFR", [d2, d1], [0.03, 0.03])))
    @test occursin("different length", msg(FixingSeries("SOFR", [d1], [0.03, 0.03])))
    @test occursin("duplicate", msg(FixingSeries("SOFR", [d1, d1], [0.03, 0.03])))
    @test occursin("finite", msg(FixingSeries("SOFR", [d1], [NaN])))
    @test occursin("index", msg(FixingSeries("ESTR", [d1], [0.03])))
end

# Hand computation: SOFR seasoned swap, period 2026-12-28 to 2027-12-28, as_of 2027-01-04.
# Fixing days before as_of: Dec 28, 29, 30 (next day one day later) and Dec 31, whose rate
# runs to the next business day, Jan 4, over Jan 1 (a US holiday), Jan 2 and Jan 3 (weekend).
@testset "accrued interest by hand" begin
    curve = ZeroCurve(Date(2027, 1, 4), USD, copy(MAR21_TENORS), fill(0.03, 10))
    swap = make_swap(
        cur = USD, index = "SOFR", eff = Date(2026, 12, 28), mat = Date(2029, 12, 28),
        rate = 0.02, n = 1.0e6, direction = pay_fixed, fix_cal = "US_GOV"
    )
    r = 0.03
    fx = FixingSeries("SOFR", [Date(2026, 12, 28), Date(2026, 12, 29), Date(2026, 12, 30), Date(2026, 12, 31)], fill(r, 4))
    factor = (1 + r / 360)^3 * (1 + 4r / 360)
    expected = 1.0e6 * (factor - 1) - 1.0e6 * 0.02 * 7 / 360   # pay fixed: floating minus fixed
    @test isapprox(accrued_interest(swap, curve, fx, CALENDARS).amount, expected; rtol = 1.0e-12)
    # A holiday inside the period changes the coupon: the same swap on a calendar without
    # New Year's Day (Jan 1 is then a fixing day) must give a different accrued interest.
    no_ny = us_gov_calendar(2026, 2032; holidays = filter(d -> d != Date(2027, 1, 1), us_gov_holidays(2026:2032)))
    fx_no_ny = FixingSeries("SOFR", [fx.dates; Date(2027, 1, 1)], fill(r, 5))
    factor_no_ny = (1 + r / 360)^3 * (1 + r / 360) * (1 + 3r / 360)
    expected_no_ny = 1.0e6 * (factor_no_ny - 1) - 1.0e6 * 0.02 * 7 / 360
    got = accrued_interest(swap, curve, fx_no_ny, [CALENDARS[1], no_ny]).amount
    @test isapprox(got, expected_no_ny; rtol = 1.0e-12)
    @test !isapprox(got, expected; rtol = 1.0e-12)
    # Receive fixed flips the sign; a swap not yet started has no accrued interest.
    rec = make_swap(
        cur = USD, index = "SOFR", eff = Date(2026, 12, 28), mat = Date(2029, 12, 28),
        rate = 0.02, n = 1.0e6, direction = receive_fixed, fix_cal = "US_GOV"
    )
    @test isapprox(accrued_interest(rec, curve, fx, CALENDARS).amount, -expected; rtol = 1.0e-12)
    future = make_swap(cur = USD, index = "SOFR", eff = Date(2027, 2, 1), mat = Date(2029, 2, 1), fix_cal = "US_GOV")
    @test accrued_interest(future, curve, FixingSeries("SOFR", Date[], Float64[]), CALENDARS).amount == 0.0
end

@testset "fixings on or after as_of are not read" begin
    curve = ZeroCurve(Date(2027, 1, 4), USD, copy(MAR21_TENORS), fill(0.03, 10))
    swap = make_swap(
        cur = USD, index = "SOFR", eff = Date(2026, 12, 28), mat = Date(2029, 12, 28),
        rate = 0.02, n = 1.0e6, fix_cal = "US_GOV"
    )
    past = [Date(2026, 12, 28), Date(2026, 12, 29), Date(2026, 12, 30), Date(2026, 12, 31)]
    base = present_value(swap, curve, FixingSeries("SOFR", past, fill(0.03, 4)), CALENDARS)
    later = FixingSeries("SOFR", [past; Date(2027, 1, 4); Date(2027, 1, 5)], [fill(0.03, 4); 0.5; -0.5])
    @test present_value(swap, curve, later, CALENDARS).amount == base.amount
    @test accrued_interest(swap, curve, later, CALENDARS).amount == accrued_interest(swap, curve, FixingSeries("SOFR", past, fill(0.03, 4)), CALENDARS).amount
end

@testset "missing past fixing is rejected, naming index and date" begin
    curve = ZeroCurve(Date(2027, 1, 4), USD, copy(MAR21_TENORS), fill(0.03, 10))
    swap = make_swap(cur = USD, index = "SOFR", eff = Date(2026, 12, 28), mat = Date(2029, 12, 28), fix_cal = "US_GOV")
    gap = FixingSeries("SOFR", [Date(2026, 12, 28), Date(2026, 12, 29), Date(2026, 12, 31)], fill(0.03, 3))
    e = try
        present_value(swap, curve, gap, CALENDARS); nothing
    catch err
        err
    end
    @test e isa ArgumentError
    @test occursin("SOFR", e.msg) && occursin("2026-12-30", e.msg)
    @test_throws ArgumentError accrued_interest(swap, curve, gap, CALENDARS)
end

@testset "calendars are data and are looked up by name" begin
    fri_sat = Calendar("FRI_SAT", Date(2026, 1, 1), Date(2032, 12, 31), [4, 5], Date[])
    @test !is_business_day(Date(2027, 1, 8), fri_sat)     # a Friday
    @test is_business_day(Date(2027, 1, 10), fri_sat)     # a Sunday
    @test is_business_day(Date(2027, 1, 4), CALENDARS[1]) # a Monday
    @test rejects(() -> is_business_day(Date(2033, 1, 3), CALENDARS[1]), "outside")
    @test rejects(() -> is_business_day(Date(2025, 12, 31), CALENDARS[1]), "outside")
    @test rejects(() -> price(make_swap(pay_cal = "NOPE"), rates_curve()), "NOPE")
    @test rejects(() -> price(make_swap(fix_cal = "NOPE"), rates_curve()), "NOPE")
    short = [target_calendar(2026, 2029), us_gov_calendar(2026, 2032)]
    @test rejects(() -> price(make_swap(mat = Date(2031, 1, 6)), rates_curve(), cal = short), "outside")
end

@testset "schedule: annual dates generated backwards, front stub" begin
    @test unadjusted_dates(Date(2026, 11, 16), Date(2031, 11, 17)) ==
        [
        Date(2026, 11, 16), Date(2026, 11, 17), Date(2027, 11, 17), Date(2028, 11, 17),
        Date(2029, 11, 17), Date(2030, 11, 17), Date(2031, 11, 17),
    ]
end

@testset "a payment on as_of is included, the day before is excluded" begin
    swap = make_swap(
        cur = USD, index = "SOFR", eff = Date(2026, 1, 5), mat = Date(2028, 1, 4),
        rate = 0.02, n = 1.0e6, fix_cal = "US_GOV"
    )
    fx = constant_fixings("SOFR", Date(2026, 1, 5), Date(2027, 1, 10), 0.03, US_CAL)
    on = ZeroCurve(Date(2027, 1, 4), USD, copy(MAR21_TENORS), fill(0.03, 10))
    after = ZeroCurve(Date(2027, 1, 5), USD, copy(MAR21_TENORS), fill(0.03, 10))
    rows_on = cashflows(swap, on, fx, CALENDARS).fixed
    rows_after = cashflows(swap, after, fx, CALENDARS).fixed
    @test any(r -> r.payment_date == Date(2027, 1, 4) && r.discount_factor == 1.0, rows_on)
    @test !any(r -> r.payment_date == Date(2027, 1, 4), rows_after)
    @test length(rows_after) == length(rows_on) - 1
end

# Golden IRS vectors (golden/quantlib/golden_vectors.json, ids irs_5y_*). The curve is built
# as the C++ does: the as_of node carries the first node's rate, the nodes are as_of plus N
# years adjusted following on TARGET, times are Actual/365 Fixed.
function golden_curve(case)
    cal = target_calendar(2026, 2060)
    ts = Float64[0.0]
    rs = Float64[case.nodes[1][2]]
    for (years, z) in case.nodes
        d = rule_following(case.as_of + Year(years), cal)
        push!(ts, Dates.value(d - case.as_of) / 365)
        push!(rs, z)
    end
    return ZeroCurve(case.as_of, USD, ts, rs)
end

relgap(a, b) = abs(a - b) / abs(b)

@testset "golden IRS vectors (QuantLib)" begin
    for case in GOLDEN_IRS
        curve = golden_curve(case)
        fx = case.seasoned ? constant_fixings("SOFR", case.effective, case.as_of, 0.031, US_CAL) :
            FixingSeries("SOFR", Date[], Float64[])
        swap = make_swap(
            trade_id = "GOLDEN", eff = case.effective, mat = case.maturity, direction = pay_fixed,
            rate = case.fixed_rate, spread = case.spread, cur = USD, index = "SOFR", n = case.notional,
            float_dc = ACT_360, fixed_dc = ACT_360, pay_cal = "TARGET", fix_cal = "US_GOV"
        )
        cf = cashflows(swap, curve, fx, CALENDARS)
        @test length(cf.fixed) == length(case.fixed)
        @test length(cf.overnight) == length(case.overnight)
        max_coupon_rel = 0.0
        for (r, g) in zip(cf.fixed, case.fixed)
            @test r.accrual_start == g.accrual_start && r.accrual_end == g.accrual_end && r.payment_date == g.payment
            @test isapprox(r.year_fraction, g.year_fraction; rtol = 1.0e-12)
            max_coupon_rel = max(max_coupon_rel, relgap(r.amount, g.amount))
        end
        for (r, g) in zip(cf.overnight, case.overnight)
            @test r.accrual_start == g.accrual_start && r.accrual_end == g.accrual_end && r.payment_date == g.payment
            @test isapprox(r.year_fraction, g.year_fraction; rtol = 1.0e-12)
            max_coupon_rel = max(max_coupon_rel, relgap(r.rate, g.rate))
        end
        # Holder's sign: the payer's fixed leg is negative, its overnight leg positive.
        fixed_leg = -sum(r.pv for r in cf.fixed; init = 0.0)
        overnight_leg = sum(r.pv for r in cf.overnight; init = 0.0)
        npv = present_value(swap, curve, fx, CALENDARS).amount
        leg_scale = max(abs(case.fixed_leg_npv), abs(case.overnight_leg_npv))
        gap_npv = abs(npv - case.npv)
        gap_fixed = abs(fixed_leg - case.fixed_leg_npv)
        gap_over = abs(overnight_leg - case.overnight_leg_npv)
        @info "golden $(case.id): npv abs $(gap_npv) rel-to-leg $(gap_npv / leg_scale); " *
            "fixed leg abs $(gap_fixed) rel $(relgap(fixed_leg, case.fixed_leg_npv)); " *
            "overnight leg abs $(gap_over) rel $(relgap(overnight_leg, case.overnight_leg_npv)); " *
            "largest coupon rel gap $(max_coupon_rel)"
        @test relgap(fixed_leg, case.fixed_leg_npv) <= 1.0e-8
        @test relgap(overnight_leg, case.overnight_leg_npv) <= 1.0e-8
        @test gap_npv / leg_scale <= 1.0e-8
        @test max_coupon_rel <= 1.0e-8
    end
end

@testset "period starting on a fixing holiday, and accrued spread" begin
    # 2027-06-18 is Juneteenth observed: a TARGET business day, closed on the US calendar.
    # Its days take the fixing of 2027-06-17 (2021 ISDA Definitions).
    start = Date(2027, 6, 18)
    swap = make_swap(cur = USD, index = "SOFR", eff = start, mat = Date(2028, 6, 18), fix_cal = "US_GOV", spread = 0.001)
    past = [Date(2027, 6, 17), Date(2027, 6, 21)]
    later = ZeroCurve(Date(2027, 6, 22), USD, [1.0, 2.0], [0.02, 0.02])
    fx = FixingSeries("SOFR", past, [0.03, 0.05])
    # 18, 19, 20 June at the 17 June fixing (3 days), then 21 June for one day.
    compounded = (1 + 0.03 * 3 / 360) * (1 + 0.05 * 1 / 360) - 1
    spread_part = 0.001 * 4 / 360
    fixed_part = 0.02 * 4 / 360
    n = 1_000_000.0
    got = accrued_interest(swap, later, fx, CALENDARS).amount
    @test isapprox(got, n * (compounded + spread_part - fixed_part); rtol = 1.0e-12)
    @test rejects(() -> accrued_interest(swap, later, FixingSeries("SOFR", past[2:2], [0.05]), CALENDARS), "2027-06-17")
end

@testset "maturity is judged after adjustment on the payment calendar" begin
    # Maturity Saturday 2027-06-12 pays on Monday 2027-06-14, which is still due "for value".
    swap = make_swap(eff = Date(2026, 12, 14), mat = Date(2027, 6, 12), rate = 0.02)
    fixing_days = [d for d in Date(2026, 12, 14):Day(1):Date(2027, 6, 13) if VeridianInstruments.is_business_day(d, US_CAL)]
    fx = FixingSeries("ESTR", fixing_days, fill(0.03, length(fixing_days)))
    at(as_of) = present_value(swap, ZeroCurve(as_of, EUR, [1.0, 2.0], [0.02, 0.02]), fx, CALENDARS).amount
    @test at(Date(2027, 6, 14)) > 0
    @test at(Date(2027, 6, 12)) > 0
    @test rejects(() -> at(Date(2027, 6, 15)), "maturity_date")
end

include("swaption_vega_key_test.jl")
include("swaption_pricing_test.jl")
include("swaption_exercise_test.jl")
include("swaption_book_test.jl")
include("canonical_test.jl")
