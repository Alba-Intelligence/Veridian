# The inputs of the report: computed from the book, the market and the batch definition.

# CRR Article 92(6)(b): the market-risk own funds requirements are multiplied by 12,5 to give RWEA.
const RWEA_MULTIPLE = 12.5

"One prescribed tenor: net delta (MAR21.19, PV per unit rate), risk weight (MAR21.42), weighted sensitivity."
struct TenorRow
    tenor::Float64
    net::Float64
    risk_weight::Float64
    weighted::Float64
end

"One correlation scenario: K_b (MAR21.4(4)), S_b (sum of weighted sensitivities) and the capital amount."
struct ScenarioRow
    scenario::Symbol
    k_b::Float64
    s_b::Float64
    amount::Float64
end

"One EBA indicator: its cells as given in the task brief, the numerator, the denominator and the ratio."
struct Indicator
    id::String
    numerator_cells::String
    denominator_cells::String
    denominator_name::String
    numerator::Float64
    denominator::Float64
    ratio::Float64
end

"Everything the report prints. `plan` is a `VeridianBatch.Plan` or `nothing`."
struct ReportInputs
    batch_name::String
    definition_hash::String
    as_of::Date
    trades::Int
    currency::String
    measures::Vector{String}
    window_seconds::Float64
    tenors::Vector{TenorRow}
    scenarios::Vector{ScenarioRow}
    charge::Float64
    rwea::Float64
    assets::Float64
    liabilities::Float64
    indicators::Vector{Indicator}
    denominators::NamedTuple
    plan::Union{Nothing, Plan}
end

# The denominators must be positive and finite; the error names the field.
function check_denominators(denominators)
    for field in (:total_rwea, :total_assets, :total_liabilities)
        hasproperty(denominators, field) || throw(
            ArgumentError(
                "build_report: denominators must name $field (INVENTED whole-bank values in USD)"
            )
        )
        x = getproperty(denominators, field)
        (x isa Real && isfinite(x) && x > 0) || throw(
            ArgumentError(
                "build_report: denominator $field must be positive and finite, got $x"
            )
        )
    end
    return nothing
end

function single_currency(swaps)
    ccys = unique(string(s.fixed.notional.currency) for s in swaps)
    length(ccys) == 1 || throw(
        ArgumentError(
            "build_report: one currency is supported; the book has $(join(ccys, ", "))"
        )
    )
    return only(ccys)
end

measure_text(m::GirrDeltaMeasure) =
    "GIRR delta, $(m.currency), one-sided bump of $(m.bump_bp) bp at $(length(m.tenors)) tenors"
measure_text(m::GirrDeltaChargeMeasure) = "GIRR delta charge, $(m.currency)"

"""
    build_report(swaps, curve, fixings, calendars, definition, denominators; plan = nothing)

Computes the inputs of the demonstration report for a single-currency book of overnight swaps:
the GIRR delta by tenor and its charge (MAR21), the fair values of the swaps, and the EBA
indicators with the invented `denominators` (a NamedTuple with `total_rwea`, `total_assets`,
`total_liabilities`). The as-of date is the curve's. Rejects an empty book, several currencies,
a measure of another currency, and a denominator that is not positive and finite.
"""
function build_report(
        swaps, curve, fixings, calendars, definition::BatchDefinition, denominators;
        plan::Union{Nothing, Plan} = nothing
    )
    isempty(swaps) && throw(ArgumentError("build_report: the book is empty"))
    check_denominators(denominators)
    ccy = single_currency(swaps)
    check_measures(definition, ccy)

    net = net_sensitivities(book_sensitivities(swaps, curve, fixings, calendars))
    pvs = [present_value(s, curve, fixings, calendars).amount for s in swaps]
    assets = sum(p -> max(p, 0.0), pvs; init = 0.0)
    liabilities = -sum(p -> min(p, 0.0), pvs; init = 0.0)
    return report_inputs(definition, denominators, plan, ccy, length(swaps), curve.as_of, net, assets, liabilities)
end

"Rejects a measure whose currency is not the book's `ccy`."
function check_measures(definition::BatchDefinition, ccy::AbstractString)
    for m in definition.measures
        m.currency == ccy || throw(
            ArgumentError(
                "build_report: measure of currency $(m.currency) does not match the book's $ccy"
            )
        )
    end
    return nothing
end

"""
    report_inputs(definition, denominators, plan, ccy, trades, as_of, net, assets, liabilities)

The inputs of the report from what both paths know once the net delta (`tenor => amount` pairs), the
assets and liabilities (USD, positive) and the trade count are known: the scenarios and the charge
(MAR21), the RWEA, the EBA indicators. Shared by `build_report` and `build_report_from_chunks`.
"""
function report_inputs(
        definition::BatchDefinition, denominators, plan::Union{Nothing, Plan}, ccy::AbstractString,
        trades::Integer, as_of::Date, net, assets::Real, liabilities::Real
    )
    bucket = GirrBucket(ccy, net)
    scen = girr_delta_scenarios([bucket])
    charge = max(scen.medium, scen.high, scen.low)
    ws = VeridianFRTB.weighted_sensitivities(bucket; reduce_specified = false, domestic_currency = nothing)
    tenors = [
        TenorRow(net[k].first, net[k].second, VeridianFRTB.RISK_WEIGHTS[k], ws[k])
            for k in eachindex(net)
    ]
    scenarios = [
        ScenarioRow(
            sc, VeridianFRTB.within_bucket_charge(ws, VeridianFRTB.correlation_matrix(sc)),
            sum(ws), getproperty(scen, sc)
        ) for sc in (:medium, :high, :low)
    ]

    gross = assets + liabilities

    rwea = RWEA_MULTIPLE * charge
    # MKR_16 and MKR_19 both divide by (C + D): total assets plus total liabilities (EBA list, sheet 8).
    assets_and_liabilities = denominators.total_assets + denominators.total_liabilities
    indicators = [
        Indicator(
            "MKR_6", "C 02.00 r0540", "C 02.00 r0010, c0010", "total RWEA",
            rwea, denominators.total_rwea, rwea / denominators.total_rwea
        ),
        Indicator(
            "MKR_16", "F 10.00", "F 01.01 r0380 + F 01.02 r0300", "total assets plus total liabilities",
            gross, assets_and_liabilities, gross / assets_and_liabilities
        ),
        Indicator(
            "MKR_19", "F 10.00, F 11.01, F 11.02", "F 01.01 r0380 + F 01.02 r0300", "total assets plus total liabilities",
            gross, assets_and_liabilities, gross / assets_and_liabilities
        ),
    ]

    return ReportInputs(
        definition.name, definition_hash(definition), as_of, Int(trades), ccy,
        [measure_text(m) for m in definition.measures], window_seconds(definition), tenors, scenarios,
        charge, rwea, assets, liabilities, indicators, denominators, plan
    )
end
