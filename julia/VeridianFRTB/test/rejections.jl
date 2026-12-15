# Rejections: each must raise an ArgumentError that names the problem.
# Each rejection has a negative control: the same input with the fault removed passes.

# The message of the ArgumentError raised by f(), or nothing when f() returns.
function rejection_message(f)
    try
        f()
    catch e
        e isa ArgumentError || rethrow()
        return e.msg
    end
    return nothing
end

full(cur, amt = 1.0e6) = GirrBucket(cur, [t => amt for t in TENORS])

@testset "Rejection: tenors not exactly the ten prescribed" begin
    # Missing 30y.
    missing_30 = GirrBucket("EUR", [t => 1.0e6 for t in TENORS[1:9]])
    msg = rejection_message(() -> girr_delta_scenarios([missing_30]))
    @test msg !== nothing
    @test occursin("30.0", msg)
    @test occursin("EUR", msg) || occursin("missing", msg)
    # Negative control: all ten tenors pass.
    @test rejection_message(() -> girr_delta_scenarios([full("EUR")])) === nothing

    # An eleventh, non-prescribed tenor 0.75y.
    extra = GirrBucket("EUR", vcat([t => 1.0e6 for t in TENORS], [0.75 => 1.0e6]))
    msg = rejection_message(() -> girr_delta_scenarios([extra]))
    @test msg !== nothing
    @test occursin("0.75", msg)
    @test rejection_message(() -> girr_delta_scenarios([full("EUR")])) === nothing

    # Tenor 10y given twice, 30y missing.
    twice = GirrBucket("EUR", vcat([t => 1.0e6 for t in TENORS[1:9]], [10.0 => 1.0e6]))
    msg = rejection_message(() -> girr_delta_scenarios([twice]))
    @test msg !== nothing
    @test occursin("10.0", msg)
    @test rejection_message(() -> girr_delta_scenarios([full("EUR")])) === nothing

    # Empty bucket: no tenors at all.
    empty_bucket = GirrBucket("EUR", Pair{Float64,Float64}[])
    msg = rejection_message(() -> girr_delta_scenarios([empty_bucket]))
    @test msg !== nothing
    @test occursin("0.25", msg)
end

@testset "Rejection: non-finite amounts" begin
    for bad in (NaN, Inf, -Inf)
        b = GirrBucket("USD", [t => (t == 5.0 ? bad : 1.0e6) for t in TENORS])
        msg = rejection_message(() -> girr_delta_scenarios([b]))
        @test msg !== nothing
        @test occursin("5.0", msg)
        @test occursin("finite", msg)
    end
    # Negative control: the same bucket with a finite amount at 5y passes.
    @test rejection_message(() -> girr_delta_scenarios([GirrBucket("USD", [t => 1.0e6 for t in TENORS])])) === nothing
end

@testset "Rejection: duplicate currency" begin
    msg = rejection_message(() -> girr_delta_scenarios([full("EUR"), full("EUR", 2.0e6)]))
    @test msg !== nothing
    @test occursin("EUR", msg)
    @test occursin("duplicate", lowercase(msg))
    # Negative control: two different currencies pass.
    @test rejection_message(() -> girr_delta_scenarios([full("EUR"), full("USD")])) === nothing
end

@testset "Rejection: empty list of buckets" begin
    msg = rejection_message(() -> girr_delta_scenarios(GirrBucket{Float64}[]))
    @test msg !== nothing
    @test occursin("empty", lowercase(msg))
    @test rejection_message(() -> girr_delta_scenarios([full("EUR")])) === nothing
    @test rejection_message(() -> girr_delta_charge(GirrBucket{Float64}[])) !== nothing
end
