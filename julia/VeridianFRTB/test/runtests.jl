using Test
using ForwardDiff
using VeridianFRTB
using VeridianFRTB: TENORS, RISK_WEIGHTS, base_correlation

include("helpers.jl")
include("table2.jl")
include("hand_cases.jl")
include("properties.jl")
include("rejections.jl")
include("autodiff.jl")
include("reduced_weights.jl")
