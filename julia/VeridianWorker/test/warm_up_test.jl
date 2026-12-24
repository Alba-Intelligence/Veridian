# The warm-up the worker runs before `ready` (src/WarmUp.jl). Included by runtests.jl after
# production_models_test.jl, which registers the production models.

# In a fresh process, so that the cases run from the package image alone: this process has loaded Aqua and JET,
# which invalidate compiled methods (the Arrow writers), and a worker loads neither. No environment switch (D-143).
# The bound is generous; the measured time is printed.
@testset "after precompile the collateral cases run in under 5 s, with no environment switch" begin
    script = """
    using VeridianWorker
    const W = VeridianWorker
    requested = W.warm_up_collateral_requested()
    t = @elapsed ran = W.warm_up_collateral(mktempdir(); log = IOBuffer())
    ok = sort(ran) == sort([W.COLLATERAL_WARM_UP_PV, W.COLLATERAL_EXPOSURE, W.VM_COLLATERAL_CALL])
    print(requested, " ", ok, " ", t)
    """
    out = split(read(`$(Base.julia_cmd()) $WORKER_FLAGS --project=$PROJECT -e $script`, String))
    requested, ran_all, t = parse(Bool, out[1]), parse(Bool, out[2]), parse(Float64, out[3])
    println("collateral cases in a process started from the package image: ", round(t; digits = 3), " s")
    @test !requested
    @test ran_all
    @test t < 5
end

# The golden records (D-143 guard). The golden cases of VeridianCollateral (G-01 to G-42, table and inputs as
# in its golden tests) give collateral calls. The raw record of each (result_record, the type the Arrow writer
# compiles for) has a Julia type; a type the warm-up never produced is a shape that a first real job would compile
# (tens of seconds), so the test lists the golden ids whose type is not among the warm-up's record types. The warm-up
# records come from W.case_record (the same inputs, run directly: no Arrow compile in the test).
module GoldenRecords

    using Dates, Test
    using VeridianCollateral

    include(joinpath(pkgdir(VeridianCollateral), "test", "helpers.jl"))
    include(joinpath(pkgdir(VeridianCollateral), "test", "golden_cases.jl"))

    # The collateral call of a golden case, with the inputs of golden_tests.jl (run_golden there).
    function run_golden(c::GoldenCase)
        terms = usd_terms(; c.terms...)
        inventory_held = CollateralInventory(holdings = c.holdings)
        inventory_posted = c.posted_absent ? nothing : CollateralInventory(holdings = c.posted)
        membership = NettingSetMembership(trade_ids = Set(["T-1"]))
        schedule = demo_schedule(lines = c.lines === nothing ? demo_lines() : c.lines)
        return variation_margin_result(
            c.exposure, terms, schedule, membership, inventory_held, c.prices, DEMO_FX, VALUATION_DATE;
            inventory_posted = inventory_posted
        )
    end

    "The Julia type of the raw record (result_record) of each golden case, by id."
    function raw_types()::Dict{String, DataType}
        return Dict{String, DataType}(c.id => typeof(VeridianCollateral.result_record(run_golden(c))) for c in GOLDEN_CASES)
    end

end # module GoldenRecords

"The ids of the golden cases whose stored record type is not in `warmed`."
golden_ids_not_warmed(types::Dict{String, DataType}, warmed::Set{DataType})::Vector{String} =
    sort!([id for (id, t) in types if !(t in warmed)])

# The golden cases whose record no job can give, with the reason. Only these are left out of the guard, and the
# test checks that each is indeed not warmed (an entry that a warm-up case covers must be removed).
const NOT_A_JOB_RECORD = Dict(
    "G-38" => "an absent posted inventory: collateral_inventory_posted is a required input of " *
        "collateral:vm_collateral_call, so its absence is a Rejection, never a stored record",
)

@testset "every golden case's raw record type was produced by the collateral warm-up (D-143)" begin
    # the warm-up cases run directly (no job, no Arrow): their outcomes and raw record types
    warm = Dict(c.name => W.case_record(c) for c in W.COLLATERAL_WARM_UP_CASES)
    for c in W.COLLATERAL_WARM_UP_CASES
        c.vm && @test warm[c.name].outcome == c.outcome
    end
    warmed = Set{DataType}(typeof(r) for r in values(warm))
    types = GoldenRecords.raw_types()
    println("golden raw record types: ", length(Set(values(types))), "; warm-up record types: ", length(warmed))
    # a failure lists the golden ids; the cases no job can give are named in NOT_A_JOB_RECORD
    @test golden_ids_not_warmed(types, warmed) == sort!(collect(keys(NOT_A_JOB_RECORD)))
    # negative control: with no warmed type every golden case is listed
    @test golden_ids_not_warmed(types, Set{DataType}()) == sort!(collect(keys(types)))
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
                W.COLLATERAL_WARM_UP_PV, W.COLLATERAL_EXPOSURE, W.VM_COLLATERAL_CALL,
            ]
        )
    end
    withenv("VERIDIAN_WARM_UP_COLLATERAL" => "0") do
        @test !W.warm_up_collateral_requested()
    end
end

@testset "a collateral model that fails in the warm-up stops the worker" begin
    W.register_model!(W.VM_COLLATERAL_CALL, (job, inputs, prerequisites) -> throw(W.Rejection("collateral broken on purpose")))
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
        push!(cases, W.CollateralCase("wrong_outcome", "post", "as_priced", "no_collateral_call"; changes = ["minimum_transfer_amount" => "0.00"]))
        e = try
            mktempdir() do root
                W.warm_up_collateral(root; log = IOBuffer())
            end
            nothing
        catch err
            err
        end
        @test e isa W.WarmUpError && occursin("expected no_collateral_call", sprint(showerror, e))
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
