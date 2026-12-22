"""
    VeridianReport

The demonstration report for a book of overnight swaps, as Markdown: `build_report` computes the
inputs (the FRTB GIRR delta charge of MAR21, the fair values of the swaps and the EBA risk
indicators over invented denominators), and `render_report` writes them. The rendering is a pure
function of its inputs. The denominators are invented and labelled so.

Vocabulary: bucket = all GIRR risk factors of one currency (MAR21.41); net delta = PV change per
unit rate summed over the trades (MAR21.19, MAR21.4(2)); charge = the largest scenario (MAR21.7).
"""
module VeridianReport

using Dates
using VeridianBatch
using VeridianFRTB
using VeridianInstruments
using VeridianIRSBook
import SHA
import VeridianCanonical
import VeridianCollateral

include("format.jl")
include("demo.jl")
include("inputs.jl")
include("chunks.jl")
include("render.jl")
include("submission.jl")
include("collateral_call_statement.jl")
include("vm_demo.jl")

export ReportInputs, build_report, build_report_from_chunks, render_report
export DEMO_DENOMINATORS, demo_definition, format_usd
export SubmissionHeader, SubmissionCell, submission_header, submission_cells, submission_checks,
    render_submission, cells_csv
export render_collateral_call_statement, vm_statement_single

end # module
