# The wording of the collateral call statement that the audit of 2026-12-24 found wrong or unclear
# (MED-1, MED-2, MED-4, LOW-1 to LOW-3), the rejected records that keep the exposure and the pools, the
# exposure record of a netting set with no trade in force, and the cross-check of the two stored
# exposures. Included by runtests.jl after vm_statement_tests.jl (vm_case, vm_render, cash).

# The demo terms of the receive side with some terms replaced.
function demo_terms_with(; kw...)
    t = VeridianReport.vm_demo_inputs(:receive; n = 20).terms
    fields = Dict{Symbol, Any}(f => getfield(t, f) for f in fieldnames(CsaTerms))
    merge!(fields, Dict(kw))
    return CsaTerms(; fields...)
end

@testset "statement: |D| below the minimum transfer amount is shown exactly (MED-1)" begin
    # |D| = 499,999.9960 would show as 500,000.00 at the cent, the minimum transfer amount itself.
    c = vm_case(:receive; exposure = "499999.996")
    @test c.record.outcome == "no_collateral_call"
    text = vm_render(c)
    @test occursin(
        "No collateral call: the difference USD 499,999.9960 is below the minimum transfer amount of USD 500,000.00.",
        text
    )
    @test !occursin("the difference USD 500,000.00 is below", text)
end

@testset "statement: the minimum transfer amount is tested before rounding (MED-2, D-142)" begin
    text = vm_render(vm_case(:receive; exposure = "167765035.37"))
    @test !occursin("A collateral call below this amount is not made.", text)
    @test occursin(
        "- Minimum transfer amount: USD 500,000.00. It is tested on the difference D before rounding: " *
            "no collateral call is made when |D| is below it. A return rounded down below it is still made (D-142).",
        text
    )
end

@testset "statement: an amount with no base currency is named so, never bare (MED-4)" begin
    c = vm_case(:receive; exposure = "167765035.37", terms = demo_terms_with(base_currency = nothing))
    @test c.record.outcome == "rejected"
    text = vm_render(c)
    @test occursin("- Base currency: not set", text)
    @test occursin(
        "- Minimum transfer amount: 500,000.00 (currency unknown: the base currency is not set).", text
    )
    # Every amount of the terms carries a currency code or the named text.
    for l in split(text, '\n')
        startswith(l, "- Threshold") || startswith(l, "- Independent") || continue
        @test occursin("(currency unknown: the base currency is not set)", l)
    end
    # The exposure record carries its own currency (the present values').
    @test occursin("Netting set exposure from the bank's side: USD 167,765,035.37.", text)
end

@testset "statement: the display rounding is stated once (LOW-1)" begin
    text = vm_render(vm_case(:receive; exposure = "167765035.37", held = cash("1000000")))
    rule = "Amounts are shown to the minor unit of the base currency (the cent for USD), rounded half to even, " *
        "and stored to 4 decimal places (D-004). A figure shown to 4 decimal places is the stored figure."
    @test count(rule, text) == 1
    @test !occursin("for display", text)
    @test !occursin("shown to the cent.", text)
    # The rule comes before the first amount of the statement.
    @test findfirst(rule, text).start < findfirst("USD ", text).start
end

@testset "statement: the collateral interest rate is a percentage a year (LOW-2)" begin
    text = vm_render(vm_case(:receive; exposure = "167765035.37"))
    @test occursin("- Collateral interest rate: 4.30% a year. It is not used in this calculation.", text)
    text = vm_render(vm_case(:receive; exposure = "0", terms = demo_terms_with(csa_collateral_rate = "0.043125")))
    @test occursin("- Collateral interest rate: 4.3125% a year.", text)
end

@testset "statement: an unknown rejection reason fails loudly (LOW-3)" begin
    unknown = (reason = :not_a_reason, item = "x", asset_ref = nothing, sub_reason = nothing)
    @test_throws KeyError(:not_a_reason) VeridianReport.rejection_text(unknown)
    # The words cover the package's closed lists exactly (a reason added there needs words here).
    @test Set(keys(VeridianReport.REASON_WORDS)) == Set(VeridianCollateral.REJECTION_REASONS)
    @test Set(keys(VeridianReport.SUB_REASON_WORDS)) == Set(VeridianCollateral.REJECTION_SUB_REASONS)
end

@testset "statement: a rejected record shows the pools it computed" begin
    c = vm_case(:receive; exposure = nothing, held = cash("1000000"))
    @test c.record.outcome == "rejected"
    @test haskey(c.record, :pool_held)
    text = vm_render(c)
    @test occursin("| USD cash | 1,000,000 |", text)
    @test occursin("Pool value after the limits: USD 1,000,000.00.", text)
    @test occursin("## Credit support amount\n\nNot computed.", text)
end

@testset "statement: a netting set with no trade in force has the exposure zero" begin
    c = vm_case(:receive; exposure = "0")
    zero_record = merge(c, (exposure = (trades = Int64(0),),))
    text = vm_render(zero_record)
    @test occursin("Trades counted: 0.", text)
    @test occursin(
        "Netting set exposure from the bank's side: USD 0.00. No trade is in force: the exposure is zero, " *
            "in the base currency of the terms.",
        text
    )
end

@testset "statement: the two stored exposures must agree" begin
    c = vm_case(:receive; exposure = "100000")
    other = exposure_record((exposure = dec("100000.0001"), trades = ["T0001"], missing = String[]); base_currency = "USD")
    err = try
        vm_render(merge(c, (exposure = other,)))
        nothing
    catch e
        e
    end
    @test err isa ArgumentError
    @test occursin("100,000.0001", sprint(showerror, err))
end
