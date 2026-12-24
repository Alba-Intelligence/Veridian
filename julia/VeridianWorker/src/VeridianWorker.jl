"""
    VeridianWorker

The Julia worker of the control plane (docs/design/worker-wire.md, version 1).
It reads bundles of jobs from stdin as length-prefixed JSON frames, runs the
registered model of each job, writes the canonical result file and reports each
job on stdout. Logs go to stderr.
"""
module VeridianWorker

using Dates: Dates, Date, DateTime
using JSON: JSON
using PrecompileTools: @setup_workload, @compile_workload
using SHA: SHA
using VeridianCanonical: SCHEME, result_id, Money, YearFraction
using VeridianCollateral: VeridianCollateral, InputError, StorageBoundaryError, calendar_named, exposure_record,
    collateral_call, netting_set_exposure, parse_agreement, parse_csa_terms, parse_fx_rates, parse_inventory,
    parse_membership, parse_prices, parse_schedule, parse_trade_references, result_record
using VeridianFRTB: GirrBucket, girr_delta_scenarios, TENORS
using VeridianIRSBook: demo_book, demo_market, demo_calendars, book_sensitivities, net_sensitivities
using VeridianInstruments: present_value
import VeridianResults

include("Wire.jl")
include("Messages.jl")
include("Models.jl")
include("TestModels.jl")
include("ProductionModels.jl")
include("PvChunk.jl")
include("CollateralModels.jl")
include("Loop.jl")
include("WarmUpCollateral.jl")
include("WarmUp.jl")

export ProtocolError, read_frame, write_frame
export Bundle, Job, Input, Prerequisite, Stop, decode_command
export encode_ready, encode_started, encode_succeeded, encode_rejected
export Rejection, register_model!, registered_models
export test_model_code, register_test_models!
export production_model_code, register_production_models!
export main, run_from_environment
export warm_up, WarmUpError

# Test hook: a print at load time must go to stderr, never to the wire (bin/worker.jl).
function __init__()
    get(ENV, "VERIDIAN_TEST_PRINT_AT_LOAD", "") == "1" && println("printed at load by VeridianWorker")
    return nothing
end

end # module
