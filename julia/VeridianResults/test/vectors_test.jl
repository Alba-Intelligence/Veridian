# Every value in the frozen result and content vectors round-trips: the codec
# invariant canonical_bytes(read_result(write_result(v))) == canonical_bytes(v).

@testset "result vectors round trip" begin
    doc = fixture_document("canonical_v1_vectors.json")
    @test doc["scheme"] == SCHEME
    @test length(doc["vectors"]) >= 40
    for entry in doc["vectors"]
        value = fixture_value(entry["value"])
        @test bytes2hex(canonical_bytes(value)) == entry["bytes_hex"]  # the builder is faithful
        @test same_canonical(roundtrip(value), value)
    end
end

@testset "content vectors round trip" begin
    doc = fixture_document("content_v1_vectors.json")
    @test doc["scheme"] == SCHEME
    @test length(doc["vectors"]) >= 40
    for entry in doc["vectors"]
        value = fixture_value(entry["value"])
        @test bytes2hex(canonical_bytes(value)) == entry["bytes_hex"]
        @test same_canonical(roundtrip(value), value)
    end
end
