# The warm-up the worker runs before `ready` (src/WarmUp.jl). Included by runtests.jl after
# production_models_test.jl, which registers the production models.

@testset "warm-up runs every production model" begin
    ran = W.warm_up(log = IOBuffer())
    @test sort(ran) == sort([W.IRS_PRICE_CHUNK, W.IRS_VALUE_CHUNK, W.IRS_CHARGE])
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
