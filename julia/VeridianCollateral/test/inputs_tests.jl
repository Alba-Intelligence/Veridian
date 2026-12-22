# The JSON input parsers (src/inputs.jl) on the fixtures of the golden case G-04: a valid
# input; a JSON number where a decimal is expected (refused, naming the field); an unknown
# field (refused); a missing optional term (nothing, then named by collateral_call); a missing
# required field (refused); and the round trip of G-04 through JSON. Field paths in an
# InputError are dotted, with 0-based list indexes (lines[5] is the sixth line).

# The InputError that f throws, or nothing when f returns.
function input_error_of(f)
    try
        f()
    catch e
        return e
    end
    return nothing
end

# The text with one piece replaced. The old piece must occur exactly once.
function json_with(text::String, old::String, new::String)
    count(old, text) == 1 || error("test setup: $(repr(old)) must occur once")
    return replace(text, old => new)
end

const CSA_JSON = """
{
  "base_currency": "USD",
  "csa_threshold_counterparty": "0",
  "csa_threshold_bank": "0",
  "minimum_transfer_amount": "500000.00",
  "rounding_unit": "10000.00",
  "independent_amount_counterparty": "0",
  "independent_amount_bank": "0",
  "csa_collateral_rate": "0.0430",
  "valuation_calendar": "US_GOV",
  "eligible_collateral_schedule": "csa-demo"
}
"""

const SCHEDULE_JSON = """
{
  "fx_haircut": "0.08",
  "concentration_limits": [{"concentration_group": "IG corporate", "max_share": "0.25"}],
  "lines": [
    {"line_ref": "USD cash", "asset_class": "cash", "form": "cash", "currency": "USD", "haircut": "0"},
    {"line_ref": "EUR cash", "asset_class": "cash", "form": "cash", "currency": "EUR", "haircut": "0"},
    {"line_ref": "GBP cash", "asset_class": "cash", "form": "cash", "currency": "GBP", "haircut": "0"},
    {"line_ref": "JPY cash", "asset_class": "cash", "form": "cash", "currency": "JPY", "haircut": "0"},
    {"line_ref": "CHF cash", "asset_class": "cash", "form": "cash", "currency": "CHF", "haircut": "0"},
    {"line_ref": "UST up to 1 y", "asset_class": "US Treasury", "form": "security", "currency": "USD", "maturity_from_years": "0", "maturity_to_years": "1", "haircut": "0.005"},
    {"line_ref": "UST 1 to 5 y", "asset_class": "US Treasury", "form": "security", "currency": "USD", "maturity_from_years": "1", "maturity_to_years": "5", "haircut": "0.02"},
    {"line_ref": "UST 5 to 10 y", "asset_class": "US Treasury", "form": "security", "currency": "USD", "maturity_from_years": "5", "maturity_to_years": "10", "haircut": "0.04"},
    {"line_ref": "UST over 10 y", "asset_class": "US Treasury", "form": "security", "currency": "USD", "maturity_from_years": "10", "haircut": "0.06"},
    {"line_ref": "IG corporate", "asset_class": "investment-grade corporate bond", "form": "security", "currency": "USD", "maturity_from_years": "0", "haircut": "0.10", "concentration_group": "IG corporate"}
  ]
}
"""

const HELD_JSON = """
{"holdings": [
  {"asset_ref": "USD-CASH", "description": "USD cash", "asset_class": "cash", "form": "cash", "currency": "USD", "quantity": "1000000.00"}
]}
"""

const POSTED_EMPTY_JSON = """{"holdings": []}"""

const PRICES_JSON = """{"valuation_date": "2026-12-15", "prices": {}}"""

const FX_JSON = """
{"valuation_date": "2026-12-15", "base_currency": "USD",
 "rates": {"EUR": "1.0850", "GBP": "1.2700", "JPY": "0.0067"}}
"""

const MEMBERSHIP_JSON = """{"trade_ids": ["T-1"]}"""

const REFS_JSON = """
{"trades": [{"trade_id": "T-1", "counterparty_ref": "CP-1", "netting_set_ref": "NS-1"}]}
"""

const AGREEMENT_JSON = """
{"agreement_ref": "CSA-CP1-NS1", "netting_set_ref": "NS-1", "counterparty_ref": "CP-1",
 "known_netting_sets": ["NS-1"]}
"""

@testset "parse_csa_terms" begin
    t = parse_csa_terms(CSA_JSON)
    @test t == usd_terms()
    @test parse_csa_terms(Vector{UInt8}(codeunits(CSA_JSON))) == usd_terms()

    e = input_error_of(() -> parse_csa_terms(json_with(CSA_JSON, "\"minimum_transfer_amount\": \"500000.00\"", "\"minimum_transfer_amount\": 500000.00")))
    @test e isa InputError
    @test e.field == "csa_terms.minimum_transfer_amount"

    e = input_error_of(() -> parse_csa_terms(json_with(CSA_JSON, "\"base_currency\": \"USD\",", "\"base_currency\": \"USD\",\n  \"extra_term\": \"1\",")))
    @test e isa InputError
    @test e.field == "csa_terms.extra_term"

    # Not an object at all: the root is named.
    e = input_error_of(() -> parse_csa_terms("[]"))
    @test e isa InputError
    @test e.field == "csa_terms"
    @test input_error_of(() -> parse_csa_terms("{")) isa InputError

    # A missing term is nothing, and collateral_call names it (missing_term), never a default.
    t2 = parse_csa_terms(json_with(CSA_JSON, "\"minimum_transfer_amount\": \"500000.00\",", ""))
    @test t2.minimum_transfer_amount === nothing
    r = collateral_call_margin(
        dec("3456789.12"), t2, demo_schedule(), NettingSetMembership(trade_ids = Set(["T-1"])),
        CollateralInventory(holdings = [cash_holding("USD-CASH", "USD", "1000000.00")]),
        Dict{String, Decimal}(), DEMO_FX, VALUATION_DATE
    )
    @test r.outcome == :rejected
    @test RejectionItem(:missing_term, "minimum_transfer_amount") in r.rejections
end

@testset "parse_schedule" begin
    s = parse_schedule(SCHEDULE_JSON)
    @test s.fx_haircut == dec("0.08")
    @test length(s.lines) == 10
    @test s.lines[1] == EligibleCollateralLine(line_ref = "USD cash", asset_class = "cash", form = :cash, currency = "USD", haircut = dec("0"))
    @test s.lines[10].concentration_group == "IG corporate"
    @test s.lines[10].haircut == dec("0.10")
    @test s.lines[10].maturity_to_years === nothing
    @test s.lines[6].form == :security
    @test s.concentration_limits == [ConcentrationLimit("IG corporate", dec("0.25"))]

    # A JSON number where a decimal is expected: the haircut of lines[5].
    e = input_error_of(() -> parse_schedule(json_with(SCHEDULE_JSON, "\"haircut\": \"0.005\"", "\"haircut\": 0.005")))
    @test e isa InputError
    @test e.field == "eligible_collateral_schedule.lines[5].haircut"

    e = input_error_of(() -> parse_schedule(json_with(SCHEDULE_JSON, "\"fx_haircut\": \"0.08\",", "\"fx_haircut\": \"0.08\",\n  \"haircut_policy\": \"x\",")))
    @test e isa InputError
    @test e.field == "eligible_collateral_schedule.haircut_policy"

    # A missing FX haircut is nothing, and collateral_call names it.
    s2 = parse_schedule(json_with(SCHEDULE_JSON, "\"fx_haircut\": \"0.08\",", ""))
    @test s2.fx_haircut === nothing
    r = collateral_call_margin(
        dec("3456789.12"), usd_terms(), s2, NettingSetMembership(trade_ids = Set(["T-1"])),
        CollateralInventory(holdings = [cash_holding("USD-CASH", "USD", "1000000.00")]),
        Dict{String, Decimal}(), DEMO_FX, VALUATION_DATE
    )
    @test r.outcome == :rejected
    @test RejectionItem(:missing_term, "fx_haircut") in r.rejections

    # Required structure: the lines, the list of limits (an empty list is written []), a haircut.
    e = input_error_of(() -> parse_schedule("""{"fx_haircut": "0.08", "concentration_limits": []}"""))
    @test e isa InputError
    @test e.field == "eligible_collateral_schedule.lines"
    e = input_error_of(
        () -> parse_schedule(
            """{"fx_haircut": "0.08", "concentration_limits": [],
            "lines": [{"line_ref": "A", "asset_class": "cash", "form": "cash", "currency": "USD"}]}"""
        )
    )
    @test e isa InputError
    @test e.field == "eligible_collateral_schedule.lines[0].haircut"
    e = input_error_of(() -> parse_schedule(json_with(SCHEDULE_JSON, "\"concentration_limits\": [{\"concentration_group\": \"IG corporate\", \"max_share\": \"0.25\"}],", "")))
    @test e isa InputError
    @test e.field == "eligible_collateral_schedule.concentration_limits"

    e = input_error_of(() -> parse_schedule(json_with(SCHEDULE_JSON, "\"form\": \"cash\", \"currency\": \"CHF\"", "\"form\": \"stock\", \"currency\": \"CHF\"")))
    @test e isa InputError
    @test e.field == "eligible_collateral_schedule.lines[4].form"
end

@testset "parse_inventory (held and posted)" begin
    held = parse_inventory(HELD_JSON)
    @test held == CollateralInventory(holdings = [cash_holding("USD-CASH", "USD", "1000000.00")])
    @test held.holdings[1].maturity_date === nothing

    text = """
    {"holdings": [
      {"asset_ref": "UST-F", "description": "UST F", "asset_class": "US Treasury", "form": "security", "currency": "USD", "quantity": "2000000.00", "maturity_date": "2029-12-15"}
    ]}
    """
    inv = parse_inventory(text)
    @test inv.holdings == [security_holding("UST-F", "UST F", "US Treasury", "2000000.00", MAT_UST_1_5Y)]

    # An empty list is a real zero.
    @test parse_inventory(POSTED_EMPTY_JSON; name = "collateral_inventory_posted") == CollateralInventory(holdings = CollateralHolding[])

    # A JSON number: the field names the series (posted or held) and the index.
    e = input_error_of(() -> parse_inventory(json_with(HELD_JSON, "\"quantity\": \"1000000.00\"", "\"quantity\": 1000000.00")))
    @test e isa InputError
    @test e.field == "collateral_inventory.holdings[0].quantity"
    e = input_error_of(() -> parse_inventory(json_with(HELD_JSON, "\"quantity\": \"1000000.00\"", "\"quantity\": 1000000.00"); name = "collateral_inventory_posted"))
    @test e isa InputError
    @test e.field == "collateral_inventory_posted.holdings[0].quantity"

    e = input_error_of(() -> parse_inventory(json_with(HELD_JSON, "\"currency\": \"USD\",", "\"currency\": \"USD\", \"haircut\": \"0\",")))
    @test e isa InputError
    @test e.field == "collateral_inventory.holdings[0].haircut"

    # form is required and closed: "cash" or "security", never a default.
    e = input_error_of(() -> parse_inventory(json_with(HELD_JSON, "\"form\": \"cash\"", "\"form\": \"stock\"")))
    @test e isa InputError
    @test e.field == "collateral_inventory.holdings[0].form"
    e = input_error_of(() -> parse_inventory(json_with(HELD_JSON, "\"form\": \"cash\",", "")))
    @test e isa InputError
    @test e.field == "collateral_inventory.holdings[0].form"

    # A security with no maturity date is nothing, and collateral_call names the asset (ineligible_asset).
    no_maturity = parse_inventory("""{"holdings": [{"asset_ref": "UST-F", "description": "UST F", "asset_class": "US Treasury", "form": "security", "currency": "USD", "quantity": "2000000.00"}]}""")
    r = collateral_call_margin(
        dec("1000000.00"), usd_terms(), demo_schedule(), NettingSetMembership(trade_ids = Set(["T-1"])),
        no_maturity, Dict("UST-F" => dec("100.00")), DEMO_FX, VALUATION_DATE
    )
    @test r.outcome == :rejected
    @test RejectionItem(:ineligible_asset, "UST F", "UST-F") in r.rejections

    # Required structure: the holdings list.
    e = input_error_of(() -> parse_inventory("{}"))
    @test e isa InputError
    @test e.field == "collateral_inventory.holdings"
end

@testset "parse_prices" begin
    p = parse_prices("""{"valuation_date": "2026-12-15", "prices": {"UST-F": "98.50"}}""")
    @test p.valuation_date == VALUATION_DATE
    @test p.prices == Dict("UST-F" => dec("98.50"))

    e = input_error_of(() -> parse_prices("""{"valuation_date": "2026-12-15", "prices": {"UST-F": 98.5}}"""))
    @test e isa InputError
    @test e.field == "prices.prices.UST-F"

    e = input_error_of(() -> parse_prices("""{"valuation_date": "2026-12-15", "prices": {}, "source": "feed"}"""))
    @test e isa InputError
    @test e.field == "prices.source"

    e = input_error_of(() -> parse_prices("""{"prices": {"UST-F": "98.50"}}"""))
    @test e isa InputError
    @test e.field == "prices.valuation_date"
    e = input_error_of(() -> parse_prices("""{"valuation_date": "15/12/2026", "prices": {}}"""))
    @test e isa InputError
    @test e.field == "prices.valuation_date"

    # A missing price is nothing in the map: collateral_call names the security (missing_price).
    no_price = parse_prices(PRICES_JSON).prices
    r = collateral_call_margin(
        dec("1000000.00"), usd_terms(), demo_schedule(), NettingSetMembership(trade_ids = Set(["T-1"])),
        CollateralInventory(holdings = [security_holding("UST-F", "UST F", "US Treasury", "2000000.00", MAT_UST_1_5Y)]),
        no_price, DEMO_FX, VALUATION_DATE
    )
    @test r.outcome == :rejected
    @test RejectionItem(:missing_price, "missing price for UST F", "UST-F") in r.rejections
end

@testset "parse_fx_rates" begin
    f = parse_fx_rates(FX_JSON)
    @test f.valuation_date == VALUATION_DATE
    @test f.base_currency == "USD"
    @test f.rates == DEMO_FX

    e = input_error_of(() -> parse_fx_rates(json_with(FX_JSON, "\"EUR\": \"1.0850\"", "\"EUR\": 1.085")))
    @test e isa InputError
    @test e.field == "fx_rates.rates.EUR"

    e = input_error_of(() -> parse_fx_rates(json_with(FX_JSON, "\"base_currency\": \"USD\",", "\"base_currency\": \"USD\", \"source\": \"x\",")))
    @test e isa InputError
    @test e.field == "fx_rates.source"

    e = input_error_of(() -> parse_fx_rates(json_with(FX_JSON, "\"base_currency\": \"USD\",", "")))
    @test e isa InputError
    @test e.field == "fx_rates.base_currency"

    # CHF is missing on purpose (A-21): collateral_call names the pair and the date (missing_fx_rate).
    r = collateral_call_margin(
        dec("1000000.00"), usd_terms(), demo_schedule(), NettingSetMembership(trade_ids = Set(["T-1"])),
        CollateralInventory(holdings = [cash_holding("USD-CASH", "USD", "500000.00"), cash_holding("CHF-CASH", "CHF", "1000000.00")]),
        Dict{String, Decimal}(), f.rates, VALUATION_DATE
    )
    @test r.outcome == :rejected
    @test RejectionItem(:missing_fx_rate, "missing FX rate CHF/USD on 2026-12-15", "CHF-CASH") in r.rejections
end

@testset "parse_membership" begin
    m = parse_membership(MEMBERSHIP_JSON)
    @test m == NettingSetMembership(trade_ids = Set(["T-1"]))
    @test parse_membership("""{"trade_ids": []}""") == NettingSetMembership(trade_ids = Set{String}())

    e = input_error_of(() -> parse_membership("""{"trade_ids": [1]}"""))
    @test e isa InputError
    @test e.field == "netting_set_membership.trade_ids[0]"

    e = input_error_of(() -> parse_membership("""{"trade_ids": ["T-1", "T-1"]}"""))
    @test e isa InputError
    @test e.field == "netting_set_membership.trade_ids[1]"

    e = input_error_of(() -> parse_membership("""{"trade_ids": ["T-1"], "name": "x"}"""))
    @test e isa InputError
    @test e.field == "netting_set_membership.name"

    e = input_error_of(() -> parse_membership("""{}"""))
    @test e isa InputError
    @test e.field == "netting_set_membership.trade_ids"
end

@testset "parse_trade_references" begin
    refs = parse_trade_references(REFS_JSON)
    @test refs == [TradeReferences(trade_id = "T-1", counterparty_ref = "CP-1", netting_set_ref = "NS-1")]

    # No netting set named is nothing: the trade is excluded and listed (no_netting_set).
    two = parse_trade_references(
        """{"trades": [
        {"trade_id": "T-1", "counterparty_ref": "CP-1", "netting_set_ref": "NS-1"},
        {"trade_id": "T-2", "counterparty_ref": "CP-1"}]}"""
    )
    @test two[2].netting_set_ref === nothing
    r = collateral_call_margin(
        dec("1000000.00"), usd_terms(), demo_schedule(), NettingSetMembership(trade_ids = Set(["T-1", "T-2"])),
        CollateralInventory(holdings = [cash_holding("USD-CASH", "USD", "1000000.00")]),
        Dict{String, Decimal}(), DEMO_FX, VALUATION_DATE; trade_references = two
    )
    @test ExcludedTrade("T-2", Set([:no_netting_set])) in r.excluded_trades

    e = input_error_of(() -> parse_trade_references("""{"trades": [{"trade_id": "T-1", "counterparty_ref": 1}]}"""))
    @test e isa InputError
    @test e.field == "trade_references.trades[0].counterparty_ref"

    e = input_error_of(() -> parse_trade_references("""{"trades": [{"trade_id": "T-1", "counterparty_ref": "CP-1", "side": "bank"}]}"""))
    @test e isa InputError
    @test e.field == "trade_references.trades[0].side"

    e = input_error_of(() -> parse_trade_references("""{"trades": [{"trade_id": "T-1", "netting_set_ref": "NS-1"}]}"""))
    @test e isa InputError
    @test e.field == "trade_references.trades[0].counterparty_ref"
end

@testset "parse_agreement" begin
    a = parse_agreement(AGREEMENT_JSON)
    @test a.agreement_ref == AGREEMENT_REF
    @test a.netting_set_ref == NETTING_SET_REF
    @test a.counterparty == COUNTERPARTY
    @test a.known_netting_sets == KNOWN_NETTING_SETS

    e = input_error_of(() -> parse_agreement(json_with(AGREEMENT_JSON, "\"counterparty_ref\": \"CP-1\"", "\"counterparty_ref\": 1")))
    @test e isa InputError
    @test e.field == "agreement.counterparty_ref"

    e = input_error_of(() -> parse_agreement(json_with(AGREEMENT_JSON, "\"agreement_ref\": \"CSA-CP1-NS1\",", "\"agreement_ref\": \"CSA-CP1-NS1\", \"status\": \"live\",")))
    @test e isa InputError
    @test e.field == "agreement.status"

    e = input_error_of(() -> parse_agreement(json_with(AGREEMENT_JSON, "\"netting_set_ref\": \"NS-1\",", "")))
    @test e isa InputError
    @test e.field == "agreement.netting_set_ref"
    e = input_error_of(() -> parse_agreement(json_with(AGREEMENT_JSON, ",\n \"known_netting_sets\": [\"NS-1\"]", "")))
    @test e isa InputError
    @test e.field == "agreement.known_netting_sets"
end

@testset "round trip: G-04 inputs as JSON, parsed, through collateral_call" begin
    g = only(c for c in GOLDEN_CASES if c.id == "G-04")
    a = parse_agreement(AGREEMENT_JSON)
    p = parse_prices(PRICES_JSON)
    f = parse_fx_rates(FX_JSON)
    r = collateral_call(
        dec("3456789.12"), parse_csa_terms(CSA_JSON), parse_schedule(SCHEDULE_JSON),
        parse_membership(MEMBERSHIP_JSON), parse_inventory(HELD_JSON),
        parse_inventory(POSTED_EMPTY_JSON; name = "collateral_inventory_posted"),
        p.prices, f.rates, p.valuation_date;
        agreement_ref = a.agreement_ref, known_at = KNOWN_AT, recorded_at = RECORDED_AT,
        business_day = us_gov_business_day, trade_references = parse_trade_references(REFS_JSON),
        netting_set_ref = a.netting_set_ref, counterparty = a.counterparty,
        known_netting_sets = a.known_netting_sets
    )
    @test r.outcome == g.outcome
    @test r.amount == g.amount
    @test r.pool_held.pool_value == g.pool_value
    @test r.difference == g.difference
    @test r.credit_support_amount == dec("3456789.12")

    # The same inputs built in Julia (run_golden) give the same result.
    rg = run_golden(g)
    @test r.outcome == rg.outcome
    @test r.amount == rg.amount
    @test r.difference == rg.difference
    @test r.collateral_position == rg.collateral_position
    @test r.credit_support_amount == rg.credit_support_amount
end
