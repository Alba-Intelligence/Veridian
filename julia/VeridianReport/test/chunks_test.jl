# build_report_from_chunks: the report from the chunk results of irs:price_chunk and irs:value_chunk.
# Included by runtests.jl after its own helpers (AS_OF, CURVE, FIXINGS, CALENDARS, DEF, DEN, one_swap).
#
# The chunk rows are built here from VeridianIRSBook and VeridianInstruments, the same arithmetic the
# worker models run, with each Money rounded to 4 decimal places (half to even, as VeridianCanonical's
# scaled). The worker's test environment cannot be used from here, so the rows are not produced by the
# worker itself.

using VeridianIRSBook: book_sensitivities, net_sensitivities
using VeridianFRTB: TENORS

const CHUNK_BOOK = demo_book(1000; as_of = AS_OF, seed = 1)
const CHUNK_SIZE = 50

# A value rounded to 4 decimal places as a Money is (half to even), returned as a Float64.
rounded4(x::Real)::Float64 = Float64(round(BigInt, big(x) * 10_000) // big(10)^4)

# The price rows (trades, tenor, amount) of each chunk of `swaps`, from its per-trade sensitivities.
function price_chunks_of(sens, swaps; size = CHUNK_SIZE)
    out = Vector{Vector{NamedTuple}}()
    for start in 0:size:(length(swaps) - 1)
        range = (start + 1):min(start + size, length(swaps))
        net = net_sensitivities(sens[range])
        push!(out, [(trades = Int64(length(range)), tenor = t, amount = rounded4(v)) for (t, v) in net])
    end
    return out
end

# The value rows (trades, kind, amount) of each chunk: the assets and the absolute liabilities.
function value_chunks_of(pvs; size = CHUNK_SIZE)
    out = Vector{Vector{NamedTuple}}()
    for start in 0:size:(length(pvs) - 1)
        range = (start + 1):min(start + size, length(pvs))
        p = pvs[range]
        assets = sum(x -> max(x, 0.0), p; init = 0.0)
        liabilities = -sum(x -> min(x, 0.0), p; init = 0.0)
        push!(
            out, [
                (trades = Int64(length(range)), kind = "assets", amount = rounded4(assets)),
                (trades = Int64(length(range)), kind = "liabilities", amount = rounded4(liabilities)),
            ]
        )
    end
    return out
end

const CHUNK_SENS = book_sensitivities(CHUNK_BOOK, CURVE, FIXINGS, CALENDARS)
const CHUNK_PVS = [present_value(s, CURVE, FIXINGS, CALENDARS).amount for s in CHUNK_BOOK]
const CHUNK_PRICE = price_chunks_of(CHUNK_SENS, CHUNK_BOOK)
const CHUNK_VALUE = value_chunks_of(CHUNK_PVS)
const CHUNK_PLAN = plan(
    jobs_for(
        DEF, length(CHUNK_BOOK); seconds_per_position = 0.01,
        seconds_per_curve_bump = 1.0
    ), 4, window_seconds(DEF)
)

chunked(price, value) = build_report_from_chunks(price, value, DEF, DEN; plan = CHUNK_PLAN, curve_as_of = AS_OF)

# The exception message raised by f, or nothing when f returns.
function message_of(f)
    e = caught(f)
    e === nothing && return nothing
    e isa ArgumentError || rethrow(e)
    return e.msg
end

@testset "chunk rows of the test are rounded as the models round" begin
    @test length(CHUNK_PRICE) == 20 && length(CHUNK_VALUE) == 20
    @test all(c -> length(c) == 10, CHUNK_PRICE)
    @test all(c -> [r.kind for r in c] == ["assets", "liabilities"], CHUNK_VALUE)
    @test rounded4(0.123449) == 0.1234 && rounded4(-2.5e-5) == 0.0
end

@testset "the chunked report equals the single-process report, byte for byte (1)" begin
    single = render_report(build_report(CHUNK_BOOK, CURVE, FIXINGS, CALENDARS, DEF, DEN; plan = CHUNK_PLAN))
    from_chunks = render_report(chunked(CHUNK_PRICE, CHUNK_VALUE))
    @test from_chunks == single
    # Negative control: the comparison is not vacuous (a different book gives a different report).
    other = render_report(
        build_report(
            demo_book(1000; as_of = AS_OF, seed = 2), CURVE, FIXINGS, CALENDARS,
            DEF, DEN; plan = CHUNK_PLAN
        )
    )
    @test other != single
end

@testset "the chunked report's figures agree with the book (1)" begin
    r = chunked(CHUNK_PRICE, CHUNK_VALUE)
    single = build_report(CHUNK_BOOK, CURVE, FIXINGS, CALENDARS, DEF, DEN; plan = CHUNK_PLAN)
    @test r.trades == 1000
    @test r.currency == "USD"
    @test r.as_of == AS_OF
    @test r.charge ≈ single.charge rtol = 1.0e-9
    @test r.assets ≈ single.assets atol = 20 * 0.5e-4
    @test r.liabilities ≈ single.liabilities atol = 20 * 0.5e-4
end

@testset "rejected chunk sets name the problem (2)" begin
    # Differing tenors between chunks.
    shifted = deepcopy(CHUNK_PRICE)
    shifted[4] = [
        (trades = r.trades, tenor = k == 1 ? 1 / 3 : r.tenor, amount = r.amount)
            for (k, r) in enumerate(shifted[4])
    ]
    @test occursin("tenor", message_of(() -> chunked(shifted, CHUNK_VALUE)))

    # A trade count that differs between a price chunk and the value chunks.
    counts = deepcopy(CHUNK_VALUE)
    counts[7] = [(trades = r.trades + 1, kind = r.kind, amount = r.amount) for r in counts[7]]
    @test occursin("trade count", message_of(() -> chunked(CHUNK_PRICE, counts)))

    # An empty list, and a different number of chunks on each side.
    @test occursin("no chunks", message_of(() -> chunked(Vector{NamedTuple}[], Vector{NamedTuple}[])))
    @test occursin("chunks", message_of(() -> chunked(CHUNK_PRICE[1:19], CHUNK_VALUE)))

    # Denominators are checked as in build_report.
    bad = merge(DEN, (total_rwea = 0.0,))
    @test occursin(
        "total_rwea", message_of(
            () -> build_report_from_chunks(
                CHUNK_PRICE, CHUNK_VALUE, DEF, bad;
                plan = CHUNK_PLAN, curve_as_of = AS_OF
            )
        )
    )

    # Negative control: the unchanged chunk sets are accepted.
    @test message_of(() -> chunked(CHUNK_PRICE, CHUNK_VALUE)) === nothing
end

@testset "the order of the chunks does not change the report (3)" begin
    base = render_report(chunked(CHUNK_PRICE, CHUNK_VALUE))
    @test render_report(chunked(reverse(CHUNK_PRICE), reverse(CHUNK_VALUE))) == base
    @test render_report(
        chunked(
            CHUNK_PRICE[[7, 1, 20, 3, 2, 4, 5, 6, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19]],
            CHUNK_VALUE[[20, 19, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18]]
        )
    ) == base
end

# Rows as VeridianResults.read_result decodes them: amounts are Money, tenors are YearFraction.
decoded(chunks; currency = "USD") = [
    [
        merge(
            r, (amount = Money(r.amount, currency),),
            hasproperty(r, :tenor) ? (tenor = YearFraction(rationalize(r.tenor)),) : (;)
        ) for r in c
    ] for c in chunks
]

@testset "decoded rows (Money, YearFraction) give the same report (4)" begin
    base = render_report(chunked(CHUNK_PRICE, CHUNK_VALUE))
    @test render_report(chunked(decoded(CHUNK_PRICE), decoded(CHUNK_VALUE))) == base
end

@testset "a decoded amount in another currency is rejected (5)" begin
    @test occursin("currency", message_of(() -> chunked(decoded(CHUNK_PRICE; currency = "EUR"), decoded(CHUNK_VALUE))))
    @test occursin("currency", message_of(() -> chunked(decoded(CHUNK_PRICE), decoded(CHUNK_VALUE; currency = "EUR"))))
end
