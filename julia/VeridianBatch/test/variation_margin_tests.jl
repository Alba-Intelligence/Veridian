# Tests for the variation margin measure (TASK J8). Included by runtests.jl after the IRS tests.

# TASK J8: the variation margin measure -------------------------------------------------

# Pinned before the variation margin measure existed: the IRS demo definition keeps its hash.
const IRS_DEMO_HASH = "9b01660ab884b14cd7b4e8c493afbb8ef789b83d584b476d30c9bdaf1d4a0741"
# Pinned once the measure existed: a regression pin of the canonical encoding of vm_only() below.
const VM_ONLY_HASH = "beddb8f788fccaac7ab5786c5f16c85acc4016dce67bb06e21f25c4ea0a0d4f7"

@testset "pinned: the IRS demo definition hash is unchanged" begin
    @test definition_hash(worked()) == IRS_DEMO_HASH
end

const CURVE_IDS_USD = [
    "curve/USD/base", "curve/USD/tenor-0.25y", "curve/USD/tenor-0.5y", "curve/USD/tenor-1.0y",
    "curve/USD/tenor-2.0y", "curve/USD/tenor-3.0y", "curve/USD/tenor-5.0y", "curve/USD/tenor-10.0y",
    "curve/USD/tenor-15.0y", "curve/USD/tenor-20.0y", "curve/USD/tenor-30.0y",
]

@testset "golden: an IRS-only definition produces the jobs it produced before" begin
    jobs = jobs_for(worked(), 120; chunk = 50, seconds_per_position = 0.5, seconds_per_curve_bump = 30.0)
    expected = vcat(
        [(id, 30.0) for id in CURVE_IDS_USD],
        [
            ("reval/USD/chunk-0000", 25.0), ("reval/USD/chunk-0001", 25.0), ("reval/USD/chunk-0002", 10.0),
            ("net/USD", 60.0), ("charge/USD", 60.0),
        ],
    )
    @test [(j.id, j.duration_seconds) for j in jobs] == expected
    @test all(isempty(j.depends_on) for j in jobs if startswith(j.id, "curve/"))
    @test all(j.depends_on == CURVE_IDS_USD for j in jobs if startswith(j.id, "reval/"))
    @test only([j for j in jobs if j.id == "net/USD"]).depends_on ==
        ["reval/USD/chunk-0000", "reval/USD/chunk-0001", "reval/USD/chunk-0002"]
    @test only([j for j in jobs if j.id == "charge/USD"]).depends_on == ["net/USD"]
    @test all(isempty(j.model) && isempty(j.input_names) for j in jobs)
end

vm_measure(; agreement = "CSA-CP1-NS1", netting = "NS-1", currency = "USD", view = "as_priced") =
    VariationMarginMeasure(agreement, netting, currency, view)

vm_only(; view = "as_priced") = BatchDefinition(
    "BK-VM-EOD",
    Perimeter(:book, "BK"),
    [vm_measure(view = view)],
    DailySchedule(21, 0, "Europe/London"),
    Deadline(3, 0; escalation_lead_minutes = 60),
)

@testset "constructors: VariationMarginMeasure" begin
    m = vm_measure()
    @test m.agreement_ref == "CSA-CP1-NS1"
    @test m.netting_set_ref == "NS-1"
    @test m.currency == "USD"
    @test m.book_view == "as_priced"
    @test vm_measure(view = "mirror").book_view == "mirror"
    @test vm_measure() isa VeridianBatch.Measure
    for bad in ("Mirror", "", "as priced", "none")
        e = thrown(() -> vm_measure(view = bad))
        @test e isa ArgumentError
        @test occursin("book_view", sprint(showerror, e))
    end
    # no default book view: the argument is required
    @test_throws MethodError VariationMarginMeasure("CSA-CP1-NS1", "NS-1", "USD")
    e = thrown(() -> vm_measure(agreement = ""))
    @test e isa ArgumentError
    @test occursin("agreement_ref", sprint(showerror, e))
    e = thrown(() -> vm_measure(agreement = "CSA/1"))
    @test e isa ArgumentError
    @test occursin("agreement_ref", sprint(showerror, e))
    e = thrown(() -> vm_measure(netting = ""))
    @test e isa ArgumentError
    @test occursin("netting_set_ref", sprint(showerror, e))
    e = thrown(() -> vm_measure(currency = "usd"))
    @test e isa ArgumentError
    @test occursin("currency", sprint(showerror, e))
end

@testset "constructors: variation margin measures must not share an agreement or netting set" begin
    per = Perimeter(:book, "BK")
    sched = DailySchedule(21, 0, "Europe/London")
    dl = Deadline(3, 0; escalation_lead_minutes = 60)
    e = thrown(
        () -> BatchDefinition(
            "b", per,
            [vm_measure(netting = "NS-1"), vm_measure(netting = "NS-2")], sched, dl
        )
    )
    @test e isa ArgumentError
    @test occursin("agreement_ref", sprint(showerror, e))
    e = thrown(
        () -> BatchDefinition(
            "b", per,
            [vm_measure(agreement = "A1"), vm_measure(agreement = "A2")], sched, dl
        )
    )
    @test e isa ArgumentError
    @test occursin("netting_set_ref", sprint(showerror, e))
end

@testset "variation margin jobs: topology for 1000 positions in chunks of 50" begin
    def = vm_only()
    jobs = jobs_for(def, 1000; chunk = 50, seconds_per_position = 0.5, seconds_per_curve_bump = 30.0)
    # the curves of the currency are made for the margin measure, and nothing else of the IRS stages
    @test length(jobs) == 11 + 20 + 1 + 1
    @test isempty([j for j in jobs if startswith(j.id, "reval/") || startswith(j.id, "net/")])
    pv = [j for j in jobs if startswith(j.id, "pv/")]
    ex = [j for j in jobs if startswith(j.id, "exposure/")]
    vc = [j for j in jobs if startswith(j.id, "vm_collateral_call/")]
    @test length(pv) == 1000 ÷ 50
    @test length(ex) == 1
    @test length(vc) == 1
    @test [j.id for j in pv] == ["pv/CSA-CP1-NS1/chunk-$(lpad(k, 4, '0'))" for k in 0:19]
    @test all(j.model == "irs:pv_chunk" for j in pv)
    @test all(j.depends_on == CURVE_IDS_USD for j in pv)
    @test all(j.duration_seconds == 25.0 for j in pv)
    ex = only(ex)
    @test ex.id == "exposure/NS-1"
    @test ex.model == "collateral:exposure"
    @test ex.duration_seconds == 60.0
    @test ex.depends_on == [j.id for j in pv]
    @test ex.input_names == ["chunk_$(lpad(k - 1, 4, '0'))" => pv[k].id for k in 1:length(pv)]
    vc = only(vc)
    @test vc.id == "vm_collateral_call/CSA-CP1-NS1"
    @test vc.model == "collateral:vm_collateral_call"
    @test vc.depends_on == [ex.id]
    @test vc.input_names == ["exposure" => ex.id]
    # the planner accepts the graph (no cycle) and the exposure starts after every chunk has finished
    p = plan(jobs, 4, window_seconds(def))
    @test p.earliest_start[ex.id] == maximum(p.earliest_start[j.id] + j.duration_seconds for j in pv)
    @test p.earliest_start[vc.id] == p.earliest_start[ex.id] + ex.duration_seconds
end

@testset "variation margin jobs: a partial last chunk and a shared curve set" begin
    # 120 positions in chunks of 50: three chunks of 50, 50 and 20 positions
    jobs = jobs_for(vm_only(), 120; chunk = 50, seconds_per_position = 0.5, seconds_per_curve_bump = 30.0)
    pv = [j for j in jobs if startswith(j.id, "pv/")]
    @test [j.duration_seconds for j in pv] == [25.0, 25.0, 10.0]
    @test length([j for j in jobs if startswith(j.id, "curve/")]) == 11
    # an IRS USD measure and a USD margin measure share one set of curve jobs
    both = BatchDefinition(
        "BK-BOTH", Perimeter(:book, "BK"),
        [GirrDeltaMeasure("USD"), GirrDeltaChargeMeasure("USD"), vm_measure()],
        DailySchedule(21, 0, "Europe/London"), Deadline(3, 0; escalation_lead_minutes = 60)
    )
    jobs2 = jobs_for(both, 120; chunk = 50, seconds_per_position = 0.5, seconds_per_curve_bump = 30.0)
    @test length([j for j in jobs2 if startswith(j.id, "curve/")]) == 11
    @test length(jobs2) == 11 + 3 + 1 + 1 + 3 + 1 + 1
    @test plan(jobs2, 4, window_seconds(both)).feasible
end

@testset "variation margin jobs: two builds are equal" begin
    a = jobs_for(vm_only(), 1000; chunk = 50, seconds_per_position = 0.5, seconds_per_curve_bump = 30.0)
    b = jobs_for(vm_only(), 1000; chunk = 50, seconds_per_position = 0.5, seconds_per_curve_bump = 30.0)
    @test a == b
end

@testset "variation margin: the book view changes the hash, not the job ids" begin
    @test definition_hash(vm_only(view = "as_priced")) != definition_hash(vm_only(view = "mirror"))
    ids(view) = [
        j.id for j in jobs_for(
                vm_only(view = view), 120; chunk = 50,
                seconds_per_position = 0.5, seconds_per_curve_bump = 30.0
            )
    ]
    @test ids("as_priced") == ids("mirror")
    base = definition_hash(vm_only())
    @test base != definition_hash(worked())
    changed = [
        vm_only(view = "mirror"),
        BatchDefinition(
            "BK-VM-EOD", Perimeter(:book, "BK"), [vm_measure(agreement = "CSA-CP2-NS1")],
            DailySchedule(21, 0, "Europe/London"), Deadline(3, 0; escalation_lead_minutes = 60)
        ),
        BatchDefinition(
            "BK-VM-EOD", Perimeter(:book, "BK"), [vm_measure(netting = "NS-2")],
            DailySchedule(21, 0, "Europe/London"), Deadline(3, 0; escalation_lead_minutes = 60)
        ),
        BatchDefinition(
            "BK-VM-EOD", Perimeter(:book, "BK"), [vm_measure(currency = "EUR")],
            DailySchedule(21, 0, "Europe/London"), Deadline(3, 0; escalation_lead_minutes = 60)
        ),
    ]
    hashes = [definition_hash(d) for d in changed]
    @test all(h != base for h in hashes)
    @test length(unique(hashes)) == length(hashes)
end

@testset "variation margin: the pinned hash of the margin definition" begin
    @test definition_hash(vm_only()) == VM_ONLY_HASH
end

margin_jobs(view) = jobs_for(
    vm_only(view = view), 120; chunk = 50,
    seconds_per_position = 0.5, seconds_per_curve_bump = 30.0
)

@testset "literal inputs: the exposure job carries the book view, the others none" begin
    jobs = margin_jobs("as_priced")
    ex = only([j for j in jobs if startswith(j.id, "exposure/")])
    @test ex.literal_inputs == ["book_view" => "as_priced"]
    @test only([j for j in margin_jobs("mirror") if startswith(j.id, "exposure/")]).literal_inputs ==
        ["book_view" => "mirror"]
    @test all(isempty(j.literal_inputs) for j in jobs if !startswith(j.id, "exposure/"))
    # the IRS stages carry none either
    @test all(
        isempty(j.literal_inputs) for j in jobs_for(
                worked(), 120; chunk = 50,
                seconds_per_position = 0.5, seconds_per_curve_bump = 30.0
            )
    )
end

@testset "literal inputs: two measures differing only in book view differ in the exposure job" begin
    a = margin_jobs("as_priced")
    b = margin_jobs("mirror")
    @test [j.id for j in a] == [j.id for j in b]
    @test a != b
    @test [j for j in a if !startswith(j.id, "exposure/")] == [j for j in b if !startswith(j.id, "exposure/")]
end

@testset "literal inputs: the definition hash does not change" begin
    @test definition_hash(vm_only()) == VM_ONLY_HASH
    @test definition_hash(worked()) == IRS_DEMO_HASH
end
