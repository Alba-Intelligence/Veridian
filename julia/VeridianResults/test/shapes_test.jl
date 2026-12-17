# Round trips for hand-written values: scalars at their limits, nested and mixed
# lists, records of every shape, and the table and value file layouts.

@testset "scalars round trip" begin
    scalars = [
        true,
        false,
        typemin(Int64),
        typemax(Int64),
        Int64(0),
        "",
        "Zürich 東京 😀",
        "a\0b",
        "\0",
        "\0\0",
        Date(1970, 1, 1),
        Date(1, 1, 1),
        Date(-5_000_000, 1, 1),
        Date(5_000_000, 1, 1),
        Timestamp(-1),
        Timestamp(typemin(Int64)),
        Timestamp(typemax(Int64)),
    ]
    for v in scalars
        @test same_canonical(roundtrip(v), v)
    end
end

@testset "kinded values at their limits round trip" begin
    values = [
        Money(12345 // 100, "USD"),
        Money(-1 // 3, "EUR"),
        Money(0, "JPY"),
        Money((big(10)^38 - 1) // big(10)^4, "USD"),
        Money(-(big(10)^38 - 1) // big(10)^4, "USD"),
        Rate(25 // 1000),
        Rate((big(10)^38 - 1) // big(10)^6),
        Rate(-(big(10)^38 - 1) // big(10)^6),
        DiscountFactor(1),
        DiscountFactor(1 // 3),
        DiscountFactor(-95 // 100),
        DiscountFactor(0),
        DiscountFactor(123456789012),
        YearFraction(182 // 364),
        YearFraction(-3 // 12),
        YearFraction(0 // 7),
        YearFraction(typemax(Int64) // 1),
        YearFraction(typemin(Int64) // 1),
    ]
    for v in values
        @test same_canonical(roundtrip(v), v)
    end
end

@testset "lists round trip" begin
    lists = [
        Any[],
        Any[Int64(1), Int64(2)],
        Any[Int64(1), "a", true],
        Any[Any[], Any[]],
        Any[Any[Int64(1)], Any["a"]],
        Any[Any[], Int64(1)],
        Any[Money(1, "USD"), Int64(3)],
        Any[Date(2026, 1, 1), Timestamp(5), YearFraction(1 // 3)],
        Any[Any[Any[Int64(1)], "x"], Any[]],
        Any["ab", "c"],
        Any[typemin(Int64), typemax(Int64)],
    ]
    for v in lists
        @test same_canonical(roundtrip(v), v)
    end
end

@testset "records round trip" begin
    nested = (
        id = "swap-1",
        legs = Any[
            (pv = Money(1234567 // 100, "USD"), as_of = Timestamp(0)),
            (pv = Money(-5, "EUR"), as_of = Timestamp(1)),
        ],
        curve = Any[DiscountFactor(99 // 100), DiscountFactor(97 // 100)],
        span = YearFraction(182 // 364),
        empty = Any[],
        inner = (ok = true, n = Int64(-1), note = "é"),
    )
    @test same_canonical(roundtrip(nested), nested)
    @test same_canonical(roundtrip((;)), (;))  # zero fields
    unicode_names = (z = Int64(2), é = Int64(1), B = Int64(3))
    @test same_canonical(roundtrip(unicode_names), unicode_names)
end

@testset "lists of records round trip (table and value layouts)" begin
    same_shape = Any[
        (id = Int64(1), amt = Money(1 // 1, "USD")),
        (id = Int64(2), amt = Money(2 // 1, "USD")),
    ]
    different_shape = Any[(a = Int64(1),), (b = "x",)]
    same_name_other_kind = Any[(a = Int64(1),), (a = "x",)]
    zero_fields = Any[(;), (;)]
    field_named_value = Any[(value = Int64(1),), (value = Int64(2),)]
    empty_then_full = Any[(xs = Any[],), (xs = Any[Int64(1)],)]
    for v in (same_shape, different_shape, same_name_other_kind, zero_fields, field_named_value, empty_then_full)
        @test same_canonical(roundtrip(v), v)
    end
end

@testset "Records with Money (and YearFraction) fields read back" begin
    rows = Any[
        (id = Int64(1), amt = Money(1 // 1, "USD")),
        (id = Int64(2), amt = Money(2 // 1, "USD")),
    ]
    back = roundtrip(rows)
    @test back isa Vector
    @test same_canonical(back, rows)
    single = (amt = Money(12345 // 100, "EUR"), span = YearFraction(182 // 364))
    @test same_canonical(roundtrip(single), single)
end

# The expected digests were taken from the writer before the fix, with JSON
# not loaded (the package environment). The encoding must not change with JSON loaded.
@testset "Encoded bytes are the same with JSON loaded" begin
    single = (
        ts = Timestamp(1_700_000_000_000_000), amt = Money(1234567 // 100, "EUR"),
        tenor = YearFraction(182 // 364), scenario = "low",
    )
    rows = Any[
        (id = Int64(1), amt = Money(1 // 1, "USD"), ts = Timestamp(5)),
        (id = Int64(2), amt = Money(2 // 1, "USD"), ts = Timestamp(6)),
    ]
    nested = (
        id = "swap-1", legs = Any[(pv = Money(1 // 1, "USD"), as_of = Timestamp(0))],
        span = YearFraction(1 // 3),
    )
    @test bytes2hex(SHA.sha256(to_bytes(single))) == "72a942d4023ecda991388a41977b5ef108babcf9be04c4c103e1d1c1207c0087"
    @test bytes2hex(SHA.sha256(to_bytes(rows))) == "71327b96d2b3efc134285a9cb44492a2e88cd3b819945b6afc339843a4cfd3bb"
    @test bytes2hex(SHA.sha256(to_bytes(nested))) == "0ce502bb4f6243df4ae7b5fb2d027a8fc5ecdd43367615b9eb022f3bca802a8b"
    @test same_canonical(roundtrip(single), single)
    @test same_canonical(roundtrip(nested), nested)
end

@testset "record and year fraction are never confused" begin
    ratio = (num = Int64(1), den = Int64(2))
    back = roundtrip(ratio)
    @test back isa NamedTuple
    @test !(back isa YearFraction)
    @test same_canonical(back, ratio)
    @test roundtrip(YearFraction(1 // 2)) isa YearFraction
    @test to_bytes(ratio) != to_bytes(YearFraction(1 // 2))
end

@testset "table layout: rows of one schema, metadata in the schema" begin
    rows = Any[
        (id = Int64(1), amt = Money(1 // 1, "USD")),
        (id = Int64(2), amt = Money(2 // 1, "USD")),
    ]
    tbl = Arrow.Table(to_bytes(rows); convert = false)
    @test sort(collect(Arrow.names(tbl))) == [:amt, :id]
    @test length(getproperty(tbl, :id)) == 2
    meta = Arrow.getmetadata(tbl)
    @test get(meta, "veridian.layout", nothing) == "veridian_arrow_v1"
    @test get(meta, "veridian.scheme", nothing) == SCHEME
    @test get(meta, "veridian.result_hash", nothing) == bytes2hex(result_hash(rows))
end

@testset "value layout: one row in one column named value" begin
    tbl = Arrow.Table(to_bytes(Int64(7)); convert = false)
    @test collect(Arrow.names(tbl)) == [:value]
    @test length(getproperty(tbl, :value)) == 1
    tbl = Arrow.Table(to_bytes(Any[(a = Int64(1),), (b = "x",)]); convert = false)
    @test collect(Arrow.names(tbl)) == [:value]
end
