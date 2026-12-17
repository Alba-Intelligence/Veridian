# Refusals: values the layout cannot hold exactly, and files the reader must
# not accept (nulls, unknown layout, scheme, extension names, bad hash,
# truncation). Each refusal is an ArgumentError, and the message is checked.

# Wrappers whose Arrow extension names the reader does not know, or knows for another type.
struct UnknownTag
    x::Int64
end
ArrowTypes.arrowname(::Type{UnknownTag}) = Symbol("veridian.unknown")
ArrowTypes.ArrowType(::Type{UnknownTag}) = Int64
ArrowTypes.toarrow(t::UnknownTag) = t.x

struct MoneyNamedInt
    x::Int64
end
ArrowTypes.arrowname(::Type{MoneyNamedInt}) = Symbol("veridian.money")
ArrowTypes.ArrowType(::Type{MoneyNamedInt}) = Int64
ArrowTypes.toarrow(t::MoneyNamedInt) = t.x

"True when `f` throws an ArgumentError whose message contains `fragment`."
function refuses(f, fragment)
    e = refusal(f)
    return e isa ArgumentError && occursin(fragment, e.msg)
end

@testset "writer refuses values without an exact layout" begin
    @test refuses(() -> to_bytes(1.5), "Float64")
    @test refuses(() -> to_bytes(Int32(3)), "Int32")
    @test refuses(() -> to_bytes(nothing), "Nothing")
    @test refuses(() -> to_bytes(missing), "Missing")
    @test refuses(() -> to_bytes(:sym), "Symbol")
    @test refuses(() -> to_bytes(Any[Int64(1), 2.5]), "Float64")
    @test refuses(() -> to_bytes((a = 1.0,)), "Float64")
    @test refuses(() -> to_bytes(String([0xff])), "UTF-8")
    @test refuses(() -> to_bytes(Any[String([0xff])]), "UTF-8")
end

@testset "writer refuses decimal overflow" begin
    @test refuses(() -> to_bytes(Money(big(10)^34, "USD")), "Money")
    @test refuses(() -> to_bytes(Money(-big(10)^34, "USD")), "Money")
    @test refuses(() -> to_bytes(Money(big(10)^35, "USD")), "Money")
    @test refuses(() -> to_bytes(Rate(big(10)^32)), "Rate")
    @test refuses(() -> to_bytes(Any[Money(big(10)^40, "USD")]), "Money")
end

@testset "writer refuses dates and year fractions beyond their integers" begin
    @test refuses(() -> to_bytes(Date(6_000_000, 1, 1)), "Date")
    @test refuses(() -> to_bytes(Date(-6_000_000, 1, 1)), "Date")
    @test refuses(() -> to_bytes(YearFraction(big(2)^63 // 1)), "YearFraction")
    @test refuses(() -> to_bytes(YearFraction(1 // big(2)^63)), "YearFraction")
end

@testset "boundaries the writer accepts" begin
    @test same_canonical(roundtrip(YearFraction(-big(2)^63 // 1)), YearFraction(-big(2)^63 // 1))
    @test same_canonical(roundtrip(YearFraction((big(2)^63 - 1) // 1)), YearFraction((big(2)^63 - 1) // 1))
    @test same_canonical(roundtrip(Date(5_000_000, 1, 1)), Date(5_000_000, 1, 1))
end

@testset "reader refuses files that are not ours" begin
    value = Int64(1)
    @test refuses(() -> read_result(Vector{UInt8}("not an arrow file at all")), "")
    bytes = to_bytes(Any[Int64(1), Int64(2), Int64(3)])
    @test refuses(() -> read_result(bytes[1:(end - 20)]), "")
    @test refuses(() -> read_result(arrow_bytes((value = [value],))), "layout")
    layout_other = merge(good_metadata(value), Dict("veridian.layout" => "veridian_arrow_v0"))
    @test refuses(() -> read_result(arrow_bytes((value = [value],); metadata = layout_other)), "layout")
    scheme_other = merge(good_metadata(value), Dict("veridian.scheme" => "sha1_v9"))
    @test refuses(() -> read_result(arrow_bytes((value = [value],); metadata = scheme_other)), "scheme")
end

@testset "reader refuses nulls" begin
    meta = good_metadata(Int64(1))
    bytes = arrow_bytes((value = Union{Missing, Int64}[missing],); metadata = meta)
    @test refuses(() -> read_result(bytes), "null")
    nested = arrow_bytes((value = [Union{Missing, Int64}[1, missing]],); metadata = meta)
    @test refuses(() -> read_result(nested), "null")
end

@testset "reader refuses unknown and mismatched extension names" begin
    meta = good_metadata(Int64(1))
    @test refuses(() -> read_result(arrow_bytes((value = [UnknownTag(1)],); metadata = meta)), "veridian.unknown")
    @test refuses(() -> read_result(arrow_bytes((value = [MoneyNamedInt(1)],); metadata = meta)), "veridian.money")
end

@testset "reader refuses values that are not in canonical form" begin
    meta = good_metadata(Int64(1))
    # 2/4 is not in lowest terms; the reader never reduces it.
    bytes = arrow_bytes((value = [VeridianResults.YearWire(2, 4)],); metadata = meta)
    @test refuses(() -> read_result(bytes), "lowest terms")
    bytes = arrow_bytes((value = [VeridianResults.YearWire(1, 0)],); metadata = meta)
    @test refuses(() -> read_result(bytes), "positive")
    # Mantissa 12 with exponent 0 is not 7 significant digits: canonical form is 1200000e-5.
    bytes = arrow_bytes((value = [VeridianResults.DiscountWire(12, 0)],); metadata = meta)
    @test refuses(() -> read_result(bytes), "canonical form")
    # A huge exponent is refused before any power of ten is computed.
    for e in (typemax(Int32), typemin(Int32), Int32(10_001))
        bytes = arrow_bytes((value = [VeridianResults.DiscountWire(1_000_000, e)],); metadata = meta)
        @test refuses(() -> read_result(bytes), "out of range")
    end
    huge = DiscountFactor(big(10)^10_010)
    @test refuses(() -> write_result(IOBuffer(), huge), "out of range")
end

@testset "reader refuses an untagged struct: {num, den} is not a year fraction" begin
    pair = (num = Int64(1), den = Int64(2))
    bytes = arrow_bytes((value = [pair],); metadata = good_metadata(pair))
    @test refuses(() -> read_result(bytes), "tag")
end

@testset "reader refuses a hash that does not match the decoded value" begin
    bytes = arrow_bytes((value = Int64[2],); metadata = good_metadata(Int64(1)))
    @test refuses(() -> read_result(bytes), "hash")
end
