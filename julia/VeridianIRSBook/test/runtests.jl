using Test
using Dates
using VeridianInstruments
using VeridianInstruments: MAR21_TENORS
using VeridianFRTB
using VeridianIRSBook

const AS_OF = Date(2026, 12, 15)
curve, fixings, calendars = demo_market(AS_OF)
const TARGET_CAL = only(filter(c -> c.name == "TARGET", calendars))
const USGOV_CAL = only(filter(c -> c.name == "US_GOV", calendars))

# The exception raised by f, or nothing when f returns.
function caught(f)
    try
        f()
    catch e
        return e
    end
    return nothing
end

function one_swap(; id = "S1", eff = AS_OF, years = 5, direction = pay_fixed, notional = 1.0e7,
        rate = 0.035, spread = 0.0, currency = USD)
    return ois_swap(trade_id = id, effective = eff, maturity = AS_OF + Year(years), direction = direction,
        notional = notional, rate = rate, spread = spread, currency = currency)
end

@testset "determinism" begin
    a = demo_book(50; as_of = AS_OF, seed = 1)
    @test length(a) == 50
    @test a == demo_book(50; as_of = AS_OF, seed = 1)
    @test a == demo_book(50; as_of = AS_OF)          # seed 1 is the default
    @test a != demo_book(50; as_of = AS_OF, seed = 2)
    @test [s.trade_id for s in a[1:2]] == ["T0001", "T0002"]
    @test a[50].trade_id == "T0050"
    # Fields of the first three trades, recorded from the first green run (seed 1).
    @test (a[1].effective_date, a[1].maturity_date, a[1].direction) ==
        (Date(2026, 12, 15), Date(2041, 12, 16), pay_fixed)
    @test (a[1].fixed.notional.amount, a[1].fixed.rate, a[1].floating.spread) == (3.9192854e7, 0.0322, 0.0)
    @test (a[2].effective_date, a[2].maturity_date, a[2].direction) ==
        (Date(2026, 8, 14), Date(2047, 12, 16), pay_fixed)
    @test (a[2].fixed.notional.amount, a[2].fixed.rate, a[2].floating.spread) == (3.4520091e7, 0.0419, 0.0)
    @test (a[3].effective_date, a[3].maturity_date, a[3].direction) ==
        (Date(2026, 12, 15), Date(2027, 12, 15), pay_fixed)
    @test (a[3].fixed.notional.amount, a[3].fixed.rate, a[3].floating.spread) == (3.0684872e7, 0.0357, 0.0)
end

@testset "demo book mix and ranges (1000 trades)" begin
    book = demo_book(1000; as_of = AS_OF, seed = 1)
    share(p) = count(p, book) / length(book)
    @test [s.trade_id for s in book] == ["T" * lpad(string(i), 4, '0') for i in 1:1000]
    @test all(s -> isempty(validate(s)), book)
    @test all(s -> s.fixed.notional.currency == USD && s.floating.notional.currency == USD, book)
    @test all(s -> s.fixed.notional.amount == s.floating.notional.amount, book)
    @test 0.15 <= share(s -> s.effective_date < AS_OF) <= 0.25
    @test 0.05 <= share(s -> s.effective_date > AS_OF) <= 0.15
    @test 0.05 <= share(s -> s.floating.spread > 0) <= 0.15
    @test all(s -> 0.0 <= s.floating.spread <= 30.0e-4, book)
    @test all(s -> 0.025 <= s.fixed.rate <= 0.045, book)
    @test all(s -> 1.0e6 <= s.fixed.notional.amount <= 5.0e7, book)
    @test 0.4 <= share(s -> s.direction == pay_fixed) <= 0.6
    @test any(s -> s.direction == receive_fixed, book)
    @test all(s -> AS_OF + Year(1) <= s.maturity_date <= AS_OF + Year(30) + Day(7), book)
    seasoned = filter(s -> s.effective_date < AS_OF, book)
    @test all(s -> AS_OF - Month(18) - Day(7) <= s.effective_date <= AS_OF - Month(1), seasoned)
    forward = filter(s -> s.effective_date > AS_OF, book)
    @test all(s -> s.effective_date <= AS_OF + Year(2) + Day(7), forward)
    @test all(s -> is_business_day(s.effective_date, TARGET_CAL) && is_business_day(s.effective_date, USGOV_CAL), book)
    @test all(s -> is_business_day(s.maturity_date, TARGET_CAL) && is_business_day(s.maturity_date, USGOV_CAL), book)
end

@testset "netting" begin
    s = one_swap(id = "N1")
    rev = one_swap(id = "N2", direction = receive_fixed)
    per = book_sensitivities([s, rev], curve, fixings, calendars)
    gross = sum(abs(x.amount.amount) for tr in per for x in tr)
    @test gross > 0
    net = net_sensitivities(per)
    @test all(p -> abs(last(p)) < 1.0e-6 * gross, net)
    charge = book_charge([s, rev], curve, fixings, calendars)
    @test abs(charge.charge) < 1.0e-6 * gross
end

@testset "net equals element-wise sum of per-trade sensitivities" begin
    book = demo_book(30; as_of = AS_OF, seed = 7)
    per = book_sensitivities(book, curve, fixings, calendars)
    net = net_sensitivities(per)
    @test [p.first for p in net] == collect(MAR21_TENORS)
    for k in eachindex(MAR21_TENORS)
        expected = sum(per[i][k].amount.amount for i in eachindex(per))
        @test isapprox(last(net[k]), expected; rtol = 1.0e-12, atol = 1.0e-9)
    end
end

@testset "one-swap charge equals the FRTB charge of its girr_delta" begin
    for s in (one_swap(id = "C1"), one_swap(id = "C2", eff = AS_OF - Month(6), years = 7, direction = receive_fixed,
            spread = 0.0015))
        d = girr_delta(s, curve, fixings, calendars)
        direct = girr_delta_charge([GirrBucket("USD", [x.tenor_years => x.amount.amount for x in d])])
        res = book_charge([s], curve, fixings, calendars)
        @test isapprox(res.charge, direct; rtol = 1.0e-12)
        @test res.charge == max(res.medium, res.high, res.low)
    end
end

@testset "linearity: a second identical trade doubles the charge" begin
    s = one_swap(id = "L1", years = 10, rate = 0.04)
    twin = one_swap(id = "L2", years = 10, rate = 0.04)
    one = book_charge([s], curve, fixings, calendars)
    two = book_charge([s, twin], curve, fixings, calendars)
    @test one.charge > 0
    @test isapprox(two.charge, 2 * one.charge; rtol = 1.0e-9)
end

@testset "rejections name the trade id" begin
    eur = one_swap(id = "TEUR-9", currency = EUR)
    e = caught(() -> book_sensitivities([eur], curve, fixings, calendars))
    @test e isa ArgumentError
    @test occursin("TEUR-9", sprint(showerror, e))
    e = caught(() -> book_charge([eur], curve, fixings, calendars))
    @test e isa ArgumentError
    @test occursin("TEUR-9", sprint(showerror, e))

    # A seasoned trade with no past fixings: the pricer's missing-fixing error, with its id.
    seasoned = one_swap(id = "TMISS", eff = AS_OF - Month(3))
    e = caught(() -> book_charge([one_swap(id = "OK"), seasoned], curve,
        FixingSeries("SOFR", Date[], Float64[]), calendars))
    @test e isa ArgumentError
    @test occursin("TMISS", sprint(showerror, e))
end

@testset "a book with more than one currency is rejected, naming the currency" begin
    e = caught(() -> book_charge([one_swap(id = "U1"), one_swap(id = "U2", currency = EUR)], curve, fixings, calendars))
    @test e isa ArgumentError
    @test occursin("EUR", sprint(showerror, e))
end

@testset "timing (printed, not asserted)" begin
    book = demo_book(1000; as_of = AS_OF, seed = 1)
    t0 = time()
    res = book_charge(book, curve, fixings, calendars)
    elapsed = time() - t0
    println("book_charge, 1000 swaps: ", round(elapsed; digits = 2), " s")
    println("demo_book(1000) scenarios: medium=", res.medium, " high=", res.high,
        " low=", res.low, " charge=", res.charge)
    @test res.charge > 0
end
