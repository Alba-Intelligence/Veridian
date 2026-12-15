# Builds the IRS report from the chunk results of the distributed run, and checks it against the
# single-process report of the same book. Run by Veridian.Worker.IrsReportTest with the environment in
# control_plane/test/support/irs_report_env (VeridianResults, VeridianReport, VeridianIRSBook).
#
#   julia --project=irs_report_env build_report.jl OUT.md PRICE_LIST VALUE_LIST CHARGE_RESULT
#
# PRICE_LIST and VALUE_LIST are text files with one result file path per line, in chunk order.
# CHARGE_RESULT is the irs:charge result file. Writes the distributed report to OUT.md, prints
# whether it equals the single-process report byte for byte, and exits 1 when it does not (or when
# the charge of the chunks differs from the charge node's result). The plan is the one of
# julia/VeridianReport/bin/demo.jl (same jobs, same assumed durations, 4 workers).
using Dates
using VeridianBatch: jobs_for, plan, release_check, window_seconds
using VeridianIRSBook: demo_market, demo_book
using VeridianResults: read_result
using VeridianCanonical: Money, YearFraction
using VeridianReport

length(ARGS) == 4 || error("usage: build_report.jl OUT.md PRICE_LIST VALUE_LIST CHARGE_RESULT")
out_path, price_list, value_list, charge_path = ARGS

# The decoded rows hold a Money (units of 10^-4) and a YearFraction; build_report_from_chunks reads
# them as Float64 (its row shapes), so they are converted here, exactly for these magnitudes.
plain(x::Money) = Float64(x.units) / 10_000
plain(x::YearFraction) = Float64(x.value)
plain(x) = x

result_rows(path::AbstractString) =
    [NamedTuple{keys(r)}(map(plain, values(r))) for r in read_result(read(path))]

function read_chunks(list::AbstractString)
    paths = filter(!isempty, strip.(readlines(list)))
    return [result_rows(p) for p in paths]
end

const N_POSITIONS = 1000
const AS_OF = Date(2026, 12, 15)

definition = demo_definition()

# Durations are stated assumptions, not measurements (docs/design/batch-dsl.md).
jobs = jobs_for(definition, N_POSITIONS; chunk = 50, seconds_per_position = 0.5, seconds_per_curve_bump = 30.0)
the_plan = plan(jobs, 4, window_seconds(definition))
release_check(the_plan)

price = read_chunks(price_list)
value = read_chunks(value_list)
length(price) == 20 || error("expected 20 price chunk results, got $(length(price))")
length(value) == 20 || error("expected 20 value chunk results, got $(length(value))")

distributed = build_report_from_chunks(price, value, definition, DEMO_DENOMINATORS;
    plan = the_plan, curve_as_of = AS_OF)

charges = [r.amount for r in result_rows(charge_path) if r.scenario == "charge"]
length(charges) == 1 || error("the charge result has $(length(charges)) charge rows, expected 1")
isapprox(only(charges), distributed.charge; rtol = 1e-9) || error(
    "the charge of the chunks ($(distributed.charge)) differs from the irs:charge node ($(only(charges)))")

# The single-process report of the same book (demo.jl's computation).
swaps = demo_book(N_POSITIONS; as_of = AS_OF)
curve, fixings, calendars = demo_market(AS_OF)
single = build_report(swaps, curve, fixings, calendars, definition, DEMO_DENOMINATORS; plan = the_plan)

text_distributed = render_report(distributed)
text_single = render_report(single)
write(out_path, text_distributed)
println("report written to ", out_path)

charge_line = only([l for l in split(text_distributed, "\n") if startswith(l, "Charge, the largest")])
occursin(format_usd(distributed.charge), charge_line) || error("the charge line does not carry the charge: $charge_line")

if text_distributed == text_single
    println("distributed report == single-process report: byte for byte (", ncodeunits(text_single), " bytes)")
else
    lines_d = split(text_distributed, "\n")
    lines_s = split(text_single, "\n")
    k = findfirst(i -> i > length(lines_s) || i > length(lines_d) || lines_d[i] != lines_s[i], 1:max(length(lines_d), length(lines_s)))
    println(stderr, "distributed report differs from the single-process report at line ", k)
    println(stderr, "  distributed: ", k <= length(lines_d) ? lines_d[k] : "<end>")
    println(stderr, "  single:      ", k <= length(lines_s) ? lines_s[k] : "<end>")
    exit(1)
end
