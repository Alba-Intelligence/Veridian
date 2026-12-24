"""
    VeridianCollateral

The variation margin check of one collateral agreement on one valuation date
(specs 32, 32b, 32d; docs/design/collateral-scenarios.md). Pure functions over exact
decimals (`Decimal` = `Rational{BigInt}`, never Float64): the pool value after
haircut, the credit support amount, the difference, the delivery or return amount,
the excluded trades, and the named rejections. Veridian records the collateral calls it
computes; it issues none.
"""
module VeridianCollateral

using Dates

include("decimal.jl")
include("terms.jl")
include("calendars.jl")
include("pool.jl")
include("excluded.jl")
include("exposure.jl")
include("collateral_call.jl")
include("records.jl")
include("records_read.jl")
include("inputs.jl")
include("demo.jl")

export Decimal, dec, round_up_to_multiple, round_down_to_multiple, is_multiple_of
export InputError, parse_csa_terms, parse_schedule, parse_inventory, parse_prices
export parse_fx_rates, parse_membership, parse_trade_references, parse_agreement
export demo_inputs, demo_netting_set, calendar_named, ValuationCalendar
export CsaTerms, EligibleCollateralLine, EligibleCollateralSchedule, ConcentrationLimit
export CollateralHolding, CollateralInventory, NettingSetMembership, RejectionItem
export TradeReferences, ExcludedTrade, excluded_trades, validate_schedule, netting_set_exposure
export PoolLine, PoolValuation, ConcentrationCheck, pool_valuation, eligible_line_for
export is_complete, market_value, value_after_haircut, maturity_known
export VariationMarginResult, collateral_call, is_collateral_call, sorted_rejections
export format_amount
export StorageBoundaryError, result_record, result_from_record, exposure_record

end # module
