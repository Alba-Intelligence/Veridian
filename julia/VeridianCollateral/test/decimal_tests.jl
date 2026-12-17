# Decimal representation: exact rationals, parsed from text, never from Float64.

@testset "decimal: parsed exactly from text" begin
    # spec: 32 CsaTermsNeverDefaulted (no floating point in money)
    @test dec("499999.99") == big(49999999) // 100
    @test dec("-750000.00") == -750000
    @test dec("0.0067") == big(67) // 10000
    @test dec("1.0850") == big(1085) // 1000
    @test dec("50001250") == 50001250
    @test typeof(dec("1.5")) == Decimal
end

@testset "decimal: a Float64 is refused, never converted" begin
    # spec: 32 CsaTermsNeverDefaulted (no floating point in money)
    @test_throws ArgumentError dec(0.1)
    @test_throws ArgumentError dec(1.5)
    @test_throws ArgumentError dec("1.5e3")
    @test_throws ArgumentError dec("12,5")
    @test_throws ArgumentError dec("")
end

@testset "decimal: integers and rationals pass through exactly" begin
    @test dec(7) == 7
    @test dec(big(7) // 3) == big(7) // 3
    @test dec(-3) == -3
end

@testset "minor unit of the base currency" begin
    # spec: 32b PoolValueRoundedOnce (A-23: minor unit of the base currency)
    @test VeridianCollateral.minor_unit_digits("USD") == 2
    @test VeridianCollateral.minor_unit_digits("EUR") == 2
    @test VeridianCollateral.minor_unit_digits("JPY") == 0
    @test_throws ArgumentError VeridianCollateral.minor_unit_digits("XYZ")
end
