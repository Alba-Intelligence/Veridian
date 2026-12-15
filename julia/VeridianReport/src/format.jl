# Number formats of the report: whole units with thousands separators, ratios to 4 decimals.

"Whole units with thousands separators: 1234567.4 gives \"1,234,567\"; -12.0 gives \"-12\"."
function format_usd(x::Real)::String
    isfinite(x) || throw(ArgumentError("format_usd: amount must be finite, got $x"))
    n = round(Int, x)
    return (n < 0 ? "-" : "") * group_digits(string(abs(n)))
end

"A count or a number of seconds, in whole units with thousands separators (as `format_usd`)."
format_count(x::Real)::String = format_usd(x)

"A ratio to 4 decimals, rounded half away from zero: 0.12345 gives \"0.1235\"."
function format_ratio(x::Real)::String
    isfinite(x) || throw(ArgumentError("format_ratio: ratio must be finite, got $x"))
    n = round(Int, abs(x) * 10_000)
    text = string(div(n, 10_000), ".", lpad(string(mod(n, 10_000)), 4, '0'))
    return (x < 0 && n != 0 ? "-" : "") * text
end

"A tenor in years, without trailing zeros: 0.25, 1, 30."
format_tenor(t::Real)::String = t == round(t) ? string(Int(round(t))) : string(t)

function group_digits(digits::AbstractString)::String
    out = IOBuffer()
    n = length(digits)
    for (i, c) in enumerate(digits)
        i > 1 && (n - i + 1) % 3 == 0 && write(out, ',')
        write(out, c)
    end
    return String(take!(out))
end
