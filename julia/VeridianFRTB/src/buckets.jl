# Input: one bucket per currency, with the net sensitivity at each tenor (MAR21.4(2)).

"""
    GirrBucket(currency, sensitivities)

The GIRR risk factors of one currency (MAR21.41). `sensitivities` is a collection of
`tenor => amount` pairs, where `amount` is the net sensitivity (PV change per unit
rate, MAR21.19) at that tenor in years. Netting across instruments is the caller's job.
Each of the ten prescribed tenors must appear exactly once; use zero where the net
sensitivity is zero. Validation happens in `girr_delta_scenarios`.
"""
struct GirrBucket{T<:Real}
    currency::String
    sensitivities::Vector{Pair{Float64,T}}
end

function GirrBucket(currency::AbstractString, sensitivities)
    pairs = collect(sensitivities)
    T = foldl(promote_type, (typeof(last(p)) for p in pairs); init = Float64)
    return GirrBucket{T}(String(currency), [Float64(first(p)) => T(last(p)) for p in pairs])
end

# Rejects an empty list and two buckets for one currency.
function validate_buckets(buckets)
    isempty(buckets) && throw(ArgumentError("GIRR delta: the list of buckets is empty; at least one currency is needed"))
    seen = Set{String}()
    for b in buckets
        b.currency in seen && throw(ArgumentError(
            "GIRR delta: duplicate bucket for currency $(b.currency); net all sensitivities of a currency into one bucket (MAR21.41)"))
        push!(seen, b.currency)
    end
    return nothing
end

# The amounts of a bucket aligned to TENORS. Rejects a tenor that is not prescribed,
# a prescribed tenor given twice or not at all, and a non-finite amount.
function aligned_amounts(b::GirrBucket{T}) where {T}
    out = Vector{T}(undef, length(TENORS))
    seen = falses(length(TENORS))
    for (t, a) in b.sensitivities
        i = findfirst(==(t), TENORS)
        i === nothing && throw(ArgumentError(
            "GIRR delta, bucket $(b.currency): tenor $t is not one of the ten prescribed tenors (MAR21.8, MAR21.42)"))
        seen[i] && throw(ArgumentError(
            "GIRR delta, bucket $(b.currency): tenor $t is given more than once"))
        seen[i] = true
        out[i] = a
    end
    for i in eachindex(TENORS)
        seen[i] || throw(ArgumentError(
            "GIRR delta, bucket $(b.currency): prescribed tenor $(TENORS[i]) is missing; give 0 when the net sensitivity is zero (MAR21.8)"))
        isfinite(out[i]) || throw(ArgumentError(
            "GIRR delta, bucket $(b.currency): sensitivity at tenor $(TENORS[i]) is not finite"))
    end
    return out
end

# Weighted sensitivities WS_k = RW_k * s_k in the order of TENORS (MAR21.4(3)).
function weighted_sensitivities(b::GirrBucket; reduce_specified::Bool, domestic_currency)
    rw = risk_weights(b.currency; reduce_specified, domestic_currency)
    return rw .* aligned_amounts(b)
end
