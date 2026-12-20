# The collateral part of the warm-up (TASK J7; included by WarmUp.jl's module, after CollateralModels.jl).
# Each case is one pass of irs:pv_chunk -> collateral:exposure -> collateral:vm_call, through warm_up_job: the
# same path as a real job (bundle decoding, input files, the result file, and its read-back). The Arrow writer
# and reader compile once per record shape (docs/design/open-tasks.md, J5), so a case is the smallest input that
# gives one shape: the demo fixtures of VeridianCollateral, a book of one trade, and a CSA term changed where the
# real outcome needs it (a zero minimum transfer amount for a delivery, a huge one for a no_call).
# The inputs are files in a directory of the warm-up's mktempdir: nothing reaches a result directory.

const COLLATERAL_WARM_UP_AS_OF = "2026-12-15T00:00:00.000000Z"
const COLLATERAL_WARM_UP_PV = production_model_code("irs:pv_chunk")

"A warm-up case: `name`, the demo `side`, the `view` (as_priced or mirror), the CSA term `changes`, the
number of trades `n` and the chunk size, the chunk indexes `skip` left out, and the `outcome` the margin call
must give (a `vm` false case checks the exposure only)."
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
end

CollateralCase(name, side, view, outcome; n = 1, size = 1, skip = Int[], changes = [], vm = true) =
    CollateralCase(
    name, side, view, n, size, collect(Int, skip),
    Pair{String, Any}[String(k) => v for (k, v) in changes], vm, outcome
)

"The cases of the warm-up. Their record shapes are the shapes of the collateral results (see the probe note in the report)."
const COLLATERAL_WARM_UP_CASES = CollateralCase[
    CollateralCase("delivery_bank", "post", "as_priced", "delivery"; changes = ["minimum_transfer_amount" => "0.00"]),
    CollateralCase("delivery_counterparty", "receive", "mirror", "delivery"; changes = ["minimum_transfer_amount" => "0.00"]),
    CollateralCase("no_call", "post", "as_priced", "no_call"; changes = ["minimum_transfer_amount" => "1000000000.00"]),
    CollateralCase("rejected_missing_term", "post", "as_priced", "rejected"; changes = ["minimum_transfer_amount" => nothing]),
    CollateralCase("exposure_missing_pv", "post", "as_priced", ""; n = 2, skip = [1], vm = false),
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

"""
    collateral_case(root, case; log) -> NamedTuple

Runs one pass of `case` under `root`: the irs:pv_chunk results, collateral:exposure and, when `case.vm`,
collateral:vm_call. Returns the stored record of the last model run (the margin call, or the exposure).
A model that does not succeed throws a WarmUpError (warm_up_job).
"""
function collateral_case(root::AbstractString, case::CollateralCase; log::IO)
    prerequisites = Any[]
    for index in 0:div(case.n - 1, case.size)
        index in case.skip && continue
        reply = warm_up_job(
            root, COLLATERAL_WARM_UP_PV, job_inputs(root, chunk_files(case.n, case.size, index)), Any[], log;
            as_of = COLLATERAL_WARM_UP_AS_OF
        )
        push!(prerequisites, prerequisite_of("chunk_$index", reply))
    end
    exposure_files = netting_files(case.n)
    exposure_files["agreement"] = collateral_fixture(case.side, "agreement.json")
    exposure_files["book_view"] = collateral_bytes(case.view)
    exposure = warm_up_job(
        root, COLLATERAL_EXPOSURE, job_inputs(root, exposure_files), prerequisites, log;
        as_of = COLLATERAL_WARM_UP_AS_OF
    )
    case.vm || return read_reply(exposure)
    vm_files = netting_files(case.n)
    vm_files["agreement"] = collateral_fixture(case.side, "agreement.json")
    vm_files["csa_terms"] = collateral_terms(case.side, case.changes)
    vm_files["eligible_collateral_schedule"] = collateral_fixture(case.side, "schedule.json")
    vm_files["collateral_inventory"] = collateral_fixture(case.side, "inventory_held.json")
    vm_files["collateral_inventory_posted"] = collateral_fixture(case.side, "inventory_posted.json")
    vm_files["collateral_prices"] = collateral_fixture(case.side, "prices.json")
    vm_files["fx_rates"] = collateral_fixture(case.side, "fx_rates.json")
    vm_files["valuation_date"] = collateral_bytes("2026-12-15")
    vm = warm_up_job(
        root, COLLATERAL_VM_CALL, job_inputs(root, vm_files), [prerequisite_of("exposure", exposure)], log;
        as_of = COLLATERAL_WARM_UP_AS_OF
    )
    return read_reply(vm)
end

"""
    warm_up_collateral(root; log) -> Vector{String}

Runs every case of COLLATERAL_WARM_UP_CASES under `root` and returns the codes of the models it ran. Throws a
WarmUpError when a model does not succeed, or when a margin call does not give the outcome of its case.
"""
function warm_up_collateral(root::AbstractString; log::IO)::Vector{String}
    for case in COLLATERAL_WARM_UP_CASES
        record = collateral_case(root, case; log = log)
        if case.vm && record.outcome != case.outcome
            throw(WarmUpError("collateral case $(case.name): outcome $(record.outcome), expected $(case.outcome)"))
        end
    end
    return [COLLATERAL_WARM_UP_PV, COLLATERAL_EXPOSURE, COLLATERAL_VM_CALL]
end
