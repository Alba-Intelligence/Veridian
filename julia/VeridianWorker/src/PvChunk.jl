# The production model irs:pv_chunk: the dirty present value of each trade of a chunk that is not terminated.
# Included by VeridianWorker.jl after ProductionModels.jl, whose helpers (input_text, int_input, date_input,
# select_chunk) it uses; registered by register_production_models!.
#
# Inputs: the scalars of irs:value_chunk (seed, n_positions, chunk_size, as_of, chunk_index; the run tag is
# ignored), plus the optional file `terminated_trades`: a JSON list of trade ids removed from this chunk.
# Absent or empty bytes mean none. An id that is not in this chunk is a rejection naming it.
#
# Result: a list of records, one per trade of the chunk that is not terminated, in book order:
# `(trade_id, present_value)`, trade_id a String, present_value a Money in the trade's notional currency
# (VeridianCanonical rounds the Float64 PV to 4 decimal places, half-even). This is the only Float64-to-exact boundary: no chunk-level sum.

"""
The trade ids named by the `terminated_trades` input, which must be a JSON list of ids of trades of `chunk`.
An absent input or empty bytes name none. Malformed bytes, or an id that is not in `chunk`, are a Rejection.
"""
function terminated_trades(inputs, chunk)::Set{String}
    haskey(inputs, "terminated_trades") || return Set{String}()
    isempty(inputs["terminated_trades"]) && return Set{String}()
    text = input_text(inputs, "terminated_trades")
    ids = try
        JSON.parse(text)
    catch
        throw(Rejection("input terminated_trades must be a JSON list of trade ids, got $(repr(text))"))
    end
    (ids isa AbstractVector && all(id -> id isa AbstractString, ids)) ||
        throw(Rejection("input terminated_trades must be a JSON list of trade id strings, got $(repr(text))"))
    present = Set{String}(s.trade_id for s in chunk)
    out = Set{String}()
    for id in ids
        id in present || throw(Rejection("terminated trade $id is not in this chunk (input terminated_trades)"))
        push!(out, String(id))
    end
    return out
end

"""
`irs:pv_chunk`: the per-trade present values of the chunk named by the inputs (see `select_chunk`), without the
trades that `terminated_trades` names (see `terminated_trades`), in book order.
"""
function pv_chunk(job, inputs, prerequisites)
    chunk, curve, fixings, calendars = select_chunk(inputs)
    terminated = terminated_trades(inputs, chunk)
    return [
        (
            trade_id = s.trade_id,
            present_value = Money(present_value(s, curve, fixings, calendars).amount, string(s.fixed.notional.currency)),
        )
            for s in chunk if !(s.trade_id in terminated)
    ]
end
