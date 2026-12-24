# The two demo books of the scenarios note: S-15 (the bank posts, the book as priced,
# net PV -167,765,035.37) and S-14 (the bank receives, the mirror, +167,765,035.37), each
# read from demo/<side>/ by demo_inputs. The netting set exposure of the demo book is
# not in the fixtures (it comes from the pricer), so each side is called with a stand-in
# exposure of the same size and the opposite sign.

# collateral_call on the exposure e with the inputs of one demo side.
function demo_collateral_call(side::Symbol, e::Decimal)
    i = demo_inputs(side; calendars = DEMO_CALENDARS)
    return collateral_call(
        e, i.terms, i.schedule, i.membership, i.inventory_held, i.inventory_posted,
        i.prices, i.fx_rates, i.valuation_date;
        agreement_ref = i.agreement_ref, known_at = i.known_at, recorded_at = i.recorded_at,
        valuation_calendar = i.valuation_calendar, trade_references = i.trade_references,
        netting_set_ref = i.netting_set_ref, counterparty = i.counterparty,
        known_netting_sets = i.known_netting_sets
    )
end

# The text of one demo fixture of a side.
demo_text(side::AbstractString, file::AbstractString) =
    read(joinpath(pkgdir(VeridianCollateral), "demo", side, file), String)

@testset "demo netting set: T0001..T<n> in NS-1 with CP-1" begin
    d = demo_netting_set(3)
    @test d.membership == NettingSetMembership(trade_ids = Set(["T0001", "T0002", "T0003"]))
    @test [t.trade_id for t in d.trade_references] == ["T0001", "T0002", "T0003"]
    @test all(t -> t.netting_set_ref == "NS-1" && t.counterparty_ref == "CP-1", d.trade_references)
    @test length(demo_netting_set(1000).trade_references) == 1000
end

@testset "demo fixtures hold no JSON number where a decimal is expected" begin
    files = (
        "agreement.json", "csa_terms.json", "schedule.json", "inventory_held.json",
        "inventory_posted.json", "prices.json", "fx_rates.json",
    )
    for side in ("post", "receive"), file in files
        text = demo_text(side, file)
        @test !occursin(r"[:\[,]\s*-?\d", text)
    end
    # The strict parsers read every fixture of both sides.
    for side in ("post", "receive")
        @test parse_agreement(demo_text(side, "agreement.json")) isa NamedTuple
        @test parse_csa_terms(demo_text(side, "csa_terms.json")) isa CsaTerms
        @test parse_schedule(demo_text(side, "schedule.json")) isa EligibleCollateralSchedule
        @test parse_inventory(demo_text(side, "inventory_held.json")) isa CollateralInventory
        @test parse_inventory(demo_text(side, "inventory_posted.json"); name = "collateral_inventory_posted") isa CollateralInventory
        @test parse_prices(demo_text(side, "prices.json")) isa NamedTuple
        @test parse_fx_rates(demo_text(side, "fx_rates.json")) isa NamedTuple
    end
end

@testset "demo_inputs: the side is :post or :receive; the calendar is the one given (M-3)" begin
    @test_throws ArgumentError demo_inputs(:other; calendars = DEMO_CALENDARS)
    i = demo_inputs(:post; calendars = DEMO_CALENDARS)
    @test i.valuation_calendar == US_GOV
    @test_throws UndefKeywordError demo_inputs(:post)   # no calendar is taken by default
    e = try
        demo_inputs(:post; calendars = [c for c in DEMO_CALENDARS if c.name != "US_GOV"])
    catch err
        err
    end
    @test e isa InputError && e.field == "csa_terms.valuation_calendar"
    @test i.valuation_date == Date(2026, 12, 15)
    @test length(i.membership.trade_ids) == 1000
    @test i.inventory_held == CollateralInventory(holdings = CollateralHolding[])
    @test i.inventory_posted == CollateralInventory(holdings = CollateralHolding[])
end

@testset "S-15 the bank posts: a delivery by the bank" begin
    # The stand-in: the net PV of the demo book from the bank's side (section 2).
    r = demo_collateral_call(:post, dec("-167765035.37"))
    @info "S-15 (post): E = -167765035.37, R = $(format_amount(r.credit_support_amount)), " *
        "B = $(format_amount(r.collateral_position)), D = $(format_amount(r.difference)), " *
        "amount = $(format_amount(r.amount)), payer = $(r.payer), outcome = $(r.outcome)"
    @test isempty(r.rejections)
    @test r.outcome == :delivery
    @test r.payer == :bank
    @test r.amount == dec("167770000.00")
    @test r.credit_support_amount == dec("-167765035.37")
    @test r.collateral_position == 0
    @test r.difference == dec("-167765035.37")
end

@testset "S-14 the bank receives: a delivery by the counterparty" begin
    r = demo_collateral_call(:receive, dec("167765035.37"))
    @info "S-14 (receive): E = +167765035.37, R = $(format_amount(r.credit_support_amount)), " *
        "B = $(format_amount(r.collateral_position)), D = $(format_amount(r.difference)), " *
        "amount = $(format_amount(r.amount)), payer = $(r.payer), outcome = $(r.outcome)"
    @test isempty(r.rejections)
    @test r.outcome == :delivery
    @test r.payer == :counterparty
    @test r.amount == dec("167770000.00")
    @test r.credit_support_amount == dec("167765035.37")
    @test r.collateral_position == 0
    @test r.difference == dec("167765035.37")
end
