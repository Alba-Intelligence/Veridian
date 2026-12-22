# The trades of a netting set that are left out of its exposure (16 ExplicitExclusions,
# 32 MembersShareTheCounterparty). A trade is listed with every reason of the closed
# list that applies; a trade is never moved to another netting set.

"""
    excluded_trades(membership, trade_references, netting_set_ref, counterparty, known_netting_sets)

The candidates are the members of the membership and the trades that name this
netting set. Each candidate is tested:
- no netting set named: no_netting_set;
- names another netting set: unresolved_netting_set when that set is not in
  `known_netting_sets`, otherwise membership_disagreement;
- names this set but is not in its membership: membership_disagreement;
- counterparty not the netting set's: counterparty_disagreement.
A candidate with no reference record is not listed here: collateral_call names it as a
missing input. Trades that pass are not listed. Sorted by trade id.
"""
function excluded_trades(
        membership::NettingSetMembership, trade_references::AbstractVector{TradeReferences},
        netting_set_ref::AbstractString, counterparty::AbstractString,
        known_netting_sets::AbstractSet{<:AbstractString}
    )::Vector{ExcludedTrade}
    refs = Dict(t.trade_id => t for t in trade_references)
    names_this = Set(t.trade_id for t in trade_references if t.netting_set_ref == netting_set_ref)
    candidates = union(membership.trade_ids, names_this)
    listed = ExcludedTrade[]
    for id in sort(collect(candidates))
        ref = get(refs, id, nothing)
        ref === nothing && continue
        reasons = Set{Symbol}()
        if ref.netting_set_ref === nothing
            push!(reasons, :no_netting_set)
        elseif ref.netting_set_ref != netting_set_ref
            push!(reasons, ref.netting_set_ref in known_netting_sets ? :membership_disagreement : :unresolved_netting_set)
        elseif !(id in membership.trade_ids)
            push!(reasons, :membership_disagreement)
        end
        ref.counterparty_ref != counterparty && push!(reasons, :counterparty_disagreement)
        isempty(reasons) || push!(listed, ExcludedTrade(id, reasons))
    end
    return listed
end
