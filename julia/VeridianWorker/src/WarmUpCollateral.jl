# The collateral part of the warm-up (TASK J7; included by WarmUp.jl's module, after CollateralModels.jl).
# Each case is one pass of irs:pv_chunk -> collateral:exposure -> collateral:vm_collateral_call, through warm_up_job: the
# same path as a real job (bundle decoding, input files, the result file, and its read-back). The Arrow writer
# and reader compile once per record shape (docs/design/open-tasks.md, J5), and a record's shape is its Julia
# type: which keys are present (a nothing value is absent), the element types of the pool lines and checks, and
# whether a pool is empty. A case is an input (a CSA term, a holding, a price, an FX rate) that gives one shape.
# The cases with `held`, `posted`, `prices` or `fx` replace the demo fixture of that file (the inputs only; the
# code paths are the same). The inputs are files in a directory of the warm-up's mktempdir: nothing reaches a
# result directory. case_record runs the same inputs through the model functions without a job and without the
# codec: the warm-up test uses it to check outcomes and record types fast (no Arrow compile).

const COLLATERAL_WARM_UP_AS_OF = "2026-12-15T00:00:00.000000Z"
const COLLATERAL_WARM_UP_PV = production_model_code("irs:pv_chunk")

"A warm-up case: `name`, the demo `side`, the `view` (as_priced or mirror), the CSA term `changes`, the
number of trades `n` and the chunk size, the chunk indexes `skip` left out, and the `outcome` the collateral call
must give (a `vm` false case checks the exposure only). `held`, `posted` (the holdings of the inventories, as
JSON values), `prices` and `fx` (the JSON documents) replace the demo fixtures; nothing keeps the fixture.
`terminated` true terminates every trade of the book (each chunk's terminated_trades names all its trades) and
leaves the netting set with no member: the real zero exposure. `extra_lines` (JSON values) are added to the
lines of the demo schedule."
struct CollateralCase
    name::String
    side::String
    view::String
    n::Int
    size::Int
    skip::Vector{Int}
    changes::Vector{Pair{String, Any}}
    vm::Bool
    outcome::String
    held::Union{Nothing, Vector{Dict{String, Any}}}
    posted::Union{Nothing, Vector{Dict{String, Any}}}
    prices::Union{Nothing, Dict{String, Any}}
    fx::Union{Nothing, Dict{String, Any}}
    terminated::Bool
    extra_lines::Vector{Dict{String, Any}}
end

CollateralCase(
    name, side, view, outcome; n = 1, size = 1, skip = Int[], changes = [], vm = true,
    held = nothing, posted = nothing, prices = nothing, fx = nothing, terminated = false,
    extra_lines = Dict{String, Any}[]
) = CollateralCase(
    name, side, view, n, size, collect(Int, skip),
    Pair{String, Any}[String(k) => v for (k, v) in changes], vm, outcome,
    held, posted, prices, fx, terminated, collect(Dict{String, Any}, extra_lines)
)

"A cash holding of the warm-up inputs, in its own currency (quantity is the cash amount)."
warm_cash(currency::AbstractString, quantity::AbstractString)::Dict{String, Any} = Dict{String, Any}(
    "asset_ref" => currency * "-CASH", "description" => currency * " cash", "asset_class" => "cash",
    "form" => "cash", "currency" => currency, "quantity" => quantity,
)

"A USD security holding of the warm-up inputs (quantity is the face amount, maturity an ISO date)."
warm_security(ref::AbstractString, asset_class::AbstractString, quantity::AbstractString, maturity::AbstractString)::Dict{String, Any} =
    Dict{String, Any}(
    "asset_ref" => ref, "description" => ref, "asset_class" => asset_class, "form" => "security",
    "currency" => "USD", "quantity" => quantity, "maturity_date" => maturity,
)

"The prices document of the warm-up inputs: the price (per 100) of each asset ref, valued on the valuation date."
warm_prices(prices::Dict{String, String})::Dict{String, Any} = Dict{String, Any}(
    "valuation_date" => "2026-12-15", "prices" => Dict{String, Any}(prices),
)

const WARM_UST_F = warm_security("UST-F", "US Treasury", "2000000.00", "2029-12-15")
const WARM_IG = warm_security("IG-CORP", "investment-grade corporate bond", "1000000.00", "2031-12-15")

# One case per raw record type (the type of result_record, which the Arrow writer compiles for). Each case below
# gives one type; the golden group it covers (test/golden_cases.jl ids, same raw type) is in its comment:
#   delivery_bank               G-02, G-03, G-07, G-29, G-32, G-37, G-39 (empty pools)
#   no_collateral_call                     G-01, G-25 (empty pools)
#   cash_delivery               G-04, G-05, G-06, G-10, G-11, G-12, G-13, G-16, G-23, G-28, G-30, G-31, G-34, G-40
#                               (cash pool; foreign cash G-16 and return G-05 have the same type)
#   cash_no_collateral_call                G-08, G-09, G-26 (cash pool, no collateral call)
#   security_delivery           G-15, G-18 (security pool with maturity and price)
#   security_no_collateral_call            G-19 (security pool, no collateral call)
#   concentration_breached      G-14, G-17, G-24 (mixed pool, concentration check)
#   posted_cash_no_collateral_call         G-36 (posted cash pool, no collateral call)
#   posted_cash_return          G-33 (posted cash pool, return)
#   posted_mixed               G-35 (both pools, security and foreign cash posted)
#   rejected_missing_term       G-27a, G-27b (rejections {reason, item}; empty pools, kept, L-5)
#   rejected_missing_price      a security with no price alone in the pool (no golden case)
#   rejected_ineligible_mixed   G-20 (cash and an ineligible security: the pools of a rejection are kept, L-5)
#   rejected_missing_fx         G-21 (cash and foreign cash with no FX rate)
#   rejected_price_mixed        G-22 (cash and a security with no price)
#   rejected_no_maturity        G-41 (a security with no maturity date: no line)
#   rejected_unknown_currency   G-42 (rejections with sub_reason, no amount stored in the unknown base)
#   rejected_unknown_line_ccy   G-42b (sub_reason, a complete pool kept)
#   G-38 (an absent posted inventory) is not a shape a job gives: the posted inventory is a required input of
#   the job, so its absence is a Rejection, never a stored record (warm_up_test.jl names it).
#   exposure_missing_pv         the collateral:exposure record of a missing present value (not a collateral call)
#   exposure_no_trade           the collateral:exposure record (trades = 0) of a netting set with every trade
#                               terminated (M-2; the collateral call on it has the type of no_collateral_call)
const COLLATERAL_WARM_UP_CASES = CollateralCase[
    CollateralCase("exposure_no_trade", "post", "as_priced", "no_collateral_call"; n = 2, terminated = true),
    CollateralCase("delivery_bank", "post", "as_priced", "delivery"; changes = ["minimum_transfer_amount" => "0.00"]),
    CollateralCase("no_collateral_call", "post", "as_priced", "no_collateral_call"; changes = ["minimum_transfer_amount" => "1000000000.00"]),
    CollateralCase("rejected_missing_term", "post", "as_priced", "rejected"; changes = ["minimum_transfer_amount" => nothing]),
    CollateralCase("exposure_missing_pv", "post", "as_priced", ""; n = 2, skip = [1], vm = false),
    # Pools of the book of 20 trades (exposure +8,730,210.23 on the mirror view, the receive side).
    CollateralCase("cash_delivery", "receive", "mirror", "delivery"; n = 20, size = 5, held = [warm_cash("USD", "1000000.00")]),
    CollateralCase("cash_no_collateral_call", "receive", "mirror", "no_collateral_call"; n = 20, size = 5, held = [warm_cash("USD", "8500000.00")]),
    CollateralCase(
        "security_delivery", "receive", "mirror", "delivery"; n = 20, size = 5,
        held = [WARM_UST_F], prices = warm_prices(Dict("UST-F" => "98.50"))
    ),
    CollateralCase(
        "security_no_collateral_call", "receive", "mirror", "no_collateral_call"; n = 20, size = 5,
        held = [warm_security("UST-F", "US Treasury", "8800000.00", "2029-12-15")], prices = warm_prices(Dict("UST-F" => "98.50"))
    ),
    CollateralCase(
        "concentration_breached", "receive", "mirror", "delivery"; n = 20, size = 5,
        held = [warm_cash("USD", "500000.00"), WARM_IG], prices = warm_prices(Dict("IG-CORP" => "100.00"))
    ),
    CollateralCase(
        "posted_cash_no_collateral_call", "post", "as_priced", "no_collateral_call"; n = 20, size = 5,
        posted = [warm_cash("USD", "8330210.23")]
    ),
    CollateralCase(
        "posted_cash_return", "post", "as_priced", "return"; n = 20, size = 5,
        posted = [warm_cash("USD", "9500000.00")]
    ),
    CollateralCase(
        "posted_mixed", "post", "as_priced", "delivery"; n = 20, size = 5,
        held = [WARM_UST_F],
        posted = [warm_cash("EUR", "2000000.00"), warm_security("UST-5-10", "US Treasury", "1000000.00", "2034-12-15")],
        prices = warm_prices(Dict("UST-F" => "98.50", "UST-5-10" => "101.25"))
    ),
    CollateralCase(
        "rejected_missing_price", "receive", "mirror", "rejected"; n = 20, size = 5,
        held = [WARM_UST_F], prices = warm_prices(Dict{String, String}())
    ),
    CollateralCase(
        "rejected_unknown_currency", "receive", "mirror", "rejected"; n = 20, size = 5,
        held = [warm_cash("USD", "400000.00")], changes = ["base_currency" => "XYZ"],
        fx = Dict{String, Any}("valuation_date" => "2026-12-15", "base_currency" => "XYZ", "rates" => Dict{String, Any}())
    ),
    CollateralCase(
        "rejected_ineligible_mixed", "receive", "mirror", "rejected"; n = 20, size = 5,
        held = [warm_cash("USD", "500000.00"), warm_security("ACME", "common stock", "10000.00", "2031-12-15")],
        prices = warm_prices(Dict("ACME" => "50.00"))
    ),
    CollateralCase(
        "rejected_missing_fx", "receive", "mirror", "rejected"; n = 20, size = 5,
        held = [warm_cash("USD", "500000.00"), warm_cash("CHF", "1000000.00")]
    ),
    CollateralCase(
        "rejected_price_mixed", "receive", "mirror", "rejected"; n = 20, size = 5,
        held = [warm_cash("USD", "500000.00"), WARM_UST_F], prices = warm_prices(Dict{String, String}())
    ),
    CollateralCase(
        "rejected_no_maturity", "receive", "mirror", "rejected"; n = 20, size = 5,
        held = [delete!(warm_security("UST-NOMAT", "US Treasury", "1000000.00", "2029-12-15"), "maturity_date")],
        prices = warm_prices(Dict("UST-NOMAT" => "99.00"))
    ),
    CollateralCase(
        "rejected_unknown_line_ccy", "receive", "mirror", "rejected"; n = 20, size = 5,
        held = [warm_cash("USD", "400000.00")],
        extra_lines = [
            Dict{String, Any}(
                "line_ref" => "XYZ cash", "asset_class" => "cash", "form" => "cash", "currency" => "XYZ", "haircut" => "0",
            ),
        ]
    ),
]

collateral_bytes(s::AbstractString) = Vector{UInt8}(codeunits(String(s)))

"The bytes of the demo fixture `file` of `side` of VeridianCollateral."
function collateral_fixture(side::AbstractString, file::AbstractString)
    package = pkgdir(VeridianCollateral)
    package === nothing && throw(WarmUpError("the VeridianCollateral package has no directory: no demo fixtures"))
    return collateral_bytes(read(joinpath(package, "demo", side, file), String))
end

"The csa_terms of `side` with `changes` applied (a nothing value removes the field)."
function collateral_terms(side::AbstractString, changes)
    terms = JSON.parse(String(collateral_fixture(side, "csa_terms.json")))
    for (key, value) in changes
        value === nothing ? delete!(terms, key) : (terms[key] = value)
    end
    return collateral_bytes(JSON.json(terms))
end

"The schedule of `side` with `extra_lines` added (the demo fixture as it is when there are none)."
function collateral_schedule(side::AbstractString, extra_lines)
    isempty(extra_lines) && return collateral_fixture(side, "schedule.json")
    schedule = JSON.parse(String(collateral_fixture(side, "schedule.json")))
    append!(schedule["lines"], extra_lines)
    return collateral_bytes(JSON.json(schedule))
end

"The membership and trade reference files of a netting set of `n` trades (netting set NS-1, counterparty CP-1)."
function netting_files(n::Integer)::Dict{String, Vector{UInt8}}
    ids = ["T" * lpad(string(i), 4, '0') for i in 1:n]
    refs = [Dict("trade_id" => id, "counterparty_ref" => "CP-1", "netting_set_ref" => "NS-1") for id in ids]
    return Dict{String, Vector{UInt8}}(
        "netting_set_membership" => collateral_bytes(JSON.json(Dict("trade_ids" => ids))),
        "trade_references" => collateral_bytes(JSON.json(Dict("trades" => refs))),
    )
end

"The scalar files of the irs:pv_chunk job of chunk `index` of an `n`-trade book in chunks of `size`."
function chunk_files(n::Integer, size::Integer, index::Integer)::Dict{String, Vector{UInt8}}
    return Dict{String, Vector{UInt8}}(
        "seed" => collateral_bytes("1"),
        "n_positions" => collateral_bytes(string(n)),
        "chunk_index" => collateral_bytes(string(index)),
        "chunk_size" => collateral_bytes(string(size)),
        "as_of" => collateral_bytes("2026-12-15"),
    )
end

"The files as job inputs (name, content id, file reference), each written into a new directory under `root`."
function job_inputs(root::AbstractString, files::AbstractDict{String, Vector{UInt8}})::Vector{Dict{String, Any}}
    dir = mktempdir(root)
    return [
        begin
            path = joinpath(dir, name)
            write(path, files[name])
            Dict{String, Any}("name" => name, "content_id" => "content/sha256_v1/" * WARM_UP_ID, "ref" => file_uri(path))
        end
            for name in sort!(collect(keys(files)))
    ]
end

"The prerequisite of a job from a succeeded reply: its result id and reference."
prerequisite_of(name::AbstractString, reply) =
    Dict{String, Any}("name" => name, "result_id" => reply["result_hash"], "ref" => reply["result_ref"])

"The stored record of a succeeded reply, read back from its result file (the check a real job's result passes)."
read_reply(reply) = VeridianResults.read_result(read(file_path(reply["result_ref"])))

"The bytes of an inventory document (`holdings`), or of the demo fixture `file` when the case gives no holdings."
inventory_bytes(holdings, side::AbstractString, file::AbstractString) =
    holdings === nothing ? collateral_fixture(side, file) : collateral_bytes(JSON.json(Dict("holdings" => holdings)))

"""
    case_files(case) -> NamedTuple

The inputs of `case`, by job: `chunks` (the chunk index and the files of each irs:pv_chunk job, in order),
`exposure` (the collateral:exposure files) and `vm` (the collateral:vm_collateral_call files, nothing when `case.vm` is false).
"""
function case_files(case::CollateralCase)
    chunks = [(index, chunk_files(case.n, case.size, index)) for index in 0:div(case.n - 1, case.size) if !(index in case.skip)]
    if case.terminated
        for (index, files) in chunks
            ids = ["T" * lpad(string(k), 4, '0') for k in (index * case.size + 1):min((index + 1) * case.size, case.n)]
            files["terminated_trades"] = collateral_bytes(JSON.json(ids))
        end
    end
    members = case.terminated ? 0 : case.n
    exposure = netting_files(members)
    exposure["agreement"] = collateral_fixture(case.side, "agreement.json")
    exposure["book_view"] = collateral_bytes(case.view)
    case.vm || return (chunks = chunks, exposure = exposure, vm = nothing)
    vm = netting_files(members)
    vm["agreement"] = collateral_fixture(case.side, "agreement.json")
    vm["csa_terms"] = collateral_terms(case.side, case.changes)
    vm["eligible_collateral_schedule"] = collateral_schedule(case.side, case.extra_lines)
    vm["collateral_inventory"] = inventory_bytes(case.held, case.side, "inventory_held.json")
    vm["collateral_inventory_posted"] = inventory_bytes(case.posted, case.side, "inventory_posted.json")
    vm["collateral_prices"] = case.prices === nothing ?
        collateral_fixture(case.side, "prices.json") : collateral_bytes(JSON.json(case.prices))
    vm["fx_rates"] = case.fx === nothing ?
        collateral_fixture(case.side, "fx_rates.json") : collateral_bytes(JSON.json(case.fx))
    vm["valuation_date"] = collateral_bytes("2026-12-15")
    return (chunks = chunks, exposure = exposure, vm = vm)
end

"""
    collateral_case(root, case; log) -> NamedTuple

Runs one pass of `case` under `root` through warm_up_job: the irs:pv_chunk results, collateral:exposure and, when
`case.vm`, collateral:vm_collateral_call. Returns the stored record of the last model run (the collateral call, or the exposure).
A model that does not succeed throws a WarmUpError.
"""
function collateral_case(root::AbstractString, case::CollateralCase; log::IO)
    files = case_files(case)
    prerequisites = Any[]
    for (index, chunk) in files.chunks
        reply = warm_up_job(
            root, COLLATERAL_WARM_UP_PV, job_inputs(root, chunk), Any[], log; as_of = COLLATERAL_WARM_UP_AS_OF
        )
        push!(prerequisites, prerequisite_of("chunk_$index", reply))
    end
    exposure = warm_up_job(
        root, COLLATERAL_EXPOSURE, job_inputs(root, files.exposure), prerequisites, log;
        as_of = COLLATERAL_WARM_UP_AS_OF
    )
    vm_files = files.vm
    vm_files === nothing && return read_reply(exposure)
    vm = warm_up_job(
        root, VM_COLLATERAL_CALL, job_inputs(root, vm_files), [prerequisite_of("exposure", exposure)], log;
        as_of = COLLATERAL_WARM_UP_AS_OF
    )
    return read_reply(vm)
end

"""
    case_record(case) -> NamedTuple

The record of `case` as the model functions return it (before the codec): the same inputs as collateral_case,
run directly, with no job, no files and no Arrow. Its Julia type is the raw record type of the case.
"""
function case_record(case::CollateralCase)
    job(model) = Job(1, :computation, "calc/sha256_v1/" * WARM_UP_ID, model, COLLATERAL_WARM_UP_AS_OF, Input[], Prerequisite[])
    files = case_files(case)
    prerequisites = Dict{String, Any}()
    for (index, chunk) in files.chunks
        prerequisites["chunk_$index"] = pv_chunk(job(COLLATERAL_WARM_UP_PV), chunk, Dict{String, Any}())
    end
    exposure = collateral_exposure(job(COLLATERAL_EXPOSURE), files.exposure, prerequisites)
    vm_files = files.vm
    vm_files === nothing && return exposure
    return vm_collateral_call(job(VM_COLLATERAL_CALL), vm_files, Dict{String, Any}("exposure" => exposure))
end

"""
    collateral_warm_up_records(root; log) -> Dict{String, Any}

Runs every case of COLLATERAL_WARM_UP_CASES under `root` and returns the stored record of each, by case name
(the record read back from its result file). Throws a WarmUpError when a model does not succeed, or when a
collateral call does not give the outcome of its case.
"""
function collateral_warm_up_records(root::AbstractString; log::IO)::Dict{String, Any}
    records = Dict{String, Any}()
    for case in COLLATERAL_WARM_UP_CASES
        record = collateral_case(root, case; log = log)
        if case.vm && record.outcome != case.outcome
            throw(WarmUpError("collateral case $(case.name): outcome $(record.outcome), expected $(case.outcome)"))
        end
        records[case.name] = record
    end
    return records
end

"""
    warm_up_collateral(root; log) -> Vector{String}

Runs every case of COLLATERAL_WARM_UP_CASES under `root` (collateral_warm_up_records) and returns the codes of
the models it ran.
"""
function warm_up_collateral(root::AbstractString; log::IO)::Vector{String}
    collateral_warm_up_records(root; log = log)
    return [COLLATERAL_WARM_UP_PV, COLLATERAL_EXPOSURE, VM_COLLATERAL_CALL]
end
