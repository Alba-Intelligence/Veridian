# Tests for VeridianCollateral: the variation margin check of spec 32b and the
# rejections of spec 32d, against the golden cases of
# docs/design/collateral-scenarios.md sections 3 to 5 and the ASSUMED additions
# G-28 to G-31. Run with:
#   julia --project=test test/runtests.jl
using Test
using VeridianCollateral
# Test-only: the priced demo book (book_exposure_tests.jl).
using VeridianIRSBook: demo_book, demo_market
using VeridianInstruments: present_value, USD
import VeridianCanonical as VC

include("helpers.jl")
include("golden_cases.jl")

@testset "VeridianCollateral" begin
    include("decimal_tests.jl")
    include("rounding_tests.jl")
    include("constructor_tests.jl")
    include("pool_tests.jl")
    include("golden_tests.jl")
    include("rejection_tests.jl")
    include("excluded_trades_tests.jl")
    include("exposure_tests.jl")
    include("book_exposure_tests.jl")
    include("invariant_tests.jl")
    include("two_way_tests.jl")
    include("negative_controls.jl")
    include("inputs_tests.jl")
    include("demo_tests.jl")
end
