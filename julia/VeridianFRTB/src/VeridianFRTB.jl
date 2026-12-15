"""
    VeridianFRTB

FRTB standardised approach: delta capital charge for general interest rate risk
(GIRR), MAR21.4 to MAR21.7 of the Basel framework, as specified in
`specs/regulatory/11b-girr-delta-charge.allium`.

Input: one `GirrBucket` per currency, holding the net sensitivity at each of the
ten prescribed tenors. The package depends on the standard library only and is
generic over the number type, so ForwardDiff dual numbers propagate.

Vocabulary: bucket = all GIRR risk factors of one currency (MAR21.41);
scenario = medium, high or low correlations (MAR21.6).
"""
module VeridianFRTB

include("tenors.jl")
include("correlations.jl")
include("buckets.jl")
include("charge.jl")

export GirrBucket, girr_delta_scenarios, girr_delta_charge
# Used by the report to show the intermediate figures (K_b, weighted sensitivities).
public RISK_WEIGHTS, TENORS, weighted_sensitivities, within_bucket_charge, correlation_matrix

end # module
