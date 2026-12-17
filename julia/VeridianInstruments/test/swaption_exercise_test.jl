# Exercise of a European swaption with physical settlement (design: docs/design/composed-instruments.md,
# section 6 point 6). Included from runtests.jl after swaption_pricing_test.jl, so the fixtures
# there (make_swaption, swpt_underlying, swpt_error_message) are in scope.

# Physically settled swaption on a payer underlying, expiring 2028-01-04.
const EX_SWAPTION = make_swaption(underlying = swpt_underlying(pay_fixed))
const EX_EXPIRY = EX_SWAPTION.expiry_date

@testset "swaption exercise: physical settlement returns the underlying swap" begin
    out = VeridianInstruments.exercise(EX_SWAPTION, EX_EXPIRY)
    @test out isa OisSwap
    @test out === EX_SWAPTION.underlying
    @test out == EX_SWAPTION.underlying
end

@testset "swaption exercise: only on the expiry date" begin
    before = EX_EXPIRY - Day(1)
    after = EX_EXPIRY + Day(1)
    @test_throws ArgumentError VeridianInstruments.exercise(EX_SWAPTION, before)
    @test_throws ArgumentError VeridianInstruments.exercise(EX_SWAPTION, after)
    msg = swpt_error_message(() -> VeridianInstruments.exercise(EX_SWAPTION, before))
    @test occursin(string(before), msg) && occursin(string(EX_EXPIRY), msg)
    msg = swpt_error_message(() -> VeridianInstruments.exercise(EX_SWAPTION, after))
    @test occursin(string(after), msg) && occursin(string(EX_EXPIRY), msg)
end

@testset "swaption exercise: cash settlement is refused, naming the trade" begin
    cash_swaption = VeridianInstruments.Swaption(
        EX_SWAPTION.trade_id, EX_SWAPTION.effective_date, EX_SWAPTION.maturity_date,
        EX_SWAPTION.underlying, EX_EXPIRY, VeridianInstruments.cash
    )
    @test_throws ArgumentError VeridianInstruments.exercise(cash_swaption, EX_EXPIRY)
    msg = swpt_error_message(() -> VeridianInstruments.exercise(cash_swaption, EX_EXPIRY))
    @test occursin("cash settlement is not built", msg)
    @test occursin(EX_SWAPTION.trade_id, msg)
end

@testset "swaption exercise: the capability is no longer missing" begin
    @test isempty(missing_implementations())
end
