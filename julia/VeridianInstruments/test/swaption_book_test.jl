# A book of positions of mixed types (design: docs/design/composed-instruments.md, section 6 point 5).
# Included from runtests.jl after swaption_exercise_test.jl, so the fixtures of
# swaption_pricing_test.jl (rates_curve, make_swap, make_swaption, swpt_underlying,
# swpt_volatility, swpt_value, price, no_fixings, SWPT_CAL, SWPT_LOCAL_SIGMA) are in scope.

# The one call shape used for every position in the book. Defined here, in the test: the book
# needs no production code. The book is a Vector{Instrument}; each element dispatches once on its
# concrete type.
book_value_of(x::OisSwap, ctx) = present_value(x, ctx.curve, no_fixings(x), ctx.calendars)
book_value_of(x::VeridianInstruments.Swaption, ctx) =
    present_value(x, ctx.volatility, ctx.curve, no_fixings(x.underlying), ctx.calendars)

const BOOK_CTX = (
    curve = rates_curve(),
    volatility = swpt_volatility(SWPT_LOCAL_SIGMA),
    calendars = SWPT_CAL,
)
const BOOK_SWAP = make_swap(rate = 0.02)
const BOOK_SWAPTION = make_swaption(underlying = swpt_underlying(pay_fixed))
const BOOK = Instrument[BOOK_SWAP, BOOK_SWAPTION]

struct ProbeInstrument <: Instrument end

@testset "book: every position prices through one call shape" begin
    amounts = [book_value_of(x, BOOK_CTX) for x in BOOK]
    @test length(amounts) == length(BOOK)
    @test all(m -> m.currency == EUR, amounts)
    individually = price(BOOK_SWAP, BOOK_CTX.curve) +
        swpt_value(BOOK_SWAPTION, SWPT_LOCAL_SIGMA, BOOK_CTX.curve)
    @test isapprox(sum(m.amount for m in amounts), individually; rtol = 1.0e-12)
end

@testset "book: present_value is type stable for each position" begin
    fixings = no_fixings(BOOK_SWAP)
    @test (Test.@inferred present_value(BOOK_SWAP, BOOK_CTX.curve, fixings, SWPT_CAL)) isa Money
    @test (
        Test.@inferred present_value(
            BOOK_SWAPTION, BOOK_CTX.volatility, BOOK_CTX.curve,
            no_fixings(BOOK_SWAPTION.underlying), SWPT_CAL
        )
    ) isa Money
    @test eltype(BOOK) === Instrument
end

@testset "book: girr_delta is type stable for each position" begin
    fixings = no_fixings(BOOK_SWAP)
    @test (Test.@inferred girr_delta(BOOK_SWAP, BOOK_CTX.curve, fixings, SWPT_CAL)) isa Vector{<:TenorSensitivity}
    @test (
        Test.@inferred girr_delta(
            BOOK_SWAPTION, BOOK_CTX.volatility, BOOK_CTX.curve,
            no_fixings(BOOK_SWAPTION.underlying), SWPT_CAL
        )
    ) isa Vector{<:TenorSensitivity}
end

@testset "book: the swaption type is concrete and carries the GIRR capabilities" begin
    @test isconcretetype(VeridianInstruments.Swaption{OisSwap})
    caps_swaption = VeridianInstruments.capabilities(BOOK_SWAPTION)
    caps_swap = VeridianInstruments.capabilities(BOOK_SWAP)
    @test :GirrVegaCapability in caps_swaption
    @test :GirrCurvatureCapability in caps_swaption
    @test !(:GirrVegaCapability in caps_swap)
    @test !(:GirrCurvatureCapability in caps_swap)
    @test caps_swaption isa Tuple
    @test caps_swap isa Tuple
end

@testset "book: capabilities of an unknown instrument type raise MethodError" begin
    @test_throws MethodError VeridianInstruments.capabilities(ProbeInstrument)
    @test_throws MethodError VeridianInstruments.capabilities(ProbeInstrument())
end
