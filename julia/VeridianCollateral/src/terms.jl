# Value types of spec 32 (reference data), 16 (trade references) and 32b/32d
# (results), by the names of the spec. Enum-like values are Symbols; a missing term
# is nothing, never a default (32 CsaTermsNeverDefaulted). Every decimal field is
# built by dec: an Integer, a Rational or decimal text is exact, a Float64 is
# refused with an ArgumentError (H3).

# 32b CollateralCallOutcome and 32d/32b RejectionReason. bank_would_post is retired (D-141):
# the bank may post, so a collateral call the bank must pay is computed, never rejected.
const COLLATERAL_CALL_OUTCOMES = (:no_collateral_call, :delivery, :return, :rejected)
const REJECTION_REASONS = (
    :missing_term, :invalid_term, :missing_input,
    :not_a_valuation_date, :ineligible_asset, :missing_price, :missing_fx_rate,
)
# The three reasons that name a held or posted asset (asset_ref present). A security with
# no maturity date is ineligible_asset (D-142, G-41): there is no maturity_date item.
const ASSET_REASONS = (:ineligible_asset, :missing_price, :missing_fx_rate)
# 32b RejectionSubReason: refines an invalid_term only (D-142, G-42).
const REJECTION_SUB_REASONS = (:unknown_currency,)
# 32 CollateralForm.
const COLLATERAL_FORMS = (:cash, :security)
# 16 NettingSetExclusion: the closed list of reasons a trade is left out.
const NETTING_SET_EXCLUSIONS = (
    :no_netting_set, :unresolved_netting_set, :counterparty_disagreement, :membership_disagreement,
)

# A decimal input: nothing stays nothing; anything else goes through dec (Float64 refused).
exact(x) = x === nothing ? nothing : dec(x)

# 32 CsaTerms: the variation margin terms of one agreement version.
struct CsaTerms
    base_currency::Union{Nothing, String}
    csa_threshold_counterparty::Union{Nothing, Decimal}
    csa_threshold_bank::Union{Nothing, Decimal}
    minimum_transfer_amount::Union{Nothing, Decimal}
    rounding_unit::Union{Nothing, Decimal}
    independent_amount_counterparty::Union{Nothing, Decimal}
    independent_amount_bank::Union{Nothing, Decimal}
    csa_collateral_rate::Union{Nothing, Decimal}
    valuation_calendar::Union{Nothing, String}
    eligible_collateral_schedule::Union{Nothing, String}

    function CsaTerms(;
            base_currency = nothing,
            csa_threshold_counterparty = nothing, csa_threshold_bank = nothing,
            minimum_transfer_amount = nothing, rounding_unit = nothing,
            independent_amount_counterparty = nothing, independent_amount_bank = nothing,
            csa_collateral_rate = nothing, valuation_calendar = nothing,
            eligible_collateral_schedule = nothing
        )
        return new(
            base_currency === nothing ? nothing : String(base_currency),
            exact(csa_threshold_counterparty), exact(csa_threshold_bank),
            exact(minimum_transfer_amount), exact(rounding_unit),
            exact(independent_amount_counterparty), exact(independent_amount_bank),
            exact(csa_collateral_rate),
            valuation_calendar === nothing ? nothing : String(valuation_calendar),
            eligible_collateral_schedule === nothing ? nothing : String(eligible_collateral_schedule),
        )
    end
end

# 32 EligibleCollateralLine: one row of the schedule. form is required (:cash or
# :security). Residual maturity in years: the lower bound is required for a security;
# an absent upper bound means no upper end (A-17).
struct EligibleCollateralLine
    line_ref::String
    asset_class::String
    form::Symbol
    currency::String
    maturity_from_years::Union{Nothing, Decimal}
    maturity_to_years::Union{Nothing, Decimal}
    haircut::Decimal
    concentration_group::Union{Nothing, String}

    function EligibleCollateralLine(;
            line_ref, asset_class, form, currency,
            maturity_from_years = nothing, maturity_to_years = nothing,
            haircut, concentration_group = nothing
        )
        form in COLLATERAL_FORMS || throw(ArgumentError("form must be :cash or :security, got $(repr(form))"))
        return new(
            String(line_ref), String(asset_class), form, String(currency),
            exact(maturity_from_years), exact(maturity_to_years), exact(haircut),
            concentration_group === nothing ? nothing : String(concentration_group),
        )
    end
end

# 32 ConcentrationLimit: the share of the pool value before the limit (Q-06).
struct ConcentrationLimit
    concentration_group::String
    max_share::Decimal

    ConcentrationLimit(concentration_group::AbstractString, max_share) = new(String(concentration_group), exact(max_share))
end

# 32 EligibleCollateralSchedule: fx_haircut is added to the asset haircut for cash
# not in the base currency (A-18); absent is missing, never zero.
struct EligibleCollateralSchedule
    lines::Vector{EligibleCollateralLine}
    fx_haircut::Union{Nothing, Decimal}
    concentration_limits::Vector{ConcentrationLimit}

    function EligibleCollateralSchedule(;
            lines, fx_haircut = nothing, concentration_limits = ConcentrationLimit[]
        )
        return new(
            collect(EligibleCollateralLine, lines), exact(fx_haircut),
            collect(ConcentrationLimit, concentration_limits),
        )
    end
end

# 32 CollateralHolding: quantity is the cash amount, or the face amount of a security.
# form is required (:cash or :security), never taken as cash by default (32). A security
# needs its maturity_date to be matched to a residual maturity band (32d, G-41).
struct CollateralHolding
    asset_ref::String
    description::String
    asset_class::String
    form::Symbol
    currency::String
    quantity::Decimal
    maturity_date::Union{Nothing, Date}

    function CollateralHolding(;
            asset_ref, description, asset_class, form, currency, quantity, maturity_date = nothing
        )
        form in COLLATERAL_FORMS || throw(ArgumentError("form must be :cash or :security, got $(repr(form))"))
        return new(
            String(asset_ref), String(description), String(asset_class), form, String(currency),
            exact(quantity), maturity_date,
        )
    end
end

# 32 CollateralInventory: an empty inventory is a real zero (32d AbsentInventoryNeverZero). One holding
# per asset_ref: an asset listed twice is an ArgumentError, never counted twice.
struct CollateralInventory
    holdings::Vector{CollateralHolding}

    function CollateralInventory(; holdings)
        list = collect(CollateralHolding, holdings)
        seen = Set{String}()
        for h in list
            h.asset_ref in seen && throw(ArgumentError("asset_ref $(repr(h.asset_ref)) is listed twice in one inventory"))
            push!(seen, h.asset_ref)
        end
        return new(list)
    end
end

# 32 NettingSetMembership: the trade ids a netting set nets.
@kwdef struct NettingSetMembership
    trade_ids::Set{String}
end

# 16 TradeReferences: the references a trade carries. netting_set_ref is nothing
# when the source names none (no_netting_set).
@kwdef struct TradeReferences
    trade_id::String
    counterparty_ref::String
    netting_set_ref::Union{Nothing, String} = nothing
end

# 16 ExcludedTrade: one trade left out of a netting set, with every reason of the
# closed list that applies.
struct ExcludedTrade
    trade_id::String
    reasons::Set{Symbol}

    function ExcludedTrade(trade_id::AbstractString, reasons::AbstractSet{Symbol})
        all(r -> r in NETTING_SET_EXCLUSIONS, reasons) ||
            throw(ArgumentError("reason outside the closed list 16 NettingSetExclusion: $(collect(reasons))"))
        return new(String(trade_id), Set{Symbol}(reasons))
    end
end

# Value equality by content, field by field: the values are compared as values, in
# sets and in tests (Julia's default is not relied on for these structs).
value_equal(a, b) = typeof(a) === typeof(b) && all(f -> getfield(a, f) == getfield(b, f), fieldnames(typeof(a)))
value_hash(a, h::UInt) = foldl(
    (acc, f) -> hash(getfield(a, f), acc), fieldnames(typeof(a));
    init = hash(nameof(typeof(a)), h)
)

# 32b RejectionItem: the reason, the named item, the asset for the asset reasons (asset_ref
# absent otherwise), and the sub-reason for invalid_term only (nothing otherwise).
struct RejectionItem
    reason::Symbol
    item::String
    asset_ref::Union{Nothing, String}
    sub_reason::Union{Nothing, Symbol}

    function RejectionItem(
            reason::Symbol, item::AbstractString, asset_ref::Union{Nothing, AbstractString} = nothing;
            sub_reason::Union{Nothing, Symbol} = nothing
        )
        reason in REJECTION_REASONS || throw(ArgumentError("unknown rejection reason $reason"))
        (reason in ASSET_REASONS) == (asset_ref !== nothing) ||
            throw(ArgumentError("asset_ref is given for the asset reasons only, got $reason $item"))
        if sub_reason !== nothing
            reason == :invalid_term || throw(ArgumentError("a sub-reason belongs to invalid_term only, got $reason"))
            sub_reason in REJECTION_SUB_REASONS || throw(ArgumentError("unknown sub-reason $(repr(sub_reason))"))
        end
        return new(reason, String(item), asset_ref === nothing ? nothing : String(asset_ref), sub_reason)
    end
end

for T in (
        CsaTerms, EligibleCollateralLine, ConcentrationLimit, EligibleCollateralSchedule,
        CollateralHolding, CollateralInventory, NettingSetMembership, TradeReferences,
        ExcludedTrade, RejectionItem,
    )
    @eval Base.:(==)(a::$T, b::$T) = value_equal(a, b)
    @eval Base.hash(a::$T, h::UInt) = value_hash(a, h)
end
