# Excluded trades (H2; 32 MembersShareTheCounterparty, 16 NettingSetExclusion):
# a trade is listed with every reason of the closed list that applies; a trade
# is never moved to another netting set; a clean trade is not listed.

@testset "excluded trades: each reason of the closed list (H2)" begin
    # spec: 16 NettingSetExclusion, ExcludedTrade; 32 MembersShareTheCounterparty
    membership = NettingSetMembership(trade_ids = Set(["T-1", "T-2", "T-3", "T-4", "T-6", "T-7"]))
    refs = [
        TradeReferences(trade_id = "T-1", counterparty_ref = "CP-1", netting_set_ref = "NS-1"),
        TradeReferences(trade_id = "T-2", counterparty_ref = "CP-1", netting_set_ref = nothing),
        TradeReferences(trade_id = "T-3", counterparty_ref = "CP-2", netting_set_ref = "NS-1"),
        TradeReferences(trade_id = "T-4", counterparty_ref = "CP-1", netting_set_ref = "NS-9"),
        TradeReferences(trade_id = "T-5", counterparty_ref = "CP-1", netting_set_ref = "NS-1"),
        TradeReferences(trade_id = "T-6", counterparty_ref = "CP-1", netting_set_ref = "NS-2"),
        TradeReferences(trade_id = "T-7", counterparty_ref = "CP-2", netting_set_ref = "NS-2"),
    ]
    listed = excluded_trades(membership, refs, "NS-1", "CP-1", Set(["NS-1", "NS-2"]))
    @test listed == [
        ExcludedTrade("T-2", Set([:no_netting_set])),
        ExcludedTrade("T-3", Set([:counterparty_disagreement])),
        ExcludedTrade("T-4", Set([:unresolved_netting_set])),
        ExcludedTrade("T-5", Set([:membership_disagreement])),
        ExcludedTrade("T-6", Set([:membership_disagreement])),
        ExcludedTrade("T-7", Set([:counterparty_disagreement, :membership_disagreement])),
    ]
end

@testset "a clean member is not excluded (H2)" begin
    # spec: 32 MembersShareTheCounterparty (a trade that passes its tests is used)
    membership = NettingSetMembership(trade_ids = Set(["T-1"]))
    refs = [TradeReferences(trade_id = "T-1", counterparty_ref = "CP-1", netting_set_ref = "NS-1")]
    @test isempty(excluded_trades(membership, refs, "NS-1", "CP-1", Set(["NS-1"])))
end

@testset "a reason outside the closed list is refused (H2)" begin
    # spec: 16 NettingSetExclusion (closed list)
    @test_throws ArgumentError ExcludedTrade("T-1", Set([:made_up_reason]))
end

@testset "the result carries the excluded trades of a computed collateral call (H2)" begin
    # spec: 32b ExposureFromTheBanksSide (excluded trades are listed on the result)
    membership = NettingSetMembership(trade_ids = Set(["T-1", "T-3"]))
    refs = [
        TradeReferences(trade_id = "T-1", counterparty_ref = "CP-1", netting_set_ref = "NS-1"),
        TradeReferences(trade_id = "T-3", counterparty_ref = "CP-2", netting_set_ref = "NS-1"),
    ]
    res = variation_margin_result(
        dec("3600000.00"), usd_terms(), demo_schedule(), membership,
        CollateralInventory(holdings = [cash_holding("USD-CASH", "USD", "3000000.00")]),
        Dict{String, Decimal}(), DEMO_FX, VALUATION_DATE; trade_references = refs
    )
    @test res.outcome == :delivery
    @test res.excluded_trades == [ExcludedTrade("T-3", Set([:counterparty_disagreement]))]
end
