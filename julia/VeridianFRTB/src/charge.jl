# MAR21.4(4), MAR21.4(5), MAR21.6 and MAR21.7: the aggregation and the public API.

# K_b = sqrt(max(0, sum_k sum_l rho_kl WS_k WS_l)) with rho_kk = 1 (MAR21.4(4)).
function within_bucket_charge(w::AbstractVector, R::AbstractMatrix{Float64})
    q = sum(R[k, l] * w[k] * w[l] for k in eachindex(w), l in eachindex(w))
    return sqrt(max(zero(q), q))
end

# Quantity under the root of MAR21.4(5): sum_b K_b^2 + sum_{c != b} gamma S_b S_c.
function across_quantity(S::AbstractVector, K::AbstractVector, gamma::Real)
    total = sum(K[b]^2 for b in eachindex(K))
    for b in eachindex(S), c in eachindex(S)
        b == c && continue
        total += gamma * S[b] * S[c]
    end
    return total
end

# MAR21.4(5): if the quantity is negative, S_b is clamped to [-K_b, K_b] and the
# formula applied again. For gamma in [0, 1] the clamped quantity is at least
# (1 - gamma) sum K_b^2 >= 0, so the final max(0, .) only guards rounding.
function across_bucket_charge(S::AbstractVector, K::AbstractVector, gamma::Real)
    q = across_quantity(S, K, gamma)
    if q < 0
        Sc = [max(min(S[b], K[b]), -K[b]) for b in eachindex(S)]
        q = across_quantity(Sc, K, gamma)
    end
    return sqrt(max(zero(q), q))
end

# The charge of one scenario from the weighted sensitivities of each bucket.
function scenario_amount(ws::AbstractVector{<:AbstractVector}, scenario::Symbol)
    R = correlation_matrix(scenario)
    K = [within_bucket_charge(w, R) for w in ws]
    S = [sum(w) for w in ws]
    return across_bucket_charge(S, K, scenario_gamma(scenario))
end

"""
    girr_delta_scenarios(buckets; reduce_specified = false, domestic_currency = nothing)

The GIRR delta capital amount under each MAR21.6 scenario, as a named tuple in the
order `(medium, high, low)`. Rejects an empty list, duplicate currencies, tenors that
are not exactly the ten prescribed, and non-finite amounts, with an `ArgumentError`.

`reduce_specified = true` divides the risk weights by sqrt(2) for the specified
currencies and `domestic_currency` (MAR21.44); it is off by default.
"""
function girr_delta_scenarios(buckets::AbstractVector{<:GirrBucket};
        reduce_specified::Bool = false, domestic_currency = nothing)
    validate_buckets(buckets)
    ws = [weighted_sensitivities(b; reduce_specified, domestic_currency) for b in buckets]
    return (
        medium = scenario_amount(ws, :medium),
        high = scenario_amount(ws, :high),
        low = scenario_amount(ws, :low),
    )
end

"""
    girr_delta_charge(buckets; kwargs...)

The GIRR delta capital charge: the largest of the three scenario amounts (MAR21.7).
Same keywords and rejections as `girr_delta_scenarios`. The result has the number
type of the sensitivities (Float64 for Float64 input).
"""
function girr_delta_charge(buckets::AbstractVector{<:GirrBucket}; kwargs...)
    s = girr_delta_scenarios(buckets; kwargs...)
    return max(s.medium, s.high, s.low)
end
