# Per-trade and net GIRR delta, and the charge of a single-currency book.

# GIRR delta of one trade. A rejection by the pricer is rethrown as an ArgumentError naming the
# trade; the trade is never skipped.
function trade_sensitivities(swap::OisSwap, curve, fixings, calendars)
    try
        return girr_delta(swap, curve, fixings, calendars)
    catch e
        throw(ArgumentError("trade $(swap.trade_id) rejected by the pricer: " * sprint(showerror, e)))
    end
end

"""
    book_sensitivities(swaps, curve, fixings, calendars)

The GIRR delta of each trade (a vector of vectors of `TenorSensitivity`, in the order of
`swaps`, at the ten MAR21.8 tenors). A trade the pricer rejects raises an `ArgumentError`
naming its trade id.
"""
function book_sensitivities(swaps::AbstractVector{OisSwap}, curve, fixings, calendars)
    return [trade_sensitivities(s, curve, fixings, calendars) for s in swaps]
end

"""
    net_sensitivities(per_trade)

Net GIRR delta of the book: `tenor => amount` for each of the ten MAR21.8 tenors, the sum of
the per-trade amounts at that tenor (MAR21.4(2)). Errors if a trade's tenors are not the
prescribed ten in order.
"""
function net_sensitivities(per_trade)::Vector{Pair{Float64,Float64}}
    net = Pair{Float64,Float64}[t => 0.0 for t in MAR21_TENORS]
    for sens in per_trade
        length(sens) == length(MAR21_TENORS) || throw(ArgumentError(
            "net_sensitivities: a trade has $(length(sens)) tenors, expected $(length(MAR21_TENORS))"))
        for k in eachindex(MAR21_TENORS)
            sens[k].tenor_years == MAR21_TENORS[k] || throw(ArgumentError(
                "net_sensitivities: tenor $(sens[k].tenor_years) where $(MAR21_TENORS[k]) is expected"))
            net[k] = net[k].first => net[k].second + sens[k].amount.amount
        end
    end
    return net
end

"""
    book_charge(swaps, curve, fixings, calendars; kw...)

The GIRR delta of a single-currency book: `(medium, high, low, charge)`, the capital amount
under each MAR21.6 scenario and the charge (the largest, MAR21.7). The net sensitivities form
one `GirrBucket` of the book's currency. Keywords go to `girr_delta_scenarios`. A book with
more than one currency is rejected with an `ArgumentError` naming the currency.
"""
function book_charge(swaps::AbstractVector{OisSwap}, curve, fixings, calendars; kw...)
    isempty(swaps) && throw(ArgumentError("book_charge: the book is empty"))
    currencies = unique(string(s.fixed.notional.currency) for s in swaps)
    length(currencies) == 1 || throw(ArgumentError(
        "book_charge: a book with more than one currency is not supported yet; " *
        "$(join(currencies[2:end], ", ")) differs from $(currencies[1])"))
    net = net_sensitivities(book_sensitivities(swaps, curve, fixings, calendars))
    s = girr_delta_scenarios([GirrBucket(only(currencies), net)]; kw...)
    return (medium = s.medium, high = s.high, low = s.low, charge = max(s.medium, s.high, s.low))
end
