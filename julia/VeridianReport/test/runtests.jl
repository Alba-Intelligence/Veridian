using Test
using Dates
using VeridianInstruments: present_value, pay_fixed, receive_fixed
using VeridianBatch: plan, jobs_for, window_seconds
using VeridianIRSBook: demo_market, demo_book, ois_swap, book_charge
using VeridianReport
using VeridianCanonical: Money, YearFraction

const AS_OF = Date(2026, 12, 15)
const CURVE, FIXINGS, CALENDARS = demo_market(AS_OF)
const DEF = demo_definition()
const DEN = DEMO_DENOMINATORS

# The exception raised by f, or nothing when f returns.
function caught(f)
    try
        f()
    catch e
        return e
    end
    return nothing
end

one_swap(; id = "S1", direction = pay_fixed, notional = 1.0e7, rate = 0.035) =
    ois_swap(
    trade_id = id, effective = AS_OF, maturity = AS_OF + Year(5), direction = direction,
    notional = notional, rate = rate, spread = 0.0
)

indicator(r, id) = only(filter(i -> i.id == id, r.indicators))

# Maximal runs of lines starting with "|": the tables of a rendered report.
function table_blocks(text::AbstractString)
    blocks = String[]
    current = String[]
    for line in split(text, '\n')
        if startswith(line, "|")
            push!(current, line)
        elseif !isempty(current)
            push!(blocks, join(current, '\n'))
            empty!(current)
        end
    end
    isempty(current) || push!(blocks, join(current, '\n'))
    return blocks
end

@testset "fair values" begin
    s = one_swap()
    r = build_report([s], CURVE, FIXINGS, CALENDARS, DEF, DEN)
    pv = present_value(s, CURVE, FIXINGS, CALENDARS).amount
    if pv >= 0
        @test r.assets == pv
        @test r.liabilities == 0.0
    else
        @test r.assets == 0.0
        @test r.liabilities == -pv
    end

    # Opposite swaps on the same terms: the PVs are exact negations.
    pair = [one_swap(id = "S1"), one_swap(id = "S2", direction = receive_fixed)]
    rp = build_report(pair, CURVE, FIXINGS, CALENDARS, DEF, DEN)
    @test rp.assets == rp.liabilities
    @test rp.assets > 0
end

@testset "ratios by hand (2-swap book)" begin
    swaps = [one_swap(id = "S1"), one_swap(id = "S2", direction = receive_fixed, notional = 2.0e7, rate = 0.04)]
    den = (total_rwea = 1.0e9, total_assets = 1.0e10, total_liabilities = 2.0e10)
    r = build_report(swaps, CURVE, FIXINGS, CALENDARS, DEF, den)
    c = book_charge(swaps, CURVE, FIXINGS, CALENDARS)
    gross = sum(abs(present_value(s, CURVE, FIXINGS, CALENDARS).amount) for s in swaps)
    @test indicator(r, "MKR_6").ratio ≈ 12.5 * c.charge / 1.0e9 rtol = 1.0e-12
    @test indicator(r, "MKR_16").numerator ≈ gross rtol = 1.0e-12
    @test indicator(r, "MKR_16").ratio ≈ gross / 3.0e10 rtol = 1.0e-12   # (C + D): total assets plus total liabilities
    @test indicator(r, "MKR_19").ratio ≈ gross / 3.0e10 rtol = 1.0e-12
    @test 0 <= indicator(r, "MKR_6").ratio <= 1
end

@testset "charge printed equals book_charge" begin
    swaps = demo_book(20; seed = 1)
    r = build_report(swaps, CURVE, FIXINGS, CALENDARS, DEF, DEN)
    c = book_charge(swaps, CURVE, FIXINGS, CALENDARS)
    @test r.charge == c.charge
    @test occursin(format_usd(c.charge), render_report(r))
end

@testset "golden report (layout, not numbers)" begin
    r = build_report(demo_book(20; seed = 1), CURVE, FIXINGS, CALENDARS, DEF, DEN)
    golden = joinpath(@__DIR__, "golden_report.md")
    @test isfile(golden)
    @test render_report(r) == read(golden, String)
end

@testset "determinism" begin
    swaps = demo_book(20; seed = 1)
    text = render_report(build_report(swaps, CURVE, FIXINGS, CALENDARS, DEF, DEN))
    again = render_report(build_report(swaps, CURVE, FIXINGS, CALENDARS, DEF, DEN))
    @test text == again
    @test !occursin(r"\d{2}:\d{2}:\d{2}", text)   # no clock time: as_of is the only date, an input
end

@testset "denominators: rejected, or flagged when a ratio is above 1" begin
    swaps = [one_swap()]
    for field in (:total_rwea, :total_assets, :total_liabilities), bad in (0.0, -1.0, NaN, Inf)
        den = merge(DEN, NamedTuple{(field,)}((bad,)))
        e = caught(() -> build_report(swaps, CURVE, FIXINGS, CALENDARS, DEF, den))
        @test e isa ArgumentError
        @test occursin(string(field), e.msg)
    end
    small = merge(DEN, (total_assets = 1.0, total_liabilities = 1.0))
    text = render_report(build_report(swaps, CURVE, FIXINGS, CALENDARS, DEF, small))
    @test occursin("outside [0,1]: check the invented denominators", text)
end

@testset "every table carries paragraph or cell ids" begin
    swaps = demo_book(20; seed = 1)
    jobs = jobs_for(DEF, length(swaps); seconds_per_position = 0.01, seconds_per_curve_bump = 1.0)
    p = plan(jobs, 4, window_seconds(DEF))
    text = render_report(build_report(swaps, CURVE, FIXINGS, CALENDARS, DEF, DEN; plan = p))
    for needle in (
            "MAR21.19", "MAR21.42", "MAR21.6", "MAR21.7", "C 02.00", "r0540", "r0010", "c0010",
            "MKR_6", "MKR_16", "MKR_19", "F 01.01", "r0380", "F 01.02", "r0300",
            "F 10.00", "F 11.01", "F 11.02",
        )
        @test occursin(needle, text)
    end
    @test occursin("DEMONSTRATION REPORT: bank-wide denominators below are INVENTED", text)
    @test occursin("Critical path", text)
    @test occursin("Projected completion", text)
    blocks = table_blocks(text)
    @test !isempty(blocks)
    id_pattern = r"MAR21\.\d+|[CF] \d{2}\.\d{2}|MKR_\d+"
    @test all(b -> occursin(id_pattern, b), blocks)
end

include("chunks_test.jl")
include("submission_test.jl")
include("vm_statement_tests.jl")
include("vm_statement_text_tests.jl")
