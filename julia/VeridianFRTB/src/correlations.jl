# MAR21.45 to MAR21.47 and MAR21.50: correlations, and the three scenarios of MAR21.6.

const TENOR_DECAY = 0.03        # footnote 13 of Table 2
const CORRELATION_FLOOR = 0.4   # Table 2 minimum
const GAMMA_BASE = 0.5          # MAR21.50, between buckets (currencies)
const SCENARIOS = (:medium, :high, :low)

"""
    base_correlation(tk, tl)

The medium-scenario correlation between two tenors of the same curve:
max(exp(-3% * |Tk - Tl| / min(Tk, Tl)), 40%) (MAR21.46, footnote 13).
"""
base_correlation(tk::Real, tl::Real) =
    max(exp(-TENOR_DECAY * abs(tk - tl) / min(tk, tl)), CORRELATION_FLOOR)

"""
    scenario_correlation(scenario, rho)

Apply a MAR21.6 scenario to a correlation (or to gamma): medium leaves it, high
multiplies by 1.25 capped at 100%, low is max(2 rho - 100%, 75% rho).
"""
function scenario_correlation(scenario::Symbol, rho::Real)
    scenario === :medium && return rho
    scenario === :high && return min(1.25 * rho, 1.0)
    scenario === :low && return max(2 * rho - 1.0, 0.75 * rho)
    throw(ArgumentError("unknown correlation scenario $(repr(scenario))"))
end

"The 10x10 correlation matrix of MAR21.46 under a scenario; diagonal is 100%."
correlation_matrix(scenario::Symbol) =
    [scenario_correlation(scenario, base_correlation(a, b)) for a in TENORS, b in TENORS]

"Gamma between two buckets under a scenario (MAR21.50 and MAR21.6)."
scenario_gamma(scenario::Symbol) = scenario_correlation(scenario, GAMMA_BASE)
