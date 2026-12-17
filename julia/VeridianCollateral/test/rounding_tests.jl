# Rounding helpers: round up or down to a multiple of the rounding unit, and
# half-even to the minor unit of the base currency (A-23). Exact rationals.

@testset "round up to a multiple (delivery)" begin
    # spec: 32b DeliveryRoundsUp (the smallest multiple at or above D)
    unit = dec("10000.00")
    @test round_up_to_multiple(dec("500000.00"), unit) == dec("500000.00")
    @test round_up_to_multiple(dec("500000.01"), unit) == dec("510000.00")
    @test round_up_to_multiple(dec("2456789.12"), unit) == dec("2460000.00")
    @test round_up_to_multiple(dec("37654321.09"), unit) == dec("37660000.00")
    @test round_up_to_multiple(dec("0.01"), unit) == dec("10000.00")
end

@testset "round down to a multiple (return)" begin
    # spec: 32b ReturnRoundsDown (the largest multiple at or below |D|)
    unit = dec("10000.00")
    @test round_down_to_multiple(dec("1456789.12"), unit) == dec("1450000.00")
    @test round_down_to_multiple(dec("2500000.00"), unit) == dec("2500000.00")
    @test round_down_to_multiple(dec("1234567.89"), unit) == dec("1230000.00")
    @test round_down_to_multiple(dec("1234.00"), unit) == dec("0.00")
    @test round_down_to_multiple(dec("0"), unit) == dec("0")
end

@testset "a multiple is recognised exactly" begin
    # spec: 32b AmountIsMultipleOfRoundingUnit
    @test is_multiple_of(dec("510000.00"), dec("10000.00"))
    @test !is_multiple_of(dec("510000.01"), dec("10000.00"))
    @test is_multiple_of(dec("0"), dec("10000.00"))
    @test is_multiple_of(dec("7.5"), dec("2.5"))
    @test !is_multiple_of(dec("7.6"), dec("2.5"))
end

@testset "a rounding unit not above zero is refused" begin
    # spec: 32 CsaTerms.is_complete (rounding_unit > 0), 32d G-27
    @test_throws ArgumentError round_up_to_multiple(dec("1"), dec("0"))
    @test_throws ArgumentError round_down_to_multiple(dec("1"), dec("-10000"))
    @test_throws ArgumentError is_multiple_of(dec("1"), dec("0"))
end

@testset "half-even to the minor unit (A-23)" begin
    # spec: 32b PoolValueRoundedOnce (G-23: 308,207.705 to 308,207.70)
    half_even = VeridianCollateral.round_half_even_to_minor_unit
    @test half_even(dec("308207.705"), "USD") == dec("308207.70")
    @test half_even(dec("308207.715"), "USD") == dec("308207.72")
    @test half_even(dec("308207.704"), "USD") == dec("308207.70")
    @test half_even(dec("308207.706"), "USD") == dec("308207.71")
    @test half_even(dec("-0.005"), "USD") == dec("0.00")
    @test half_even(dec("1234.5"), "JPY") == dec("1234")
    @test half_even(dec("1235.5"), "JPY") == dec("1236")
    @test half_even(dec("308207.705"), "USD") != dec("308207.71")
end
