# The production models: `irs:price_chunk`, `irs:value_chunk`, `irs:pv_chunk` (src/PvChunk.jl) and `irs:charge` (the swap book of
# VeridianIRSBook, its GIRR delta charge of VeridianFRTB), and `collateral:exposure` and `collateral:vm_collateral_call`
# (src/CollateralModels.jl, the variation margin of VeridianCollateral). Registered by bin/worker.jl
# on every start, with or without VERIDIAN_TEST_MODELS.
#
# Scalars: each input is a file, and its bytes are the value as text (ASCII decimal
# for integers, YYYY-MM-DD for dates). A malformed value is a Rejection naming the input.
#
# Results (VeridianResults types). The codec reads back a Money inside a record only
# when JSON is loaded, which the worker always does, so results are shaped as tables of
# rows (a top-level vector of records), which read back:
# - a chunk: one row per MAR21.8 tenor, in order, `(trades, tenor, amount)`: `trades`
#   is the chunk's trade count (Int64), `tenor` a YearFraction, `amount` the net of the
#   chunk's trades at that tenor, a Money (4 decimal places; VeridianCanonical rounds,
#   the codec has no Float64).
# - the charge: four rows `(scenario, amount)`, scenario "low", "medium", "high" or
#   "charge" (the largest of the three), amounts in Money of the book's currency.

"The code identifier of the production model called `name` (the scheme of test_model_code)."
production_model_code(name::AbstractString) = "model_code/sha256_v1/" * bytes2hex(SHA.sha256(Vector{UInt8}(codeunits(name))))

const IRS_PRICE_CHUNK = production_model_code("irs:price_chunk")
const IRS_CHARGE = production_model_code("irs:charge")
const IRS_VALUE_CHUNK = production_model_code("irs:value_chunk")
const IRS_PV_CHUNK = production_model_code("irs:pv_chunk")
const COLLATERAL_EXPOSURE = production_model_code("collateral:exposure")
const VM_COLLATERAL_CALL = production_model_code("collateral:vm_collateral_call")

"The text of input `name`."
function input_text(inputs::AbstractDict{<:AbstractString, Vector{UInt8}}, name::AbstractString)
    haskey(inputs, name) || throw(Rejection("input $name is missing"))
    bytes::Vector{UInt8} = copy(inputs[name])
    s = String(bytes)
    isvalid(s) || throw(Rejection("input $name is not UTF-8 text"))
    return s
end

"The integer value of input `name`: an optional minus sign and ASCII digits, nothing else."
function int_input(inputs::AbstractDict{<:AbstractString, Vector{UInt8}}, name::AbstractString)::Int64
    s = input_text(inputs, name)
    occursin(r"\A-?[0-9]+\z", s) || throw(Rejection("input $name must be an integer, got $(repr(s))"))
    v = tryparse(Int64, s)
    v === nothing && throw(Rejection("input $name does not fit an Int64: $s"))
    return v
end

"The date value of input `name`, as YYYY-MM-DD."
function date_input(inputs::AbstractDict{<:AbstractString, Vector{UInt8}}, name::AbstractString)::Date
    s = input_text(inputs, name)
    occursin(r"\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z", s) ||
        throw(Rejection("input $name must be an ISO date YYYY-MM-DD, got $(repr(s))"))
    try
        return Date(s)
    catch e
        e isa ArgumentError || rethrow()
        throw(Rejection("input $name is not a real date: $s"))
    end
end

"""
The chunk that the inputs of `irs:price_chunk` and `irs:value_chunk` name, with its market: the swaps
`[chunk_index*chunk_size, min((chunk_index+1)*chunk_size, n_positions))` (0-based) of
`demo_book(n_positions; as_of, seed)`, and `demo_market(as_of)`. Returns `(chunk, curve, fixings, calendars)`.
"""
function select_chunk(inputs)
    seed = int_input(inputs, "seed")
    n = int_input(inputs, "n_positions")
    index = int_input(inputs, "chunk_index")
    size = int_input(inputs, "chunk_size")
    as_of = date_input(inputs, "as_of")
    n >= 1 || throw(Rejection("n_positions must be at least 1, got $n"))
    size >= 1 || throw(Rejection("chunk_size must be at least 1, got $size"))
    index >= 0 || throw(Rejection("chunk_index must be zero or more (0-based), got $index"))
    last_index = div(n - 1, size)
    index <= last_index || throw(
        Rejection(
            "chunk_index $index is beyond the last chunk $last_index of $n positions in chunks of $size (0-based)"
        )
    )
    book = demo_book(n; as_of, seed)
    curve, fixings, calendars = demo_market(as_of)
    start = index * size
    count = min(size, n - start)
    return (book[(start + 1):(start + count)], curve, fixings, calendars)
end

"""
`irs:price_chunk`: the net GIRR delta of the chunk named by the inputs (see `select_chunk`), one row per tenor.
"""
function price_chunk(job, inputs, prerequisites)
    chunk, curve, fixings, calendars = select_chunk(inputs)
    net = net_sensitivities(book_sensitivities(chunk, curve, fixings, calendars))
    currency = string(first(chunk).fixed.notional.currency)
    trades = Int64(length(chunk))
    return [
        (trades = trades, tenor = YearFraction(Rational(tenor)), amount = Money(amount, currency))
            for (tenor, amount) in net
    ]
end

"""
`irs:value_chunk`: the fair values of the chunk named by the inputs (see `select_chunk`), each swap priced on
its own (dirty present value, VeridianInstruments.present_value, as VeridianReport.build_report does). Two rows:
`(trades, kind = "assets", amount)`, the sum of the positive trade PVs, then `(trades, kind = "liabilities", amount)`,
the absolute sum of the negative ones.
"""
function value_chunk(job, inputs, prerequisites)
    chunk, curve, fixings, calendars = select_chunk(inputs)
    currency = string(first(chunk).fixed.notional.currency)
    trades = Int64(length(chunk))
    assets = 0.0
    liabilities = 0.0
    for s in chunk
        p = present_value(s, curve, fixings, calendars).amount
        assets += max(p, 0.0)
        liabilities += -min(p, 0.0)
    end
    return [
        (trades = trades, kind = "assets", amount = Money(assets, currency)),
        (trades = trades, kind = "liabilities", amount = Money(liabilities, currency)),
    ]
end

"""
Adds the net amounts of one `irs:price_chunk` result to `totals` (units of 10^-4) and checks its
shape; returns the currency (the one given, or the chunk's) and the chunk's trade count.
"""
function add_chunk!(totals::Vector{BigInt}, chunk, name::AbstractString, currency::Union{Nothing, String})
    is_row(r) = r isa NamedTuple && haskey(r, :trades) && haskey(r, :tenor) && haskey(r, :amount)
    (chunk isa AbstractVector && all(is_row, chunk)) ||
        throw(Rejection("prerequisite $name is not an irs:price_chunk result"))
    length(chunk) == length(TENORS) ||
        throw(Rejection("prerequisite $name has $(length(chunk)) tenors, expected $(length(TENORS))"))
    trades = chunk[1].trades
    for k in eachindex(TENORS)
        row = chunk[k]
        row.trades == trades ||
            throw(Rejection("prerequisite $name has differing trade counts ($trades and $(row.trades))"))
        row.tenor.value == Rational(TENORS[k]) ||
            throw(Rejection("prerequisite $name has tenor $(row.tenor.value) where $(TENORS[k]) is expected"))
        currency === nothing || row.amount.currency == currency ||
            throw(Rejection("prerequisite $name is in $(row.amount.currency), expected $currency"))
        totals[k] += row.amount.units
    end
    return something(currency, chunk[1].amount.currency), Int(trades)
end

"""
`irs:charge`: the element-wise sum of the `irs:price_chunk` results among the prerequisites
(net sensitivities are linear, MAR21.4(2)), one GirrBucket of the book's currency, the three
scenario amounts and the charge.
"""
function irs_charge(job, inputs, prerequisites)
    isempty(prerequisites) && throw(Rejection("irs:charge needs at least one irs:price_chunk result"))
    totals = zeros(BigInt, length(TENORS))
    currency = nothing
    for name in sort!(collect(keys(prerequisites)))
        currency, _ = add_chunk!(totals, prerequisites[name], name, currency)
    end
    amounts = [Float64(t // big(10)^4) for t in totals]
    bucket = GirrBucket(currency, [TENORS[k] => amounts[k] for k in eachindex(TENORS)])
    s = girr_delta_scenarios([bucket])
    return [
        (scenario = "low", amount = Money(s.low, currency)),
        (scenario = "medium", amount = Money(s.medium, currency)),
        (scenario = "high", amount = Money(s.high, currency)),
        (scenario = "charge", amount = Money(max(s.medium, s.high, s.low), currency)),
    ]
end

"Registers the production models under their code identifiers."
function register_production_models!()
    register_model!(IRS_PRICE_CHUNK, price_chunk)
    register_model!(IRS_CHARGE, irs_charge)
    register_model!(IRS_VALUE_CHUNK, value_chunk)
    register_model!(IRS_PV_CHUNK, pv_chunk)
    register_model!(COLLATERAL_EXPOSURE, collateral_exposure)
    register_model!(VM_COLLATERAL_CALL, vm_collateral_call)
    return nothing
end
