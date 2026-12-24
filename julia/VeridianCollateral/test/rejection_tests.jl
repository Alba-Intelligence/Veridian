# Rejections of the variation margin check (32d): every gate is named, nothing
# is defaulted, every problem is listed together, and a rejected result has no
# amount and no payer. Tags name the 32d rule or invariant each test reproduces.

# One collateral call on the demo inputs, with any input replaced by a keyword. inventory
# is the held side, posted the posted side (nothing: an absent version; the default is
# an empty version, a real zero).
function vm(;
        exposure = dec("1000000.00"), terms = usd_terms(),
        schedule = demo_schedule(),
        membership = NettingSetMembership(trade_ids = Set(["T-1"])),
        holdings = [cash_holding("USD-CASH", "USD", "1000000.00")],
        inventory = CollateralInventory(holdings = holdings),
        posted = EMPTY_POSTED,
        prices = Dict{String, Decimal}(), fx = DEMO_FX,
        valuation_date = VALUATION_DATE, valuation_calendar = US_GOV,
        trade_references = demo_trade_refs()
    )
    return variation_margin_result(
        exposure, terms, schedule, membership, inventory, prices, fx, valuation_date;
        inventory_posted = posted, valuation_calendar = valuation_calendar, trade_references = trade_references
    )
end

rejected_items(res) = Set(res.rejections)

@testset "RejectionItem: the asset reasons carry the asset; there is no maturity_date item (D-142)" begin
    # spec: 32d RejectionReason, 32b RejectionItem (asset_ref present for the three asset reasons only)
    @test RejectionItem(:missing_term, "rounding_unit").asset_ref === nothing
    @test RejectionItem(:missing_price, "missing price for UST F", "UST-F").asset_ref == "UST-F"
    @test_throws ArgumentError RejectionItem(:missing_price, "missing price for UST F")
    # a security with no maturity date is ineligible_asset, never a missing_input item (D-142, G-41)
    @test RejectionItem(:ineligible_asset, "UST no maturity", "UST-X").asset_ref == "UST-X"
    @test_throws ArgumentError RejectionItem(:missing_input, "maturity_date.UST-X", "UST-X")
    @test_throws ArgumentError RejectionItem(:missing_term, "rounding_unit", "UST-F")
    @test_throws ArgumentError RejectionItem(:missing_input, "collateral_inventory", "UST-F")
    @test_throws ArgumentError RejectionItem(:not_a_reason, "x")
end

@testset "bank_would_post is retired: no such reason (D-141)" begin
    # spec: 32d (bank_would_post retired; the bank may post, the collateral call is computed by 32b)
    @test !(:bank_would_post in VeridianCollateral.REJECTION_REASONS)
    @test_throws ArgumentError RejectionItem(:bank_would_post, "R = -750000.00")
end

@testset "a missing CSA terms version is named; the pools are still computed" begin
    # spec: 32 InputRejectionsNameEveryTerm (terms = null names csa_terms); 32b (the pools are
    # absent only when an inventory or the schedule is absent)
    res = vm(terms = nothing)
    @test res.outcome == :rejected
    @test rejected_items(res) == Set([RejectionItem(:missing_term, "csa_terms")])
    @test res.pool_held !== nothing
    @test res.pool_posted !== nothing
    @test res.amount === nothing
end

@testset "a missing CSA terms version still lists the pool problems (H4)" begin
    # spec: 32d InputRejectionsListedInFull (pool problems that need no base currency)
    res = vm(
        terms = nothing, holdings = [
            security_holding("UST-F", "UST F", "US Treasury", "1000000.00", MAT_UST_1_5Y),
            security_holding("ACME", "ACME common stock", "common stock", "10000.00", MAT_IG),
        ], prices = Dict{String, Decimal}()
    )
    @test rejected_items(res) == Set(
        [
            RejectionItem(:missing_term, "csa_terms"),
            RejectionItem(:missing_price, "missing price for UST F", "UST-F"),
            RejectionItem(:ineligible_asset, "ACME common stock", "ACME"),
        ]
    )
end

@testset "an absent base currency: missing_term, plus the pool problems that need no base (H4)" begin
    # spec: 32d InputRejectionsListedInFull; the FX check needs the base currency and is not made
    res = vm(
        terms = usd_terms(base_currency = nothing), holdings = [
            security_holding("UST-F", "UST F", "US Treasury", "1000000.00", MAT_UST_1_5Y),
        ], prices = Dict{String, Decimal}()
    )
    @test rejected_items(res) == Set(
        [
            RejectionItem(:missing_term, "base_currency"),
            RejectionItem(:missing_price, "missing price for UST F", "UST-F"),
        ]
    )
    @test res.pool_held !== nothing
end

@testset "a missing eligible collateral schedule version is named" begin
    # spec: 32 InputRejectionsNameEveryTerm (schedule = null)
    res = vm(schedule = nothing)
    @test res.outcome == :rejected
    @test rejected_items(res) == Set([RejectionItem(:missing_term, "eligible_collateral_schedule")])
    @test res.pool_held === nothing
    @test res.pool_posted === nothing
end

@testset "every absent CSA term is named by its field" begin
    # spec: 32 CsaTermsNeverDefaulted, 32d InputRejectionsNameEveryTerm (missing_term)
    for field in (
            :csa_threshold_counterparty, :csa_threshold_bank,
            :minimum_transfer_amount, :rounding_unit, :independent_amount_counterparty,
            :independent_amount_bank, :csa_collateral_rate, :valuation_calendar,
            :eligible_collateral_schedule,
        )
        @testset "$field" begin
            res = vm(terms = usd_terms(; NamedTuple{(field,)}((nothing,))...))
            @test res.outcome == :rejected
            @test res.amount === nothing
            @test rejected_items(res) == Set([RejectionItem(:missing_term, String(field))])
        end
    end
end

@testset "a term present but unusable is invalid_term, never replaced" begin
    # spec: 32 CsaTermsNeverDefaulted, 32d InputRejectionsNameEveryTerm (invalid_term)
    for field in (
            :csa_threshold_counterparty, :csa_threshold_bank, :minimum_transfer_amount,
            :independent_amount_counterparty, :independent_amount_bank,
        )
        @testset "$field negative" begin
            res = vm(terms = usd_terms(; NamedTuple{(field,)}((dec("-1.00"),))...))
            @test res.outcome == :rejected
            @test rejected_items(res) == Set([RejectionItem(:invalid_term, String(field))])
        end
    end
end

@testset "a rounding unit not above zero is rejected naming it (G-27)" begin
    # spec: 32d InputRejectionsNameEveryTerm (rounding_unit <= 0), 32 CsaTerms.is_complete
    for unit in (dec("0.00"), dec("-10000.00"))
        res = vm(terms = usd_terms(rounding_unit = unit))
        @test res.outcome == :rejected
        @test rejected_items(res) == Set([RejectionItem(:invalid_term, "rounding_unit")])
    end
end

@testset "every problem is listed together, not only the first" begin
    # spec: 32d InputRejectionsListedInFull
    res = vm(
        terms = usd_terms(
            minimum_transfer_amount = nothing, rounding_unit = dec("-1.00"),
            csa_threshold_bank = nothing
        ), membership = nothing, inventory = nothing
    )
    @test res.outcome == :rejected
    @test rejected_items(res) == Set(
        [
            RejectionItem(:missing_term, "minimum_transfer_amount"),
            RejectionItem(:invalid_term, "rounding_unit"),
            RejectionItem(:missing_term, "csa_threshold_bank"),
            RejectionItem(:missing_input, "netting_set_membership"),
            RejectionItem(:missing_input, "collateral_inventory"),
        ]
    )
end

@testset "a missing netting set membership version is missing_input" begin
    # spec: 32d MissingInputsNamed
    res = vm(membership = nothing)
    @test rejected_items(res) == Set([RejectionItem(:missing_input, "netting_set_membership")])
end

@testset "a missing netting set exposure is missing_input" begin
    # spec: 32d MissingInputsNamed
    res = vm(exposure = nothing)
    @test rejected_items(res) == Set([RejectionItem(:missing_input, "netting_set_exposure")])
end

@testset "an absent held inventory is never zero collateral" begin
    # spec: 32d AbsentInventoryNeverZero
    res = vm(inventory = nothing)
    @test res.outcome == :rejected
    @test res.pool_held === nothing
    @test res.pool_posted !== nothing
    @test res.collateral_position === nothing
    @test rejected_items(res) == Set([RejectionItem(:missing_input, "collateral_inventory")])
end

@testset "an absent posted inventory is never zero collateral (G-38)" begin
    # spec: 32d AbsentInventoryNeverZero (posted side), MissingInputsNamed
    res = vm(posted = nothing)
    @test res.outcome == :rejected
    @test res.pool_posted === nothing
    @test res.pool_held !== nothing
    @test res.collateral_position === nothing
    @test res.payer === nothing
    @test res.amount === nothing
    @test rejected_items(res) == Set([RejectionItem(:missing_input, "collateral_inventory_posted")])
end

@testset "an empty posted inventory is a real zero (G-39)" begin
    # spec: 32d AbsentInventoryNeverZero (an empty inventory is a real zero), 32b CollateralPositionFormula
    res = vm(exposure = dec("1000000.00"), posted = EMPTY_POSTED)
    @test res.pool_posted.pool_value == 0
    @test res.collateral_position == dec("1000000.00")
    @test isempty(res.rejections)
end

@testset "posted-side problems are listed with the same names as held-side ones" begin
    # spec: 32d LineRejectionsNameTheAsset (both pools, the same test written once per pool)
    res = vm(
        posted = CollateralInventory(
            holdings = [
                security_holding("UST-P", "UST P", "US Treasury", "1000000.00", MAT_UST_1_5Y),
                security_holding("ACME-P", "ACME common stock", "common stock", "10000.00", MAT_IG),
            ]
        ),
        prices = Dict{String, Decimal}()
    )
    @test res.outcome == :rejected
    @test rejected_items(res) == Set(
        [
            RejectionItem(:missing_price, "missing price for UST P", "UST-P"),
            RejectionItem(:ineligible_asset, "ACME common stock", "ACME-P"),
        ]
    )
end

@testset "a security with no maturity date is ineligible_asset, naming the asset (G-41, D-142)" begin
    # spec: 32d LineRejectionsNameTheAsset, PlacedOnlyWithMaturity; 32e PoolLine.maturity_known (derived), 32 OnlyScheduledAssetsCount
    res = vm(
        holdings = [security_holding("UST-NOMAT", "UST no maturity", "US Treasury", "1000000.00", nothing)],
        prices = Dict("UST-NOMAT" => dec("99.00"))
    )
    @test res.outcome == :rejected
    @test rejected_items(res) == Set([RejectionItem(:ineligible_asset, "UST no maturity", "UST-NOMAT")])
    @test res.pool_held.is_complete == false
    @test res.amount === nothing
end

@testset "a holding whose form differs from the line's form is ineligible (OnlyScheduledAssetsCount)" begin
    # spec: 32 OnlyScheduledAssetsCount (same asset class, same form, same currency); 32 CollateralHolding.form
    cash_form_ust = CollateralHolding(
        asset_ref = "UST-X", description = "UST as cash", asset_class = "US Treasury", form = :cash,
        currency = "USD", quantity = dec("1000000.00"), maturity_date = nothing,
    )
    res = vm(holdings = [cash_form_ust])
    @test rejected_items(res) == Set([RejectionItem(:ineligible_asset, "UST as cash", "UST-X")])
end

@testset "a base-currency line needs no FX rate, and a rate row for it is ignored (G-40)" begin
    # spec: 32e BaseCurrencyNeedsNoRate, 32d NoFxRateAskedInBaseCurrency
    res = vm(exposure = dec("3600000.00"), holdings = [cash_holding("USD-CASH", "USD", "3000000.00")], fx = Dict{String, Decimal}())
    @test res.outcome == :delivery
    @test res.amount == dec("600000.00")
    @test isempty(res.rejections)
    with_row = vm(
        exposure = dec("3600000.00"), holdings = [cash_holding("USD-CASH", "USD", "3000000.00")],
        fx = Dict("USD" => dec("1.2000"))
    )
    @test with_row.amount == res.amount
end

@testset "a missing FX haircut of the schedule is missing_term, named" begin
    # spec: 32d ScheduleItemsNamed, 32 EligibleCollateralSchedule.is_complete
    res = vm(schedule = demo_schedule(fx_haircut = nothing))
    @test rejected_items(res) == Set([RejectionItem(:missing_term, "fx_haircut")])
end

@testset "a security line without its lower maturity bound is named" begin
    # spec: 32d ScheduleItemsNamed (eligible_line.<line_ref>.maturity_from)
    lines = demo_lines()
    lines[6] = EligibleCollateralLine(
        line_ref = "UST up to 1 y", asset_class = "US Treasury",
        form = :security, currency = "USD", maturity_from_years = nothing,
        maturity_to_years = dec("1"), haircut = dec("0.005")
    )
    res = vm(
        schedule = demo_schedule(lines = lines),
        holdings = [security_holding("UST-1Y", "UST to 1 y", "US Treasury", "1000000.00", MAT_UST_1Y)],
        prices = Dict("UST-1Y" => dec("99.80"))
    )
    @test res.outcome == :rejected
    @test RejectionItem(:missing_term, "eligible_line.UST up to 1 y.maturity_from") in res.rejections
end

@testset "a concentration group without a limit is named" begin
    # spec: 32d ScheduleItemsNamed (concentration_limit.<group>)
    res = vm(
        schedule = demo_schedule(limits = ConcentrationLimit[]),
        holdings = [security_holding("IG-CORP", "IG corp", "investment-grade corporate bond", "1000000.00", MAT_IG)],
        prices = Dict("IG-CORP" => dec("100.00"))
    )
    @test rejected_items(res) == Set([RejectionItem(:missing_term, "concentration_limit.IG corporate")])
end

@testset "an ineligible asset, a missing price and a missing FX rate are each named" begin
    # spec: 32d LineRejectionsNameTheAsset (G-20, G-21, G-22 together)
    res = vm(
        holdings = [
            security_holding("ACME", "ACME common stock", "common stock", "10000.00", MAT_IG),
            cash_holding("CHF-CASH", "CHF", "1000000.00"),
            security_holding("UST-F", "UST F", "US Treasury", "1000000.00", MAT_UST_1_5Y),
        ], prices = Dict("ACME" => dec("50.00"))
    )
    @test rejected_items(res) == Set(
        [
            RejectionItem(:ineligible_asset, "ACME common stock", "ACME"),
            RejectionItem(:missing_fx_rate, "missing FX rate CHF/USD on 2026-12-15", "CHF-CASH"),
            RejectionItem(:missing_price, "missing price for UST F", "UST-F"),
        ]
    )
end

@testset "a foreign-currency security is covered by no line (M1)" begin
    # spec: 32 OnlyScheduledAssetsCount (securities not in the base currency are covered by no line)
    # EUR security: face 1,000,000 at 98.00 = 980,000 EUR, x 1.0850 = 1,063,300.00 USD.
    eur_bond = security_holding("EUR-BOND", "EUR gov bond", "EUR government bond", "1000000.00", MAT_UST_1_5Y; ccy = "EUR")
    @test dec("1000000.00") * dec("98.00") / 100 * DEMO_FX["EUR"] == dec("1063300.00")
    # Even with a line for it in the schedule, the foreign security stays ineligible.
    lines = vcat(
        demo_lines(), [
            EligibleCollateralLine(
                line_ref = "EUR govt", asset_class = "EUR government bond", form = :security,
                currency = "EUR", maturity_from_years = dec("0"), maturity_to_years = nothing,
                haircut = dec("0.02")
            ),
        ]
    )
    res = vm(
        schedule = demo_schedule(lines = lines), holdings = [eur_bond],
        prices = Dict("EUR-BOND" => dec("98.00"))
    )
    @test res.outcome == :rejected
    @test rejected_items(res) == Set([RejectionItem(:ineligible_asset, "EUR gov bond", "EUR-BOND")])
    # Without any line it is ineligible too.
    res2 = vm(holdings = [eur_bond], prices = Dict("EUR-BOND" => dec("98.00")))
    @test rejected_items(res2) == Set([RejectionItem(:ineligible_asset, "EUR gov bond", "EUR-BOND")])
end

@testset "an unknown base currency is a named rejection, never a throw (M2)" begin
    # spec: 32 CsaTermsNeverDefaulted (invalid_term, named); the base currency has no minor unit
    res = vm(terms = usd_terms(base_currency = "XYZ"), holdings = CollateralHolding[])
    @test res.outcome == :rejected
    # the item names the currency, with the sub-reason (D-142, G-42); no base_currency item
    @test rejected_items(res) == Set([RejectionItem(:invalid_term, "currency XYZ", sub_reason = :unknown_currency)])
    @test res.pool_held !== nothing
    @test res.pool_held.pool_value === nothing
end

@testset "a holding in a currency without a minor unit matches no line: ineligible_asset (D-142)" begin
    # spec: 32d UnknownCurrencyNamed (no currency item for a holding), 32e eligible_line_for (a holding in an
    # unknown currency matches no line); the holding is named as ineligible, never as invalid_term
    res = vm(holdings = [cash_holding("XYZ-CASH", "XYZ", "1000.00")])
    @test res.outcome == :rejected
    @test rejected_items(res) == Set([RejectionItem(:ineligible_asset, "XYZ cash", "XYZ-CASH")])
end

@testset "a missing maturity date is ineligible_asset, never missing_input (negative control, D-142, G-41)" begin
    # spec: 32d PlacedOnlyWithMaturity, LineRejectionsNameTheAsset; 32e PoolLine.maturity_known (derived only)
    # Negative control: the old rule reported "maturity_date.<ref>" as missing_input. No such item may appear.
    holding = security_holding("UST-NOMAT", "UST no maturity", "US Treasury", "1000000.00", nothing)
    res = vm(holdings = [holding], prices = Dict("UST-NOMAT" => dec("99.00")))
    @test res.outcome == :rejected
    @test rejected_items(res) == Set([RejectionItem(:ineligible_asset, "UST no maturity", "UST-NOMAT")])
    @test !any(i -> i.reason == :missing_input || startswith(i.item, "maturity_date"), res.rejections)
    @test res.pool_held.pool_value === nothing
    @test res.collateral_position === nothing
end

@testset "overlapping eligible lines are a named rejection, never a throw (M3)" begin
    # spec: 32 OneLinePerAsset (validated before recording): the rejection names the overlap
    overlapping = vcat(
        demo_lines(), [
            EligibleCollateralLine(
                line_ref = "UST dup", asset_class = "US Treasury", form = :security, currency = "USD",
                maturity_from_years = dec("0"), maturity_to_years = nothing, haircut = dec("0.01"),
            ),
        ]
    )
    schedule = demo_schedule(lines = overlapping)
    items = validate_schedule(schedule)
    @test RejectionItem(:invalid_term, "eligible_collateral_schedule.overlap.UST dup") in items
    @test RejectionItem(:invalid_term, "eligible_collateral_schedule.overlap.UST 1 to 5 y") in items
    res = vm(
        schedule = schedule,
        holdings = [security_holding("UST-F", "UST F", "US Treasury", "1000000.00", MAT_UST_1_5Y)],
        prices = Dict("UST-F" => dec("100.00"))
    )
    @test res.outcome == :rejected
    @test items ⊆ res.rejections
end

@testset "a schedule without overlaps validates clean (M3)" begin
    # spec: 32 OneLinePerAsset
    @test isempty(validate_schedule(demo_schedule()))
end

@testset "incomplete inputs with a negative requirement list only the inputs" begin
    # spec: 32b ComputeVariationMargin (the arithmetic runs only on complete inputs; R and D are
    #       not computed for a rejected result)
    res = vm(exposure = dec("-750000.00"), membership = nothing)
    @test rejected_items(res) == Set([RejectionItem(:missing_input, "netting_set_membership")])
    @test res.difference === nothing
end

@testset "a member trade without its references is a named missing input" begin
    # spec: 16 TradeReferences; 32 MembersShareTheCounterparty (a member must resolve)
    membership = NettingSetMembership(trade_ids = Set(["T-1", "T-2"]))
    res = vm(membership = membership)
    @test RejectionItem(:missing_input, "trade_references.T-2") in res.rejections
    @test res.outcome == :rejected
end

@testset "a rejected result has no amount and no payer, and names what is behind it" begin
    # spec: 32d RejectionsNameTheItem, ComputedResultHasCompleteInputs
    res = vm(membership = nothing)
    @test res.amount === nothing
    @test res.payer === nothing
    @test !isempty(res.rejections)
    @test all(i -> !isempty(i.item), res.rejections)
end

@testset "a computed result has no rejections" begin
    # spec: 32d RejectionsNameTheItem (a computed result has none)
    res = vm(exposure = dec("3600000.00"), holdings = [cash_holding("USD-CASH", "USD", "3000000.00")])
    @test res.outcome == :delivery
    @test res.payer == :counterparty
    @test isempty(res.rejections)
end

@testset "a date that is not a business day is rejected, never called (H1)" begin
    # spec: 32d not_a_valuation_date (the date is not a business day of the valuation calendar), InputRejectionsListedInFull
    saturday = Date(2026, 12, 19)
    holiday = Date(2026, 12, 25)
    for d in (saturday, holiday)
        res = vm(
            exposure = dec("3600000.00"), holdings = [cash_holding("USD-CASH", "USD", "3000000.00")],
            valuation_date = d
        )
        @test res.outcome == :rejected
        @test res.amount === nothing
        @test rejected_items(res) == Set([RejectionItem(:not_a_valuation_date, "not a business day: $d")])
    end
end

@testset "a calendar the terms name but nobody gives is invalid_term, never a default (H1, L-2)" begin
    # spec: 32d invalid_term (valuation_calendar), CsaTermsNeverDefaulted
    res = vm(valuation_calendar = nothing)
    @test res.outcome == :rejected
    @test rejected_items(res) == Set([RejectionItem(:invalid_term, "valuation_calendar")])
end

@testset "a computed result carries the identities and the fields of 32b (M5)" begin
    # spec: 32b VariationMarginResult (agreement, valuation_date, known_at, recorded_at, terms,
    #       schedule, membership, inventory_held, inventory_posted, pool_held, pool_posted)
    res = vm(exposure = dec("3600000.00"), holdings = [cash_holding("USD-CASH", "USD", "3000000.00")])
    @test res.agreement_ref == AGREEMENT_REF
    @test res.valuation_date == VALUATION_DATE
    @test res.known_at == KNOWN_AT
    @test res.recorded_at == RECORDED_AT
    @test res.terms !== nothing
    @test res.schedule !== nothing
    @test res.membership !== nothing
    @test res.inventory_held !== nothing
    @test res.inventory_posted !== nothing
    @test res.pool_held !== nothing
    @test res.pool_posted !== nothing
    @test res.excluded_trades == ExcludedTrade[]
end
