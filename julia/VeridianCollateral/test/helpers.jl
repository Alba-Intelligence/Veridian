# Shared helpers for the VeridianCollateral tests: exact decimals, the seeded
# generator for property-style loops, and the demo schedule and terms of
# docs/design/collateral-scenarios.md section 3 (ASSUMED values, A-01 to A-25).
using Dates
using Test
using VeridianCollateral
import VeridianIRSBook

const VALUATION_DATE = Date(2026, 12, 15)

# Seeded linear congruential generator (no new dependency, deterministic).
mutable struct Lcg
    state::UInt64
end

function next_bits!(g::Lcg)::UInt64
    g.state = g.state * 6364136223846793005 + 1442695040888963407
    return g.state
end

# Integer in lo:hi.
function rand_int!(g::Lcg, lo::Int, hi::Int)::Int
    return lo + Int((next_bits!(g) >> 33) % UInt64(hi - lo + 1))
end

# Exact decimal (cents) in lo_cents:hi_cents, as a Decimal.
function rand_dec!(g::Lcg, lo_cents::Int, hi_cents::Int)
    return dec(rand_int!(g, lo_cents, hi_cents)) / 100
end

# Demo terms (A-05 to A-08): thresholds 0, MTA 500,000.00, rounding unit
# 10,000.00, independent amounts 0. Overrides by keyword; nothing removes a term.
function usd_terms(; overrides...)
    base = (
        base_currency = "USD",
        csa_threshold_counterparty = dec("0"),
        csa_threshold_bank = dec("0"),
        minimum_transfer_amount = dec("500000.00"),
        rounding_unit = dec("10000.00"),
        independent_amount_counterparty = dec("0"),
        independent_amount_bank = dec("0"),
        csa_collateral_rate = dec("0.0430"),
        valuation_calendar = "US_GOV",
        eligible_collateral_schedule = "csa-demo",
    )
    return CsaTerms(; merge(base, NamedTuple(overrides))...)
end

# Demo schedule (A-16 to A-19): USD, EUR, GBP, JPY and CHF cash; US Treasuries
# in four residual maturity bands; investment-grade corporate bonds.
function demo_lines()
    cash_line(ccy) = EligibleCollateralLine(
        line_ref = "$ccy cash", asset_class = "cash", form = :cash,
        currency = ccy, haircut = dec("0"),
    )
    ust(ref, from, to, haircut) = EligibleCollateralLine(
        line_ref = ref, asset_class = "US Treasury", form = :security,
        currency = "USD", maturity_from_years = dec(from), maturity_to_years = to === nothing ? nothing : dec(to),
        haircut = dec(haircut),
    )
    return [
        cash_line("USD"), cash_line("EUR"), cash_line("GBP"), cash_line("JPY"), cash_line("CHF"),
        ust("UST up to 1 y", "0", "1", "0.005"),
        ust("UST 1 to 5 y", "1", "5", "0.02"),
        ust("UST 5 to 10 y", "5", "10", "0.04"),
        ust("UST over 10 y", "10", nothing, "0.06"),
        EligibleCollateralLine(
            line_ref = "IG corporate", asset_class = "investment-grade corporate bond",
            form = :security, currency = "USD", maturity_from_years = dec("0"),
            maturity_to_years = nothing, haircut = dec("0.10"),
            concentration_group = "IG corporate",
        ),
    ]
end

function demo_schedule(; fx_haircut = dec("0.08"), limits = [ConcentrationLimit("IG corporate", dec("0.25"))], lines = demo_lines())
    return EligibleCollateralSchedule(lines = lines, fx_haircut = fx_haircut, concentration_limits = limits)
end

# A holding of cash in its own currency (quantity is the cash amount).
function cash_holding(ref::String, ccy::String, amount::AbstractString)
    return CollateralHolding(
        asset_ref = ref, description = "$ccy cash", asset_class = "cash", form = :cash,
        currency = ccy, quantity = dec(amount), maturity_date = nothing,
    )
end

# A holding of a security (quantity is the face amount). maturity = nothing models a
# security with no maturity date (G-41).
function security_holding(
        ref::String, description::String, asset_class::String, face::AbstractString,
        maturity::Union{Nothing, Date}; ccy = "USD"
    )
    return CollateralHolding(
        asset_ref = ref, description = description, asset_class = asset_class, form = :security,
        currency = ccy, quantity = dec(face), maturity_date = maturity,
    )
end

# Demo FX rates on 2026-12-15 (A-21), USD for one unit. CHF is missing on purpose.
const DEMO_FX = Dict(
    "EUR" => dec("1.0850"),
    "GBP" => dec("1.2700"),
    "JPY" => dec("0.0067"),
)

# Maturities of the demo securities, each inside one band (no band boundary; the
# band bounds are an open question of spec 32).
const MAT_UST_1Y = Date(2027, 6, 30)     # about 0.54 y
const MAT_UST_1_5Y = Date(2029, 12, 15)  # 3 y
const MAT_UST_5_10Y = Date(2034, 12, 15) # 8 y
const MAT_IG = Date(2031, 12, 15)        # 5 y, the IG band has no upper end

# The valuation calendar of the demo (A-09, A-14): the full US_GOV calendar of the pricer
# (VeridianIRSBook.demo_calendars, valid from two years before the valuation date to 36 after),
# never a short list of holidays (audit M-3).
const DEMO_CALENDARS = VeridianIRSBook.demo_calendars(VALUATION_DATE)
const US_GOV = calendar_named("US_GOV", DEMO_CALENDARS)

# The identities of the demo agreement, passed to collateral_call (ASSUMED values).
const AGREEMENT_REF = "CSA-CP1-NS1"
const NETTING_SET_REF = "NS-1"
const COUNTERPARTY = "CP-1"
const KNOWN_AT = DateTime(2026, 12, 15, 18, 0)
const RECORDED_AT = DateTime(2026, 12, 15, 18, 5)
const KNOWN_NETTING_SETS = Set([NETTING_SET_REF])

# The references of trade T-1, a member of the demo netting set.
demo_trade_refs() = [TradeReferences(trade_id = "T-1", counterparty_ref = COUNTERPARTY, netting_set_ref = NETTING_SET_REF)]

# An empty posted inventory (a present version with no holdings: a real zero).
const EMPTY_POSTED = CollateralInventory(holdings = CollateralHolding[])

# The VariationMarginResult of collateral_call with the demo identities and calendar; any keyword
# replaces one of them. inventory_held is positional; inventory_posted defaults to an empty
# version, and nothing passed for either models an absent version.
function variation_margin_result(
        exposure, terms, schedule, membership, inventory_held, prices, fx, valuation_date::Date;
        inventory_posted = EMPTY_POSTED,
        valuation_calendar = US_GOV, trade_references = demo_trade_refs(),
        netting_set_ref = NETTING_SET_REF, counterparty = COUNTERPARTY, known_netting_sets = KNOWN_NETTING_SETS
    )
    return collateral_call(
        exposure, terms, schedule, membership, inventory_held, inventory_posted, prices, fx, valuation_date;
        agreement_ref = AGREEMENT_REF, known_at = KNOWN_AT, recorded_at = RECORDED_AT,
        valuation_calendar = valuation_calendar, trade_references = trade_references,
        netting_set_ref = netting_set_ref, counterparty = counterparty,
        known_netting_sets = known_netting_sets
    )
end
