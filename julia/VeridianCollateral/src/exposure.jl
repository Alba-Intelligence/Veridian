# Netting set exposure E (32b ExposureFromTheBanksSide): the exact sum of the present
# values of the members that are not excluded. The present values are computed by the
# caller (the pricer, one PV per trade, already at the Money boundary); this file sums
# them and names what is missing. Trades left out are found by excluded_trades (16), not
# re-implemented here.

"""
    netting_set_exposure(pvs, membership, trade_references, netting_set_ref, counterparty, known_netting_sets)

`pvs` maps a trade id to its present value from the bank's side, in the base currency.
The included trades are the members of the membership less the trades that
`excluded_trades` lists. Returns `(exposure, trades, missing)`:
- `trades`: the included trade ids, sorted;
- `missing`: the included trade ids with no present value, sorted;
- `exposure`: the exact sum of the included present values, or `nothing` when any
  is missing (a missing present value is never read as zero).
A present value of a trade that is not a member is ignored.
"""
function netting_set_exposure(
        pvs::AbstractDict{String, Decimal}, membership::NettingSetMembership,
        trade_references::AbstractVector{TradeReferences}, netting_set_ref::AbstractString,
        counterparty::AbstractString, known_netting_sets::AbstractSet{<:AbstractString}
    )
    excluded = Set(e.trade_id for e in excluded_trades(membership, trade_references, netting_set_ref, counterparty, known_netting_sets))
    trades = sort!(collect(setdiff(membership.trade_ids, excluded)))
    missing = [id for id in trades if !haskey(pvs, id)]
    isempty(missing) || return (exposure = nothing, trades = trades, missing = missing)
    exposure = sum((pvs[id] for id in trades); init = zero(Decimal))
    return (exposure = exposure, trades = trades, missing = String[])
end
