# Canonical form, content hash and JSON of the instruments (design: docs/design/composed-instruments.md,
# section 4.3 and section 6 point 4; decision D-132). Included from runtests.jl after
# swaption_book_test.jl, so the fixtures there (make_swap, make_swaption, swpt_underlying) are in scope.

using VeridianCanonical: canonical_bytes
using VeridianInstruments: canonical_value, content_hash, to_json, from_json

# True when the ASCII text `needle` occurs in the canonical bytes.
bytes_contain(bytes::AbstractVector{UInt8}, needle::AbstractString) = occursin(needle, String(copy(bytes)))

# Names of Julia types and of the module: none may occur in the canonical bytes.
const FORBIDDEN_TYPE_NAMES = [
    "VeridianInstruments", "OisSwap", "Swaption", "FixedLeg", "OvernightLeg",
    "Money", "Calendar", "RatesInstrument", "Instrument",
]

const CANON_SWAP_PAY = make_swap(rate = 0.02)
const CANON_SWAP_REC = make_swap(rate = 0.02, direction = receive_fixed)
const CANON_SWAPTION = make_swaption(underlying = swpt_underlying(pay_fixed))

# Copies with one field changed, built through the constructors.
function canon_swap_with(s::OisSwap; notional = s.fixed.notional.amount, rate = s.fixed.rate, direction = s.direction)
    fixed = FixedLeg(VeridianInstruments.Money{Float64}(notional, s.fixed.notional.currency), s.fixed.day_count, rate)
    return OisSwap(s.trade_id, s.effective_date, s.maturity_date, direction, s.payment_calendar, fixed, s.floating)
end

function canon_swaption_with(
        s::VeridianInstruments.Swaption; underlying = s.underlying, expiry = s.expiry_date,
        settlement = s.settlement
    )
    return VeridianInstruments.Swaption(s.trade_id, s.effective_date, s.maturity_date, underlying, expiry, settlement)
end

@testset "canonical: JSON round trip gives back the same instrument and hash" begin
    for x in (CANON_SWAP_PAY, CANON_SWAP_REC, CANON_SWAPTION)
        y = from_json(to_json(x))
        @test y == x
        @test content_hash(y) == content_hash(x)
    end
    @test from_json(to_json(CANON_SWAP_PAY)) isa OisSwap
    @test from_json(to_json(CANON_SWAPTION)) isa VeridianInstruments.Swaption{OisSwap}
end

@testset "canonical: a swaption hashes differently from its underlying swap" begin
    @test content_hash(CANON_SWAPTION) != content_hash(CANON_SWAPTION.underlying)
    @test content_hash(CANON_SWAP_PAY) != content_hash(CANON_SWAP_REC)
end

@testset "canonical: the canonical bytes carry no Julia type name" begin
    for x in (CANON_SWAP_PAY, CANON_SWAPTION)
        bytes = canonical_bytes(canonical_value(x))
        for name in FORBIDDEN_TYPE_NAMES
            @test !bytes_contain(bytes, name)
        end
        for name in FORBIDDEN_TYPE_NAMES
            @test !occursin(name, to_json(x))
        end
    end
    # Negative control: the check finds a type name that a wrong tree carries.
    @test bytes_contain(canonical_bytes((; type_name = "OisSwap")), "OisSwap")
    @test occursin("OisSwap", "{\"type_name\":\"OisSwap\"}")
end

# Copies of an OIS swap with one field changed, for the fields that canon_swap_with does not reach.
function ois_with(
        s::OisSwap; trade_id = s.trade_id, effective = s.effective_date, maturity = s.maturity_date,
        payment_calendar = s.payment_calendar, fixed = s.fixed, floating = s.floating
    )
    return OisSwap(trade_id, effective, maturity, s.direction, payment_calendar, fixed, floating)
end

@testset "canonical: changing any single field changes the hash" begin
    base = content_hash(CANON_SWAPTION)
    under = CANON_SWAPTION.underlying
    fixed = under.fixed
    floating = under.floating
    other_day_count = fixed.day_count == ACT_360 ? ACT_365F : ACT_360
    mutated_underlying = (
        ois_with(under; trade_id = "TRADE-2"),
        ois_with(under; effective = under.effective_date + Day(1)),
        ois_with(under; maturity = under.maturity_date + Day(1)),
        ois_with(under; payment_calendar = "US_GOV"),
        ois_with(under; fixed = FixedLeg(fixed.notional, other_day_count, fixed.rate)),
        ois_with(under; floating = OvernightLeg(floating.notional, floating.day_count, floating.index_name, floating.spread + 0.0001, floating.fixing_calendar)),
        ois_with(under; floating = OvernightLeg(floating.notional, floating.day_count, "SOFR", floating.spread, floating.fixing_calendar)),
        ois_with(under; floating = OvernightLeg(floating.notional, floating.day_count, floating.index_name, floating.spread, "TARGET")),
    )
    mutants = (
        canon_swaption_with(CANON_SWAPTION; underlying = canon_swap_with(CANON_SWAPTION.underlying; notional = 2.0e6)),
        canon_swaption_with(CANON_SWAPTION; underlying = canon_swap_with(CANON_SWAPTION.underlying; rate = 0.021)),
        canon_swaption_with(CANON_SWAPTION; expiry = CANON_SWAPTION.expiry_date + Day(1)),
        canon_swaption_with(CANON_SWAPTION; underlying = canon_swap_with(CANON_SWAPTION.underlying; direction = receive_fixed)),
        canon_swaption_with(CANON_SWAPTION; settlement = VeridianInstruments.cash),
        canon_swaption_with(CANON_SWAPTION; underlying = mutated_underlying[1]),
        canon_swaption_with(CANON_SWAPTION; underlying = mutated_underlying[2]),
        canon_swaption_with(CANON_SWAPTION; underlying = mutated_underlying[3]),
        canon_swaption_with(CANON_SWAPTION; underlying = mutated_underlying[4]),
        canon_swaption_with(CANON_SWAPTION; underlying = mutated_underlying[5]),
        canon_swaption_with(CANON_SWAPTION; underlying = mutated_underlying[6]),
        canon_swaption_with(CANON_SWAPTION; underlying = mutated_underlying[7]),
        canon_swaption_with(CANON_SWAPTION; underlying = mutated_underlying[8]),
    )
    for m in mutants
        @test content_hash(m) != base
    end
end

@testset "canonical: content_hash refuses a value its canonical kind cannot keep" begin
    too_precise_notional = canon_swap_with(CANON_SWAP_PAY; notional = 1_000_000.00001)
    @test_throws ArgumentError content_hash(too_precise_notional)
    too_precise_rate = canon_swap_with(CANON_SWAP_PAY; rate = 0.0200000001)
    @test_throws ArgumentError content_hash(too_precise_rate)
    err = try
        content_hash(too_precise_rate)
    catch e
        e
    end
    @test err isa ArgumentError
    @test occursin(CANON_SWAP_PAY.trade_id, err.msg)
end

@testset "canonical: values at the canonical precision hash and round trip" begin
    at_precision = canon_swap_with(CANON_SWAP_PAY; notional = 1_000_000.0001, rate = 0.020001)
    @test from_json(to_json(at_precision)) == at_precision
    @test content_hash(at_precision) == content_hash(from_json(to_json(at_precision)))
end

# A swaption written out in full, so that its pinned hash does not depend on the fixtures above.
const PIN_UNDERLYING = VeridianInstruments.OisSwap(
    "TRADE-1", Date(2028, 1, 6), Date(2032, 1, 6), pay_fixed, "TARGET",
    FixedLeg(VeridianInstruments.Money{Float64}(1_000_000.0, EUR), ACT_360, 0.02),
    VeridianInstruments.OvernightLeg(VeridianInstruments.Money{Float64}(1_000_000.0, EUR), ACT_360, "ESTR", 0.0, "US_GOV"),
)
const PIN_SWAPTION = VeridianInstruments.Swaption(
    "SWPT-1", Date(2027, 1, 6), Date(2032, 1, 6), PIN_UNDERLYING, Date(2028, 1, 4), VeridianInstruments.physical,
)
# pinned: the canonical form of this swaption; a change means every stored hash changes
const PINNED_SWAPTION_HASH = "96cd1275aa4287f66a89eb0101dfa55207db90beb1d0d54420a11dcf7d6351cb"

@testset "canonical: the hash of a fixed swaption is pinned" begin
    @test bytes2hex(content_hash(PIN_SWAPTION)) == PINNED_SWAPTION_HASH
end

@testset "canonical: the exercised swap has the hash of the embedded swap" begin
    sw = CANON_SWAPTION
    out = from_json(to_json(VeridianInstruments.exercise(sw, sw.expiry_date)))
    @test content_hash(out) == content_hash(sw.underlying)
end

@testset "canonical: from_json refuses an unknown variant tag, naming it" begin
    err = try
        from_json("{\"variant\":\"bond\"}")
    catch e
        e
    end
    @test err isa ArgumentError
    @test occursin("bond", err.msg)
end
