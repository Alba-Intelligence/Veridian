# The variation margin check of spec 32b (ComputeVariationMargin) and its
# rejections of spec 32d (RejectIncompleteInputs, RejectBankWouldPost).
#
# Order: the gates first (every term, version, input and pool line must be present
# and complete; each problem is listed by name), then the arithmetic.

# The recorded result of one check (32b VariationMarginResult). Fields are nothing
# where the check did not reach them; a rejected result has no amount. The identities
# and the input versions are carried as passed (purity: nothing is read from a clock).
struct VariationMarginResult
    agreement_ref::String
    valuation_date::Date
    known_at::DateTime
    recorded_at::DateTime
    terms::Union{Nothing, CsaTerms}
    schedule::Union{Nothing, EligibleCollateralSchedule}
    membership::Union{Nothing, NettingSetMembership}
    inventory::Union{Nothing, CollateralInventory}
    outcome::Symbol
    netting_set_exposure::Union{Nothing, Decimal}
    credit_support_amount::Union{Nothing, Decimal}
    pool::Union{Nothing, PoolValuation}
    difference::Union{Nothing, Decimal}
    amount::Union{Nothing, Decimal}
    rejections::Set{RejectionItem}
    excluded_trades::Vector{ExcludedTrade}
end

is_margin_call(result::VariationMarginResult)::Bool = result.outcome in (:delivery, :return)

"The rejections in a fixed order: by reason, then item (32b, the shown order)."
sorted_rejections(result::VariationMarginResult) =
    sort(collect(result.rejections); by = i -> (String(i.reason), i.item))

# 32d bank_would_post: the item names R, the requirement the bank would post for.
# PROPOSED item text (no spec text): "R = <amount>".
bank_would_post_item(r::Decimal) = RejectionItem(:bank_would_post, "R = " * format_amount(r))

# One problem with a term: nothing when the term is present and usable.
function term_problem(name::String, value, usable)::Union{Nothing, RejectionItem}
    value === nothing && return RejectionItem(:missing_term, name)
    usable(value) || return RejectionItem(:invalid_term, name)
    return nothing
end

"Every absent or unusable term of the terms version, each named (32 CsaTermsNeverDefaulted)."
function term_rejections(t::CsaTerms)::Set{RejectionItem}
    problems = [
        term_problem("base_currency", t.base_currency, has_minor_unit),
        term_problem("csa_threshold_counterparty", t.csa_threshold_counterparty, v -> v >= 0),
        term_problem("csa_threshold_bank", t.csa_threshold_bank, v -> v >= 0),
        term_problem("minimum_transfer_amount", t.minimum_transfer_amount, v -> v >= 0),
        term_problem("rounding_unit", t.rounding_unit, v -> v > 0),
        term_problem("independent_amount_counterparty", t.independent_amount_counterparty, v -> v >= 0),
        term_problem("independent_amount_bank", t.independent_amount_bank, v -> v >= 0),
        term_problem("csa_collateral_rate", t.csa_collateral_rate, _ -> true),
        term_problem("valuation_calendar", t.valuation_calendar, _ -> true),
        term_problem("eligible_collateral_schedule", t.eligible_collateral_schedule, _ -> true),
    ]
    return Set(p for p in problems if p !== nothing)
end

"The schedule's missing FX haircut, lower maturity bounds and concentration limits, each named."
function schedule_rejections(s::EligibleCollateralSchedule)::Set{RejectionItem}
    items = Set{RejectionItem}()
    s.fx_haircut === nothing && push!(items, RejectionItem(:missing_term, "fx_haircut"))
    for line in s.lines
        if line.form == :security && line.maturity_from_years === nothing
            push!(items, RejectionItem(:missing_term, "eligible_line.$(line.line_ref).maturity_from"))
        end
        group = line.concentration_group
        if group !== nothing && !any(c -> c.concentration_group == group, s.concentration_limits)
            push!(items, RejectionItem(:missing_term, "concentration_limit.$group"))
        end
    end
    return items
end

# 32 CsaTerms.is_complete and EligibleCollateralSchedule.is_complete, as the gates test them.
is_complete(t::CsaTerms)::Bool = isempty(term_rejections(t))
is_complete(s::EligibleCollateralSchedule)::Bool = isempty(schedule_rejections(s) ∪ validate_schedule(s))

"""
The pool lines that are not complete, each naming its asset (32d LineRejectionsNameTheAsset).
The FX check needs the base currency: with it unknown, no FX rate is judged.
"""
function pool_rejections(
        pool::PoolValuation, base_currency::Union{Nothing, AbstractString}, valuation_date::Date
    )::Set{RejectionItem}
    items = Set{RejectionItem}()
    for l in pool.lines
        if l.eligible_line === nothing
            push!(items, RejectionItem(:ineligible_asset, l.description, l.asset_ref))
            continue
        end
        if l.eligible_line.form == :security && l.price === nothing
            push!(items, RejectionItem(:missing_price, "missing price for $(l.description)", l.asset_ref))
        end
        if base_currency !== nothing && l.fx_rate === nothing
            push!(
                items, RejectionItem(
                    :missing_fx_rate,
                    "missing FX rate $(l.currency)/$(base_currency) on $(valuation_date)", l.asset_ref
                )
            )
        end
    end
    return items
end

"""
    margin_call(exposure, terms, schedule, membership, inventory, prices, fx_rates, valuation_date;
                agreement_ref, known_at, recorded_at, business_day, trade_references,
                netting_set_ref, counterparty, known_netting_sets)

One variation margin check (32b ComputeVariationMargin). Every input is nothing when
its version is absent; `prices` and `fx_rates` are the dictionaries of `pool_valuation`.
Required keywords, with no default:
- `business_day`: the valuation calendar, a function Date -> Bool; nothing when it is
  not available (missing_input "valuation_calendar");
- `trade_references`, `netting_set_ref`, `counterparty`, `known_netting_sets`: the
  references that list the excluded trades (16) and resolve the netting set names;
- `agreement_ref`, `known_at`, `recorded_at`: the identities of the result, carried as
  passed (recorded_at is not read from a clock, so the check is a pure function).

PROPOSED (pending the owner, scenarios G-25 to G-27): R < 0 with no call due is
`no_call`; `bank_would_post` only when a call would be made (|D| at or above the
MTA and a rounded amount above 0). Accepted (32 Q-03): the MTA is tested on the net D
before rounding, and a return can round below the MTA.
"""
function margin_call(
        exposure::Union{Nothing, Decimal}, terms::Union{Nothing, CsaTerms},
        schedule::Union{Nothing, EligibleCollateralSchedule}, membership::Union{Nothing, NettingSetMembership},
        inventory::Union{Nothing, CollateralInventory}, prices::AbstractDict, fx_rates::AbstractDict,
        valuation_date::Date;
        agreement_ref::AbstractString, known_at::DateTime, recorded_at::DateTime,
        business_day::Union{Nothing, Function}, trade_references::AbstractVector{TradeReferences},
        netting_set_ref::AbstractString, counterparty::AbstractString,
        known_netting_sets::AbstractSet{<:AbstractString}
    )::VariationMarginResult
    # Gates: every input, named. Nothing below reads an absent one.
    items = Set{RejectionItem}()
    terms === nothing ? push!(items, RejectionItem(:missing_term, "csa_terms")) : union!(items, term_rejections(terms))
    if schedule === nothing
        push!(items, RejectionItem(:missing_term, "eligible_collateral_schedule"))
    else
        union!(items, schedule_rejections(schedule))
        union!(items, validate_schedule(schedule))
    end
    membership === nothing && push!(items, RejectionItem(:missing_input, "netting_set_membership"))
    inventory === nothing && push!(items, RejectionItem(:missing_input, "collateral_inventory"))
    exposure === nothing && push!(items, RejectionItem(:missing_input, "netting_set_exposure"))
    if business_day === nothing
        push!(items, RejectionItem(:missing_input, "valuation_calendar"))
    elseif !business_day(valuation_date)
        push!(items, RejectionItem(:not_a_valuation_date, "not a business day: $valuation_date"))
    end
    if membership !== nothing
        for id in sort(collect(membership.trade_ids))
            any(t -> t.trade_id == id, trade_references) ||
                push!(items, RejectionItem(:missing_input, "trade_references.$id"))
        end
    end
    if inventory !== nothing
        for h in inventory.holdings
            has_minor_unit(h.currency) || push!(items, RejectionItem(:invalid_term, "currency $(h.currency)"))
        end
    end

    base = terms === nothing ? nothing : terms.base_currency
    pool = nothing
    if inventory !== nothing && schedule !== nothing
        pool = pool_valuation(inventory.holdings, schedule, prices, fx_rates, base, valuation_date)
        union!(items, pool_rejections(pool, base, valuation_date))
    end
    if !isempty(items)
        return VariationMarginResult(
            agreement_ref, valuation_date, known_at, recorded_at, terms, schedule, membership, inventory,
            :rejected, exposure, nothing, pool, nothing, nothing, items, ExcludedTrade[],
        )
    end

    # Arithmetic (steps 1 to 4 of 32b): every input below is present and complete.
    t = terms
    owed_by_counterparty = exposure + t.independent_amount_counterparty - t.csa_threshold_counterparty
    owed_by_bank = -exposure + t.independent_amount_bank - t.csa_threshold_bank
    r = max(owed_by_counterparty, zero(Decimal)) - max(owed_by_bank, zero(Decimal))
    v = pool.pool_value::Decimal
    d = r - v
    size = abs(d)
    unit = t.rounding_unit::Decimal
    mta = t.minimum_transfer_amount::Decimal
    rounded = d > 0 ? round_up_to_multiple(d, unit) : round_down_to_multiple(size, unit)
    no_call = d == 0 || size < mta || rounded == 0
    excluded = excluded_trades(membership, trade_references, netting_set_ref, counterparty, known_netting_sets)

    if no_call
        return VariationMarginResult(
            agreement_ref, valuation_date, known_at, recorded_at, terms, schedule, membership, inventory,
            :no_call, exposure, r, pool, d, nothing, Set{RejectionItem}(), excluded,
        )
    end
    if r < 0
        return VariationMarginResult(
            agreement_ref, valuation_date, known_at, recorded_at, terms, schedule, membership, inventory,
            :rejected, exposure, r, pool, d, nothing, Set([bank_would_post_item(r)]), excluded,
        )
    end
    outcome = d > 0 ? :delivery : :return
    return VariationMarginResult(
        agreement_ref, valuation_date, known_at, recorded_at, terms, schedule, membership, inventory,
        outcome, exposure, r, pool, d, rounded, Set{RejectionItem}(), excluded,
    )
end
