# MAR21.8 and MAR21.42: the ten prescribed tenors of a risk-free yield curve (years)
# and the Table 1 risk weights, in percent as printed and as fractions.

const TENORS = (0.25, 0.5, 1.0, 2.0, 3.0, 5.0, 10.0, 15.0, 20.0, 30.0)

const RISK_WEIGHTS_PERCENT = (1.7, 1.7, 1.6, 1.3, 1.2, 1.1, 1.1, 1.1, 1.1, 1.1)

const RISK_WEIGHTS = RISK_WEIGHTS_PERCENT ./ 100

# MAR21.44 footnote 12: specified currencies, plus the bank's domestic reporting currency.
const SPECIFIED_CURRENCIES = ("EUR", "USD", "GBP", "AUD", "JPY", "SEK", "CAD")

"""
    risk_weights(currency; reduce_specified, domestic_currency)

The ten Table 1 risk weights for a bucket. They are divided by sqrt(2) only when
`reduce_specified` is set and the currency is a specified currency or the domestic
currency (MAR21.44, a bank's discretion; off by default).
"""
function risk_weights(currency::AbstractString; reduce_specified::Bool, domestic_currency)
    is_domestic = domestic_currency !== nothing && currency == domestic_currency
    reduced = reduce_specified && (currency in SPECIFIED_CURRENCIES || is_domestic)
    return reduced ? RISK_WEIGHTS ./ sqrt(2.0) : RISK_WEIGHTS
end
