# The variation margin check of spec 32b (ComputeVariationMargin, the two-way rule of
# D-141) and its rejections of spec 32d (RejectIncompleteInputs).
#
# Order: the gates first (every term, version, input and pool line must be present
# and complete; each problem is listed by name), then the arithmetic. The bank may
# post (D-141): a collateral call the bank must pay is computed, never rejected.

# The recorded result of one check (32b VariationMarginResult). Fields are nothing
# where the check did not reach them; a rejected result has no amount and no payer.
# The identities and the input versions are carried as passed (purity: nothing is
# read from a clock).
@kwdef struct VariationMarginResult
    agreement_ref::String
    valuation_date::Date
    known_at::DateTime
    recorded_at::DateTime
    outcome::Symbol
    terms::Union{Nothing, CsaTerms} = nothing
    schedule::Union{Nothing, EligibleCollateralSchedule} = nothing
    membership::Union{Nothing, NettingSetMembership} = nothing
    inventory_held::Union{Nothing, CollateralInventory} = nothing
    inventory_posted::Union{Nothing, CollateralInventory} = nothing
    netting_set_exposure::Union{Nothing, Decimal} = nothing
    credit_support_amount::Union{Nothing, Decimal} = nothing
    pool_held::Union{Nothing, PoolValuation} = nothing
    pool_posted::Union{Nothing, PoolValuation} = nothing
    collateral_position::Union{Nothing, Decimal} = nothing
    difference::Union{Nothing, Decimal} = nothing
    amount::Union{Nothing, Decimal} = nothing
    payer::Union{Nothing, Symbol} = nothing
    rejections::Set{RejectionItem} = Set{RejectionItem}()
    excluded_trades::Vector{ExcludedTrade} = ExcludedTrade[]
end

is_collateral_call(result::VariationMarginResult)::Bool = result.outcome in (:delivery, :return)

"The rejections in a fixed order: by reason, then item (32b, the shown order)."
sorted_rejections(result::VariationMarginResult) =
    sort(collect(result.rejections); by = i -> (String(i.reason), i.item))

# One problem with a term: nothing when the term is present and usable.
function term_problem(name::String, value, usable)::Union{Nothing, RejectionItem}
    value === nothing && return RejectionItem(:missing_term, name)
    usable(value) || return RejectionItem(:invalid_term, name)
    return nothing
end

# A currency with no known minor unit, as the base currency or an eligible line's: invalid_term
# with sub-reason unknown_currency, named "currency <code>" (D-142, G-42). Never a default.
currency_item(code::AbstractString)::String = "currency $code"
currency_rejection(code::AbstractString)::RejectionItem =
    RejectionItem(:invalid_term, currency_item(code); sub_reason = :unknown_currency)

# The base currency: absent is missing_term; present but with no minor unit is currency_rejection.
function base_currency_problem(code::Union{Nothing, String})::Union{Nothing, RejectionItem}
    code === nothing && return RejectionItem(:missing_term, "base_currency")
    has_minor_unit(code) && return nothing
    return currency_rejection(code)
end

"Every absent or unusable term of the terms version, each named (32 CsaTermsNeverDefaulted)."
function term_rejections(t::CsaTerms)::Set{RejectionItem}
    problems = [
        base_currency_problem(t.base_currency),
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

"""
The schedule's missing FX haircut, lower maturity bounds and concentration limits (missing_term), and its
terms out of range (invalid_term, 32 EligibleCollateralSchedule.is_complete), each named:
- "fx_haircut" when the FX haircut is below 0;
- "eligible_line.<line_ref>.haircut" when a line's haircut is below 0, or is 1 or more, or, for a cash
  line, when the haircut plus the FX haircut is 1 or more (no value would be left: the FX haircut is added
  to the haircut of cash not in the base currency, A-18);
- "concentration_limit.<group>.max_share" when a share is below 0 or above 1.
"""
function schedule_rejections(s::EligibleCollateralSchedule)::Set{RejectionItem}
    items = Set{RejectionItem}()
    fx = s.fx_haircut
    fx === nothing && push!(items, RejectionItem(:missing_term, "fx_haircut"))
    fx !== nothing && fx < 0 && push!(items, RejectionItem(:invalid_term, "fx_haircut"))
    for line in s.lines
        if line.form == :security && line.maturity_from_years === nothing
            push!(items, RejectionItem(:missing_term, "eligible_line.$(line.line_ref).maturity_from"))
        end
        h = line.haircut
        cut_too_large = h >= 1 || (line.form == :cash && fx !== nothing && h + fx >= 1)
        (h < 0 || cut_too_large) && push!(items, RejectionItem(:invalid_term, "eligible_line.$(line.line_ref).haircut"))
        group = line.concentration_group
        if group !== nothing && !any(c -> c.concentration_group == group, s.concentration_limits)
            push!(items, RejectionItem(:missing_term, "concentration_limit.$group"))
        end
    end
    for c in s.concentration_limits
        0 <= c.max_share <= 1 ||
            push!(items, RejectionItem(:invalid_term, "concentration_limit.$(c.concentration_group).max_share"))
    end
    return items
end

"""
The valuation date against the valuation calendar the terms name (32 CsaTerms.valuation_calendar). No item
when the terms or the name are absent (their own missing_term, never a second item). invalid_term
"valuation_calendar" when no calendar of that name is given (`calendar` is nothing, or has another name).
not_a_valuation_date "outside the valuation calendar <name>: <date>" when the date is outside the calendar's
validity (never taken as open), and "not a business day: <date>" on a weekend day or a holiday.
"""
function calendar_rejections(
        terms::Union{Nothing, CsaTerms}, calendar::Union{Nothing, ValuationCalendar}, valuation_date::Date
    )::Set{RejectionItem}
    (terms === nothing || terms.valuation_calendar === nothing) && return Set{RejectionItem}()
    name = terms.valuation_calendar
    (calendar === nothing || calendar.name != name) && return Set([RejectionItem(:invalid_term, "valuation_calendar")])
    covers(calendar, valuation_date) ||
        return Set([RejectionItem(:not_a_valuation_date, "outside the valuation calendar $name: $valuation_date")])
    is_business_day(calendar, valuation_date) && return Set{RejectionItem}()
    return Set([RejectionItem(:not_a_valuation_date, "not a business day: $valuation_date")])
end

"""
Refuses a price or an FX rate that is not above zero (32 PricesAndRatesNeverDefaulted): an ArgumentError
naming the key of `values` (an asset_ref or a currency). The JSON parsers refuse it first, by field path.
"""
function check_positive(values::AbstractDict, what::AbstractString)
    for (key, v) in values
        v > 0 || throw(ArgumentError("$what of $key must be above zero, got $v"))
    end
    return nothing
end

# Each eligible line whose currency has no known minor unit, named once (D-142, G-42).
currency_rejections(s::EligibleCollateralSchedule)::Set{RejectionItem} =
    Set(currency_rejection(l.currency) for l in s.lines if !has_minor_unit(l.currency))

# 32 CsaTerms.is_complete and EligibleCollateralSchedule.is_complete, as the gates test them.
is_complete(t::CsaTerms)::Bool = isempty(term_rejections(t))
is_complete(s::EligibleCollateralSchedule)::Bool =
    isempty(schedule_rejections(s) ∪ validate_schedule(s) ∪ currency_rejections(s))

"""
The pool lines that are not complete, each naming its asset (32d LineRejectionsNameTheAsset),
for one pool (held or posted; the same test for both). A security with no maturity date has
no eligible line (it cannot be placed in a band), so it is ineligible_asset by its description
and nothing else is judged for it (D-142, G-41). The FX check needs a known base currency: with
the base unknown (its own rejection, G-42) no FX rate is judged; a base-currency line is never
asked for one (G-40).
"""
function pool_rejections(
        pool::PoolValuation, base_currency::Union{Nothing, AbstractString}, valuation_date::Date
    )::Set{RejectionItem}
    fx_base = base_currency !== nothing && has_minor_unit(base_currency) ? base_currency : nothing
    items = Set{RejectionItem}()
    for l in pool.lines
        if l.eligible_line === nothing
            push!(items, RejectionItem(:ineligible_asset, l.description, l.asset_ref))
            continue
        end
        if l.eligible_line.form == :security && l.price === nothing
            push!(items, RejectionItem(:missing_price, "missing price for $(l.description)", l.asset_ref))
        end
        if fx_base !== nothing && l.fx_rate === nothing
            push!(
                items, RejectionItem(
                    :missing_fx_rate,
                    "missing FX rate $(l.currency)/$(fx_base) on $(valuation_date)", l.asset_ref
                )
            )
        end
    end
    return items
end

"""
    collateral_call(exposure, terms, schedule, membership, inventory_held, inventory_posted,
                prices, fx_rates, valuation_date; agreement_ref, known_at, recorded_at,
                valuation_calendar, trade_references, netting_set_ref, counterparty, known_netting_sets)

One variation margin check (32b ComputeVariationMargin, two-way, D-141). Every input is
nothing when its version is absent; `prices` and `fx_rates` are the dictionaries of
`pool_valuation`, each value above zero (an ArgumentError otherwise). Both inventories are
valued by the same schedule and rules (ASSUMED symmetric, 32e). Required keywords, with no default:
- `valuation_calendar`: the ValuationCalendar the terms name (calendar_named), or nothing
  when no calendar of that name is available (invalid_term "valuation_calendar", see
  calendar_rejections);
- `trade_references`, `netting_set_ref`, `counterparty`, `known_netting_sets`: the
  references that list the excluded trades (16) and resolve the netting set names;
- `agreement_ref`, `known_at`, `recorded_at`: the identities of the result, carried as
  passed (recorded_at is not read from a clock, so the check is a pure function).

The arithmetic (32b steps 1 to 5): R = max(0, E + IA_c - T_c) - max(0, -E + IA_b - T_b);
B = V held - V posted; D = R - B. A delivery when D and R have the same sign (|D| rounded
UP to the unit), otherwise a return (|D| rounded DOWN). No collateral call when D = 0, when |D| is
below the MTA (tested before rounding, both directions, Q-02, Q-03), or when the rounded
amount is 0. The payer is the counterparty when D > 0, the bank when D < 0.
"""
function collateral_call(
        exposure::Union{Nothing, Decimal}, terms::Union{Nothing, CsaTerms},
        schedule::Union{Nothing, EligibleCollateralSchedule}, membership::Union{Nothing, NettingSetMembership},
        inventory_held::Union{Nothing, CollateralInventory}, inventory_posted::Union{Nothing, CollateralInventory},
        prices::AbstractDict, fx_rates::AbstractDict, valuation_date::Date;
        agreement_ref::AbstractString, known_at::DateTime, recorded_at::DateTime,
        valuation_calendar::Union{Nothing, ValuationCalendar}, trade_references::AbstractVector{TradeReferences},
        netting_set_ref::AbstractString, counterparty::AbstractString,
        known_netting_sets::AbstractSet{<:AbstractString}
    )::VariationMarginResult
    check_positive(prices, "the price")
    check_positive(fx_rates, "the FX rate")
    # Gates: every input, named. Nothing below reads an absent one.
    items = Set{RejectionItem}()
    terms === nothing ? push!(items, RejectionItem(:missing_term, "csa_terms")) : union!(items, term_rejections(terms))
    if schedule === nothing
        push!(items, RejectionItem(:missing_term, "eligible_collateral_schedule"))
    else
        union!(items, schedule_rejections(schedule))
        union!(items, currency_rejections(schedule))
        union!(items, validate_schedule(schedule))
    end
    membership === nothing && push!(items, RejectionItem(:missing_input, "netting_set_membership"))
    inventory_held === nothing && push!(items, RejectionItem(:missing_input, "collateral_inventory"))
    inventory_posted === nothing && push!(items, RejectionItem(:missing_input, "collateral_inventory_posted"))
    exposure === nothing && push!(items, RejectionItem(:missing_input, "netting_set_exposure"))
    union!(items, calendar_rejections(terms, valuation_calendar, valuation_date))
    if membership !== nothing
        for id in sort(collect(membership.trade_ids))
            any(t -> t.trade_id == id, trade_references) ||
                push!(items, RejectionItem(:missing_input, "trade_references.$id"))
        end
    end
    # A holding in a currency with no known minor unit matches no line: ineligible_asset (D-142).
    base = terms === nothing ? nothing : terms.base_currency
    pool_held = nothing
    pool_posted = nothing
    if schedule !== nothing
        if inventory_held !== nothing
            pool_held = pool_valuation(inventory_held.holdings, schedule, prices, fx_rates, base, valuation_date)
            union!(items, pool_rejections(pool_held, base, valuation_date))
        end
        if inventory_posted !== nothing
            pool_posted = pool_valuation(inventory_posted.holdings, schedule, prices, fx_rates, base, valuation_date)
            union!(items, pool_rejections(pool_posted, base, valuation_date))
        end
    end
    if !isempty(items)
        return VariationMarginResult(
            agreement_ref = agreement_ref, valuation_date = valuation_date, known_at = known_at,
            recorded_at = recorded_at, outcome = :rejected, terms = terms, schedule = schedule,
            membership = membership, inventory_held = inventory_held, inventory_posted = inventory_posted,
            netting_set_exposure = exposure, pool_held = pool_held, pool_posted = pool_posted,
            rejections = items,
        )
    end

    # Arithmetic (steps 1 to 5 of 32b): every input below is present and complete.
    t = terms
    owed_by_counterparty = exposure + t.independent_amount_counterparty - t.csa_threshold_counterparty
    owed_by_bank = -exposure + t.independent_amount_bank - t.csa_threshold_bank
    r = max(owed_by_counterparty, zero(Decimal)) - max(owed_by_bank, zero(Decimal))
    value_held = pool_held.pool_value::Decimal
    value_posted = pool_posted.pool_value::Decimal
    b = value_held - value_posted
    d = r - b
    size = abs(d)
    unit = t.rounding_unit::Decimal
    mta = t.minimum_transfer_amount::Decimal
    same_sign = (d > 0 && r > 0) || (d < 0 && r < 0)
    rounded = same_sign ? round_up_to_multiple(size, unit) : round_down_to_multiple(size, unit)
    no_collateral_call = d == 0 || size < mta || rounded == 0
    excluded = excluded_trades(membership, trade_references, netting_set_ref, counterparty, known_netting_sets)

    base_result = (
        agreement_ref = agreement_ref, valuation_date = valuation_date, known_at = known_at,
        recorded_at = recorded_at, terms = terms, schedule = schedule, membership = membership,
        inventory_held = inventory_held, inventory_posted = inventory_posted,
        netting_set_exposure = exposure, credit_support_amount = r, pool_held = pool_held,
        pool_posted = pool_posted, collateral_position = b, difference = d,
        excluded_trades = excluded,
    )
    if no_collateral_call
        return VariationMarginResult(; base_result..., outcome = :no_collateral_call)
    end
    return VariationMarginResult(
        ; base_result..., outcome = same_sign ? :delivery : :return,
        amount = rounded, payer = d > 0 ? :counterparty : :bank,
    )
end
