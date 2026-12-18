"""
    VeridianCollateral

The variation margin check of one collateral agreement on one valuation date
(specs 32, 32b, 32d; docs/design/collateral-scenarios.md). Pure functions over exact
decimals (`Decimal` = `Rational{BigInt}`, never Float64): the pool value after
haircut, the credit support amount, the difference, the delivery or return amount,
the excluded trades, and the named rejections. Veridian records the calls it
computes; it issues none.
"""
module VeridianCollateral

using Dates

include("decimal.jl")
include("terms.jl")
include("pool.jl")
include("excluded.jl")
include("exposure.jl")
include("margin_call.jl")

export Decimal, dec, round_up_to_multiple, round_down_to_multiple, is_multiple_of
export CsaTerms, EligibleCollateralLine, EligibleCollateralSchedule, ConcentrationLimit
export CollateralHolding, CollateralInventory, NettingSetMembership, RejectionItem
export TradeReferences, ExcludedTrade, excluded_trades, validate_schedule, netting_set_exposure
export PoolLine, PoolValuation, ConcentrationCheck, pool_valuation, eligible_line_for
export is_complete, market_value, value_after_haircut
export VariationMarginResult, margin_call, is_margin_call, sorted_rejections
export bank_would_post_item, format_amount

end # module
