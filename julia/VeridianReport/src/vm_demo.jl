# The collateral call statement of the demo book in one process (TASK J9). It runs the arithmetic of the worker
# models irs:pv_chunk, collateral:exposure and collateral:vm_collateral_call (VeridianWorker/src/PvChunk.jl and
# CollateralModels.jl) on the same inputs: one Money per trade, Money(present_value(trade).amount, "USD"),
# read back as the exact decimal units / 10^4; the mirror book (:receive) negates each present value. The
# worker is not a dependency here. The result does not depend on the chunk size (the chunks only split the
# pricing). The input digests are the sha256 of the demo fixtures of the side, then the book view and n.

const VM_DEMO_FILES = [
    "agreement.json", "csa_terms.json", "fx_rates.json", "inventory_held.json",
    "inventory_posted.json", "prices.json", "schedule.json",
]
const VM_DEMO_TITLES = Dict(
    :receive => "Book A: the bank receives collateral",
    :post => "Book B: the bank posts collateral",
)

# The present values of the demo book by trade id, as exact decimals (the worker's irs:pv_chunk rows,
# chunk by chunk, each Money at 4 decimals), negated for the mirror book.
function vm_present_values(side::Symbol, n::Integer, chunk_size::Integer)::Dict{String, VeridianCollateral.Decimal}
    as_of = VeridianCollateral.DEMO_VALUATION_DATE
    book = VeridianIRSBook.demo_book(n; as_of, seed = 1)
    curve, fixings, calendars = VeridianIRSBook.demo_market(as_of)
    pvs = Dict{String, VeridianCollateral.Decimal}()
    for start in 0:chunk_size:(n - 1)
        for s in book[(start + 1):min(start + chunk_size, n)]
            pv = VeridianCanonical.Money(VeridianInstruments.present_value(s, curve, fixings, calendars).amount, "USD")
            value = VeridianCollateral.money_value(pv)
            pvs[s.trade_id] = side == :receive ? -value : value
        end
    end
    return pvs
end

"The sha256 of each demo fixture of `side` (hex), then the book view and the trade count, as the statement lists them."
function vm_inputs_digest(side::Symbol, view::AbstractString, n::Integer)::Vector{Pair{String, String}}
    dir = joinpath(pkgdir(VeridianCollateral), "demo", String(side))
    files = [
        "demo/$side/$file" => bytes2hex(SHA.sha256(read(joinpath(dir, file)))) for file in VM_DEMO_FILES
    ]
    return vcat(files, ["book_view" => view, "n" => string(n)])
end

"""
    vm_demo_inputs(side::Symbol; n::Integer)

The demo inputs of `side` (VeridianCollateral.demo_inputs) with the valuation calendar taken from the
pricer's calendars at the demo valuation date (VeridianIRSBook.demo_calendars), as the worker's
collateral:vm_collateral_call does: one calendar for the pricer and the collateral call.
"""
vm_demo_inputs(side::Symbol; n::Integer) = VeridianCollateral.demo_inputs(
    side; n, calendars = VeridianIRSBook.demo_calendars(VeridianCollateral.DEMO_VALUATION_DATE),
)

"""
    vm_statement_facts(i)::NamedTuple

The facts of the statement from the demo inputs `i` (vm_demo_inputs): the identities, the valuation
date and the CSA terms. The stored records do not hold the terms: they are read from the agreement
inputs, here the demo fixtures of the side.
"""
vm_statement_facts(i)::NamedTuple = (
    agreement_ref = i.agreement_ref, counterparty = i.counterparty, netting_set_ref = i.netting_set_ref,
    valuation_date = i.valuation_date, terms = i.terms,
)

"""
    vm_statement_single(side::Symbol; n = 1000, chunk_size = 50, heading_level = 1)::String

The collateral call statement of the demo book for `side`: :receive (book view "mirror", the bank receives
collateral, Book A) or :post (book view "as_priced", the bank posts, Book B). The statement is byte-stable.
"""
function vm_statement_single(side::Symbol; n::Int = 1000, chunk_size::Int = 50, heading_level::Int = 1)::String
    side in (:receive, :post) || throw(ArgumentError("side must be :receive or :post, got $(repr(side))"))
    n >= 1 || throw(ArgumentError("n must be at least 1, got $n"))
    chunk_size >= 1 || throw(ArgumentError("chunk_size must be at least 1, got $chunk_size"))
    view = side == :receive ? "mirror" : "as_priced"
    i = vm_demo_inputs(side; n)
    e = VeridianCollateral.netting_set_exposure(
        vm_present_values(side, n, chunk_size), i.membership, i.trade_references,
        i.netting_set_ref, i.counterparty, i.known_netting_sets,
    )
    exposure = VeridianCollateral.exposure_record(e; base_currency = "USD")
    result = VeridianCollateral.collateral_call(
        e.exposure, i.terms, i.schedule, i.membership, i.inventory_held, i.inventory_posted,
        i.prices, i.fx_rates, i.valuation_date;
        agreement_ref = i.agreement_ref, known_at = i.known_at, recorded_at = i.recorded_at,
        valuation_calendar = i.valuation_calendar, trade_references = i.trade_references,
        netting_set_ref = i.netting_set_ref, counterparty = i.counterparty,
        known_netting_sets = i.known_netting_sets,
    )
    return render_collateral_call_statement(
        VeridianCollateral.result_record(result), exposure;
        title = VM_DEMO_TITLES[side] * " (" * STATEMENT_PHRASE * ")",
        inputs_digest = vm_inputs_digest(side, view, n), facts = vm_statement_facts(i), heading_level = heading_level,
    )
end
