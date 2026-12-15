# MAR21.44: risk weights of the specified currencies and of the domestic currency
# may be divided by sqrt(2); other currencies are untouched; off by default.
@testset "Reduced risk weights (MAR21.44)" begin
    amounts = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 1.0e6, 0.0, 0.0, 0.0]   # 1,000,000 at 10y
    full = 0.011 * 1.0e6                                              # WS = 11,000
    charge(cur; kw...) = girr_delta_charge([full_bucket(cur, amounts)]; kw...)

    @test charge("USD") ≈ full                                        # default: off
    @test charge("USD"; reduce_specified = true) ≈ full / sqrt(2)     # specified currency
    @test charge("CHF"; reduce_specified = true) ≈ full               # not specified: unchanged
    @test charge("CHF"; reduce_specified = true, domestic_currency = "CHF") ≈ full / sqrt(2)
    for cur in ("EUR", "USD", "GBP", "AUD", "JPY", "SEK", "CAD")
        @test charge(cur; reduce_specified = true) ≈ full / sqrt(2)
    end
end
