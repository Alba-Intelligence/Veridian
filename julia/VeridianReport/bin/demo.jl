# The IRS demonstration in one process: book, batch definition and plan, charge, report.
#   julia --project=julia/VeridianReport/test julia/VeridianReport/bin/demo.jl [n_positions] [output.md] [submission.md submission.csv]
# The distributed run of the same book (real workers) is the test
# control_plane/test/veridian/worker/irs_distributed_test.exs; its charge equals this one.
using Dates
using VeridianBatch: jobs_for, plan, release_check, window_seconds
using VeridianIRSBook: demo_market, demo_book
using VeridianReport

n = length(ARGS) >= 1 ? parse(Int, ARGS[1]) : 1000
out = length(ARGS) >= 2 ? ARGS[2] : nothing
length(ARGS) == 3 && error("demo.jl: give both the submission text path and the CSV path, or neither")
sub_text = length(ARGS) >= 4 ? ARGS[3] : nothing
sub_csv = length(ARGS) >= 4 ? ARGS[4] : nothing

as_of = Date(2026, 12, 15)
curve, fixings, calendars = demo_market(as_of)
swaps = demo_book(n; as_of)
definition = demo_definition()

# Durations are stated assumptions, not measurements (docs/design/batch-dsl.md).
jobs = jobs_for(definition, n; chunk = 50, seconds_per_position = 0.5, seconds_per_curve_bump = 30.0)
the_plan = plan(jobs, 4, window_seconds(definition))
release_check(the_plan)

inputs = build_report(swaps, curve, fixings, calendars, definition, DEMO_DENOMINATORS; plan = the_plan)
report = render_report(inputs)
out === nothing ? print(report) : (write(out, report); println("report written to ", out))
if sub_text !== nothing
    write(sub_text, render_submission(inputs))
    write(sub_csv, cells_csv(inputs))
    println("submission written to ", sub_text, " and ", sub_csv)
end
