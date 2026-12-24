# The collateral call statement (collateral_call_statement.jl) and the single-process demo (vm_demo.jl).
# Included by runtests.jl. The cases are built from VeridianCollateral's collateral_call on the demo inputs
# (vm_demo_inputs), with the exposures and inventories stated here; the statement reads only the stored records.

import VeridianCollateral
using VeridianCollateral: collateral_call, result_record, exposure_record, dec, Decimal,
    CsaTerms, CollateralInventory, CollateralHolding, TradeReferences

const VM_TITLE = "Test statement: ASSUMED terms, not a real agreement"
const VM_DIGEST = ["agreement.json" => repeat("0", 64), "book_view" => "as_priced", "n" => "20"]
const FIXTURES = joinpath(@__DIR__, "fixtures")

# One collateral call on the demo inputs of `side`, as the stored records and the facts of the statement.
# `exposure` nothing means the exposure is missing (the record then lists the trades).
function vm_case(
        side::Symbol; n::Integer = 20, exposure = nothing, held = nothing, posted = nothing,
        refs = nothing, terms = nothing
    )
    i = VeridianReport.vm_demo_inputs(side; n)
    e = exposure === nothing ? nothing : dec(exposure)
    t = terms === nothing ? i.terms : terms
    result = collateral_call(
        e, t, i.schedule, i.membership,
        held === nothing ? i.inventory_held : held,
        posted === nothing ? i.inventory_posted : posted,
        i.prices, i.fx_rates, i.valuation_date;
        agreement_ref = i.agreement_ref, known_at = i.known_at, recorded_at = i.recorded_at,
        valuation_calendar = i.valuation_calendar, trade_references = refs === nothing ? i.trade_references : refs,
        netting_set_ref = i.netting_set_ref, counterparty = i.counterparty,
        known_netting_sets = i.known_netting_sets,
    )
    ids = sort!(collect(i.membership.trade_ids))
    refs_used = refs === nothing ? i.trade_references : refs
    excluded = Set(
        x.trade_id for x in VeridianCollateral.excluded_trades(
                i.membership, refs_used, i.netting_set_ref, i.counterparty, i.known_netting_sets
            )
    )
    included = sort!(collect(setdiff(ids, excluded)))
    erec = exposure_record(
        (exposure = e, trades = included, missing = e === nothing ? [included[1]] : String[]);
        base_currency = "USD",
    )
    facts = (
        agreement_ref = i.agreement_ref, counterparty = i.counterparty,
        netting_set_ref = i.netting_set_ref, valuation_date = i.valuation_date, terms = t,
    )
    return (record = result_record(result), exposure = erec, facts = facts)
end

vm_render(c; digest = VM_DIGEST) = render_collateral_call_statement(
    c.record, c.exposure; title = VM_TITLE, inputs_digest = digest, facts = c.facts,
)

cash(quantity; currency = "USD", ref = "H1") = CollateralInventory(
    holdings = [
        CollateralHolding(
            asset_ref = ref, description = "$currency cash", asset_class = "cash",
            form = :cash, currency = currency, quantity = dec(quantity)
        ),
    ]
)

@testset "statement: the outcome sentences" begin
    # Delivery by the counterparty: the bank is owed (receive side, E > 0, no collateral).
    c = vm_case(:receive; exposure = "167765035.37")
    @test c.record.outcome == "delivery"
    text = vm_render(c)
    @test occursin("CP-1 must deliver USD 167,770,000.00.", text)

    # Delivery by the bank: the bank owes (post side, E < 0).
    text = vm_render(vm_case(:post; exposure = "-167765035.37"))
    @test occursin("The bank must deliver USD 167,770,000.00.", text)

    # Return by the bank: collateral held above the credit support amount (D < 0, R > 0), rounded down.
    c = vm_case(:receive; exposure = "100000000", held = cash("150000000"))
    @test c.record.outcome == "return"
    @test occursin("The bank must return USD 50,000,000.00.", vm_render(c))

    # Return by the counterparty: collateral posted above the credit support amount (D > 0, R < 0).
    c = vm_case(:post; exposure = "-100000000", posted = cash("150000000"))
    @test c.record.outcome == "return"
    @test occursin("CP-1 must return USD 50,000,000.00.", vm_render(c))

    # No collateral call: below the minimum transfer amount (500,000), tested before rounding.
    c = vm_case(:receive; exposure = "100000")
    @test c.record.outcome == "no_collateral_call"
    @test occursin(
        "No collateral call: the difference USD 100,000.0000 is below the minimum transfer amount of USD 500,000.00.",
        vm_render(c)
    )

    # No collateral call: the difference is zero.
    c = vm_case(:receive; exposure = "0")
    @test occursin("No collateral call: the difference is zero.", vm_render(c))

    # Rejected: a base currency with no known minor unit, named with its sub-reason.
    t = VeridianReport.vm_demo_inputs(:receive; n = 20).terms
    bad = CsaTerms(
        base_currency = "XXX", csa_threshold_counterparty = t.csa_threshold_counterparty,
        csa_threshold_bank = t.csa_threshold_bank, minimum_transfer_amount = t.minimum_transfer_amount,
        rounding_unit = t.rounding_unit, independent_amount_counterparty = t.independent_amount_counterparty,
        independent_amount_bank = t.independent_amount_bank, csa_collateral_rate = t.csa_collateral_rate,
        valuation_calendar = t.valuation_calendar, eligible_collateral_schedule = t.eligible_collateral_schedule,
    )
    c = vm_case(:receive; exposure = "167765035.37", terms = bad)
    @test c.record.outcome == "rejected"
    text = vm_render(c)
    @test occursin("Rejected: a term is not valid: currency XXX (the currency has no known minor unit)", text)
    @test !occursin("must deliver", text)
    @test occursin("currency XXX", text)
end

@testset "statement: the rejections of a missing exposure" begin
    c = vm_case(:receive; exposure = nothing)
    @test c.record.outcome == "rejected"
    text = vm_render(c)
    @test occursin("Rejected: an input is missing: netting_set_exposure", text)
    @test occursin("not computed", text)
end

@testset "statement: an empty pool says so" begin
    text = vm_render(vm_case(:receive; exposure = "167765035.37"))
    @test occursin("nothing held", text)
    @test occursin("nothing posted", text)
    held = cash("1000000")
    text = vm_render(vm_case(:receive; exposure = "0", held = held))
    @test !occursin("nothing held", text)
    @test occursin("nothing posted", text)
    @test occursin("USD cash", text)
end

@testset "statement: trades counted and excluded" begin
    text = vm_render(vm_case(:receive; exposure = "167765035.37"))
    @test occursin("Trades counted: 20.", text)
    @test occursin("Trades excluded: none.", text)
    refs = [
        i == 2 ? TradeReferences(trade_id = "T0002", counterparty_ref = "CP-9", netting_set_ref = "NS-1") :
            TradeReferences(trade_id = "T" * lpad(string(i), 4, '0'), counterparty_ref = "CP-1", netting_set_ref = "NS-1")
            for i in 1:20
    ]
    text = vm_render(vm_case(:receive; exposure = "167765035.37", refs = refs))
    @test occursin("Trades counted: 19.", text)
    @test occursin("T0002", text)
    @test occursin("counterparty", text)
end

@testset "statement: the sections, in order, and the digests" begin
    text = vm_render(vm_case(:receive; exposure = "167765035.37"))
    @test startswith(text, "# " * VM_TITLE)
    headings = [l for l in split(text, '\n') if startswith(l, "## ")]
    @test headings == [
        "## Agreement and trades", "## Netting set exposure", "## Terms used",
        "## Credit support amount", "## Collateral held", "## Collateral posted",
        "## Concentration checks", "## Collateral position and difference", "## Decision",
        "## Rejections", "## Inputs",
    ]
    @test occursin("agreement.json: " * repeat("0", 64), text)
    @test occursin("book_view: as_priced", text)
    @test occursin("Present values are discounted on the demo curve, not on the CSA rate (assumed A-12).", text)
end

@testset "statement: a title without the ASSUMED phrase is refused" begin
    c = vm_case(:receive; exposure = "0")
    @test_throws ArgumentError render_collateral_call_statement(
        c.record, c.exposure; title = "A real agreement", inputs_digest = VM_DIGEST, facts = c.facts,
    )
end

@testset "statement: byte stable, no clock, no Float64 numbers" begin
    c = vm_case(:post; exposure = "-167765035.37", posted = cash("150000000"))
    text = vm_render(c)
    @test text == vm_render(c)
    @test !occursin("known_at", text)
    @test !occursin("recorded_at", text)
    @test !occursin(r"\d\.\d+e[-+]?\d+", text)
    @test !occursin("Float64", text)
    @test !occursin(r"\d{2}:\d{2}:\d{2}", text)
end

@testset "statement: golden layout of the two demo books (n = 20)" begin
    for side in (:post, :receive)
        golden = joinpath(FIXTURES, "vm_statement_$(side)_n20.md")
        @test isfile(golden)
        @test vm_statement_single(side; n = 20) == read(golden, String)
    end
end

@testset "vm demo: the chunk size does not change the statement" begin
    @test vm_statement_single(:receive; n = 20, chunk_size = 7) == vm_statement_single(:receive; n = 20)
    @test vm_statement_single(:post; n = 20, chunk_size = 3) == vm_statement_single(:post; n = 20)
end

@testset "vm demo: the book views negate each other" begin
    a = vm_statement_single(:receive; n = 20)
    b = vm_statement_single(:post; n = 20)
    @test occursin("book_view: mirror", a)
    @test occursin("book_view: as_priced", b)
    # The exposure line of each book: "Netting set exposure from the bank's side: USD X".
    amount(text) = dec(replace(match(r"bank's side: USD (-?[\d,]+\.\d{2})", text).captures[1], "," => ""))
    @test amount(a) == -amount(b)
    @test amount(a) != 0
end
