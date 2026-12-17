# The one conversion between a 0-based ordinal (D-121) and a Julia index (1-based):
# VeridianResults.ordinal_to_index and index_to_ordinal, and the decoder's use of them.

@testset "ordinal helpers: round trips and refusals (D-121)" begin
    @test VeridianResults.ordinal_to_index(0) == 1
    @test VeridianResults.ordinal_to_index(41) == 42
    @test VeridianResults.index_to_ordinal(1) == 0
    @test VeridianResults.index_to_ordinal(42) == 41
    @test all(VeridianResults.index_to_ordinal(VeridianResults.ordinal_to_index(i)) == i for i in 0:1000)
    @test all(VeridianResults.ordinal_to_index(VeridianResults.index_to_ordinal(j)) == j for j in 1:1000)
    @test_throws ArgumentError VeridianResults.ordinal_to_index(-1)
    @test_throws ArgumentError VeridianResults.index_to_ordinal(0)
    @test_throws ArgumentError VeridianResults.index_to_ordinal(-1)
end

@testset "decode at ordinal 0 and at the last ordinal" begin
    # A one-row scalar: its only row is ordinal 0.
    @test roundtrip(Int64(5)) == 5
    # A list of untagged integers: first and last elements, by ordinal.
    value = Any[Int64(10), Int64(20), Int64(30)]
    back = roundtrip(value)
    @test back[VeridianResults.ordinal_to_index(0)] == 10
    @test back[VeridianResults.ordinal_to_index(2)] == 30
    # A dense union column (the Arrow positions the decoder converts: type id
    # and offset, both 0-based on the Arrow side): first and last ordinal.
    io = IOBuffer()
    Arrow.write(io, (u = Union{Int64, String}[Int64(1), "two", Int64(3)],))
    seekstart(io)
    col = getproperty(Arrow.Table(io; convert = false), :u)
    @test VeridianResults.decode_at(col, VeridianResults.ordinal_to_index(0)) == 1
    @test VeridianResults.decode_at(col, VeridianResults.ordinal_to_index(2)) == 3
    # A negative ordinal is refused before any array is touched.
    @test_throws ArgumentError VeridianResults.decode_at(col, VeridianResults.ordinal_to_index(-1))
end
