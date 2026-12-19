# Constructors refuse Float64 for every decimal field, as dec(Float64) does (H3),
# and refuse an unknown enum-like form. Exact inputs (Integer, Rational, decimal
# text) are accepted.

@testset "RejectionItem carries an optional sub-reason, for invalid_term only (D-142)" begin
    # spec: 32b RejectionItem.sub_reason (RejectionSubReason), 32d UnknownCurrencyNamed
    t = RejectionItem(:invalid_term, "currency XYZ", sub_reason = :unknown_currency)
    @test t.sub_reason == :unknown_currency
    @test t.item == "currency XYZ"
    @test t.asset_ref === nothing
    @test RejectionItem(:invalid_term, "rounding_unit").sub_reason === nothing
    @test t == RejectionItem(:invalid_term, "currency XYZ", sub_reason = :unknown_currency)
    @test t != RejectionItem(:invalid_term, "currency XYZ")
    # a sub-reason belongs to invalid_term only
    @test_throws ArgumentError RejectionItem(:missing_term, "currency XYZ", sub_reason = :unknown_currency)
    @test_throws ArgumentError RejectionItem(:ineligible_asset, "UST X", "UST-X", sub_reason = :unknown_currency)
    # a sub-reason outside the closed list is refused
    @test_throws ArgumentError RejectionItem(:invalid_term, "currency XYZ", sub_reason = :not_a_sub_reason)
end

@testset "CsaTerms refuses a Float64 amount (H3)" begin
    # spec: 32 CsaTerms (every amount is a Decimal; money is never floating point)
    @test_throws ArgumentError CsaTerms(minimum_transfer_amount = 500000.0)
    @test_throws ArgumentError CsaTerms(rounding_unit = 10000.0)
    @test_throws ArgumentError CsaTerms(csa_threshold_counterparty = 0.0)
    @test_throws ArgumentError CsaTerms(csa_threshold_bank = 0.0)
    @test_throws ArgumentError CsaTerms(independent_amount_counterparty = 0.0)
    @test_throws ArgumentError CsaTerms(independent_amount_bank = 0.0)
    @test_throws ArgumentError CsaTerms(csa_collateral_rate = 0.043)
end

@testset "CsaTerms accepts exact inputs (H3)" begin
    t = CsaTerms(rounding_unit = 10000, minimum_transfer_amount = "500000.00", csa_collateral_rate = dec("0.0430"))
    @test t.rounding_unit == 10000
    @test t.minimum_transfer_amount == dec("500000.00")
    @test t.csa_collateral_rate == dec("0.0430")
end

@testset "EligibleCollateralLine refuses a Float64 haircut or maturity (H3)" begin
    # spec: 32 EligibleCollateralLine (haircut and residual maturity bounds are Decimals)
    @test_throws ArgumentError EligibleCollateralLine(
        line_ref = "x", asset_class = "cash", form = :cash, currency = "USD", haircut = 0.01
    )
    @test_throws ArgumentError EligibleCollateralLine(
        line_ref = "x", asset_class = "US Treasury", form = :security, currency = "USD",
        maturity_from_years = 1.0, haircut = dec("0.02")
    )
    @test_throws ArgumentError EligibleCollateralLine(
        line_ref = "x", asset_class = "US Treasury", form = :security, currency = "USD",
        maturity_from_years = dec("1"), maturity_to_years = 5.0, haircut = dec("0.02")
    )
end

@testset "EligibleCollateralLine refuses a form that is neither cash nor security (H3)" begin
    # spec: 32 EligibleCollateralLine (form is required; never taken as cash by default)
    @test_throws ArgumentError EligibleCollateralLine(
        line_ref = "x", asset_class = "cash", form = :bond, currency = "USD", haircut = dec("0")
    )
end

@testset "ConcentrationLimit refuses a Float64 share (H3)" begin
    # spec: 32 ConcentrationLimit (max_share is a Decimal)
    @test_throws ArgumentError ConcentrationLimit("IG corporate", 0.25)
    @test ConcentrationLimit("IG corporate", dec("0.25")).max_share == dec("0.25")
end

@testset "EligibleCollateralSchedule refuses a Float64 FX haircut (H3)" begin
    # spec: 32 EligibleCollateralSchedule (fx_haircut is a Decimal)
    @test_throws ArgumentError EligibleCollateralSchedule(lines = EligibleCollateralLine[], fx_haircut = 0.08)
    @test EligibleCollateralSchedule(lines = EligibleCollateralLine[], fx_haircut = dec("0.08")).fx_haircut == dec("0.08")
end

@testset "CollateralHolding refuses a Float64 quantity (H3)" begin
    # spec: 32 CollateralHolding (quantity is a Decimal)
    @test_throws ArgumentError CollateralHolding(
        asset_ref = "x", description = "x", asset_class = "cash", form = :cash, currency = "USD", quantity = 1.0
    )
    h = CollateralHolding(
        asset_ref = "x", description = "x", asset_class = "cash", form = :cash, currency = "USD", quantity = 1
    )
    @test h.quantity == 1
end

@testset "CollateralHolding requires its form: never taken as cash by default (D-141, 32 CollateralHolding)" begin
    # spec: 32 CollateralHolding (form is required; never taken as cash by default)
    @test_throws UndefKeywordError CollateralHolding(
        asset_ref = "x", description = "x", asset_class = "cash", currency = "USD", quantity = 1
    )
    @test_throws ArgumentError CollateralHolding(
        asset_ref = "x", description = "x", asset_class = "cash", form = :bond, currency = "USD", quantity = 1
    )
    @test CollateralHolding(
        asset_ref = "x", description = "x", asset_class = "cash", form = :security, currency = "USD", quantity = 1
    ).form == :security
end
