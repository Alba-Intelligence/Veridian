# The pool value of 32b section 4.1: one line per holding, haircuts ADDED (A-18,
# Q-05), FX haircut only on cash not in the base currency, the concentration excess
# measured against the pool value before the limit (A-19, Q-06), and one rounding of
# the total to the minor unit of the base currency (A-23).

# One asset of a pool (held or posted) with the inputs of its valuation. holding_form and
# maturity_date are the holding's own (32 CollateralHolding). A field that could not be
# found is nothing: a line with a nothing input is incomplete and is never valued.
struct PoolLine
    asset_ref::String
    description::String
    holding_form::Symbol
    maturity_date::Union{Nothing, Date}
    eligible_line::Union{Nothing, EligibleCollateralLine}
    currency::String
    quantity::Decimal
    price::Union{Nothing, Decimal}
    fx_haircut::Union{Nothing, Decimal}
    fx_rate::Union{Nothing, Decimal}
end

# 32b ConcentrationCheck: one per concentration limit of the schedule.
struct ConcentrationCheck
    concentration_group::String
    max_share::Decimal
    group_value::Decimal
    cap::Decimal
    excess::Decimal
end

# 32b PoolValuation: the three totals are nothing unless every line is complete and
# the base currency is known.
struct PoolValuation
    lines::Vector{PoolLine}
    concentration_checks::Vector{ConcentrationCheck}
    value_before_limit::Union{Nothing, Decimal}
    concentration_excess::Union{Nothing, Decimal}
    pool_value::Union{Nothing, Decimal}
    is_complete::Bool
end

for T in (PoolLine, ConcentrationCheck, PoolValuation)
    @eval Base.:(==)(a::$T, b::$T) = value_equal(a, b)
    @eval Base.hash(a::$T, h::UInt) = value_hash(a, h)
end

"""
    maturity_known(line)

A cash holding needs no maturity; a security needs its maturity_date (32e PoolLine.maturity_known, G-41).
"""
maturity_known(line::PoolLine)::Bool = line.holding_form == :cash || line.maturity_date !== nothing

"""
    is_complete(line)

Maturity known, an eligible line, a price for a security, and an FX rate and FX haircut
(32e PoolLine.is_complete). A base-currency line has rate 1 by definition (BaseCurrencyNeedsNoRate).
"""
function is_complete(line::PoolLine)::Bool
    maturity_known(line) || return false
    line.eligible_line === nothing && return false
    line.eligible_line.form == :security && line.price === nothing && return false
    return line.fx_rate !== nothing && line.fx_haircut !== nothing
end

"Cash amount, or face x price / 100 for a security; nothing when a price is missing."
function market_value(line::PoolLine)::Union{Nothing, Decimal}
    line.eligible_line === nothing && return nothing
    line.eligible_line.form == :cash && return line.quantity
    line.price === nothing && return nothing
    return line.quantity * line.price / 100
end

"Market value x (1 - asset haircut - FX haircut) x FX rate; nothing when incomplete."
function value_after_haircut(line::PoolLine)::Union{Nothing, Decimal}
    is_complete(line) || return nothing
    haircut = line.eligible_line.haircut
    return market_value(line) * (1 - haircut - line.fx_haircut) * line.fx_rate
end

# Residual maturity in years, ACT/365F (inferred: spec 32 leaves the day count open).
residual_years(maturity::Date, as_of::Date)::Decimal = big(Dates.value(maturity - as_of)) // 365

# Two lines of one asset class and currency overlap when their residual maturity
# bands intersect; cash lines of one currency always overlap. A band is [from, to),
# and an absent upper bound is no end.
function bands_overlap(a::EligibleCollateralLine, b::EligibleCollateralLine)::Bool
    (a.form == :cash && b.form == :cash) && return true
    a.maturity_to_years !== nothing && b.maturity_from_years >= a.maturity_to_years && return false
    b.maturity_to_years !== nothing && a.maturity_from_years >= b.maturity_to_years && return false
    return true
end

"""
    validate_schedule(schedule)

The schedule's overlapping lines, as named rejections (invalid_term, item
"eligible_collateral_schedule.overlap.<line_ref>", one per line in an overlap). An
empty set when the lines do not overlap (32 OneLinePerAsset, checked at the gate).
Two lines of one asset class and currency but of different forms (a cash line and a
security line) are an overlap: the asset class label does not say which form it is.
"""
function validate_schedule(schedule::EligibleCollateralSchedule)::Set{RejectionItem}
    items = Set{RejectionItem}()
    lines = schedule.lines
    overlap!(a, b) = push!(
        items, RejectionItem(:invalid_term, "eligible_collateral_schedule.overlap.$(a.line_ref)"),
        RejectionItem(:invalid_term, "eligible_collateral_schedule.overlap.$(b.line_ref)"),
    )
    for i in eachindex(lines), j in (i + 1):length(lines)
        a, b = lines[i], lines[j]
        (a.asset_class == b.asset_class && a.currency == b.currency) || continue
        # The form first: a cash line has no band to compare with a security's.
        if a.form != b.form
            overlap!(a, b)
            continue
        end
        # An incomplete security line is named by schedule_rejections, not here.
        (a.form == :security && a.maturity_from_years === nothing) && continue
        (b.form == :security && b.maturity_from_years === nothing) && continue
        bands_overlap(a, b) && overlap!(a, b)
    end
    return items
end

"""
    eligible_line_for(schedule, holding, valuation_date, base_currency)

The one line of the schedule that covers the holding, or nothing. Same asset class
and currency; for a security, the residual maturity at the valuation date inside
the band [from, to) (the band bounds are an open question of spec 32; the fixtures
avoid the boundaries). An incomplete line covers nothing. A security not in the base
currency is covered by no line (32b LineInputs, out of slice 1). When two lines
cover the holding (an overlap, named by validate_schedule), no line is chosen:
nothing is returned, and the rejection names the overlap.
"""
function eligible_line_for(
        schedule::EligibleCollateralSchedule, holding::CollateralHolding,
        valuation_date::Date, base_currency::Union{Nothing, AbstractString}
    )::Union{Nothing, EligibleCollateralLine}
    matches = EligibleCollateralLine[]
    for line in schedule.lines
        (line.asset_class == holding.asset_class && line.currency == holding.currency && line.form == holding.form) || continue
        if line.form == :cash
            push!(matches, line)
            continue
        end
        base_currency !== nothing && holding.currency != base_currency && continue
        line.maturity_from_years === nothing && continue
        holding.maturity_date === nothing && continue
        residual = residual_years(holding.maturity_date, valuation_date)
        residual >= line.maturity_from_years || continue
        (line.maturity_to_years === nothing || residual < line.maturity_to_years) || continue
        push!(matches, line)
    end
    length(matches) == 1 || return nothing
    return only(matches)
end

function pool_line(
        holding::CollateralHolding, schedule::EligibleCollateralSchedule,
        prices::AbstractDict, fx_rates::AbstractDict,
        base_currency::Union{Nothing, AbstractString}, valuation_date::Date
    )::PoolLine
    line = eligible_line_for(schedule, holding, valuation_date, base_currency)
    price = line !== nothing && line.form == :security ? get(prices, holding.asset_ref, nothing) : nothing
    if base_currency === nothing
        # The base currency is unknown: no FX rate or FX haircut can be decided.
        return PoolLine(
            holding.asset_ref, holding.description, holding.form, holding.maturity_date, line,
            holding.currency, holding.quantity, price, nothing, nothing,
        )
    end
    # The base currency's rate is 1 by definition: a rate row for it is never read (G-40).
    fx_rate = holding.currency == base_currency ? one(Decimal) : get(fx_rates, holding.currency, nothing)
    fx_haircut = if line === nothing
        nothing
    elseif line.form == :cash && holding.currency != base_currency
        schedule.fx_haircut
    else
        zero(Decimal)
    end
    return PoolLine(
        holding.asset_ref, holding.description, holding.form, holding.maturity_date, line,
        holding.currency, holding.quantity, price, fx_haircut, fx_rate,
    )
end

function concentration_check(limit::ConcentrationLimit, lines::Vector{PoolLine}, before::Decimal)::ConcentrationCheck
    group_value = sum(
        (
            value_after_haircut(l) for l in lines
                if l.eligible_line !== nothing && l.eligible_line.concentration_group == limit.concentration_group
        );
        init = zero(Decimal),
    )
    cap = limit.max_share * before
    excess = group_value > cap ? group_value - cap : zero(Decimal)
    return ConcentrationCheck(limit.concentration_group, limit.max_share, group_value, cap, excess)
end

"""
    pool_valuation(holdings, schedule, prices, fx_rates, base_currency, valuation_date)

The pool of 32b section 4.1. `prices` maps an asset_ref to its price per 100 face at
the valuation date; `fx_rates` maps a currency to its units of the base currency at
the valuation date (the base currency itself needs no rate). A holding without a
price or a rate is an incomplete line: no total is summed over it (A-22). When the
base currency is nothing or has no minor unit, no total is given (the lines are
still listed, and the FX fields are nothing).
"""
function pool_valuation(
        holdings::AbstractVector{CollateralHolding}, schedule::EligibleCollateralSchedule,
        prices::AbstractDict, fx_rates::AbstractDict, base_currency::Union{Nothing, AbstractString},
        valuation_date::Date
    )::PoolValuation
    lines = PoolLine[pool_line(h, schedule, prices, fx_rates, base_currency, valuation_date) for h in holdings]
    if base_currency === nothing || !has_minor_unit(base_currency) || !all(is_complete, lines)
        return PoolValuation(lines, ConcentrationCheck[], nothing, nothing, nothing, false)
    end
    before = sum((value_after_haircut(l) for l in lines); init = zero(Decimal))
    checks = ConcentrationCheck[concentration_check(limit, lines, before) for limit in schedule.concentration_limits]
    excess = sum((c.excess for c in checks); init = zero(Decimal))
    pool_value = round_half_even_to_minor_unit(before - excess, base_currency)
    return PoolValuation(lines, checks, before, excess, pool_value, true)
end
