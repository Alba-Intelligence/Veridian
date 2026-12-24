# The full Arrow round trip of the stored records (TASK J5), run only with
# VERIDIAN_FULL_ROUNDTRIP=1: every golden case and both demo sides are written by
# VeridianResults, read back, and compared value by value; the cross-process check spawns two
# Julia processes. Each distinct record shape costs Arrow.jl a cold compile (about 10 to 40 s),
# so this file takes about 11 minutes. Included by runtests.jl after records_tests.jl.

@testset "FULL: every golden case is written and read back exactly, the hash is stable" begin
    boundary = Dict{String, Tuple{String, Any}}()
    for c in GOLDEN_CASES
        r = run_golden(c)
        try
            check_round_trip(r, run_golden(c))
        catch e
            e isa StorageBoundaryError || rethrow()
            boundary[c.id] = (e.field, e.value)
        end
    end
    @test isempty(boundary)
end

@testset "FULL: both demo sides store and read back exactly" begin
    for side in (:post, :receive)
        r = demo_result(side)
        check_round_trip(r, demo_result(side))
        @test r.outcome in (:delivery, :return, :no_collateral_call, :rejected)
    end
end

@testset "FULL: the exposure node reads back through Arrow" begin
    inp = demo_inputs(:post; calendars = DEMO_CALENDARS)
    pvs = priced_demo_book(VeridianCollateral.DEMO_TRADE_COUNT)
    dict = Dict{String, Decimal}(zip(pvs.ids, pvs.decs))
    e = netting_set_exposure(dict, inp.membership, inp.trade_references, "NS-1", "CP-1", Set(["NS-1"]))
    back = VR.read_result(arrow_bytes(exposure_record(e; base_currency = "USD")))
    @test back.trades == Int64(VeridianCollateral.DEMO_TRADE_COUNT)
    @test big(back.netting_set_exposure.units) // big(10)^4 == e.exposure

    partial = copy(dict)
    delete!(partial, "T0007")
    e2 = netting_set_exposure(partial, inp.membership, inp.trade_references, "NS-1", "CP-1", Set(["NS-1"]))
    @test VR.read_result(arrow_bytes(exposure_record(e2; base_currency = "USD"))).missing_present_values == ["T0007"]
end

@testset "FULL: collateral calls at different known_at give byte-identical Arrow files" begin
    c = golden("G-03")
    r1 = run_golden(c)
    terms = usd_terms(; c.terms...)
    r2 = collateral_call(
        c.exposure, terms, demo_schedule(lines = demo_lines()), NettingSetMembership(trade_ids = Set(["T-1"])),
        CollateralInventory(holdings = c.holdings), CollateralInventory(holdings = c.posted), c.prices,
        DEMO_FX, VALUATION_DATE; agreement_ref = AGREEMENT_REF, known_at = DateTime(2030, 1, 1, 9, 0),
        recorded_at = DateTime(2030, 1, 1, 9, 1), valuation_calendar = US_GOV,
        trade_references = demo_trade_refs(), netting_set_ref = NETTING_SET_REF, counterparty = COUNTERPARTY,
        known_netting_sets = KNOWN_NETTING_SETS
    )
    @test arrow_bytes(result_record(r1)) == arrow_bytes(result_record(r2))
end

# Cross-process stability: two separate Julia processes write the same golden cases; their
# Arrow files and result hashes must be identical (the writer is test/records_xproc_writer.jl).
@testset "FULL: two processes write the same bytes and hashes for two golden cases" begin
    julia = Base.julia_cmd()
    project = Base.active_project()
    writer = joinpath(@__DIR__, "records_xproc_writer.jl")
    dirs = [mktempdir() for _ in 1:2]
    for d in dirs
        run(pipeline(`$julia --project=$project $writer $d`; stdout = joinpath(d, "log.txt"), stderr = joinpath(d, "log.txt")))
    end
    for id in ("G-03", "G-17")
        @test isfile(joinpath(dirs[1], "$id.arrow"))
        @test read(joinpath(dirs[1], "$id.arrow")) == read(joinpath(dirs[2], "$id.arrow"))
        @test read(joinpath(dirs[1], "$id.hash")) == read(joinpath(dirs[2], "$id.hash"))
    end
end
