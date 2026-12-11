# Ordinal lint over this package's src/ (rules and regexes: julia/ordinal_lint.jl).
include(joinpath(@__DIR__, "..", "..", "ordinal_lint.jl"))

@testset "ordinal lint: self-test controls" begin
    @test isempty(ordinal_lint_selftest())
end

@testset "ordinal lint: src/ has no untagged literal ordinal indexing" begin
    violations = ordinal_lint(joinpath(@__DIR__, "..", "src"))
    @test isempty(violations)
    for (path, n, text) in violations
        @info "ordinal lint" path n text
    end
end
