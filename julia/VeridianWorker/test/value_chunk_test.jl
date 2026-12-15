# The production model irs:value_chunk (src/ProductionModels.jl). Included by runtests.jl after
# production_models_test.jl, whose helpers (IRS_BOOK, IRS_MARKET, chunk_inputs, with_inputs,
# model_job, codec_round_trip, rejection_reason, write_input, run_main, stream, frame_of,
# bundle_json, job_json, input_json, types) it uses.

using VeridianInstruments: present_value
using VeridianCanonical: Money

const VALUE = W.production_model_code("irs:value_chunk")

"""
The assets and liabilities of a book, by the definition of VeridianReport.build_report: the sum of
the positive trade PVs, and the absolute sum of the negative ones, each swap priced on its own.
The worker's test environment does not depend on VeridianReport, so the definition is restated here.
"""
function book_values(swaps, curve, fixings, calendars)
    pvs = [present_value(s, curve, fixings, calendars).amount for s in swaps]
    return (assets = sum(p -> max(p, 0.0), pvs; init = 0.0),
            liabilities = -sum(p -> min(p, 0.0), pvs; init = 0.0))
end

@testset "irs:value_chunk is registered" begin
    @test VALUE in W.registered_models()
    @test VALUE != W.production_model_code("irs:price_chunk")
    @test VALUE != W.production_model_code("irs:charge")
end

@testset "chunk values sum to the book's assets and liabilities" begin
    curve, fixings, calendars = IRS_MARKET
    whole = book_values(IRS_BOOK, curve, fixings, calendars)
    assets = big(0)
    liabilities = big(0)
    trades = 0
    for i in 0:19
        out = codec_round_trip(W.value_chunk(model_job(VALUE), chunk_inputs(i), Dict{String,Any}()))
        @test length(out) == 2
        @test out[1].kind == "assets"
        @test out[2].kind == "liabilities"
        @test out[1].trades == 50 && out[2].trades == 50
        @test out[1].amount.currency == "USD" && out[2].amount.currency == "USD"
        trades += out[1].trades
        assets += out[1].amount.units
        liabilities += out[2].amount.units
    end
    @test trades == 1000
    # Each chunk is rounded to 4 decimal places on each side: 20 chunks, half a unit each.
    @test abs(Float64(assets // big(10)^4) - whole.assets) <= 20 * 0.5e-4
    @test abs(Float64(liabilities // big(10)^4) - whole.liabilities) <= 20 * 0.5e-4
    # Negative control: the book has both assets and liabilities, so the check is not vacuous.
    @test whole.assets > 0 && whole.liabilities > 0
end

@testset "a one-swap chunk equals the pricer's PV" begin
    curve, fixings, calendars = IRS_MARKET
    pv = present_value(IRS_BOOK[1], curve, fixings, calendars).amount
    out = codec_round_trip(W.value_chunk(model_job(VALUE), chunk_inputs(0; size = 1), Dict{String,Any}()))
    @test out[1].trades == 1 && out[2].trades == 1
    @test out[1].amount == Money(max(pv, 0.0), "USD")
    @test out[2].amount == Money(-min(pv, 0.0), "USD")
    # Negative control: the other side of the one-swap chunk is not the same figure.
    @test out[1].amount != Money(max(-pv, 0.0), "USD") || pv == 0
end

@testset "irs:value_chunk rejects what irs:price_chunk rejects, naming the field" begin
    ok = chunk_inputs(0)
    run_value(inputs) = W.value_chunk(model_job(VALUE), inputs, Dict{String,Any}())
    for (field, change) in [
            ("seed", "seed" => nothing),
            ("seed", "seed" => "1.5"),
            ("n_positions", "n_positions" => "0"),
            ("chunk_size", "chunk_size" => "0"),
            ("chunk_size", "chunk_size" => "-50"),
            ("chunk_index", "chunk_index" => "-1"),
            ("as_of", "as_of" => "2026-02-30"),
            ("as_of", "as_of" => "15/12/2026")]
        reason = rejection_reason(() -> run_value(with_inputs(ok, change)))
        @test reason !== nothing
        @test occursin(field, reason)
    end
    beyond = rejection_reason(() -> run_value(chunk_inputs(20)))
    @test beyond !== nothing
    @test occursin("chunk_index", beyond)
    @test rejection_reason(() -> run_value(chunk_inputs(19))) === nothing      # negative control
    @test rejection_reason(() -> run_value(ok)) === nothing                    # negative control
end

@testset "irs:value_chunk through the wire" begin
    dir = mktempdir()
    job = job_json(work_item = 1, model = VALUE,
                   inputs = Any[input_json(name, write_input(dir, name, text))
                                for (name, text) in ("seed" => "1", "n_positions" => "1000",
                                                     "chunk_index" => "0", "chunk_size" => "50",
                                                     "as_of" => "2026-12-15")])
    r = run_main(stream(frame_of(bundle_json(job))), joinpath(dir, "results"))
    @test r.code == 0
    @test types(r.frames)[end] == "succeeded"
    stored = read_result(read(W.file_path(r.frames[end]["result_ref"])))
    @test stored == codec_round_trip(W.value_chunk(model_job(VALUE), chunk_inputs(0), Dict{String,Any}()))

    bad = job_json(work_item = 2, model = VALUE,
                   inputs = Any[input_json("chunk_size", write_input(dir, "size", "0")),
                                input_json("seed", write_input(dir, "seed", "1")),
                                input_json("n_positions", write_input(dir, "n", "1000")),
                                input_json("chunk_index", write_input(dir, "idx", "0")),
                                input_json("as_of", write_input(dir, "asof", "2026-12-15"))])
    rb = run_main(stream(frame_of(bundle_json(bad))), joinpath(dir, "results2"))
    @test rb.code == 0
    @test types(rb.frames)[end] == "rejected"
    @test occursin("chunk_size", rb.frames[end]["reason"])
end
