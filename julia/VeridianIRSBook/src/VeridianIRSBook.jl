"""
    VeridianIRSBook

A demonstration book of single-currency overnight index swaps taken to the MAR21 GIRR delta
charge: a deterministic generator of the book (`demo_book`), the market it is priced in
(`demo_market`), per-trade and net GIRR delta (`book_sensitivities`, `net_sensitivities`) and
the charge (`book_charge`). Pricing is VeridianInstruments, the charge is VeridianFRTB.

Vocabulary: book = the trades of one currency; net = the sum over trades of one risk factor
(MAR21.4(2)); charge = the largest of the three correlation scenarios (MAR21.7).
"""
module VeridianIRSBook

using Dates
using VeridianInstruments
using VeridianInstruments: MAR21_TENORS
using VeridianFRTB

include("lcg.jl")
include("demo_calendars.jl")
include("ois_trades.jl")
include("demo_book.jl")
include("demo_market.jl")
include("book_charge.jl")

export ois_swap, demo_book, demo_market, book_sensitivities, net_sensitivities, book_charge

end # module
