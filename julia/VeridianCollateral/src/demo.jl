# The demo books of the scenarios note (S-14 the bank receives, S-15 the bank posts, section
# 6): the JSON fixtures of demo/receive and demo/post, parsed by the strict parsers, and the
# membership and trade references of the demo netting set, generated from n. The values are
# the ASSUMED terms of collateral-scenarios.md section 3 (A-05 to A-11, A-16 to A-21).

const DEMO_VALUATION_DATE = Date(2026, 12, 15)
const DEMO_TRADE_COUNT = 1000
const DEMO_KNOWN_AT = DateTime(2026, 12, 15, 18, 0)
const DEMO_RECORDED_AT = DateTime(2026, 12, 15, 18, 5)
# The valuation calendar of the demo (A-14, US_GOV) is not held here: the caller passes the calendars
# (for example VeridianIRSBook.demo_calendars, the pricer's), so the collateral call and the pricer read
# one calendar.

"""
    demo_netting_set(n)

The membership and the trade references of the demo netting set: trades T0001 to T<n>
(the ids of VeridianIRSBook.demo_book), all in netting set NS-1 with counterparty CP-1.
Returns `(membership, trade_references)`.
"""
function demo_netting_set(n::Integer)
    n >= 0 || throw(ArgumentError("the trade count must not be negative, got $n"))
    ids = ["T" * lpad(string(i), 4, '0') for i in 1:n]
    membership = NettingSetMembership(trade_ids = Set(ids))
    refs = TradeReferences[
        TradeReferences(trade_id = id, counterparty_ref = "CP-1", netting_set_ref = "NS-1") for id in ids
    ]
    return (membership = membership, trade_references = refs)
end

"""
    demo_inputs(side; calendars, n = DEMO_TRADE_COUNT)

The inputs of one demo book, ready for collateral_call, read from `demo/<side>/` in the package
directory (`side` is :post, S-15, or :receive, S-14). The netting set exposure is not an
input here: it comes from the pricer, and the caller passes it to collateral_call. `calendars`
(required) are the calendar versions to choose the valuation calendar from (records with the
fields of ValuationCalendar, such as VeridianIRSBook.demo_calendars(valuation date)). Returns a
NamedTuple with the keywords and positional inputs of collateral_call (terms, schedule,
membership, inventory_held, inventory_posted, prices, fx_rates, valuation_date, the
identities, trade_references, valuation_calendar, known_at, recorded_at). An input that does not
belong to the demo valuation date, or to the agreement's netting set and counterparty, or a
valuation calendar the calendars do not hold, is refused with an InputError.
"""
function demo_inputs(side::Symbol; calendars, n::Integer = DEMO_TRADE_COUNT)
    side in (:post, :receive) || throw(ArgumentError("side must be :post or :receive, got $(repr(side))"))
    dir = joinpath(pkgdir(@__MODULE__), "demo", String(side))
    file(name::AbstractString) = read(joinpath(dir, name), String)

    agreement = parse_agreement(file("agreement.json"))
    terms = parse_csa_terms(file("csa_terms.json"))
    schedule = parse_schedule(file("schedule.json"))
    held = parse_inventory(file("inventory_held.json"))
    posted = parse_inventory(file("inventory_posted.json"); name = "collateral_inventory_posted")
    prices = parse_prices(file("prices.json"))
    fx = parse_fx_rates(file("fx_rates.json"))
    netting = demo_netting_set(n)

    agreement.netting_set_ref == "NS-1" ||
        throw(InputError("agreement.netting_set_ref", "the demo netting set is NS-1, got $(repr(agreement.netting_set_ref))"))
    agreement.counterparty == "CP-1" ||
        throw(InputError("agreement.counterparty_ref", "the demo counterparty is CP-1, got $(repr(agreement.counterparty))"))
    prices.valuation_date == DEMO_VALUATION_DATE ||
        throw(InputError("prices.valuation_date", "not the demo valuation date $DEMO_VALUATION_DATE"))
    fx.valuation_date == DEMO_VALUATION_DATE ||
        throw(InputError("fx_rates.valuation_date", "not the demo valuation date $DEMO_VALUATION_DATE"))
    fx.base_currency == terms.base_currency ||
        throw(InputError("fx_rates.base_currency", "not the base currency of csa_terms"))
    valuation_calendar = calendar_named(terms.valuation_calendar, calendars)
    valuation_calendar === nothing &&
        throw(InputError("csa_terms.valuation_calendar", "no calendar named $(repr(terms.valuation_calendar)) among the calendars given"))

    return (
        agreement_ref = agreement.agreement_ref,
        netting_set_ref = agreement.netting_set_ref,
        counterparty = agreement.counterparty,
        known_netting_sets = agreement.known_netting_sets,
        terms = terms,
        schedule = schedule,
        membership = netting.membership,
        inventory_held = held,
        inventory_posted = posted,
        prices = prices.prices,
        fx_rates = fx.rates,
        valuation_date = DEMO_VALUATION_DATE,
        trade_references = netting.trade_references,
        valuation_calendar = valuation_calendar,
        known_at = DEMO_KNOWN_AT,
        recorded_at = DEMO_RECORDED_AT,
    )
end
