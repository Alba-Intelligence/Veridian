# The submission view (spec specs/regulatory/19d-demo-submission-view.allium). Included from runtests.jl,
# which defines CURVE, FIXINGS, CALENDARS, DEF, DEN and AS_OF.

const SUB_DEMO01_ROWS = ["0010", "0020", "0030", "0040", "0050", "0060", "0070", "0080", "0090", "0100"]

# Written by hand from the spec: 10 x 3 cells for C DEMO.01, 3 x 3 + 1 for C DEMO.02, 12 published cells.
const SUB_EXPECTED_KEYS = sort(
    vcat(
        [("C DEMO.01", r, c) for r in SUB_DEMO01_ROWS for c in ("0010", "0020", "0030")],
        [("C DEMO.02", r, c) for r in ("0010", "0020", "0030") for c in ("0010", "0020", "0030")],
        [("C DEMO.02", "0040", "0030")],
        [
            ("C 02.00", "0540", "0010"), ("C 02.00", "0010", "0010"),
            ("F 10.00", "0010", "0010"), ("F 10.00", "0010", "0020"), ("F 10.00", "0020", "0010"), ("F 10.00", "0020", "0020"),
            ("F 11.01", "0010", "0010"), ("F 11.01", "0010", "0020"), ("F 11.02", "0010", "0005"), ("F 11.02", "0010", "0007"),
            ("F 01.01", "0380", "0010"), ("F 01.02", "0300", "0010"),
        ]
    )
)

sub_cell(cells, t, r, c) = only(filter(x -> x.template == t && x.row == r && x.column == c, cells))

# The report with one field replaced: the test copy of the inputs for a failing check.
function with_field(r::ReportInputs, name::Symbol, value)
    vals = Any[f === name ? value : getfield(r, f) for f in fieldnames(ReportInputs)]
    return ReportInputs(vals...)
end

sub_report(; n = 20) = build_report(demo_book(n; seed = 1), CURVE, FIXINGS, CALENDARS, DEF, DEN)

@testset "submission: cell set and hand-checkable values" begin
    r = sub_report()
    cells = submission_cells(r)
    @test length(cells) == 52
    @test sort([(c.template, c.row, c.column) for c in cells]) == SUB_EXPECTED_KEYS
    @test [t.tenor for t in r.tenors] == [0.25, 0.5, 1.0, 2.0, 3.0, 5.0, 10.0, 15.0, 20.0, 30.0]
    # MAR21.42 Table 1, GIRR regular volatility currency, as written by hand (no MAR21.44 reduction).
    rw = [0.017, 0.017, 0.016, 0.013, 0.012, 0.011, 0.011, 0.011, 0.011, 0.011]
    for (i, w) in enumerate(rw)
        @test sub_cell(cells, "C DEMO.01", SUB_DEMO01_ROWS[i], "0020").value ≈ w atol = 1.0e-12
        net = sub_cell(cells, "C DEMO.01", SUB_DEMO01_ROWS[i], "0010").value
        @test sub_cell(cells, "C DEMO.01", SUB_DEMO01_ROWS[i], "0030").value ≈ w * net rtol = 1.0e-9
    end
    @test sub_cell(cells, "C DEMO.02", "0040", "0030").value == r.charge
    @test sub_cell(cells, "C 02.00", "0540", "0010").value ≈ 12.5 * r.charge rtol = 1.0e-12
    @test sub_cell(cells, "C 02.00", "0010", "0010").value == DEN.total_rwea
    @test sub_cell(cells, "F 01.01", "0380", "0010").value == DEN.total_assets
    @test sub_cell(cells, "F 01.02", "0300", "0010").value == DEN.total_liabilities
    @test sub_cell(cells, "F 10.00", "0010", "0010").value == r.assets
    @test sub_cell(cells, "F 10.00", "0010", "0020").value == r.liabilities
    for (t, row, col) in (
            ("F 10.00", "0020", "0010"), ("F 10.00", "0020", "0020"), ("F 11.01", "0010", "0010"),
            ("F 11.01", "0010", "0020"), ("F 11.02", "0010", "0005"), ("F 11.02", "0010", "0007"),
        )
        @test sub_cell(cells, t, row, col).value == 0.0
    end
    @test sub_cell(cells, "C DEMO.02", "0010", "0030").value == r.scenarios[1].amount
end

@testset "submission: checks PASS for the demo book, FAIL shown for a broken copy" begin
    r = sub_report()
    lines = split(render_submission(r), '\n')
    chk = filter(l -> startswith(l, "| CHK"), lines)
    @test length(chk) == 9   # CHK1, CHK2, CHK3 x3 scenarios, CHK4, CHK5 x3 indicators
    @test !isempty(chk)
    @test all(l -> occursin("| PASS |", l), chk)
    @test !any(l -> occursin("| FAIL |", l), chk)
    for id in ("CHK1", "CHK2", "CHK3", "CHK4", "CHK5")
        @test any(l -> startswith(l, "| " * id * " |"), chk)
    end

    bad = with_field(r, :charge, 1.1 * r.charge)
    blines = split(render_submission(bad), '\n')
    bchk = filter(l -> startswith(l, "| CHK"), blines)
    @test any(l -> startswith(l, "| CHK1 | FAIL |"), bchk)
    @test !any(l -> startswith(l, "| CHK1 | PASS |"), bchk)
    bcsv = split(chomp(cells_csv(bad)), '\n')
    @test length(bcsv) == 53
end

@testset "submission: CSV shape" begin
    r = sub_report()
    csv = cells_csv(r)
    @test endswith(csv, "\n")
    lines = split(chomp(csv), '\n')
    @test lines[1] == "template,row,column,value,source"
    @test length(lines) == 53
    @test all(l -> count(==(','), l) == 4, lines)
    @test !occursin('"', csv)
    keys = [Tuple(split(l, ',')[1:3]) for l in lines[2:end]]
    @test issorted(keys)
    @test allunique(keys)
end

@testset "submission: determinism" begin
    r = sub_report()
    @test render_submission(r) == render_submission(r)
    @test cells_csv(r) == cells_csv(r)
    again = sub_report()
    @test render_submission(again) == render_submission(r)
    @test cells_csv(again) == cells_csv(r)
end

@testset "submission: NOT A FILING and INVENTED in the first lines" begin
    text = render_submission(sub_report())
    head = join(first(split(text, '\n'), 6), '\n')
    @test occursin("NOT A FILING", head)
    @test occursin("INVENTED", head)
    @test occursin("DEMO ENTITY (invented)", head)
    @test occursin("no EBA taxonomy version", head)
    @test occursin("NOT A FILING", last(split(chomp(text), '\n')))
end

@testset "submission: 1000-swap text prints each template heading once" begin
    r = build_report(demo_book(1000; as_of = AS_OF), CURVE, FIXINGS, CALENDARS, DEF, DEN)
    lines = split(render_submission(r), '\n')
    for code in ("C DEMO.01", "C DEMO.02")
        @test count(l -> startswith(l, code * " - "), lines) == 1
    end
    @test count(l -> startswith(l, "Published templates"), lines) == 1
    @test length(split(chomp(cells_csv(r)), '\n')) == 53
end

@testset "submission: golden files (generated once, reviewed)" begin
    r = sub_report()
    gmd = joinpath(@__DIR__, "golden_submission.md")
    gcsv = joinpath(@__DIR__, "golden_submission.csv")
    @test isfile(gmd)
    @test isfile(gcsv)
    @test render_submission(r) == read(gmd, String)
    @test cells_csv(r) == read(gcsv, String)
end
