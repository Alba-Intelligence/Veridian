# The report from the chunk results of the worker's irs:price_chunk and irs:value_chunk: a book priced
# in chunks, the rows of each chunk summed here in exact arithmetic on the 10^-4 units (as irs:charge does).
#
# Vocabulary as in the report: tenor = MAR21.8 tenor; value chunk = fair values, assets and liabilities.
#
# Row shapes (result rows, one vector per chunk). An amount is a `Money` in USD as decoded, or a number of
# 4 decimal places; a tenor is a `YearFraction` as decoded, or a number.
# - price chunk: one row per MAR21 tenor, in order, with fields `trades`, `tenor` (a year fraction) and
#   `amount`. All rows share one trade count.
# - value chunk: two rows, `kind` "assets" then "liabilities", with fields `trades` and `amount` (as above).
# The rows carry no chunk number, so the trade counts of the price chunks and of the value chunks are
# compared as multisets: the order of the chunks does not matter.

using VeridianCanonical: Money, YearFraction
using VeridianFRTB: TENORS

"The currency of the chunk results: the rows carry none, and the report is in USD."
const CHUNK_CURRENCY = "USD"

chunk_error(msg::AbstractString) = ArgumentError("build_report_from_chunks: " * msg)

"An amount of 4 decimal places as an integer count of 10^-4 units (exact for amounts below 10^11)."
units4(x::Real)::BigInt = round(BigInt, Float64(x) * 10_000)
function units4(x::Money)::BigInt
    x.currency == CHUNK_CURRENCY || throw(
        chunk_error(
            "an amount is in currency $(x.currency), expected $CHUNK_CURRENCY"
        )
    )
    return x.units
end

tenor_years(x::Real)::Float64 = Float64(x)
tenor_years(x::YearFraction)::Float64 = Float64(x.value)

function require_fields(row, fields::Tuple, label::AbstractString, c::Integer)
    all(f -> hasproperty(row, f), fields) || throw(
        chunk_error(
            "$label chunk $c has a row without $(join(fields, ", "))"
        )
    )
    return nothing
end

# The trade count and the net amounts (10^-4 units) of one price chunk, the tenors checked in order.
function price_chunk_totals(chunk, c::Integer)
    chunk isa AbstractVector || throw(chunk_error("price chunk $c is not a vector of rows"))
    length(chunk) == length(TENORS) || throw(
        chunk_error(
            "price chunk $c has $(length(chunk)) rows, expected $(length(TENORS)) (one per tenor)"
        )
    )
    trades = nothing
    units = Vector{BigInt}(undef, length(TENORS))
    for k in eachindex(TENORS)
        row = chunk[k]
        require_fields(row, (:trades, :tenor, :amount), "price", c)
        isapprox(tenor_years(row.tenor), TENORS[k]; atol = 1.0e-12) || throw(
            chunk_error(
                "price chunk $c has tenor $(tenor_years(row.tenor)) where $(TENORS[k]) is expected"
            )
        )
        trades === nothing && (trades = row.trades)
        row.trades == trades || throw(
            chunk_error(
                "price chunk $c has differing trade counts ($trades and $(row.trades))"
            )
        )
        units[k] = units4(row.amount)
    end
    return Int(trades), units
end

# The trade count and the assets and liabilities (10^-4 units) of one value chunk.
function value_chunk_totals(chunk, c::Integer)
    chunk isa AbstractVector || throw(chunk_error("value chunk $c is not a vector of rows"))
    length(chunk) == 2 || throw(chunk_error("value chunk $c has $(length(chunk)) rows, expected 2 (assets, liabilities)"))
    kinds = ("assets", "liabilities")
    trades = nothing
    units = Vector{BigInt}(undef, 2)
    for k in 1:2
        row = chunk[k]
        require_fields(row, (:trades, :kind, :amount), "value", c)
        row.kind == kinds[k] || throw(
            chunk_error(
                "value chunk $c row $k is \"$(row.kind)\", expected \"$(kinds[k])\""
            )
        )
        trades === nothing && (trades = row.trades)
        row.trades == trades || throw(
            chunk_error(
                "value chunk $c has differing trade counts ($trades and $(row.trades))"
            )
        )
        units[k] = units4(row.amount)
    end
    return Int(trades), units[1], units[2]
end

"""
    build_report_from_chunks(price_chunks, value_chunks, definition, denominators; plan = nothing, curve_as_of)

The inputs of the same report as `build_report`, from the chunk results: `price_chunks` and `value_chunks`
are vectors with one vector of result rows per chunk (see the row shapes above). The net delta per tenor and
the assets and liabilities are summed over the chunks in exact arithmetic; the rest is `report_inputs`, shared
with `build_report`. `curve_as_of` is the as-of date of the market the chunks were priced in. Rejects no
chunks, a different number of price and value chunks, chunks whose tenors are not the MAR21 tenors in order,
trade counts that differ within a chunk or between the price and value chunks, and invalid denominators.
"""
function build_report_from_chunks(
        price_chunks, value_chunks, definition::BatchDefinition, denominators;
        plan::Union{Nothing, Plan} = nothing, curve_as_of::Date
    )
    check_denominators(denominators)
    isempty(price_chunks) && throw(chunk_error("there are no chunks"))
    length(price_chunks) == length(value_chunks) || throw(
        chunk_error(
            "there are $(length(price_chunks)) price chunks but $(length(value_chunks)) value chunks"
        )
    )
    check_measures(definition, CHUNK_CURRENCY)

    net_units = zeros(BigInt, length(TENORS))
    price_trades = Int[]
    for (c, chunk) in enumerate(price_chunks)
        trades, units = price_chunk_totals(chunk, c)
        push!(price_trades, trades)
        net_units .+= units
    end

    assets_units = big(0)
    liabilities_units = big(0)
    value_trades = Int[]
    for (c, chunk) in enumerate(value_chunks)
        trades, a, l = value_chunk_totals(chunk, c)
        push!(value_trades, trades)
        assets_units += a
        liabilities_units += l
    end
    sort(price_trades) == sort(value_trades) || throw(
        chunk_error(
            "the price and value chunks have different trade counts (price $(sort(price_trades)), " *
                "value $(sort(value_trades)))"
        )
    )

    net = [Float64(TENORS[k]) => Float64(net_units[k] // big(10)^4) for k in eachindex(TENORS)]
    return report_inputs(
        definition, denominators, plan, CHUNK_CURRENCY, sum(price_trades), curve_as_of, net,
        Float64(assets_units // big(10)^4), Float64(liabilities_units // big(10)^4)
    )
end
