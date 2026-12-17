# Residual maturity of a rates instrument and the vega bucket key of a swaption
# (design: docs/design/composed-instruments.md, sections 4.2 and 6 point 3).

# A rates instrument with no residual_maturity_at method. The vega key must go through the
# underlying's required function, so a swaption on this type cannot be bucketed.
struct ProbeRates <: RatesInstrument end

function vk_ois(; eff = Date(2028, 1, 4), mat = Date(2033, 1, 4))
    fixed = FixedLeg(Money{Float64}(1.0e6, EUR), ACT_360, 0.02)
    floating = OvernightLeg(Money{Float64}(1.0e6, EUR), ACT_360, "ESTR", 0.0, "TARGET")
    return OisSwap("VK-UNDERLYING", eff, mat, pay_fixed, "TARGET", fixed, floating)
end

# A 1y-into-5y swaption as of 2027-01-04: expiry 2028-01-04, underlying starts after expiry.
const VK_AS_OF = Date(2027, 1, 4)
const VK_EXPIRY = Date(2028, 1, 4)

function vk_swaption(underlying)
    return VeridianInstruments.Swaption(
        "VK-SWAPTION", Date(2027, 1, 6), underlying.maturity_date,
        underlying, VK_EXPIRY, VeridianInstruments.physical
    )
end

# True when f() raises an ArgumentError whose message contains every string in parts.
function vk_rejects(f, parts...)
    try
        f()
    catch e
        return e isa ArgumentError && all(p -> occursin(p, e.msg), parts)
    end
    return false
end

@testset "residual maturity of an OIS swap" begin
    date = Date(2027, 1, 4)
    swap = vk_ois(eff = Date(2026, 1, 6), mat = Date(2032, 1, 4))   # 5 years after the date
    expected = Dates.value(Date(2032, 1, 4) - date) / 365            # ACT/365F, from the dates
    @test isapprox(residual_maturity_at(swap, date), expected; rtol = 1.0e-12)
    @test isapprox(residual_maturity_at(swap, date), 5.0; atol = 0.01)
    @test residual_maturity_at(swap, Date(2032, 1, 4)) == 0.0
    @test vk_rejects(() -> residual_maturity_at(swap, Date(2032, 1, 5)), "2032-01-05", "2032-01-04")
end

@testset "vega key of a swaption" begin
    swaption = vk_swaption(vk_ois())
    @test isempty(validate(swaption))
    key = vega_key(swaption, VK_AS_OF)
    @test keys(key) == (:option_maturity_years, :residual_maturity_years)
    @test isapprox(key.option_maturity_years, Dates.value(VK_EXPIRY - VK_AS_OF) / 365; rtol = 1.0e-12)
    @test isapprox(key.option_maturity_years, 1.0; atol = 0.01)
    @test key.residual_maturity_years == residual_maturity_at(swaption.underlying, VK_EXPIRY)
    @test isapprox(key.residual_maturity_years, 5.0; atol = 0.01)
    @test vk_rejects(() -> vega_key(swaption, Date(2028, 1, 5)), "2028-01-05", "2028-01-04")
end

@testset "vega key goes through the underlying's residual maturity" begin
    # Method-table check: the OIS swap has the method, a rates instrument without it does not.
    @test hasmethod(residual_maturity_at, Tuple{OisSwap, Date})
    @test !hasmethod(residual_maturity_at, Tuple{ProbeRates, Date})
    # Behaviour check: a swaption on the probe has no residual maturity, so no key.
    probe = VeridianInstruments.Swaption(
        "VK-PROBE", Date(2027, 1, 6), Date(2033, 1, 6),
        ProbeRates(), VK_EXPIRY, VeridianInstruments.physical
    )
    @test_throws MethodError vega_key(probe, VK_AS_OF)
end
