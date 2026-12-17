using Arrow
using Dates
using JSON
using SHA
using Test
using VeridianResults

# Characterisation probes: what Arrow.jl stores exactly. Each testset writes a
# table to an IOBuffer, reads it back, and checks the exact value and the exact
# column type. Where a round trip is not exact, the check is @test_broken with
# a comment on the observed behaviour. No check is loosened.

# Round trip with default read options.
function rt(tbl; kw...)
    io = IOBuffer()
    Arrow.write(io, tbl; kw...)
    seekstart(io)
    return Arrow.Table(io)
end

# Round trip with read options passed through (for example convert=false).
function rtread(tbl; wkw = (), rkw = ())
    io = IOBuffer()
    Arrow.write(io, tbl; wkw...)
    seekstart(io)
    return Arrow.Table(io; rkw...)
end

# Custom extension type: a tagged Int64 whose Arrow extension name must survive.
struct Tag
    x::Int64
end
ArrowTypes.arrowname(::Type{Tag}) = Symbol("veridian.probe.Tag")
ArrowTypes.JuliaType(::Val{Symbol("veridian.probe.Tag")}, S) = Tag
ArrowTypes.ArrowType(::Type{Tag}) = Int64
ArrowTypes.toarrow(t::Tag) = t.x
ArrowTypes.fromarrow(::Type{Tag}, x::Int64) = Tag(x)

const EPOCH_MS = Dates.value(DateTime(1970, 1, 1))
const MICRO_OF_2026 = (Dates.value(DateTime(2026, 12, 8, 12, 34, 56, 123)) - EPOCH_MS) * 1000 + 456

@testset "VeridianResults probes" begin

    @testset "Decimal128 scale 4" begin
        D = Arrow.Decimal{38, 4, Int128}
        big = Int128(10)^38 - 1
        vals = [D(0), D(1), D(-1), D(12345), D(big), D(-big)]
        tbl = rt((d = vals,))
        # Read-back type parameters are Int32 (precision, scale), not Int.
        @test eltype(tbl.d) === Arrow.Decimal{Int32(38), Int32(4), Int128}
        @test_broken eltype(tbl.d) === D # reads back with Int32 parameters, see above
        @test [x.value for x in tbl.d] == [0, 1, -1, 12345, big, -big]
    end

    @testset "Decimal128 scale 6" begin
        D = Arrow.Decimal{38, 6, Int128}
        big = Int128(10)^38 - 1
        vals = [D(0), D(1), D(-1), D(123456789), D(big), D(-big)]
        tbl = rt((d = vals,))
        # Read-back type parameters are Int32 (precision, scale), not Int.
        @test eltype(tbl.d) === Arrow.Decimal{Int32(38), Int32(6), Int128}
        @test_broken eltype(tbl.d) === D # reads back with Int32 parameters, see above
        @test [x.value for x in tbl.d] == [0, 1, -1, 123456789, big, -big]
    end

    @testset "timestamp microsecond UTC, convert=false" begin
        TS = Arrow.Timestamp{Arrow.Meta.TimeUnit.MICROSECOND, :UTC}
        tbl = rtread((t = [TS(MICRO_OF_2026)],); rkw = (convert = false,))
        @test eltype(tbl.t) === TS
        @test tbl.t[1].x == MICRO_OF_2026
    end

    @testset "timestamp microsecond UTC, default read" begin
        TS = Arrow.Timestamp{Arrow.Meta.TimeUnit.MICROSECOND, :UTC}
        tbl = rt((t = [TS(MICRO_OF_2026)],))
        # Default read converts to a ZonedDateTime with millisecond precision
        # (Arrow.jl warns about this); the microsecond part is lost.
        @test_broken eltype(tbl.t) === TS
    end

    @testset "date32" begin
        dates = [Dates.Date(2026, 12, 8), Dates.Date(1970, 1, 1), Dates.Date(1600, 2, 29)]
        tbl = rt((d = dates,))
        @test eltype(tbl.d) === Dates.Date
        @test collect(tbl.d) == dates
    end

    @testset "nested struct" begin
        S = NamedTuple{(:id, :inner), Tuple{Int64, NamedTuple{(:code, :amount), Tuple{String, Int64}}}}
        vals = S[(id = 1, inner = (code = "a", amount = 10)), (id = 2, inner = (code = "", amount = -3))]
        tbl = rt((s = vals,))
        @test eltype(tbl.s) === S
        @test collect(tbl.s) == vals
    end

    @testset "list of struct" begin
        E = NamedTuple{(:code, :amount), Tuple{String, Int64}}
        rows = [E[(code = "a", amount = 1), (code = "b", amount = 2)], E[]]
        tbl = rt((l = rows,))
        @test eltype(eltype(tbl.l)) === E
        @test [collect(r) for r in tbl.l] == rows
        # Rows come back as SubArray views over an Arrow.Struct, not Vector.
        @test_broken eltype(tbl.l) === Vector{E} # actual: SubArray{E,1,Arrow.Struct,...}
    end

    @testset "heterogeneous list (dense union)" begin
        rows = [Union{Int64, String}[1, "a"], Union{Int64, String}[2]]
        tbl = rt((h = rows,))
        @test [collect(r) for r in tbl.h] == rows
        # Read back with Missing added to the element union (nullable on read).
        @test eltype(eltype(tbl.h)) === Union{Missing, Int64, String} # observed read type
        @test_broken eltype(eltype(tbl.h)) === Union{Int64, String} # Missing is added on read
        # Dense or sparse union layout: recorded, not assumed.
        @test occursin("DenseUnion", string(typeof(tbl.h)))
    end

    @testset "empty list (list of null)" begin
        rows = [Missing[], Missing[]]
        tbl = rt((e = rows,))
        @test length.(tbl.e) == [0, 0]
        @test eltype(eltype(tbl.e)) === Missing
    end

    @testset "custom extension name" begin
        tbl = rt((c = [Tag(1), Tag(2)],))
        @test eltype(tbl.c) === Tag
        @test [x.x for x in tbl.c] == [1, 2]
        meta = Arrow.getmetadata(tbl.c)
        @test meta !== nothing
        @test get(meta, "ARROW:extension:name", nothing) == "veridian.probe.Tag"
    end

    @testset "schema-level metadata" begin
        tbl = rt((x = Int64[1, 2],); metadata = Dict("veridian.schema" => "v1"))
        meta = Arrow.getmetadata(tbl)
        @test meta !== nothing
        @test get(meta, "veridian.schema", nothing) == "v1"
    end

    @testset "non-nullable fields stay non-nullable" begin
        tbl = rt((a = Int64[1, 2], b = Union{Missing, Int64}[1, missing]))
        @test eltype(tbl.a) === Int64
        @test eltype(tbl.b) === Union{Missing, Int64}
    end
end

# The codec (D-100 work package 2): round trips and refusals.
using VeridianCanonical
include("support.jl")
include("vectors_test.jl")
include("shapes_test.jl")
include("refusal_test.jl")
include("ordinal_test.jl")
include("ordinal_lint_test.jl")
