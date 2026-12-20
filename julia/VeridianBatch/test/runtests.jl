# Tests for VeridianBatch (D-122 prototype). Written before the implementation.
using Test
using VeridianBatch

# The exception thrown by `f`, or `nothing` when it returns.
function thrown(f)
    try
        f()
    catch e
        return e
    end
    return nothing
end

# The worked example of D-122: every day at 21:00, book BK, GIRR delta (USD) and the charge,
# results by 03:00 next day.
worked() = BatchDefinition(
    "BK-GIRR-EOD",
    Perimeter(:book, "BK"),
    [GirrDeltaMeasure("USD"), GirrDeltaChargeMeasure("USD")],
    DailySchedule(21, 0, "Europe/London"),
    Deadline(3, 0; escalation_lead_minutes = 60),
)

@testset "constructors: the worked example is accepted" begin
    def = worked()
    @test def.perimeter.kind == :book
    @test def.perimeter.id == "BK"
    @test length(def.measures) == 2
    @test def.measures[1].bump_bp == 1.0
    @test length(def.measures[1].tenors) == 10
    @test def.measures[1].tenors[end] == 30.0
    @test def.deadline.days_after == 1
    @test window_seconds(def) == 6 * 3600.0
end

@testset "constructors: Perimeter" begin
    e = thrown(() -> Perimeter(:fund, "BK"))
    @test e isa ArgumentError
    @test occursin("kind", sprint(showerror, e))
    for k in (:desk, :book, :legal_entity)
        @test Perimeter(k, "X").kind == k
    end
    e = thrown(() -> Perimeter(:book, ""))
    @test e isa ArgumentError
    @test occursin("id", sprint(showerror, e))
end

@testset "constructors: GIRR delta measures" begin
    e = thrown(() -> GirrDeltaMeasure("usd"))
    @test e isa ArgumentError
    @test occursin("currency", sprint(showerror, e))
    e = thrown(() -> GirrDeltaChargeMeasure("US"))
    @test e isa ArgumentError
    @test occursin("currency", sprint(showerror, e))
    for bad in (0.0, -1.0)
        e = thrown(() -> GirrDeltaMeasure("USD"; bump_bp = bad))
        @test e isa ArgumentError
        @test occursin("bump_bp", sprint(showerror, e))
    end
    e = thrown(() -> GirrDeltaMeasure("USD"; tenors = Float64[]))
    @test e isa ArgumentError
    @test occursin("tenors", sprint(showerror, e))
    e = thrown(() -> GirrDeltaMeasure("USD"; tenors = [1.0, -2.0]))
    @test e isa ArgumentError
    @test occursin("tenors", sprint(showerror, e))
    @test GirrDeltaMeasure("EUR"; bump_bp = 5).bump_bp == 5.0
    @test GirrDeltaMeasure("EUR"; bump_bp = 0.01).bump_bp == 0.01
    @test_throws ArgumentError GirrDeltaMeasure("EUR"; bump_bp = 1.001)   # finer than the hash resolution
end

@testset "constructors: DailySchedule" begin
    e = thrown(() -> DailySchedule(-1, 0, "Europe/London"))
    @test e isa ArgumentError
    @test occursin("hour", sprint(showerror, e))
    e = thrown(() -> DailySchedule(24, 0, "Europe/London"))
    @test e isa ArgumentError
    @test occursin("hour", sprint(showerror, e))
    e = thrown(() -> DailySchedule(21, 60, "Europe/London"))
    @test e isa ArgumentError
    @test occursin("minute", sprint(showerror, e))
    e = thrown(() -> DailySchedule(21, -1, "Europe/London"))
    @test e isa ArgumentError
    @test occursin("minute", sprint(showerror, e))
    e = thrown(() -> DailySchedule(21, 0, ""))
    @test e isa ArgumentError
    @test occursin("time_zone", sprint(showerror, e))
end

@testset "constructors: Deadline" begin
    e = thrown(() -> Deadline(-1, 0; escalation_lead_minutes = 0))
    @test e isa ArgumentError
    @test occursin("hour", sprint(showerror, e))
    e = thrown(() -> Deadline(24, 0; escalation_lead_minutes = 0))
    @test e isa ArgumentError
    @test occursin("hour", sprint(showerror, e))
    e = thrown(() -> Deadline(3, 60; escalation_lead_minutes = 0))
    @test e isa ArgumentError
    @test occursin("minute", sprint(showerror, e))
    e = thrown(() -> Deadline(3, 0; days_after = -1, escalation_lead_minutes = 0))
    @test e isa ArgumentError
    @test occursin("days_after", sprint(showerror, e))
    e = thrown(() -> Deadline(3, 0; escalation_lead_minutes = -5))
    @test e isa ArgumentError
    @test occursin("escalation_lead_minutes", sprint(showerror, e))
end

@testset "constructors: BatchDefinition" begin
    sched = DailySchedule(21, 0, "Europe/London")
    per = Perimeter(:book, "BK")
    ms = [GirrDeltaMeasure("USD")]
    dl = Deadline(3, 0; escalation_lead_minutes = 60)

    e = thrown(() -> BatchDefinition("", per, ms, sched, dl))
    @test e isa ArgumentError
    @test occursin("name", sprint(showerror, e))

    e = thrown(() -> BatchDefinition("b", per, GirrDeltaMeasure[], sched, dl))
    @test e isa ArgumentError
    @test occursin("measures", sprint(showerror, e))

    e = thrown(() -> BatchDefinition("b", per, [GirrDeltaMeasure("USD"), GirrDeltaMeasure("USD")], sched, dl))
    @test e isa ArgumentError
    @test occursin("measures", sprint(showerror, e))

    # deadline not after the start: same clock time on the same day, or earlier on the same day
    e = thrown(() -> BatchDefinition("b", per, ms, sched, Deadline(21, 0; days_after = 0, escalation_lead_minutes = 0)))
    @test e isa ArgumentError
    @test occursin("deadline", sprint(showerror, e))
    e = thrown(() -> BatchDefinition("b", per, ms, sched, Deadline(20, 0; days_after = 0, escalation_lead_minutes = 0)))
    @test e isa ArgumentError
    @test occursin("deadline", sprint(showerror, e))

    # the escalation lead cannot exceed the window (6 hours here)
    e = thrown(() -> BatchDefinition("b", per, ms, sched, Deadline(3, 0; escalation_lead_minutes = 361)))
    @test e isa ArgumentError
    @test occursin("escalation_lead_minutes", sprint(showerror, e))
end

# Hash: every field of the definition, changed alone, changes the hash ----------

function variant(;
        name = "BK-GIRR-EOD", kind = :book, id = "BK", measures = nothing,
        hour = 21, minute = 0, zone = "Europe/London",
        dhour = 3, dminute = 0, days = 1, lead = 60
    )
    ms = something(measures, [GirrDeltaMeasure("USD"), GirrDeltaChargeMeasure("USD")])
    return BatchDefinition(
        name, Perimeter(kind, id), ms, DailySchedule(hour, minute, zone),
        Deadline(dhour, dminute; days_after = days, escalation_lead_minutes = lead)
    )
end

@testset "definition_hash: stable and sensitive to each field" begin
    base = definition_hash(worked())
    @test base isa String
    @test length(base) == 64
    @test definition_hash(worked()) == base
    @test definition_hash(variant()) == base

    changed = [
        variant(name = "BK-GIRR-EOD-2"),
        variant(kind = :desk),
        variant(id = "BK2"),
        variant(measures = [GirrDeltaMeasure("USD")]),
        variant(measures = [GirrDeltaMeasure("USD"), GirrDeltaChargeMeasure("EUR")]),
        variant(measures = [GirrDeltaMeasure("USD"; bump_bp = 2.0), GirrDeltaChargeMeasure("USD")]),
        variant(measures = [GirrDeltaMeasure("USD"; tenors = [0.25, 0.5, 1.0]), GirrDeltaChargeMeasure("USD")]),
        variant(hour = 20),
        variant(minute = 30),
        variant(zone = "America/New_York"),
        variant(dhour = 4),
        variant(dminute = 30),
        variant(days = 2),
        variant(lead = 30),
    ]
    hashes = [definition_hash(d) for d in changed]
    for (k, h) in enumerate(hashes)
        @test h != base
    end
    @test length(unique(hashes)) == length(hashes)
end

# CPM and list scheduling on the hand example: diamond A(2) -> B(3), C(1) -> D(2), window 10.
diamond() = [
    Job("A", 2.0, String[]),
    Job("B", 3.0, ["A"]),
    Job("C", 1.0, ["A"]),
    Job("D", 2.0, ["B", "C"]),
]

@testset "CPM on the diamond (computed by hand)" begin
    p = plan(diamond(), 2, 10.0)
    @test p.earliest_start == Dict("A" => 0.0, "B" => 2.0, "C" => 2.0, "D" => 5.0)
    @test p.latest_start == Dict("A" => 3.0, "B" => 5.0, "C" => 7.0, "D" => 8.0)
    @test p.slack == Dict("A" => 3.0, "B" => 3.0, "C" => 5.0, "D" => 3.0)
    @test p.critical_path == ["A", "B", "D"]
    @test p.critical_path_seconds == 7.0
    @test p.window_seconds == 10.0
    @test p.workers == 2
end

@testset "list scheduling: projected completion differs from the critical path" begin
    # Three independent 3 s jobs on 2 workers: the critical path is 3 s, the projection is 6 s.
    jobs = [Job("X", 3.0, String[]), Job("Y", 3.0, String[]), Job("Z", 3.0, String[])]
    p = plan(jobs, 2, 10.0)
    @test p.critical_path_seconds == 3.0
    @test p.projected_completion == 6.0
    @test p.feasible
    # The diamond on 2 workers finishes at 7 s, the same as its critical path.
    @test plan(diamond(), 2, 10.0).projected_completion == 7.0
    # On 1 worker the diamond takes all its work: 2 + 3 + 1 + 2 = 8 s.
    @test plan(diamond(), 1, 10.0).projected_completion == 8.0
end

@testset "release_check: infeasible plans are refused with both numbers" begin
    jobs = [Job("X", 3.0, String[]), Job("Y", 3.0, String[]), Job("Z", 3.0, String[])]
    p = plan(jobs, 2, 5.0)
    @test !p.feasible
    @test p.projected_completion == 6.0
    e = thrown(() -> release_check(p))
    @test e isa ScheduleInfeasible
    msg = sprint(showerror, e)
    @test occursin(string(p.projected_completion), msg)
    @test occursin(string(p.window_seconds), msg)
    @test occursin("projected completion", msg)
    # a feasible plan passes the check silently
    @test release_check(plan(diamond(), 2, 10.0)) === nothing
end

@testset "early warning" begin
    p = plan(diamond(), 2, 10.0)
    # at the start of a feasible plan the remaining work projects to 7 s, within 10 s
    @test early_warning(p, 0.0, Set{String}()) == false
    # A finished at 2 s; B then takes 9 s instead of 3 s: B 2->11, D after B 11->13 > 10
    @test early_warning(p, 2.0, Set(["A"]); observed_durations = Dict("B" => 9.0)) == true
    # the same state without the delay stays within the window
    @test early_warning(p, 2.0, Set(["A"])) == false
    e = thrown(() -> early_warning(p, 2.0, Set(["ghost"])))
    @test e isa ArgumentError
    @test occursin("ghost", sprint(showerror, e))
end

@testset "graph validation: cycle and unknown dependency" begin
    cyc = [Job("x", 1.0, ["a"]), Job("a", 1.0, ["b"]), Job("b", 1.0, ["a"])]
    e = thrown(() -> plan(cyc, 1, 10.0))
    @test e isa ArgumentError
    msg = sprint(showerror, e)
    @test occursin("cycle", msg)
    @test occursin("\"a\"", msg) || occursin("\"b\"", msg)
    @test !occursin("\"x\"", msg)

    unknown = [Job("a", 1.0, ["ghost"])]
    e = thrown(() -> plan(unknown, 1, 10.0))
    @test e isa ArgumentError
    @test occursin("ghost", sprint(showerror, e))

    dup = [Job("a", 1.0, String[]), Job("a", 2.0, String[])]
    e = thrown(() -> plan(dup, 1, 10.0))
    @test e isa ArgumentError
    @test occursin("\"a\"", sprint(showerror, e))

    e = thrown(() -> plan(diamond(), 0, 10.0))
    @test e isa ArgumentError
    @test occursin("workers", sprint(showerror, e))
end

@testset "jobs_for: the demo graph for USD at 1000 positions" begin
    jobs = jobs_for(worked(), 1000; chunk = 50, seconds_per_position = 0.5, seconds_per_curve_bump = 30.0)
    @test length(jobs) == 11 + 20 + 1 + 1
    ids = [j.id for j in jobs]
    @test length(unique(ids)) == length(ids)
    byid = Dict(j.id => j for j in jobs)
    stage1 = [j for j in jobs if startswith(j.id, "curve/")]
    reval = [j for j in jobs if startswith(j.id, "reval/")]
    @test length(stage1) == 11
    @test length(reval) == 20
    @test all(isempty(j.depends_on) for j in stage1)
    @test all(length(j.depends_on) == 11 for j in reval)
    @test all(j.duration_seconds == 25.0 for j in reval)
    @test all(j.duration_seconds == 30.0 for j in stage1)
    net = only([j for j in jobs if startswith(j.id, "net/")])
    @test length(net.depends_on) == 20
    charge = only([j for j in jobs if startswith(j.id, "charge/")])
    @test charge.depends_on == [net.id]
    # the planner accepts the graph and every job is reachable
    p = plan(jobs, 4, window_seconds(worked()))
    @test p.feasible
    @test length(p.earliest_start) == 33
    # 1000 positions with chunk 50 gives 20 revaluation chunks; 1001 gives 21
    @test length([j for j in jobs_for(worked(), 1001; chunk = 50, seconds_per_position = 0.5, seconds_per_curve_bump = 30.0) if startswith(j.id, "reval/")]) == 21
end

@testset "demo refused at release when it cannot fit the window" begin
    jobs = jobs_for(worked(), 1000; chunk = 50, seconds_per_position = 100.0, seconds_per_curve_bump = 30.0)
    p = plan(jobs, 4, window_seconds(worked()))
    @test !p.feasible
    e = thrown(() -> release_check(p))
    @test e isa ScheduleInfeasible
    @test occursin(string(p.projected_completion), sprint(showerror, e))
end

@testset "determinism: same inputs, same plan" begin
    jobs = jobs_for(worked(), 1000; chunk = 50, seconds_per_position = 0.5, seconds_per_curve_bump = 30.0)
    p1 = plan(jobs, 4, 21600.0)
    p2 = plan(reverse(jobs), 4, 21600.0)
    @test p1 == p2
    @test plan(diamond(), 2, 10.0) == plan(diamond(), 2, 10.0)
end

include("variation_margin_tests.jl")
