# The production models of the variation margin check (TASK J6): `collateral:exposure`, the netting set
# exposure of the irs:pv_chunk results, and `collateral:vm_collateral_call`, the collateral call of spec 32b on that
# exposure. Included by VeridianWorker.jl after PvChunk.jl; registered by register_production_models!
# (ProductionModels.jl). The parsers, the arithmetic and the records are VeridianCollateral's.
#
# Inputs are files parsed by the strict parsers (inputs.jl). A malformed input, or a parser InputError,
# is a Rejection naming the field path, never a stored result. A value that is not exact at the storage
# boundary is a Rejection naming the field. A named rejection of the collateral call (missing_term,
# ineligible_asset, ...) is a normal stored result with outcome "rejected".
#
# collateral:exposure. Prerequisites: the irs:pv_chunk results, named chunk_<i> (the order does not matter).
# Inputs: netting_set_membership, trade_references, agreement (JSON), book_view ("as_priced" or "mirror":
# mirror negates every present value, the demo mirror book; anything else, or absent, is a Rejection).
# Result: exposure_record: (trades, netting_set_exposure) or (missing_present_values). A missing present
# value is a stored result that lists the trades, not a failure.
#
# collateral:vm_collateral_call. Prerequisite: the one collateral:exposure result. Inputs: csa_terms,
# eligible_collateral_schedule, collateral_inventory (held), collateral_inventory_posted, collateral_prices,
# fx_rates, netting_set_membership, trade_references, agreement (JSON), valuation_date (YYYY-MM-DD, equal to
# the date of the job's as_of). Result: result_record of the collateral call.

const CHUNK_NAME = r"\Achunk_[0-9]+\z"

"The exact decimal of a Money (units of 10^-4)."
money_decimal(m::Money)::VeridianCollateral.Decimal = big(m.units) // big(10)^4

"Runs `f()` and turns a StorageBoundaryError into a Rejection naming its field."
function stored(f)
    try
        return f()
    catch e
        e isa StorageBoundaryError || rethrow()
        throw(Rejection("$(e.field) is not exact at the storage boundary: $(e.value)"))
    end
end

"The parsed input `name` by `parse`; a parser InputError is a Rejection naming the field path."
function parsed_input(inputs, name::AbstractString, parse)
    text = input_text(inputs, name)
    try
        return parse(text)
    catch e
        e isa InputError || rethrow()
        throw(Rejection("input $name is not valid: $(e.field): $(e.reason)"))
    end
end

"Whether `book_view` is \"mirror\" (negate the present values); \"as_priced\" is false. Anything else is a Rejection."
function mirror_view(inputs)::Bool
    view = input_text(inputs, "book_view")
    view == "as_priced" && return false
    view == "mirror" && return true
    throw(Rejection("input book_view must be \"as_priced\" or \"mirror\", got $(repr(view))"))
end

"The present values of the irs:pv_chunk results among `prerequisites`, from the chunk rows, as exact decimals by trade id."
function chunk_present_values(prerequisites, mirror::Bool)
    isempty(prerequisites) && throw(Rejection("collateral:exposure needs at least one irs:pv_chunk result"))
    pvs = Dict{String, VeridianCollateral.Decimal}()
    currency = nothing
    for name in sort!(collect(keys(prerequisites)))
        occursin(CHUNK_NAME, name) ||
            throw(Rejection("prerequisite $name is not named chunk_<i> (the irs:pv_chunk results)"))
        rows = prerequisites[name]
        (rows isa AbstractVector && all(r -> r isa NamedTuple && haskey(r, :trade_id) && haskey(r, :present_value), rows)) ||
            throw(Rejection("prerequisite $name is not an irs:pv_chunk result"))
        for row in rows
            m = row.present_value
            m isa Money || throw(Rejection("prerequisite $name: the present value of $(row.trade_id) is not a Money"))
            currency === nothing || m.currency == currency ||
                throw(Rejection("prerequisite $name is in $(m.currency), expected $currency"))
            currency = m.currency
            haskey(pvs, row.trade_id) &&
                throw(Rejection("trade $(row.trade_id) has a present value in two chunks"))
            value = money_decimal(m)
            pvs[row.trade_id] = mirror ? -value : value
        end
    end
    return pvs, currency
end

"`collateral:exposure`: the netting set exposure of the irs:pv_chunk results (see the header)."
function collateral_exposure(job, inputs, prerequisites)
    mirror = mirror_view(inputs)
    pvs, currency = chunk_present_values(prerequisites, mirror)
    membership = parsed_input(inputs, "netting_set_membership", parse_membership)
    refs = parsed_input(inputs, "trade_references", parse_trade_references)
    agreement = parsed_input(inputs, "agreement", parse_agreement)
    e = netting_set_exposure(
        pvs, membership, refs, agreement.netting_set_ref, agreement.counterparty, agreement.known_netting_sets
    )
    e.exposure !== nothing && currency === nothing &&
        throw(Rejection("collateral:exposure has no present value to take the currency from"))
    # The currency is unused when no exposure is computed (the record then lists the missing trades).
    base = currency === nothing ? "" : currency
    return stored(() -> exposure_record(e; base_currency = base))
end

"The exposure of the one collateral:exposure prerequisite: a Decimal, or nothing when it lists missing present values."
function exposure_of(prerequisites)
    length(prerequisites) == 1 ||
        throw(Rejection("collateral:vm_collateral_call needs exactly one prerequisite, the collateral:exposure result, got $(length(prerequisites))"))
    name, value = only(prerequisites)
    (value isa NamedTuple && (haskey(value, :netting_set_exposure) || haskey(value, :missing_present_values))) ||
        throw(Rejection("prerequisite $name is not a collateral:exposure result"))
    haskey(value, :missing_present_values) && return nothing
    value.netting_set_exposure isa Money ||
        throw(Rejection("prerequisite $name: netting_set_exposure is not a Money"))
    return money_decimal(value.netting_set_exposure)
end

"`collateral:vm_collateral_call`: the variation margin check of spec 32b on the exposure prerequisite (see the header)."
function vm_collateral_call(job, inputs, prerequisites)
    exposure = exposure_of(prerequisites)
    # The valuation date is the date of the job's as_of; the known_at and recorded_at of the result are the
    # job's as_of instant (the job carries no other clock), and are not stored (records.jl).
    valuation = date_input(inputs, "valuation_date")
    valuation == Date(job.as_of[1:10]) ||
        throw(Rejection("input valuation_date is $valuation, but the job's as_of is on $(Date(job.as_of[1:10]))"))
    as_of = DateTime(job.as_of[1:23])
    terms = parsed_input(inputs, "csa_terms", parse_csa_terms)
    schedule = parsed_input(inputs, "eligible_collateral_schedule", parse_schedule)
    held = parsed_input(inputs, "collateral_inventory", parse_inventory)
    posted = parsed_input(inputs, "collateral_inventory_posted", t -> parse_inventory(t; name = "collateral_inventory_posted"))
    prices = parsed_input(inputs, "collateral_prices", parse_prices)
    fx = parsed_input(inputs, "fx_rates", parse_fx_rates)
    membership = parsed_input(inputs, "netting_set_membership", parse_membership)
    refs = parsed_input(inputs, "trade_references", parse_trade_references)
    agreement = parsed_input(inputs, "agreement", parse_agreement)
    prices.valuation_date == valuation ||
        throw(Rejection("input collateral_prices is dated $(prices.valuation_date), not the valuation_date $valuation"))
    fx.valuation_date == valuation ||
        throw(Rejection("input fx_rates is dated $(fx.valuation_date), not the valuation_date $valuation"))
    terms.base_currency === nothing || fx.base_currency == terms.base_currency ||
        throw(Rejection("input fx_rates has base currency $(fx.base_currency), not the base currency of csa_terms"))
    result = collateral_call(
        exposure, terms, schedule, membership, held, posted, prices.prices, fx.rates, valuation;
        agreement_ref = agreement.agreement_ref, known_at = as_of, recorded_at = as_of,
        business_day = calendar_named(terms.valuation_calendar), trade_references = refs,
        netting_set_ref = agreement.netting_set_ref, counterparty = agreement.counterparty,
        known_netting_sets = agreement.known_netting_sets,
    )
    return stored(() -> result_record(result))
end
