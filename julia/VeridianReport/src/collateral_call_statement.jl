# The collateral call statement (TASK J9): the stored record of one variation margin check as Markdown, in
# plain English. Pure: the text is a function of the record, the exposure record, the facts, the title and
# the input digests. No clock, no machine name, no Float64: every amount is the exact Rational that
# VeridianCollateral.result_from_record gives back, rounded only for display (half to even, as the package).

const Decimal = VeridianCollateral.Decimal
const STATEMENT_PHRASE = "ASSUMED terms, not a real agreement"

const REASON_WORDS = Dict(
    :missing_term => "a term is missing",
    :invalid_term => "a term is not valid",
    :missing_input => "an input is missing",
    :not_a_valuation_date => "not a valuation date",
    :ineligible_asset => "an asset is not eligible",
    :missing_price => "a price is missing",
    :missing_fx_rate => "an FX rate is missing",
)
const SUB_REASON_WORDS = Dict(:unknown_currency => "the currency has no known minor unit")
const EXCLUSION_WORDS = Dict(
    :no_netting_set => "it has no netting set",
    :unresolved_netting_set => "its netting set is not known",
    :counterparty_disagreement => "its counterparty is not the netting set's counterparty",
    :membership_disagreement => "the netting set membership does not agree with the trade",
)

"""
    decimal_text(x, digits; min_digits = 0)

`x` rounded half to even to `digits` places, with thousands separators and a leading minus for a negative
amount; trailing zeros are dropped down to `min_digits` places.
"""
function decimal_text(x::Decimal, digits::Int; min_digits::Int = 0)::String
    scale = big(10)^digits
    y = x * scale
    f = floor(BigInt, y)
    frac = y - f
    n = frac > 1 // 2 ? f + 1 : frac < 1 // 2 ? f : (iseven(f) ? f : f + 1)
    whole, rest = divrem(abs(n), scale)
    fraction = digits == 0 ? "" : lpad(string(rest), digits, '0')
    while length(fraction) > min_digits && endswith(fraction, "0")
        fraction = chop(fraction)
    end
    sign = n < 0 ? "-" : ""
    return sign * group_digits(string(whole)) * (isempty(fraction) ? "" : "." * fraction)
end

# An amount in `code`: the minor unit of the currency, or 6 places when the currency has none (shown, not rounded
# to a unit that does not exist; only the terms of a rejected statement can carry such a currency).
function money_text(x::Decimal, code::AbstractString)::String
    if VeridianCollateral.has_minor_unit(code)
        digits = VeridianCollateral.minor_unit_digits(code)
        return decimal_text(x, digits; min_digits = digits)
    end
    return decimal_text(x, 6; min_digits = 2)
end

rate_text(x::Decimal)::String = decimal_text(x, 6; min_digits = 2)
quantity_text(x::Decimal)::String = decimal_text(x, 4)
percent_text(x::Decimal)::String = decimal_text(x * 100, 4) * "%"

# The currency code and the amount, as the statement writes an amount: "USD 1.00".
labelled(x::Decimal, code::AbstractString)::String = (isempty(code) ? "" : code * " ") * money_text(x, code)

# A term of the terms version, or "not set" when the record of the terms has none.
term_text(x, code::AbstractString)::String = x === nothing ? "not set" : labelled(x, code)

function rejection_text(i)::String
    text = get(REASON_WORDS, i.reason, string(i.reason)) * ": " * i.item
    i.asset_ref === nothing || (text *= " (asset $(i.asset_ref))")
    i.sub_reason === nothing || (text *= " (" * SUB_REASON_WORDS[i.sub_reason] * ")")
    return text
end

function exclusion_text(e)::String
    reasons = [EXCLUSION_WORDS[r] for r in sort!(collect(e.reasons); by = string)]
    return "- $(e.trade_id): " * join(reasons, " and ") * "."
end

# The rows of one pool table (held or posted): a row per line, the totals after it.
function pool_block(pool, code::AbstractString, name::AbstractString)::Vector{String}
    pool === nothing && return ["Not computed."]
    isempty(pool.lines) && return ["There is nothing $name."]
    lines = String[
        "| Asset | Quantity | Price | FX rate | Haircut | FX haircut | Value after haircut |",
        "|---|---:|---:|---:|---:|---:|---:|",
    ]
    for l in pool.lines
        opt(x, f) = x === nothing ? "-" : f(x)
        push!(
            lines, "| $(l.description) | $(quantity_text(l.quantity)) | $(opt(l.price, rate_text)) | " *
                "$(opt(l.fx_rate, rate_text)) | $(opt(l.haircut, rate_text)) | $(opt(l.fx_haircut, rate_text)) | " *
                "$(opt(l.value_after_haircut_rounded, x -> money_text(x, code))) |"
        )
    end
    push!(lines, "")
    push!(
        lines, "Value before concentration limits: $(term_text(pool.value_before_limit, code)). " *
            "Pool value after the limits: $(term_text(pool.pool_value, code))."
    )
    push!(
        lines, "The pool value is computed exactly from the unrounded lines and rounded once, at the total. " *
            "The value of each line is rounded to the cent for display only."
    )
    return lines
end

function concentration_lines(r, code::AbstractString)::Vector{String}
    lines = String[]
    for (name, pool) in (("Held", r.pool_held), ("Posted", r.pool_posted)), c in (pool === nothing ? [] : pool.concentration_checks)
        status = c.excess > 0 ? "over the limit by $(labelled(c.excess, code))." : "within the limit."
        push!(
            lines, "- $name, $(c.concentration_group): value $(labelled(c.group_value, code)); " *
                "limit $(percent_text(c.max_share)) of the value before the limits, that is " *
                "$(labelled(c.cap_rounded, code)) (rounded to the cent for display); $status"
        )
    end
    isempty(lines) && return ["No concentration limit applies."]
    return lines
end

# The sentence of the decision (13 of the statement): one plain sentence.
function decision_sentence(r, facts, code::AbstractString)::String
    r.outcome == :rejected && return "Rejected: " * join(rejection_text.(r.rejections), "; ") * "."
    payer_is_counterparty = r.payer == :counterparty
    who = payer_is_counterparty ? facts.counterparty : "The bank"
    if r.outcome == :delivery
        return "$who must deliver $(labelled(r.amount, code))."
    elseif r.outcome == :return
        return "$who must return $(labelled(r.amount, code))."
    end
    d = r.difference
    d == 0 && return "No collateral call: the difference is zero."
    mta = facts.terms.minimum_transfer_amount
    abs(d) < mta && return "No collateral call: the difference $(labelled(abs(d), code)) is below the minimum transfer amount."
    return "No collateral call: the difference $(labelled(abs(d), code)) rounds to zero."
end

function credit_support_lines(r, code::AbstractString, cp::AbstractString)::Vector{String}
    r.credit_support_amount === nothing && return ["Not computed."]
    R = r.credit_support_amount
    lines = [
        "Credit support amount R: $(labelled(R, code)). R is the exposure after the independent amounts and the " *
            "thresholds of both sides (see the terms above).",
    ]
    push!(lines, "")
    if R > 0
        push!(lines, "$cp must cover $(labelled(R, code)) to the bank.")
    elseif R < 0
        push!(lines, "The bank must cover $(labelled(-R, code)) to $cp.")
    else
        push!(lines, "Neither party must cover the other.")
    end
    return lines
end

function terms_lines(t, code::AbstractString, cp::AbstractString)::Vector{String}
    t === nothing && return ["The terms are not set."]
    return [
        "- Threshold of $cp: $(term_text(t.csa_threshold_counterparty, code)). $cp posts only for the exposure above this amount.",
        "- Threshold of the bank: $(term_text(t.csa_threshold_bank, code)). The bank posts only for its own exposure above this amount.",
        "- Independent amount of $cp: $(term_text(t.independent_amount_counterparty, code)). It is added to the exposure before the threshold is taken off.",
        "- Independent amount of the bank: $(term_text(t.independent_amount_bank, code)). It is added to the bank's side of the exposure before its threshold is taken off.",
        "- Minimum transfer amount: $(term_text(t.minimum_transfer_amount, code)). A collateral call below this amount is not made.",
        "- Rounding: a delivery is rounded up, and a return is rounded down, to a multiple of $(term_text(t.rounding_unit, code)).",
        "- Eligible collateral schedule: $(something_text(t.eligible_collateral_schedule)). Valuation calendar: $(something_text(t.valuation_calendar)).",
        "- Collateral interest rate: $(t.csa_collateral_rate === nothing ? "not set" : rate_text(t.csa_collateral_rate)). It is not used in this calculation.",
    ]
end

something_text(x) = x === nothing ? "not set" : string(x)

function exclusion_lines(r)::Vector{String}
    r.excluded_trades === nothing && return ["Trades excluded: not computed."]
    isempty(r.excluded_trades) && return ["Trades excluded: none."]
    return vcat(
        ["Trades excluded: $(length(r.excluded_trades)). Each is left out of the netting set:"],
        exclusion_text.(r.excluded_trades)
    )
end

"""
    render_collateral_call_statement(record, exposure; title, inputs_digest, facts, heading_level = 1)::String

The statement of one collateral call. `record` is the stored record of the check (result_record), `exposure` the
stored record of the netting set exposure (exposure_record). `facts` is a NamedTuple with `agreement_ref`,
`counterparty`, `netting_set_ref`, `valuation_date` and `terms` (the CsaTerms the check used: the record does
not hold them). `inputs_digest` lists the input files and parameters, each with its digest or value. `title`
must contain "ASSUMED terms, not a real agreement". The title is a heading of `heading_level`, the sections
one level below. The text holds no known_at, recorded_at, clock time or machine name.
"""
function render_collateral_call_statement(
        record::NamedTuple, exposure::NamedTuple; title::AbstractString,
        inputs_digest::Vector{Pair{String, String}}, facts::NamedTuple, heading_level::Int = 1
    )::String
    occursin(STATEMENT_PHRASE, title) ||
        throw(ArgumentError("the statement title must contain \"$STATEMENT_PHRASE\", got $(repr(title))"))
    heading_level >= 1 || throw(ArgumentError("heading_level must be 1 or more, got $heading_level"))
    r = VeridianCollateral.result_from_record(record)
    t = facts.terms
    code = t === nothing || t.base_currency === nothing ? "" : t.base_currency
    h = "#"^(heading_level + 1)
    out = String["#"^heading_level * " " * title, ""]
    block!(
        out, "$h Agreement and trades", [
            "- Agreement: $(facts.agreement_ref)",
            "- Counterparty: $(facts.counterparty)",
            "- Netting set: $(facts.netting_set_ref)",
            "- Valuation date: $(facts.valuation_date)",
            "- Base currency: $(isempty(code) ? "not set" : code)",
            "",
            "Present values are discounted on the demo curve, not on the CSA rate (assumed A-12).",
            "",
            "Trades counted: $(haskey(exposure, :trades) ? exposure.trades : "not computed").",
            exclusion_lines(r)...,
        ]
    )
    block!(
        out, "$h Netting set exposure", haskey(exposure, :netting_set_exposure) ? [
                "Netting set exposure from the bank's side: $(labelled(VeridianCollateral.money_value(exposure.netting_set_exposure), code)).",
                "The exposure is computed exactly to 4 decimals and shown to the cent.",
            ] : [
                "Netting set exposure: not computed. The present values of these trades are missing: " *
                "$(join(exposure.missing_present_values, ", ")).",
            ]
    )
    block!(out, "$h Terms used", terms_lines(t, code, facts.counterparty))
    block!(out, "$h Credit support amount", credit_support_lines(r, code, facts.counterparty))
    block!(out, "$h Collateral held", pool_block(r.pool_held, code, "held"))
    block!(out, "$h Collateral posted", pool_block(r.pool_posted, code, "posted"))
    block!(out, "$h Concentration checks", concentration_lines(r, code))
    block!(
        out, "$h Collateral position and difference", r.collateral_position === nothing ? ["Not computed."] : [
                "Collateral position B (value held minus value posted): $(labelled(r.collateral_position, code)).",
                "",
                "Difference D (credit support amount R minus B): $(labelled(r.difference, code)).",
            ]
    )
    block!(out, "$h Decision", [decision_sentence(r, facts, code)])
    block!(out, "$h Rejections", isempty(r.rejections) ? ["None."] : ["- " * rejection_text(i) for i in r.rejections])
    block!(
        out, "$h Inputs", vcat(
            ["The inputs, each with its sha256 digest of the bytes read, or its value:"],
            ["- $name: $value" for (name, value) in inputs_digest],
        )
    )
    while !isempty(out) && isempty(last(out))
        pop!(out)
    end
    return join(out, "\n") * "\n"
end

# Appends a heading, its lines and a blank line.
function block!(out::Vector{String}, heading::AbstractString, lines::AbstractVector{<:AbstractString})
    push!(out, heading, "")
    append!(out, lines)
    push!(out, "")
    return out
end
