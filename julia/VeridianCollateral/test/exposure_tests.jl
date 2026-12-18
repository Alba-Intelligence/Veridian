# Netting set exposure (32b ExposureFromTheBanksSide): the exact sum of the present
# values of the members that are not excluded (16 NettingSetExclusion, 32
# MembersShareTheCounterparty). A missing present value is never read as zero.

@testset "exposure: an excluded trade is not summed (E1)" begin
    # spec: 32 MembersShareTheCounterparty (excluded trades are not in E)
    membership = NettingSetMembership(trade_ids = Set(["T-1", "T-2"]))
    refs = [
        TradeReferences(trade_id = "T-1", counterparty_ref = "CP-1", netting_set_ref = "NS-1"),
        TradeReferences(trade_id = "T-2", counterparty_ref = "CP-2", netting_set_ref = "NS-1"),
    ]
    pvs = Dict("T-1" => dec("100.25"), "T-2" => dec("50.5"))
    res = netting_set_exposure(pvs, membership, refs, "NS-1", "CP-1", Set(["NS-1"]))
    @test res.exposure == dec("100.25")
    @test res.trades == ["T-1"]
    @test res.missing == String[]
end

@testset "exposure: a present value of a non-member is ignored (E2)" begin
    # spec: 32b ExposureFromTheBanksSide (the trades in force of the netting set)
    membership = NettingSetMembership(trade_ids = Set(["T-1"]))
    refs = [TradeReferences(trade_id = "T-1", counterparty_ref = "CP-1", netting_set_ref = "NS-1")]
    pvs = Dict("T-1" => dec("10.00"), "T-9" => dec("1000000.00"))
    res = netting_set_exposure(pvs, membership, refs, "NS-1", "CP-1", Set(["NS-1"]))
    @test res.exposure == dec("10.00")
    @test res.trades == ["T-1"]
    @test res.missing == String[]
end

@testset "exposure: a missing present value is named, never zero (E3)" begin
    # spec: 32b ExposureFromTheBanksSide; 32d RejectIncompleteInputs (a missing input is named)
    membership = NettingSetMembership(trade_ids = Set(["T-1", "T-2"]))
    refs = [
        TradeReferences(trade_id = "T-1", counterparty_ref = "CP-1", netting_set_ref = "NS-1"),
        TradeReferences(trade_id = "T-2", counterparty_ref = "CP-1", netting_set_ref = "NS-1"),
    ]
    pvs = Dict("T-1" => dec("10.00"))
    res = netting_set_exposure(pvs, membership, refs, "NS-1", "CP-1", Set(["NS-1"]))
    @test res.exposure === nothing
    @test res.trades == ["T-1", "T-2"]
    @test res.missing == ["T-2"]
end

@testset "exposure: the included set is the membership minus the excluded ids (E4)" begin
    # spec: 16 NettingSetExclusion; 32 MembersShareTheCounterparty
    membership = NettingSetMembership(trade_ids = Set(["T-1", "T-2", "T-3", "T-4"]))
    refs = [
        TradeReferences(trade_id = "T-1", counterparty_ref = "CP-1", netting_set_ref = "NS-1"),
        TradeReferences(trade_id = "T-2", counterparty_ref = "CP-2", netting_set_ref = "NS-1"),
        TradeReferences(trade_id = "T-3", counterparty_ref = "CP-1", netting_set_ref = "NS-9"),
        TradeReferences(trade_id = "T-4", counterparty_ref = "CP-1", netting_set_ref = "NS-1"),
    ]
    pvs = Dict("T-1" => dec("1"), "T-2" => dec("2"), "T-3" => dec("4"), "T-4" => dec("8"))
    res = netting_set_exposure(pvs, membership, refs, "NS-1", "CP-1", Set(["NS-1"]))
    excluded = Set(e.trade_id for e in excluded_trades(membership, refs, "NS-1", "CP-1", Set(["NS-1"])))
    @test excluded == Set(["T-2", "T-3"])
    @test res.trades == sort(collect(setdiff(membership.trade_ids, excluded)))
    @test res.trades == ["T-1", "T-4"]
    @test res.exposure == dec("9")
end

@testset "exposure: an exact sum of rationals keeps every digit (E5)" begin
    # spec: 32b ExposureFromTheBanksSide (E is used as the exposure node gives it, not rounded)
    membership = NettingSetMembership(trade_ids = Set(["T-1", "T-2", "T-3"]))
    refs = [
        TradeReferences(trade_id = "T-1", counterparty_ref = "CP-1", netting_set_ref = "NS-1"),
        TradeReferences(trade_id = "T-2", counterparty_ref = "CP-1", netting_set_ref = "NS-1"),
        TradeReferences(trade_id = "T-3", counterparty_ref = "CP-1", netting_set_ref = "NS-1"),
    ]
    a = dec("1") / 3
    b = dec("2") / 7
    c = dec("0.00001234567")
    pvs = Dict("T-1" => a, "T-2" => b, "T-3" => c)
    res = netting_set_exposure(pvs, membership, refs, "NS-1", "CP-1", Set(["NS-1"]))
    @test res.exposure == a + b + c
    @test res.exposure != round(Float64(a + b + c), digits = 4)
    @test denominator(res.exposure) == denominator(a + b + c)
    @test res.missing == String[]
end
