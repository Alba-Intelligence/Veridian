# Netting set exposure of a priced book (32b ExposureFromTheBanksSide): every trade of
# demo_book is priced by the real pricer (VeridianInstruments.present_value), its PV is
# taken to the 4-decimal Money boundary (VeridianCanonical, half-even, exact) and the
# exact Decimals are summed. Test-only dependencies: VeridianIRSBook, VeridianInstruments,
# VeridianCanonical.

const BOOK_AS_OF = Date(2026, 12, 15)

# A trade's PV as an exact Decimal at the Money boundary: the amount rounded once to
# 4 decimal places (half-even, on the exact Float64 value) and held as units * 10^-4.
function money_decimal(pv)::Decimal
    m = VC.Money(pv.amount, "USD")
    return big(m.units) // big(10)^4
end

# Trade ids, exact PVs and Float64 PVs of demo_book(n) priced in demo_market(BOOK_AS_OF).
function priced_demo_book(n::Integer)
    book = demo_book(n; as_of = BOOK_AS_OF)
    curve, fixings, calendars = demo_market(BOOK_AS_OF)
    pvs = [present_value(s, curve, fixings, calendars) for s in book]
    @test all(p -> p.currency == USD, pvs)
    ids = [s.trade_id for s in book]
    decs = [money_decimal(p) for p in pvs]
    floats = [p.amount for p in pvs]
    return (ids = ids, decs = decs, floats = floats)
end

# Every trade in netting set NS-1 with counterparty CP-1 (the simple book of the test).
book_membership(ids) = NettingSetMembership(trade_ids = Set(ids))
book_references(ids) = [TradeReferences(trade_id = id, counterparty_ref = "CP-1", netting_set_ref = "NS-1") for id in ids]

@testset "book exposure: the exact sum of the per-trade PVs (B1, n = $n)" for n in (20, 1000)
    # spec: 32b ExposureFromTheBanksSide; Money boundary: VeridianCanonical (10^-4, half-even)
    book = priced_demo_book(n)
    pvs = Dict{String, Decimal}(zip(book.ids, book.decs))
    res = netting_set_exposure(pvs, book_membership(book.ids), book_references(book.ids), "NS-1", "CP-1", Set(["NS-1"]))
    E = res.exposure
    @test E !== nothing
    @test E == sum(book.decs)
    @test res.missing == String[]
    @test res.trades == sort(book.ids)

    # (b) chunk-wise sums are identical: exact sums are associative
    for chunk_size in (1, 7, 50, 1000)
        total = zero(Decimal)
        for start in 1:chunk_size:n
            chunk = book.ids[start:min(start + chunk_size - 1, n)]
            part = netting_set_exposure(pvs, book_membership(chunk), book_references(book.ids), "NS-1", "CP-1", Set(["NS-1"]))
            @test part.exposure !== nothing
            total += part.exposure
        end
        @test total == E
    end

    # (c) the exact E is within half a minor unit per trade of the Float64 sum of the PVs
    @test abs(Float64(E) - sum(book.floats)) <= n * 5.0e-5

    # (d) removing one trade from membership changes E by exactly that trade's PV
    rest = book.ids[2:end]
    res2 = netting_set_exposure(pvs, book_membership(rest), book_references(book.ids), "NS-1", "CP-1", Set(["NS-1"]))
    @test res2.exposure !== nothing
    @test E - res2.exposure == book.decs[1]

    sgn = E > 0 ? "positive: the counterparty owes the bank" :
        E < 0 ? "negative: the bank owes the counterparty" : "zero"
    @info "Q-01: demo book E = $(round(Float64(E); digits = 4)) (n = $n, $sgn)"
end
