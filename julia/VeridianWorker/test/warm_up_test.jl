# The warm-up the worker runs before `ready` (src/WarmUp.jl). Included by runtests.jl after
# production_models_test.jl, which registers the production models.

# First in this file, and before any collateral run in this process: the cases must run fast from the package
# image alone, with no environment switch (D-143). The bound is generous; the measured time is printed.
@testset "after precompile the collateral cases run in under 5 s, with no environment switch" begin
    @test !W.warm_up_collateral_requested()
    t = @elapsed ran = W.warm_up_collateral(mktempdir(); log = IOBuffer())
    println("collateral cases in a process started from the package image: ", round(t; digits = 3), " s")
    @test sort(ran) == sort([W.COLLATERAL_WARM_UP_PV, W.COLLATERAL_EXPOSURE, W.COLLATERAL_VM_CALL])
    @test t < 5
end

@testset "warm-up runs every production model" begin
    ran = W.warm_up(log = IOBuffer())
    @test sort(ran) == sort([W.IRS_PRICE_CHUNK, W.IRS_VALUE_CHUNK, W.IRS_CHARGE])
end

@testset "the collateral warm-up is opt-in (VERIDIAN_WARM_UP_COLLATERAL=1) and runs its three models" begin
    @test !W.warm_up_collateral_requested()
    withenv("VERIDIAN_WARM_UP_COLLATERAL" => "1") do
        @test W.warm_up_collateral_requested()
        ran = W.warm_up(log = IOBuffer())
        @test sort(ran) == sort(
            [
                W.IRS_PRICE_CHUNK, W.IRS_VALUE_CHUNK, W.IRS_CHARGE,
                W.COLLATERAL_WARM_UP_PV, W.COLLATERAL_EXPOSURE, W.COLLATERAL_VM_CALL,
            ]
        )
    end
    withenv("VERIDIAN_WARM_UP_COLLATERAL" => "0") do
        @test !W.warm_up_collateral_requested()
    end
end

@testset "a collateral model that fails in the warm-up stops the worker" begin
    W.register_model!(W.COLLATERAL_VM_CALL, (job, inputs, prerequisites) -> throw(W.Rejection("collateral broken on purpose")))
    try
        e = try
            withenv("VERIDIAN_WARM_UP_COLLATERAL" => "1") do
                W.warm_up(log = IOBuffer())
            end
            nothing
        catch err
            err
        end
        @test e isa W.WarmUpError && occursin("collateral broken on purpose", sprint(showerror, e))
    finally
        W.register_production_models!()
    end
end

@testset "a collateral case with another outcome stops the warm-up" begin
    cases = W.COLLATERAL_WARM_UP_CASES
    saved = copy(cases)
    try
        empty!(cases)
        push!(cases, W.CollateralCase("wrong_outcome", "post", "as_priced", "no_call"; changes = ["minimum_transfer_amount" => "0.00"]))
        e = try
            mktempdir() do root
                W.warm_up_collateral(root; log = IOBuffer())
            end
            nothing
        catch err
            err
        end
        @test e isa W.WarmUpError && occursin("expected no_call", sprint(showerror, e))
    finally
        empty!(cases)
        append!(cases, saved)
    end
end

@testset "a model that fails in the warm-up stops the worker" begin
    W.register_model!(W.IRS_VALUE_CHUNK, (job, inputs, prerequisites) -> throw(W.Rejection("broken on purpose")))
    try
        e = try
            W.warm_up(log = IOBuffer())
            nothing
        catch err
            err
        end
        @test e !== nothing && occursin("broken on purpose", sprint(showerror, e))
    finally
        W.register_production_models!()
    end
end

@testset "bin/worker.jl warms up before ready and leaves no result file" begin
    dir = mktempdir()
    r = run_worker(Vector{UInt8}[]; env_extra = Dict("VERIDIAN_RESULT_DIR" => dir, "VERIDIAN_WARM_UP" => "1"))
    @test r.code == 0
    @test types(r.frames) == ["ready"]
    @test occursin("warm-up done", r.stderr)
    @test isempty(readdir(dir))
end

@testset "VERIDIAN_WARM_UP: 0 skips the warm-up, another value stops the worker" begin
    r = run_worker(Vector{UInt8}[]; env_extra = Dict("VERIDIAN_WARM_UP" => "0"))
    @test r.code == 0
    @test types(r.frames) == ["ready"]
    @test occursin("warm-up skipped", r.stderr)
    @test !occursin("warm-up done", r.stderr)

    r = run_worker(Vector{UInt8}[]; env_extra = Dict("VERIDIAN_WARM_UP" => "no"))
    @test r.code == 3
    @test isempty(r.frames)
    @test occursin("VERIDIAN_WARM_UP", r.stderr)
end
