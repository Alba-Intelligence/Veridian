# Swaption pricing (prototype, normal model). Included from runtests.jl, so the fixtures
# there (rates_curve, make_swap, make_swaption, no_fixings, rejects, CALENDARS, MAR21_TENORS,
# AS_OF, EFF, MAT_5Y) are in scope.

using VeridianInstruments: girr_vega, girr_curvature

const SWPT_CAL = CALENDARS
const SWPT_LOCAL_SIGMA = 0.01

# Forward-starting underlying: effective 2028-01-06, the expiry of make_swaption.
swpt_underlying(direction; rate = 0.02) = make_swap(
    eff = Date(2028, 1, 6), mat = MAT_5Y, direction = direction, rate = rate
)

swpt_volatility(sigma) = VeridianInstruments.NormalVolatility(sigma)

function swpt_value(swaption, sigma, curve)
    return present_value(swaption, swpt_volatility(sigma), curve, no_fixings(swaption.underlying), SWPT_CAL).amount
end

function swpt_total_delta(swaption, sigma, curve)
    deltas = girr_delta(swaption, swpt_volatility(sigma), curve, no_fixings(swaption.underlying), SWPT_CAL)
    return sum(d.amount.amount for d in deltas)
end

# Message of the ArgumentError raised by f(), or "" when f() raises none.
function swpt_error_message(f)
    try
        f()
    catch e
        return e isa ArgumentError ? e.msg : ""
    end
    return ""
end

@testset "swaption: standard normal cdf" begin
    @test VeridianInstruments.normal_cdf(0.0) == 0.5
    @test isapprox(VeridianInstruments.normal_cdf(1.0), 0.8413447460685429; atol = 1.0e-14)
    @test isapprox(VeridianInstruments.normal_cdf(-3.0), 0.0013498980316301035; rtol = 1.0e-12)
    # erfc(2) / 2 at the boundary between the series and the continued fraction
    @test isapprox(VeridianInstruments.normal_cdf(-2 * sqrt(2)), 0.002338867490523633; rtol = 1.0e-12)
    for x in (0.3, 1.7, 4.2)
        @test isapprox(VeridianInstruments.normal_cdf(x) + VeridianInstruments.normal_cdf(-x), 1.0; atol = 1.0e-15)
    end
end

@testset "swaption: payer minus receiver is the forward swap" begin
    curve = rates_curve()
    payer = make_swaption(underlying = swpt_underlying(pay_fixed))
    receiver = make_swaption(underlying = swpt_underlying(receive_fixed))
    pv_payer = present_value(payer.underlying, curve, no_fixings(payer.underlying), SWPT_CAL).amount
    @test abs(pv_payer) > 1000.0   # not a trivially zero check
    for sigma in (0.002, 0.01, 0.03)
        diff = swpt_value(payer, sigma, curve) - swpt_value(receiver, sigma, curve)
        @test isapprox(diff, pv_payer; rtol = 1.0e-6)
    end
end

@testset "swaption: value is positive, rises with sigma, tends to intrinsic" begin
    curve = rates_curve()
    payer = make_swaption(underlying = swpt_underlying(pay_fixed; rate = 0.02))
    pv_payer = present_value(payer.underlying, curve, no_fixings(payer.underlying), SWPT_CAL).amount
    @test pv_payer > 0                       # the payer is in the money at the forward
    sigmas = (0.001, 0.005, 0.01, 0.02)
    values = [swpt_value(payer, s, curve) for s in sigmas]
    @test all(v -> v > 0, values)
    @test issorted(values)
    @test isapprox(swpt_value(payer, 1.0e-8, curve), pv_payer; rtol = 1.0e-6, atol = 1.0e-6)
    receiver = make_swaption(underlying = swpt_underlying(receive_fixed; rate = 0.02))
    @test isapprox(swpt_value(receiver, 1.0e-8, curve), 0.0; atol = 1.0e-6)
    rec_values = [swpt_value(receiver, s, curve) for s in sigmas]
    @test issorted(rec_values)
end

@testset "swaption: delta follows the underlying deep in the money, vanishes far out" begin
    curve = rates_curve()
    under = swpt_underlying(pay_fixed; rate = 0.0)
    under_total = sum(d.amount.amount for d in girr_delta(under, curve, no_fixings(under), SWPT_CAL))
    itm = make_swaption(underlying = under)
    otm = make_swaption(underlying = swpt_underlying(pay_fixed; rate = 0.1))
    @test isapprox(swpt_total_delta(itm, 0.002, curve), under_total; rtol = 0.05)
    @test abs(swpt_total_delta(otm, 0.002, curve)) <= 1.0e-6 * abs(under_total)
    @test [d.tenor_years for d in girr_delta(itm, swpt_volatility(0.002), curve, no_fixings(under), SWPT_CAL)] ==
        MAR21_TENORS
end

@testset "swaption: analytic vega equals the finite-difference vega" begin
    curve = rates_curve()
    for (direction, rate) in ((pay_fixed, 0.02), (receive_fixed, 0.03))
        swaption = make_swaption(underlying = swpt_underlying(direction; rate = rate))
        for sigma in (0.005, 0.01, 0.02)
            h = 1.0e-6 * sigma
            dv_dsigma = (swpt_value(swaption, sigma + h, curve) - swpt_value(swaption, sigma - h, curve)) / (2h)
            vega = girr_vega(swaption, swpt_volatility(sigma), curve, no_fixings(swaption.underlying), SWPT_CAL)
            @test length(vega) == 1
            @test isapprox(vega[1].amount.amount, dv_dsigma * sigma; rtol = 1.0e-4)
            key = vega_key(swaption, curve.as_of)
            @test vega[1].option_maturity_years == key.option_maturity_years
            @test vega[1].residual_maturity_years == key.residual_maturity_years
        end
    end
end

@testset "swaption: curvature risk is non-negative, zero far out of the money" begin
    curve = rates_curve()
    fx = no_fixings(swpt_underlying(pay_fixed))
    swaption = make_swaption(underlying = swpt_underlying(pay_fixed; rate = 0.025))
    cvr = girr_curvature(swaption, swpt_volatility(SWPT_LOCAL_SIGMA), curve, fx, SWPT_CAL)
    @test cvr.amount >= 0
    @test cvr.currency == EUR
    far = make_swaption(underlying = swpt_underlying(pay_fixed; rate = 0.1))
    @test girr_curvature(far, swpt_volatility(1.0e-4), curve, fx, SWPT_CAL).amount == 0
end

@testset "swaption: no capability is missing once exercise is built" begin
    @test missing_implementations() == String[]
end

@testset "swaption: value differentiates in sigma (ForwardDiff) to the analytic vega" begin
    curve = rates_curve()
    swaption = make_swaption(underlying = swpt_underlying(pay_fixed; rate = 0.02))
    for sigma in (0.005, 0.01)
        ad = ForwardDiff.derivative(s -> swpt_value(swaption, s, curve), sigma)
        vega = girr_vega(swaption, swpt_volatility(sigma), curve, no_fixings(swaption.underlying), SWPT_CAL)
        @test isapprox(ad, vega[1].amount.amount / sigma; rtol = 1.0e-10)
    end
end

@testset "swaption: input checks" begin
    curve = rates_curve()
    fx = no_fixings(swpt_underlying(pay_fixed))
    swaption = make_swaption(underlying = swpt_underlying(pay_fixed))
    expired = make_swaption(underlying = swpt_underlying(pay_fixed), expiry = Date(2027, 1, 3))
    msg = swpt_error_message(() -> present_value(expired, swpt_volatility(0.01), curve, fx, SWPT_CAL))
    @test occursin("2027-01-03", msg) && occursin("2027-01-04", msg)
    on_as_of = make_swaption(underlying = swpt_underlying(pay_fixed), expiry = AS_OF)
    msg = swpt_error_message(() -> present_value(on_as_of, swpt_volatility(0.01), curve, fx, SWPT_CAL))
    @test occursin("2027-01-04", msg)
    @test rejects(() -> present_value(swaption, swpt_volatility(0.0), curve, fx, SWPT_CAL), "sigma")
    @test rejects(() -> present_value(swaption, swpt_volatility(-0.01), curve, fx, SWPT_CAL), "sigma")
end
