# The collateral models collateral:exposure and collateral:vm_collateral_call (src/CollateralModels.jl, TASK J6).
# Included by runtests.jl last, after pv_chunk_test.jl, whose helpers (chunk_inputs, with_inputs,
# model_job, codec_round_trip, rejection_reason, text_bytes) and constants (IRS_MARKET, BOOK_AS_OF)
# it uses. The reference values are computed here from VeridianCollateral and the pricer directly.

using Dates: Date
using JSON: JSON
using VeridianCanonical: Money, result_id
using VeridianCollateral: VeridianCollateral
using VeridianIRSBook: demo_book, demo_calendars
using VeridianInstruments: present_value
using VeridianResults: VeridianResults

const COLL_CALENDARS = demo_calendars(Date(2026, 12, 15))
const EXPOSURE = W.production_model_code("collateral:exposure")
const VM_COLLATERAL_CALL = W.production_model_code("collateral:vm_collateral_call")
const COLL_N = 20
const COLL_SIZE = 5
const COLL_JOB_AS_OF = "2026-12-15T00:00:00.000000Z"

"A job of a collateral model, as of `as_of` (27 bytes, UTC, microseconds)."
coll_job(model::AbstractString; as_of::AbstractString = COLL_JOB_AS_OF) =
    W.Job(1, :computation, CALC, model, as_of, W.Input[], W.Prerequisite[])

"The exact decimal of a Money (units of 10^-4)."
money_dec(m::Money) = big(m.units) // big(10)^4

"The bytes of the demo fixture `file` of `side` (post or receive) in the VeridianCollateral package."
demo_bytes(side::AbstractString, file::AbstractString) =
    text_bytes(read(joinpath(pkgdir(VeridianCollateral), "demo", side, file), String))

"The present values of the first n trades of the demo book, rounded to Money as irs:pv_chunk rounds them."
function priced_pvs(n::Integer)
    curve, fixings, calendars = IRS_MARKET
    book = demo_book(n; as_of = BOOK_AS_OF, seed = 1)
    return Dict{String, VeridianCollateral.Decimal}(
        s.trade_id => money_dec(Money(present_value(s, curve, fixings, calendars).amount, "USD")) for s in book
    )
end

"The netting set files of the first n trades: membership and trade references (NS-1, CP-1)."
function netting_inputs(n::Integer)
    ids = ["T" * lpad(string(i), 4, '0') for i in 1:n]
    refs = [Dict("trade_id" => id, "counterparty_ref" => "CP-1", "netting_set_ref" => "NS-1") for id in ids]
    return Dict{String, Vector{UInt8}}(
        "netting_set_membership" => text_bytes(JSON.json(Dict("trade_ids" => ids))),
        "trade_references" => text_bytes(JSON.json(Dict("trades" => refs))),
    )
end

"The inputs of collateral:exposure: the netting set files, the agreement of `side` and the book view."
function exposure_inputs(side::AbstractString, book_view::AbstractString; n::Integer = COLL_N)
    inputs = netting_inputs(n)
    inputs["agreement"] = demo_bytes(side, "agreement.json")
    inputs["book_view"] = text_bytes(book_view)
    return inputs
end

"The inputs of collateral:vm_collateral_call for the demo side `side`, valued on `valuation_date`."
function vm_inputs(side::AbstractString; n::Integer = COLL_N, valuation_date::AbstractString = "2026-12-15")
    inputs = netting_inputs(n)
    inputs["agreement"] = demo_bytes(side, "agreement.json")
    inputs["csa_terms"] = demo_bytes(side, "csa_terms.json")
    inputs["eligible_collateral_schedule"] = demo_bytes(side, "schedule.json")
    inputs["collateral_inventory"] = demo_bytes(side, "inventory_held.json")
    inputs["collateral_inventory_posted"] = demo_bytes(side, "inventory_posted.json")
    inputs["collateral_prices"] = demo_bytes(side, "prices.json")
    inputs["fx_rates"] = demo_bytes(side, "fx_rates.json")
    inputs["valuation_date"] = text_bytes(valuation_date)
    return inputs
end

"The irs:pv_chunk results of the chunks of the n-trade book, round-tripped, named chunk_<i>."
function pv_prerequisites(n::Integer = COLL_N, size::Integer = COLL_SIZE)
    out = Dict{String, Any}()
    for i in 0:div(n - 1, size)
        out["chunk_$i"] = codec_round_trip(
            W.pv_chunk(model_job("irs:pv_chunk"), chunk_inputs(i; n = n, size = size), Dict{String, Any}())
        )
    end
    return out
end

"The exposure prerequisite of collateral:vm_collateral_call: the collateral:exposure result of `side`."
function exposure_prerequisite(side::AbstractString, view::AbstractString)
    value = codec_round_trip(
        W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs(side, view), pv_prerequisites())
    )
    return Dict{String, Any}("exposure" => value)
end

"The JSON of the csa_terms of `side` with `changes` applied (a nothing value removes the field)."
function changed_terms(side::AbstractString, changes::Pair...)
    terms = JSON.parse(String(copy(demo_bytes(side, "csa_terms.json"))))
    for (key, value) in changes
        value === nothing ? delete!(terms, key) : (terms[key] = value)
    end
    return text_bytes(JSON.json(terms))
end

@testset "the collateral models are registered" begin
    @test EXPOSURE in W.registered_models()
    @test VM_COLLATERAL_CALL in W.registered_models()
    @test EXPOSURE != VM_COLLATERAL_CALL
end

# (1) collateral:exposure -----------------------------------------------------------------

@testset "as priced equals netting_set_exposure over the pvs; the post side is negative (1)" begin
    i = VeridianCollateral.demo_inputs(:post; n = COLL_N, calendars = COLL_CALENDARS)
    ref = VeridianCollateral.netting_set_exposure(
        priced_pvs(COLL_N), i.membership, i.trade_references, i.netting_set_ref, i.counterparty, i.known_netting_sets
    )
    expected = VeridianCollateral.exposure_record(ref; base_currency = "USD")
    out = codec_round_trip(W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("post", "as_priced"), pv_prerequisites()))
    @test out.trades == expected.trades == COLL_N
    @test out.netting_set_exposure == expected.netting_set_exposure
    # Negative control: the exposure is a real sum, not zero.
    @test money_dec(out.netting_set_exposure) < 0
end

@testset "mirror equals the negative of as priced (1)" begin
    pre = pv_prerequisites()
    mirror = codec_round_trip(W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("receive", "mirror"), pre))
    priced = codec_round_trip(W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("post", "as_priced"), pre))
    @test mirror.netting_set_exposure.units == -priced.netting_set_exposure.units
    @test mirror.trades == priced.trades
    @test mirror.netting_set_exposure.units != 0   # negative control
end

@testset "a chunk missing from the prerequisites is listed as missing, not a failure (1)" begin
    pre = pv_prerequisites()
    delete!(pre, "chunk_2")   # the trades T0011 to T0015
    out = codec_round_trip(W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("post", "as_priced"), pre))
    @test out.missing_present_values == ["T" * lpad(string(i), 4, '0') for i in 11:15]
    @test !haskey(out, :netting_set_exposure)
    full = codec_round_trip(W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("post", "as_priced"), pv_prerequisites()))
    @test haskey(full, :netting_set_exposure)   # negative control
end

@testset "the exposure does not depend on the order of the prerequisites (1)" begin
    pre = pv_prerequisites()
    reversed = Dict{String, Any}()
    for name in reverse(sort(collect(keys(pre))))
        reversed[name] = pre[name]
    end
    a = W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("post", "as_priced"), pre)
    b = W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("post", "as_priced"), reversed)
    @test result_id(a) == result_id(b)
end

@testset "book_view absent or unknown is a rejection naming book_view; no prerequisite is one too (1)" begin
    base = exposure_inputs("post", "as_priced")
    pre = pv_prerequisites()
    run_exposure(inputs, prerequisites) = W.collateral_exposure(coll_job(EXPOSURE), inputs, prerequisites)
    for bad in (with_inputs(base, "book_view" => nothing), with_inputs(base, "book_view" => "net"))
        reason = rejection_reason(() -> run_exposure(bad, pre))
        @test reason !== nothing && occursin("book_view", reason)
    end
    @test rejection_reason(() -> run_exposure(base, pre)) === nothing   # negative control
    @test rejection_reason(() -> run_exposure(base, Dict{String, Any}())) !== nothing
    stray = merge(pre, Dict{String, Any}("other" => 1))
    reason = rejection_reason(() -> run_exposure(base, stray))
    @test reason !== nothing && occursin("other", reason)
end

# (2) collateral:vm_collateral_call ------------------------------------------------------------------

@testset "the vm collateral call equals collateral_call directly: the post side delivers by the bank, the receive side by the counterparty (2)" begin
    for (side, view, payer) in (("post", "as_priced", "bank"), ("receive", "mirror", "counterparty"))
        i = VeridianCollateral.demo_inputs(Symbol(side); n = COLL_N, calendars = COLL_CALENDARS)
        pvs = priced_pvs(COLL_N)
        view == "mirror" && (pvs = Dict(id => -v for (id, v) in pvs))
        e = VeridianCollateral.netting_set_exposure(pvs, i.membership, i.trade_references, i.netting_set_ref, i.counterparty, i.known_netting_sets)
        ref = VeridianCollateral.collateral_call(
            e.exposure, i.terms, i.schedule, i.membership, i.inventory_held, i.inventory_posted,
            i.prices, i.fx_rates, i.valuation_date;
            agreement_ref = i.agreement_ref, known_at = i.known_at, recorded_at = i.recorded_at,
            valuation_calendar = i.valuation_calendar, trade_references = i.trade_references,
            netting_set_ref = i.netting_set_ref, counterparty = i.counterparty,
            known_netting_sets = i.known_netting_sets
        )
        expected = VeridianCollateral.result_record(ref)
        out = codec_round_trip(
            W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), vm_inputs(side), exposure_prerequisite(side, view))
        )
        @test out.outcome == "delivery" && expected.outcome == "delivery"
        @test out.payer == payer == String(ref.payer)
        @test out.amount == expected.amount
        @test result_id(out) == result_id(expected)
    end
end

@testset "an absent minimum_transfer_amount is a stored rejected result naming it (2)" begin
    pre = exposure_prerequisite("post", "as_priced")
    inputs = vm_inputs("post")
    inputs["csa_terms"] = changed_terms("post", "minimum_transfer_amount" => nothing)
    out = codec_round_trip(W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), inputs, pre))
    @test out.outcome == "rejected"
    @test any(r -> r.reason == "missing_term" && r.item == "minimum_transfer_amount", out.rejections)
    @test !haskey(out, :amount)
    ok = codec_round_trip(W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), vm_inputs("post"), pre))
    @test ok.outcome == "delivery"   # negative control
end

@testset "an unknown valuation calendar is a stored rejection, invalid_term valuation_calendar, once (2, L-2)" begin
    pre = exposure_prerequisite("post", "as_priced")
    inputs = vm_inputs("post")
    inputs["csa_terms"] = changed_terms("post", "valuation_calendar" => "NOWHERE")
    out = codec_round_trip(W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), inputs, pre))
    @test out.outcome == "rejected"
    @test [(r.reason, r.item) for r in out.rejections] == [("invalid_term", "valuation_calendar")]
    inputs["csa_terms"] = changed_terms("post", "valuation_calendar" => nothing)
    out = codec_round_trip(W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), inputs, pre))
    @test [(r.reason, r.item) for r in out.rejections] == [("missing_term", "valuation_calendar")]
    @test VeridianCollateral.calendar_named("NOWHERE", COLL_CALENDARS) === nothing
end

@testset "the valuation calendar is the pricer's full US_GOV: Thanksgiving is not a valuation date (2, M-3)" begin
    day = "2026-11-26"
    inputs = vm_inputs("post"; valuation_date = day)
    for file in ("collateral_prices", "fx_rates")
        inputs[file] = text_bytes(replace(String(copy(inputs[file])), "2026-12-15" => day))
    end
    pre = exposure_prerequisite("post", "as_priced")
    out = codec_round_trip(W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL; as_of = day * "T00:00:00.000000Z"), inputs, pre))
    @test out.outcome == "rejected"
    @test [(r.reason, r.item) for r in out.rejections] == [("not_a_valuation_date", "not a business day: $day")]
    ok = codec_round_trip(W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), vm_inputs("post"), pre))
    @test ok.outcome == "delivery"   # negative control: 2026-12-15 is a business day
end

@testset "an exposure not in the base currency is a Rejection naming both currencies (2, M-1)" begin
    eur = Dict{String, Any}("exposure" => (trades = Int64(COLL_N), netting_set_exposure = Money(1, "EUR")))
    reason = rejection_reason(() -> W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), vm_inputs("post"), eur))
    @test reason !== nothing && occursin("EUR", reason) && occursin("base currency USD", reason)
    usd = Dict{String, Any}("exposure" => (trades = Int64(COLL_N), netting_set_exposure = Money(1, "USD")))
    @test rejection_reason(() -> W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), vm_inputs("post"), usd)) === nothing
    # the present values carry the trades' notional currency
    rows = W.pv_chunk(model_job("irs:pv_chunk"), chunk_inputs(0; n = COLL_N, size = COLL_SIZE), Dict{String, Any}())
    book = demo_book(COLL_SIZE; as_of = BOOK_AS_OF, seed = 1)
    @test [r.present_value.currency for r in rows] == [string(s.fixed.notional.currency) for s in book]
end

@testset "a netting set with every trade terminated has the real exposure zero, in the base currency (1, 2, M-2)" begin
    pre = Dict{String, Any}()
    for i in 0:div(COLL_N - 1, COLL_SIZE)
        ids = ["T" * lpad(string(k), 4, '0') for k in (i * COLL_SIZE + 1):((i + 1) * COLL_SIZE)]
        inputs = with_inputs(chunk_inputs(i; n = COLL_N, size = COLL_SIZE), "terminated_trades" => JSON.json(ids))
        pre["chunk_$i"] = codec_round_trip(W.pv_chunk(model_job("irs:pv_chunk"), inputs, Dict{String, Any}()))
    end
    @test all(isempty, values(pre))
    exposure = codec_round_trip(W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("post", "as_priced"; n = 0), pre))
    @test exposure == (trades = Int64(0),)
    out = codec_round_trip(
        W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), vm_inputs("post"; n = 0), Dict{String, Any}("exposure" => exposure))
    )
    @test out.outcome == "no_collateral_call"
    @test out.trades == 0
    @test out.netting_set_exposure == Money(0, "USD")
    # negative control: a member trade with no present value is still missing, never zero
    missing = codec_round_trip(W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("post", "as_priced"; n = 1), pre))
    @test missing.missing_present_values == ["T0001"]
end

@testset "a JSON number in an amount is a rejection naming the field path (2)" begin
    pre = exposure_prerequisite("post", "as_priced")
    inputs = vm_inputs("post")
    inputs["csa_terms"] = text_bytes(
        replace(String(copy(inputs["csa_terms"])), "\"minimum_transfer_amount\": \"500000.00\"" => "\"minimum_transfer_amount\": 500000")
    )
    reason = rejection_reason(() -> W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), inputs, pre))
    @test reason !== nothing && occursin("csa_terms.minimum_transfer_amount", reason)
    @test rejection_reason(() -> W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), vm_inputs("post"), pre)) === nothing
end

@testset "valuation_date must equal the date of the job's as_of (2)" begin
    pre = exposure_prerequisite("post", "as_priced")
    early = vm_inputs("post"; valuation_date = "2026-12-14")
    reason = rejection_reason(() -> W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), early, pre))
    @test reason !== nothing && occursin("valuation_date", reason)
    @test rejection_reason(() -> W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), vm_inputs("post"), pre)) === nothing
end

@testset "a missing exposure is a stored rejection naming it; a wrong prerequisite is a Rejection (2)" begin
    partial = pv_prerequisites()
    delete!(partial, "chunk_0")   # the trades T0001 to T0005 have no present value
    missing_pvs = Dict{String, Any}(
        "exposure" => codec_round_trip(
            W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("post", "as_priced"), partial)
        )
    )
    out = codec_round_trip(W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), vm_inputs("post"), missing_pvs))
    @test out.outcome == "rejected"
    @test any(r -> r.reason == "missing_input" && r.item == "netting_set_exposure", out.rejections)
    @test rejection_reason(() -> W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), vm_inputs("post"), pv_prerequisites())) !== nothing
end

# (3) the codec, (4) rerun determinism -------------------------------------------------------

@testset "both results encode and decode with an equal result id (3)" begin
    exposure = codec_round_trip(W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("post", "as_priced"), pv_prerequisites()))
    partial = pv_prerequisites()
    delete!(partial, "chunk_0")
    missing = codec_round_trip(W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("post", "as_priced"), partial))
    @test haskey(missing, :missing_present_values)
    collateral_call = W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), vm_inputs("post"), exposure_prerequisite("post", "as_priced"))
    for value in (exposure, missing, collateral_call)
        io = IOBuffer()
        VeridianResults.write_result(io, value)
        back = VeridianResults.read_result(take!(io))
        @test result_id(back) == result_id(value)
    end
end

@testset "the same inputs twice give identical result ids (4)" begin
    for _ in 1:2
        pre = pv_prerequisites()
        a = W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("receive", "mirror"), pre)
        b = W.collateral_exposure(coll_job(EXPOSURE), exposure_inputs("receive", "mirror"), pv_prerequisites())
        @test result_id(a) == result_id(b)
        p = exposure_prerequisite("receive", "mirror")
        c = W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), vm_inputs("receive"), p)
        d = W.vm_collateral_call(coll_job(VM_COLLATERAL_CALL), vm_inputs("receive"), exposure_prerequisite("receive", "mirror"))
        @test result_id(c) == result_id(d)
    end
end
