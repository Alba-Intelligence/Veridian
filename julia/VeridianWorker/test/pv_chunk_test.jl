# The production model irs:pv_chunk (src/PvChunk.jl). Included by runtests.jl after value_chunk_test.jl,
# whose helpers (IRS_MARKET, BOOK_AS_OF, chunk_inputs, with_inputs, model_job, codec_round_trip,
# rejection_reason, text_bytes) it uses.

using VeridianInstruments: present_value
using VeridianCanonical: Money, result_id
using VeridianIRSBook: demo_book
using VeridianResults: VeridianResults

const PV = W.production_model_code("irs:pv_chunk")

"The rows the pricer gives for the swaps `first:last` (1-based) of `book`, as the model must return them."
function pricer_rows(book, curve, fixings, calendars, first::Integer, last::Integer)
    return [
        (
            trade_id = book[i].trade_id,
            present_value = Money(present_value(book[i], curve, fixings, calendars).amount, "USD"),
        )
            for i in first:last
    ]
end

"""
The rows as `(trade_id, present_value)` pairs, in order. The codec reads record fields back sorted by name, so the
records are compared by field, not as NamedTuples (whose equality is order-sensitive).
"""
pairs_of(rows) = [(r.trade_id, r.present_value) for r in rows]

"The inputs of chunk 0 of the 1000-trade book (trades T0001 to T0050), for the terminated_trades tests."
const PV_OK = chunk_inputs(0)

@testset "irs:pv_chunk is registered" begin
    @test PV in W.registered_models()
    @test PV != W.production_model_code("irs:price_chunk")
    @test PV != W.production_model_code("irs:charge")
    @test PV != W.production_model_code("irs:value_chunk")
end

@testset "per-trade rows equal the pricer: chunk 0, a middle chunk, the last short chunk" begin
    curve, fixings, calendars = IRS_MARKET
    for (index, n) in ((0, 1000), (3, 1000), (20, 1010))
        book = demo_book(n; as_of = BOOK_AS_OF, seed = 1)
        first = index * 50 + 1
        last = min(index * 50 + 50, n)
        out = codec_round_trip(W.pv_chunk(model_job(PV), chunk_inputs(index; n = n), Dict{String, Any}()))
        @test pairs_of(out) == pairs_of(pricer_rows(book, curve, fixings, calendars, first, last))
        @test length(out) == last - first + 1
    end
    # Negative control: the rows carry real values, so the comparison is not vacuous.
    out = codec_round_trip(W.pv_chunk(model_job(PV), PV_OK, Dict{String, Any}()))
    @test any(r -> r.present_value.units != 0, out)
    @test out[1].trade_id == "T0001" && out[end].trade_id == "T0050"
end

@testset "the rows do not depend on chunk_size" begin
    n = 60
    whole = codec_round_trip(W.pv_chunk(model_job(PV), chunk_inputs(0; n = n, size = n), Dict{String, Any}()))
    @test length(whole) == n
    for size in (1, 7, 50)
        rows = Any[]
        for i in 0:div(n - 1, size)
            append!(rows, codec_round_trip(W.pv_chunk(model_job(PV), chunk_inputs(i; n = n, size = size), Dict{String, Any}())))
        end
        @test pairs_of(rows) == pairs_of(whole)
    end
end

@testset "a terminated trade is absent and the others are unchanged" begin
    base = codec_round_trip(W.pv_chunk(model_job(PV), PV_OK, Dict{String, Any}()))
    one = codec_round_trip(
        W.pv_chunk(model_job(PV), with_inputs(PV_OK, "terminated_trades" => "[\"T0002\"]"), Dict{String, Any}())
    )
    @test length(one) == 49
    @test !any(r -> r.trade_id == "T0002", one)
    @test pairs_of(one) == pairs_of([r for r in base if r.trade_id != "T0002"])
    two = codec_round_trip(
        W.pv_chunk(model_job(PV), with_inputs(PV_OK, "terminated_trades" => "[\"T0001\", \"T0050\"]"), Dict{String, Any}())
    )
    @test pairs_of(two) == pairs_of([r for r in base if r.trade_id ∉ ("T0001", "T0050")])
    # Negative control: a terminated id that is in the chunk does remove a row.
    @test length(one) < length(base)
end

@testset "a terminated id from another chunk is a rejection naming it" begin
    run_pv(text) = W.pv_chunk(model_job(PV), with_inputs(PV_OK, "terminated_trades" => text), Dict{String, Any}())
    reason = rejection_reason(() -> run_pv("[\"T0051\"]"))
    @test reason !== nothing
    @test occursin("T0051", reason)
    @test rejection_reason(() -> run_pv("[\"T0050\"]")) === nothing   # negative control: in this chunk
end

@testset "an empty terminated_trades file is none, as is an absent one and []" begin
    base = codec_round_trip(W.pv_chunk(model_job(PV), PV_OK, Dict{String, Any}()))
    empty = with_inputs(PV_OK, "terminated_trades" => "")
    @test pairs_of(codec_round_trip(W.pv_chunk(model_job(PV), empty, Dict{String, Any}()))) == pairs_of(base)
    @test pairs_of(codec_round_trip(W.pv_chunk(model_job(PV), with_inputs(PV_OK, "terminated_trades" => "[]"), Dict{String, Any}()))) == pairs_of(base)
end

@testset "malformed terminated_trades bytes are a rejection naming the field" begin
    run_pv(inputs) = W.pv_chunk(model_job(PV), inputs, Dict{String, Any}())
    for text in ("not json", "{\"a\":1}", "[1]", "[\"T0001\",]", "[\"T0001\"", "null", "[\"T0001\", null]")
        reason = rejection_reason(() -> run_pv(with_inputs(PV_OK, "terminated_trades" => text)))
        @test reason !== nothing
        @test occursin("terminated_trades", reason)
    end
    bytes = copy(PV_OK)
    bytes["terminated_trades"] = UInt8[0x5b, 0xff, 0x5d]
    reason = rejection_reason(() -> run_pv(bytes))
    @test reason !== nothing && occursin("terminated_trades", reason)
    # Negative control: the well-formed list is accepted.
    @test rejection_reason(() -> run_pv(with_inputs(PV_OK, "terminated_trades" => "[\"T0002\"]"))) === nothing
end

@testset "every trade terminated gives an empty result that round-trips" begin
    ids = JSON.json(["T" * lpad(string(i), 4, '0') for i in 1:50])
    out = codec_round_trip(W.pv_chunk(model_job(PV), with_inputs(PV_OK, "terminated_trades" => ids), Dict{String, Any}()))
    @test isempty(out)
end

@testset "the result encodes and decodes with an equal result hash" begin
    value = W.pv_chunk(model_job(PV), with_inputs(PV_OK, "terminated_trades" => "[\"T0002\"]"), Dict{String, Any}())
    io = IOBuffer()
    VeridianResults.write_result(io, value)
    back = VeridianResults.read_result(take!(io))
    @test pairs_of(back) == pairs_of(value)
    @test result_id(back) == result_id(value)
end

@testset "irs:pv_chunk rejects bad scalars as irs:value_chunk does, naming the field" begin
    run_pv(inputs) = W.pv_chunk(model_job(PV), inputs, Dict{String, Any}())
    for (field, change) in [
            ("seed", "seed" => nothing),
            ("n_positions", "n_positions" => "0"),
            ("chunk_size", "chunk_size" => "0"),
            ("chunk_index", "chunk_index" => "-1"),
            ("as_of", "as_of" => "2026-02-30"),
        ]
        reason = rejection_reason(() -> run_pv(with_inputs(PV_OK, change)))
        @test reason !== nothing
        @test occursin(field, reason)
    end
    @test rejection_reason(() -> run_pv(PV_OK)) === nothing   # negative control
end
