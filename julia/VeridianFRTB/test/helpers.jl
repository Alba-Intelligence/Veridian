# Test-side helpers. These restate the formulas of MAR21.4, 21.6, 21.42, 21.46
# and 21.50 in plain code, so that expected values do not come from the package.

const T1 = 0.25; const T2 = 0.5; const T3 = 1.0; const T4 = 2.0; const T5 = 3.0
const T6 = 5.0; const T7 = 10.0; const T8 = 15.0; const T9 = 20.0; const T10 = 30.0

const TENOR_LIST = [T1, T2, T3, T4, T5, T6, T7, T8, T9, T10]
const WEIGHT_LIST = [0.017, 0.017, 0.016, 0.013, 0.012, 0.011, 0.011, 0.011, 0.011, 0.011]

# Scenario transforms (MAR21.6): medium, high, low applied to a base correlation.
scenario_rho(:: Val{:medium}, r) = r
scenario_rho(:: Val{:high}, r) = min(1.25 * r, 1.0)
scenario_rho(:: Val{:low}, r) = max(2 * r - 1.0, 0.75 * r)

# Base correlation of MAR21.46 with the 40% floor (footnote 13).
base_rho(a, b) = max(exp(-0.03 * abs(a - b) / min(a, b)), 0.4)

# Sum over k,l of rho_kl w_k w_l with rho_kk = 1; the quantity under the root of MAR21.4(4).
function quadratic(w, rho)
    q = 0.0
    for k in eachindex(w), l in eachindex(w)
        r = k == l ? 1.0 : rho(k, l)
        q += r * w[k] * w[l]
    end
    return q
end

# Weighted sensitivities of a set of amounts at the ten tenors, medium RW.
ws_of(amounts) = [WEIGHT_LIST[i] * amounts[i] for i in 1:10]

# Expected three scenario values for a single bucket on the given tenor indices
# (amounts given as dict index => amount), no alternative spec needed.
function expected_bucket_scenarios(amounts)
    w = ws_of(amounts)
    out = Float64[]
    for sc in (Val(:medium), Val(:high), Val(:low))
        q = quadratic(w, (k, l) -> scenario_rho(sc, base_rho(TENOR_LIST[k], TENOR_LIST[l])))
        push!(out, sqrt(max(0.0, q)))
    end
    return out
end

# Shorthand to build a bucket with one amount per prescribed tenor (in order).
full_bucket(cur, amounts) = GirrBucket(cur, [TENOR_LIST[i] => amounts[i] for i in 1:10])
