# The production models irs:price_chunk and irs:charge (src/ProductionModels.jl).
# Included by runtests.jl after its helpers (frame_of, run_main, run_worker, job_json,
# bundle_json, input_json, stream, types, CALC, AS_OF, ECHO) are defined.

using Dates: Date
using VeridianIRSBook: demo_book, demo_market, book_sensitivities, book_charge, net_sensitivities
using VeridianFRTB: TENORS
using VeridianCanonical: YearFraction

W.register_production_models!()

const PRICE = W.production_model_code("irs:price_chunk")
const CHARGE = W.production_model_code("irs:charge")
const BOOK_AS_OF = Date(2026, 12, 15)
const IRS_BOOK = demo_book(1000; as_of = BOOK_AS_OF, seed = 1)
const IRS_MARKET = demo_market(BOOK_AS_OF)

# Helpers ---------------------------------------------------------------------------

text_bytes(s::AbstractString) = Vector{UInt8}(codeunits(String(s)))

"The inputs of a chunk job: every scalar is a file whose bytes are its text."
function chunk_inputs(index::Integer; n = 1000, size = 50, seed = 1, as_of = "2026-12-15")
    return Dict{String, Vector{UInt8}}(
        "seed" => text_bytes(string(seed)),
        "n_positions" => text_bytes(string(n)),
        "chunk_index" => text_bytes(string(index)),
        "chunk_size" => text_bytes(string(size)),
        "as_of" => text_bytes(as_of),
    )
end

"A copy of `inputs` with each `name => text` replaced; `name => nothing` removes it."
function with_inputs(inputs::AbstractDict, changes::Pair...)
    out = copy(inputs)
    for (name, text) in changes
        text === nothing ? delete!(out, name) : (out[name] = text_bytes(text))
    end
    return out
end

function model_job(model::AbstractString; calc = CALC)
    return W.Job(1, :computation, calc, model, AS_OF, W.Input[], W.Prerequisite[])
end

"The value as the codec carries it: written to an Arrow file and read back."
function codec_round_trip(value)
    io = IOBuffer()
    VeridianResults.write_result(io, value)
    return VeridianResults.read_result(take!(io))
end

"The reason of the Rejection that `f()` raises, or `nothing` when it returns."
function rejection_reason(f)
    try
        f()
        return nothing
    catch e
        e isa W.Rejection || rethrow()
        return e.reason
    end
end

function write_input(dir::AbstractString, name::AbstractString, text::AbstractString)
    path = joinpath(dir, name)
    write(path, text)
    return path
end

"The amount of scenario `name` in a charge result (rows of scenario and amount)."
charge_amount(rows, name::AbstractString) = only(filter(r -> r.scenario == name, rows)).amount

"The chunk results of the 1000-trade book, round-tripped through the codec, by name."
function chunk_results(size = 50, n = 1000)
    out = Dict{String, Any}()
    for i in 0:(div(n, size) - 1)
        out["chunk-$(lpad(i, 2, '0'))"] = codec_round_trip(
            W.price_chunk(model_job(PRICE), chunk_inputs(i; n = n, size = size), Dict{String, Any}())
        )
    end
    return out
end

# Registration --------------------------------------------------------------------

@testset "production models are registered" begin
    @test PRICE in W.registered_models()
    @test CHARGE in W.registered_models()
    @test PRICE != CHARGE
end

# (a) chunks cover the book ----------------------------------------------------------

@testset "chunk nets sum to the book net (a)" begin
    curve, fixings, calendars = IRS_MARKET
    whole = net_sensitivities(book_sensitivities(IRS_BOOK, curve, fixings, calendars))
    sums = zeros(BigInt, length(TENORS))
    trades = 0
    for i in 0:19
        out = codec_round_trip(W.price_chunk(model_job(PRICE), chunk_inputs(i), Dict{String, Any}()))
        trades += out[1].trades
        for k in eachindex(TENORS)
            sums[k] += out[k].amount.units
        end
    end
    @test trades == 1000
    for k in eachindex(TENORS)
        summed = Float64(sums[k] // big(10)^4)
        # Each chunk is rounded to 4 decimal places per tenor: 20 chunks, half a unit each.
        @test abs(summed - whole[k].second) <= 20 * 0.5e-4
        @test isapprox(summed, whole[k].second; rtol = 1.0e-9)
    end
end

@testset "a chunk result has the tenors, in order, and its trade count" begin
    out = codec_round_trip(W.price_chunk(model_job(PRICE), chunk_inputs(3), Dict{String, Any}()))
    @test length(out) == 10
    @test all(r -> r.trades == 50, out)
    @test [r.tenor.value for r in out] == [Rational(t) for t in TENORS]
    @test all(r -> r.amount.currency == "USD", out)
end

# (b) the charge equals book_charge -------------------------------------------------

@testset "irs:charge equals book_charge (b)" begin
    curve, fixings, calendars = IRS_MARKET
    charge = codec_round_trip(W.irs_charge(model_job(CHARGE), Dict{String, Vector{UInt8}}(), chunk_results()))
    ref = book_charge(IRS_BOOK, curve, fixings, calendars)
    for key in (:medium, :high, :low, :charge)
        got = Float64(charge_amount(charge, string(key)).units // big(10)^4)
        @test isapprox(got, getfield(ref, key); rtol = 1.0e-9)
    end
    @test isapprox(ref.medium, 2.6577631577174443e8; rtol = 1.0e-9)
    @test isapprox(ref.high, 2.695054521380746e8; rtol = 1.0e-9)
    @test isapprox(ref.low, 2.6199410550288334e8; rtol = 1.0e-9)
    @test charge_amount(charge, "charge").currency == "USD"
end

# (c) order of prerequisites ---------------------------------------------------------

@testset "the charge does not depend on the order of the prerequisites (c)" begin
    dir = mktempdir()
    results = joinpath(dir, "results")
    jobs = [
        job_json(
            work_item = i + 1, model = PRICE,
            inputs = Any[
                input_json(name, write_input(dir, "$name-$i", text))
                    for (name, text) in (
                        "seed" => "1", "n_positions" => "1000",
                        "chunk_index" => string(i), "chunk_size" => "50",
                        "as_of" => "2026-12-15",
                    )
            ]
        )
            for i in 0:19
    ]
    r = run_main(stream(frame_of(bundle_json(jobs...))), results)
    @test r.code == 0
    done = filter(f -> f["type"] == "succeeded", r.frames)
    @test length(done) == 20
    prereqs = [
        Dict(
            "name" => "chunk-$(lpad(f["work_item"] - 1, 2, '0'))",
            "result_id" => f["result_hash"], "ref" => f["result_ref"]
        ) for f in done
    ]
    forward = run_main(
        stream(
            frame_of(
                bundle_json(
                    job_json(
                        work_item = 100, model = CHARGE,
                        prerequisites = Any[prereqs...]
                    )
                )
            )
        ), results
    )
    backward = run_main(
        stream(
            frame_of(
                bundle_json(
                    job_json(
                        work_item = 101, model = CHARGE,
                        prerequisites = Any[reverse(prereqs)...]
                    )
                )
            )
        ), results
    )
    @test types(forward.frames)[end] == "succeeded"
    @test types(backward.frames)[end] == "succeeded"
    @test forward.frames[end]["result_hash"] == backward.frames[end]["result_hash"]
end

# (d) rejections, each with a negative control ---------------------------------------

@testset "rejections name the field (d)" begin
    price = W.production_model_code("irs:price_chunk")
    ok = chunk_inputs(0)
    run_price(inputs) = W.price_chunk(model_job(price), inputs, Dict{String, Any}())
    for (field, change) in [
            ("seed", "seed" => nothing),
            ("seed", "seed" => "1.5"),
            ("n_positions", "n_positions" => "0"),
            ("chunk_size", "chunk_size" => "0"),
            ("chunk_size", "chunk_size" => "-50"),
            ("chunk_index", "chunk_index" => "-1"),
            ("as_of", "as_of" => "2026-02-30"),
            ("as_of", "as_of" => "15/12/2026"),
        ]
        reason = rejection_reason(() -> run_price(with_inputs(ok, change)))
        @test reason !== nothing
        @test occursin(field, reason)
    end
    @test rejection_reason(() -> run_price(ok)) === nothing          # negative control
    @test rejection_reason(() -> run_price(with_inputs(ok, "as_of" => "2026-12-15"))) === nothing
end

@testset "irs:charge rejections name the problem (d)" begin
    empty_reason = rejection_reason(() -> W.irs_charge(model_job(CHARGE), Dict{String, Vector{UInt8}}(), Dict{String, Any}()))
    @test occursin("at least one", empty_reason)
    good = chunk_results()
    @test rejection_reason(() -> W.irs_charge(model_job(CHARGE), Dict{String, Vector{UInt8}}(), good)) === nothing

    shifted = copy(good)
    v = good["chunk-03"]
    shifted["chunk-03"] = [
        (
            trades = r.trades, amount = r.amount,
            tenor = YearFraction(k == 1 ? 1 // 3 : r.tenor.value),
        ) for (k, r) in enumerate(v)
    ]
    @test occursin("tenor", rejection_reason(() -> W.irs_charge(model_job(CHARGE), Dict{String, Vector{UInt8}}(), shifted)))

    counts = copy(good)
    w = good["chunk-04"]
    counts["chunk-04"] = [
        (trades = k == 2 ? r.trades + 1 : r.trades, amount = r.amount, tenor = r.tenor)
            for (k, r) in enumerate(w)
    ]
    @test occursin("trade counts", rejection_reason(() -> W.irs_charge(model_job(CHARGE), Dict{String, Vector{UInt8}}(), counts)))

    foreign = copy(good)
    foreign["other"] = "not a chunk"
    @test occursin("price_chunk", rejection_reason(() -> W.irs_charge(model_job(CHARGE), Dict{String, Vector{UInt8}}(), foreign)))
end

# (e) the end of the book ------------------------------------------------------------

@testset "a chunk beyond the end of the book is rejected (e)" begin
    price = W.production_model_code("irs:price_chunk")
    beyond = rejection_reason(() -> W.price_chunk(model_job(price), chunk_inputs(20), Dict{String, Any}()))
    @test occursin("chunk_index", beyond)
    @test rejection_reason(() -> W.price_chunk(model_job(price), chunk_inputs(19), Dict{String, Any}())) === nothing

    tail_chunk = codec_round_trip(W.price_chunk(model_job(price), chunk_inputs(20; n = 1001), Dict{String, Any}()))
    @test tail_chunk[1].trades == 1
    @test length(tail_chunk) == 10
    @test occursin("chunk_index", rejection_reason(() -> W.price_chunk(model_job(price), chunk_inputs(21; n = 1001), Dict{String, Any}())))
end

# Through the wire ------------------------------------------------------------------

@testset "a rejected chunk is a rejected frame with the field named" begin
    dir = mktempdir()
    bad = job_json(
        work_item = 1, model = PRICE,
        inputs = Any[
            input_json("chunk_size", write_input(dir, "size", "0")),
            input_json("seed", write_input(dir, "seed", "1")),
            input_json("n_positions", write_input(dir, "n", "1000")),
            input_json("chunk_index", write_input(dir, "idx", "0")),
            input_json("as_of", write_input(dir, "asof", "2026-12-15")),
        ]
    )
    r = run_main(stream(frame_of(bundle_json(bad))), joinpath(dir, "results"))
    @test r.code == 0
    @test types(r.frames) == ["ready", "started", "rejected"]
    @test occursin("chunk_size", r.frames[3]["reason"])
end

@testset "the production models run without the test models (bin/worker.jl)" begin
    r = run_worker(Any[]; env_extra = Dict("VERIDIAN_TEST_MODELS" => "0"))
    @test r.code == 0
    ready = r.frames[1]
    @test ready["type"] == "ready"
    @test PRICE in ready["models"] && CHARGE in ready["models"]
    @test W.COLLATERAL_EXPOSURE in ready["models"] && W.COLLATERAL_VM_CALL in ready["models"]
    @test !(ECHO in ready["models"])
end
