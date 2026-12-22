# The golden cases G-01 to G-42 of docs/design/collateral-scenarios.md section 5 and
# section 6 (S-14, S-15 are checked by the scenario fixtures), copied as data.
# Defaults (section 5): T = 0, IA = 0, MTA 500,000.00, rounding unit 10,000.00,
# FX rates of A-21. Each expected value is the note's, exact.
# Fields not given in the note are nothing (not checked): V (pool value), R, D
# (difference), excess, amount, B (collateral position), payer. A rejected case
# lists every rejection in full (32d InputRejectionsListedInFull).
# pool_value is the HELD pool value V held; posted_value the POSTED pool value V
# posted (nothing: 0 when the posted inventory is empty). posted_absent marks a
# posted inventory version that is absent (G-38).

struct GoldenCase
    id::String
    exposure::Union{Nothing, Decimal}
    terms::NamedTuple
    holdings::Vector{CollateralHolding}
    posted::Vector{CollateralHolding}
    posted_absent::Bool
    prices::Dict{String, Decimal}
    outcome::Symbol
    amount::Union{Nothing, Decimal}
    pool_value::Union{Nothing, Decimal}
    posted_value::Union{Nothing, Decimal}
    position::Union{Nothing, Decimal}
    payer::Union{Nothing, Symbol}
    excess::Union{Nothing, Decimal}
    credit_support::Union{Nothing, Decimal}
    difference::Union{Nothing, Decimal}
    # (reason, item, asset_ref) or (reason, item, asset_ref, sub_reason) for invalid_term (D-142)
    rejections::Vector{<:Tuple}
    # The schedule's lines when the case differs from demo_lines(); nothing otherwise.
    lines::Union{Nothing, Vector{EligibleCollateralLine}}
end

function gcase(;
        id, exposure, terms = NamedTuple(), holdings = CollateralHolding[],
        posted = CollateralHolding[], posted_absent = false,
        prices = Dict{String, Decimal}(), outcome, amount = nothing, pool_value = nothing,
        posted_value = nothing, position = nothing, payer = nothing,
        excess = nothing, credit_support = nothing, difference = nothing, rejections = Tuple[],
        lines = nothing
    )
    return GoldenCase(
        id, exposure === nothing ? nothing : dec(exposure), terms, holdings, posted, posted_absent, prices,
        outcome,
        amount === nothing ? nothing : dec(amount),
        pool_value === nothing ? nothing : dec(pool_value),
        posted_value === nothing ? nothing : dec(posted_value),
        position === nothing ? nothing : dec(position),
        payer,
        excess === nothing ? nothing : dec(excess),
        credit_support === nothing ? nothing : dec(credit_support),
        difference === nothing ? nothing : dec(difference),
        rejections,
        lines,
    )
end

const UST_F_MATURITY = MAT_UST_1_5Y

const GOLDEN_CASES = [
    # Below and at the MTA, rounding of delivery and return.
    gcase(
        id = "G-01", exposure = "499999.99", outcome = :no_collateral_call,
        pool_value = "0.00", difference = "499999.99"
    ),
    gcase(
        id = "G-02", exposure = "500000.00", outcome = :delivery, amount = "500000.00",
        pool_value = "0.00", difference = "500000.00"
    ),
    gcase(
        id = "G-03", exposure = "500000.01", outcome = :delivery, amount = "510000.00",
        pool_value = "0.00", difference = "500000.01"
    ),
    gcase(
        id = "G-04", exposure = "3456789.12", outcome = :delivery, amount = "2460000.00",
        holdings = [cash_holding("USD-CASH", "USD", "1000000.00")],
        pool_value = "1000000.00", difference = "2456789.12"
    ),
    gcase(
        id = "G-05", exposure = "2000000.00", outcome = :return, amount = "1450000.00",
        holdings = [cash_holding("USD-CASH", "USD", "3456789.12")],
        pool_value = "3456789.12", difference = "-1456789.12"
    ),
    gcase(
        id = "G-06", exposure = "0.00", outcome = :return, amount = "2500000.00",
        holdings = [cash_holding("USD-CASH", "USD", "2500000.00")],
        pool_value = "2500000.00", difference = "-2500000.00"
    ),
    # Negative requirement: rejected only when a collateral call would be made.
    # D-141: the bank may post; the collateral call is paid by the bank (was a rejection before D-141).
    gcase(
        id = "G-07", exposure = "-750000.00", outcome = :delivery, amount = "750000.00", payer = :bank,
        pool_value = "0.00", position = "0.00", credit_support = "-750000.00", difference = "-750000.00"
    ),
    gcase(
        id = "G-08", exposure = "4200000.00", outcome = :no_collateral_call,
        holdings = [cash_holding("USD-CASH", "USD", "4200000.00")],
        pool_value = "4200000.00", difference = "0.00"
    ),
    gcase(
        id = "G-09", exposure = "1000000.00", outcome = :no_collateral_call,
        holdings = [cash_holding("USD-CASH", "USD", "1499999.99")],
        pool_value = "1499999.99", difference = "-499999.99"
    ),
    gcase(
        id = "G-10", exposure = "987654321.09", outcome = :delivery, amount = "37660000.00",
        holdings = [cash_holding("USD-CASH", "USD", "950000000.00")],
        pool_value = "950000000.00", difference = "37654321.09"
    ),
    gcase(
        id = "G-11", exposure = "3250000.50", terms = (csa_threshold_counterparty = dec("1000000.00"),),
        outcome = :delivery, amount = "760000.00",
        holdings = [cash_holding("USD-CASH", "USD", "1500000.00")],
        pool_value = "1500000.00", difference = "750000.50"
    ),
    gcase(
        id = "G-12", exposure = "0.00", outcome = :return, amount = "1230000.00",
        holdings = [cash_holding("USD-CASH", "USD", "1234567.89")],
        pool_value = "1234567.89", difference = "-1234567.89"
    ),
    # Pool: haircuts, FX, concentration, rounding of the pool value.
    gcase(
        id = "G-13", exposure = "3600000.00", outcome = :delivery, amount = "600000.00",
        holdings = [cash_holding("USD-CASH", "USD", "3000000.00")],
        pool_value = "3000000.00", difference = "600000.00"
    ),
    gcase(
        id = "G-14", exposure = "4000000.00", outcome = :delivery, amount = "1070000.00",
        holdings = [
            cash_holding("USD-CASH", "USD", "1000000.00"),
            security_holding("UST-F", "UST F", "US Treasury", "2000000.00", UST_F_MATURITY),
        ],
        prices = Dict("UST-F" => dec("98.50")),
        pool_value = "2930600.00", difference = "1069400.00"
    ),
    gcase(
        id = "G-15", exposure = "5000000.00", outcome = :return, amount = "750000.00",
        holdings = [
            security_holding("UST-5-10", "UST 5-10 y", "US Treasury", "5000000.00", MAT_UST_5_10Y),
            security_holding("IG-CORP", "IG corp", "investment-grade corporate bond", "1000000.00", MAT_IG),
        ],
        prices = Dict("UST-5-10" => dec("101.25"), "IG-CORP" => dec("99.00")),
        pool_value = "5751000.00", excess = "0.00", difference = "-751000.00"
    ),
    gcase(
        id = "G-16", exposure = "2600000.00", outcome = :delivery, amount = "610000.00",
        holdings = [cash_holding("EUR-CASH", "EUR", "2000000.00")],
        pool_value = "1996400.00", difference = "603600.00"
    ),
    gcase(
        id = "G-17", exposure = "2000000.00", outcome = :return, amount = "570000.00",
        holdings = [
            cash_holding("USD-CASH", "USD", "500000.00"),
            security_holding("UST-1Y", "UST to 1 y", "US Treasury", "1000000.00", MAT_UST_1Y),
            cash_holding("GBP-CASH", "GBP", "400000.00"),
            cash_holding("JPY-CASH", "JPY", "100000000.00"),
        ],
        prices = Dict("UST-1Y" => dec("99.80")),
        pool_value = "2576770.00", difference = "-576770.00"
    ),
    gcase(
        id = "G-18", exposure = "2461000.00", outcome = :delivery, amount = "510000.00",
        holdings = [security_holding("UST-F", "UST F", "US Treasury", "2000000.00", UST_F_MATURITY)],
        prices = Dict("UST-F" => dec("100.00")),
        pool_value = "1960000.00", difference = "501000.00"
    ),
    gcase(
        id = "G-19", exposure = "2459999.99", outcome = :no_collateral_call,
        holdings = [security_holding("UST-F", "UST F", "US Treasury", "2000000.00", UST_F_MATURITY)],
        prices = Dict("UST-F" => dec("100.00")),
        pool_value = "1960000.00", difference = "499999.99"
    ),
    # Rejections (32d): each names the item.
    gcase(
        id = "G-20", exposure = "1000000.00", outcome = :rejected,
        holdings = [
            cash_holding("USD-CASH", "USD", "500000.00"),
            security_holding("ACME", "ACME common stock", "common stock", "10000.00", MAT_IG),
        ],
        prices = Dict("ACME" => dec("50.00")),
        rejections = [(:ineligible_asset, "ACME common stock", "ACME")]
    ),
    gcase(
        id = "G-21", exposure = "1000000.00", outcome = :rejected,
        holdings = [
            cash_holding("USD-CASH", "USD", "500000.00"),
            cash_holding("CHF-CASH", "CHF", "1000000.00"),
        ],
        rejections = [(:missing_fx_rate, "missing FX rate CHF/USD on 2026-12-15", "CHF-CASH")]
    ),
    gcase(
        id = "G-22", exposure = "1000000.00", outcome = :rejected,
        holdings = [
            cash_holding("USD-CASH", "USD", "500000.00"),
            security_holding("UST-F", "UST F", "US Treasury", "1000000.00", UST_F_MATURITY),
        ],
        rejections = [(:missing_price, "missing price for UST F", "UST-F")]
    ),
    gcase(
        id = "G-23", exposure = "808207.70", outcome = :delivery, amount = "500000.00",
        holdings = [cash_holding("JPY-CASH", "JPY", "50001250.00")],
        pool_value = "308207.70", difference = "500000.00"
    ),
    gcase(
        id = "G-24", exposure = "2000000.00", outcome = :delivery, amount = "530000.00",
        holdings = [
            cash_holding("USD-CASH", "USD", "1000000.00"),
            security_holding("IG-CORP", "IG corp", "investment-grade corporate bond", "1000000.00", MAT_IG),
        ],
        prices = Dict("IG-CORP" => dec("100.00")),
        pool_value = "1475000.00", excess = "425000.00", difference = "525000.00"
    ),
    # PROPOSED (pending the owner, 32d open question): G-25 to G-27 are the main
    # agent's proposed rulings refining D-140 Q-01. Negative exposure below the MTA
    # is no collateral call; zero after rounding is no collateral call; a rounding unit not above zero is
    # rejected naming it.
    # G-25: negative exposure below the MTA is no collateral call (PROPOSED).
    gcase(
        id = "G-25", exposure = "-100000.00", outcome = :no_collateral_call,
        pool_value = "0.00", credit_support = "-100000.00", difference = "-100000.00"
    ),
    gcase(
        id = "G-26", exposure = "0.00", terms = (minimum_transfer_amount = dec("0.00"),), outcome = :no_collateral_call,
        holdings = [cash_holding("USD-CASH", "USD", "1234.00")],
        pool_value = "1234.00", difference = "-1234.00"
    ),
    # Rounding unit missing, or not above zero: rejected, named.
    gcase(
        id = "G-27a", exposure = "1000000.00", terms = (rounding_unit = nothing,), outcome = :rejected,
        rejections = [(:missing_term, "rounding_unit", nothing)]
    ),
    gcase(
        id = "G-27b", exposure = "1000000.00", terms = (rounding_unit = dec("0.00"),), outcome = :rejected,
        rejections = [(:invalid_term, "rounding_unit", nothing)]
    ),
    # ASSUMED additions (this audit, not in the owner's note; PROPOSED with G-25 to G-27):
    # G-28 to G-31 pin the terms and rules the first fixtures did not exercise:
    # the bank and counterparty independent amounts and thresholds (M7), with both
    # sides of the exposure; per-line rounding of the pool (M7); and haircuts added
    # against multiplied (M7).
    # G-28: all four CSA amounts nonzero, both sides of R. R = 4,250,000.00.
    gcase(
        id = "G-28", exposure = "1000000.00",
        terms = (
            csa_threshold_counterparty = dec("250000.00"), csa_threshold_bank = dec("500000.00"),
            independent_amount_counterparty = dec("5000000.00"), independent_amount_bank = dec("3000000.00"),
        ),
        holdings = [cash_holding("USD-CASH", "USD", "1000000.00")],
        outcome = :delivery, amount = "3250000.00",
        pool_value = "1000000.00", credit_support = "4250000.00", difference = "3250000.00"
    ),
    # G-29: negative exposure, the counterparty side carries R. R = 500,000.00 = MTA.
    gcase(
        id = "G-29", exposure = "-2000000.00",
        terms = (csa_threshold_counterparty = dec("500000.00"), independent_amount_counterparty = dec("5000000.00")),
        outcome = :delivery, amount = "500000.00",
        pool_value = "0.00", credit_support = "500000.00", difference = "500000.00"
    ),
    # G-30: two JPY cash lines of 308,207.705 each. The total is 616,415.41 (rounded
    # once); rounding each line first gives 616,415.40 and a delivery of 900,000.00.
    gcase(
        id = "G-30", exposure = "1506415.41",
        holdings = [
            cash_holding("JPY-A", "JPY", "50001250.00"),
            cash_holding("JPY-B", "JPY", "50001250.00"),
        ],
        outcome = :delivery, amount = "890000.00",
        pool_value = "616415.41", difference = "890000.00"
    ),
    # G-31: EUR cash with an asset haircut of 1% and the FX haircut of 8%, ADDED
    # (9%): V = 1,974,700.00. Multiplied (8.92%) gives 1,976,436.00 and a delivery of
    # 1,000,000.00 instead of 1,010,000.00.
    gcase(
        id = "G-31", exposure = "2975000.00",
        lines = [
            demo_lines()[1], EligibleCollateralLine(
                line_ref = "EUR cash", asset_class = "cash", form = :cash,
                currency = "EUR", haircut = dec("0.01")
            ),
            demo_lines()[3:end]...,
        ],
        holdings = [cash_holding("EUR-CASH", "EUR", "2000000.00")],
        outcome = :delivery, amount = "1010000.00",
        pool_value = "1974700.00", difference = "1000300.00"
    ),
    # D-141 two-way rule (PROPOSED, pending the owner). B = V held - V posted; D = R - B;
    # a delivery when D and R have the same sign (rounded up), otherwise a return
    # (rounded down); the payer is the counterparty when D > 0, the bank when D < 0.
    # G-32: the bank posts from nothing (both inventories present and empty).
    gcase(
        id = "G-32", exposure = "-2456789.12", outcome = :delivery, amount = "2460000.00", payer = :bank,
        pool_value = "0.00", posted_value = "0.00", position = "0.00",
        credit_support = "-2456789.12", difference = "-2456789.12"
    ),
    # G-33: the counterparty returns collateral the bank over-posted.
    gcase(
        id = "G-33", exposure = "-1000000.00", outcome = :return, amount = "2000000.00", payer = :counterparty,
        posted = [cash_holding("USD-POSTED", "USD", "3000000.00")],
        pool_value = "0.00", posted_value = "3000000.00", position = "-3000000.00",
        credit_support = "-1000000.00", difference = "2000000.00"
    ),
    # G-34: one net transfer: the bank returns its held 4,000,000.00 and posts 1,500,000.00,
    # as one delivery of 5,500,000.00 (netting the two legs is ASSUMED; open question in 32b).
    gcase(
        id = "G-34", exposure = "-1500000.00", outcome = :delivery, amount = "5500000.00", payer = :bank,
        holdings = [cash_holding("USD-HELD", "USD", "4000000.00")],
        pool_value = "4000000.00", posted_value = "0.00", position = "4000000.00",
        credit_support = "-1500000.00", difference = "-5500000.00"
    ),
    # G-35: both pools with haircuts; foreign cash and its FX haircut on the posted side.
    gcase(
        id = "G-35", exposure = "-3000000.00", outcome = :delivery, amount = "1000000.00", payer = :bank,
        holdings = [security_holding("UST-1-5", "UST 1-5 y", "US Treasury", "1000000.00", MAT_UST_1_5Y)],
        prices = Dict("UST-1-5" => dec("98.50"), "UST-5-10" => dec("101.25")),
        posted = [
            cash_holding("EUR-POSTED", "EUR", "2000000.00"),
            security_holding("UST-5-10", "UST 5-10 y", "US Treasury", "1000000.00", MAT_UST_5_10Y),
        ],
        pool_value = "965300.00", posted_value = "2968400.00", position = "-2003100.00",
        credit_support = "-3000000.00", difference = "-996900.00"
    ),
    # G-36: below the MTA on the bank side.
    gcase(
        id = "G-36", exposure = "-2000000.00", outcome = :no_collateral_call,
        posted = [cash_holding("USD-POSTED", "USD", "1600000.00")],
        pool_value = "0.00", posted_value = "1600000.00", position = "-1600000.00",
        credit_support = "-2000000.00", difference = "-400000.00"
    ),
    # G-37: bank-side threshold and independent amount with R < 0.
    gcase(
        id = "G-37", exposure = "-3123456.78",
        terms = (
            csa_threshold_bank = dec("1000000.00"), independent_amount_bank = dec("500000.00"),
            independent_amount_counterparty = dec("200000.00"),
        ),
        outcome = :delivery, amount = "2630000.00", payer = :bank,
        pool_value = "0.00", posted_value = "0.00", position = "0.00",
        credit_support = "-2623456.78", difference = "-2623456.78"
    ),
    # G-38: an absent posted inventory is never zero collateral.
    gcase(
        id = "G-38", exposure = "1000000.00", posted_absent = true, outcome = :rejected,
        rejections = [(:missing_input, "collateral_inventory_posted", nothing)]
    ),
    # G-39: an empty posted inventory is a real zero.
    gcase(
        id = "G-39", exposure = "1000000.00", outcome = :delivery, amount = "1000000.00", payer = :counterparty,
        pool_value = "0.00", posted_value = "0.00", position = "0.00",
        credit_support = "1000000.00", difference = "1000000.00"
    ),
    # G-40 (PROPOSED): a base-currency line needs no FX rate; the USD row, if any, is ignored.
    gcase(
        id = "G-40", exposure = "1000000.00", outcome = :delivery, amount = "600000.00", payer = :counterparty,
        holdings = [cash_holding("USD-HELD", "USD", "400000.00")],
        pool_value = "400000.00", posted_value = "0.00", position = "400000.00",
        credit_support = "1000000.00", difference = "600000.00"
    ),
    # G-41 (ACCEPTED, D-142): a security with no maturity date cannot be placed in a residual
    # maturity band, so it is ineligible_asset naming the asset; it is never valued and never a
    # missing_input. With maturity 2029-12-15 it is valued: no collateral call (see tests).
    gcase(
        id = "G-41", exposure = "1000000.00", outcome = :rejected,
        holdings = [security_holding("UST-NOMAT", "UST no maturity", "US Treasury", "1000000.00", nothing)],
        prices = Dict("UST-NOMAT" => dec("99.00")),
        rejections = [(:ineligible_asset, "UST no maturity", "UST-NOMAT")]
    ),
    # G-42 (ACCEPTED, D-142): a base currency with no known minor unit is an unusable term,
    # named with sub-reason unknown_currency; nothing is rounded in it.
    gcase(
        id = "G-42", exposure = "1000000.00", terms = (base_currency = "XYZ",), outcome = :rejected,
        holdings = [cash_holding("USD-CASH", "USD", "400000.00")],
        rejections = [(:invalid_term, "currency XYZ", nothing, :unknown_currency)]
    ),
    # G-42b (ACCEPTED, D-142): the same, with an eligible collateral line in XYZ instead of the base.
    gcase(
        id = "G-42b", exposure = "1000000.00", outcome = :rejected,
        holdings = [cash_holding("USD-CASH", "USD", "400000.00")],
        lines = vcat(
            demo_lines(), [
                EligibleCollateralLine(
                    line_ref = "XYZ cash", asset_class = "cash", form = :cash, currency = "XYZ", haircut = dec("0")
                ),
            ]
        ),
        rejections = [(:invalid_term, "currency XYZ", nothing, :unknown_currency)]
    ),
]
