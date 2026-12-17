# European swaption on an OIS swap: normal (Bachelier) model, physical settlement. PROTOTYPE,
# not a production pricer. Exercise is not here.
#
# Conventions:
# - T = Actual/365 Fixed years from curve.as_of to expiry_date. An expired swaption is an error.
# - A = fixed-leg annuity of the underlying, absolute notional, discount factors from the curve.
# - F = K + PV_payer / A, with PV_payer the underlying's PV as a payer (pay fixed).
# - s = sigma * sqrt(T), d = (F - K) / s.
# - Payer (underlying pay_fixed): A ((F - K) Phi(d) + s phi(d)). Receiver: A ((K - F) Phi(-d) + s phi(d)).
# - girr_delta: same approach as the swap (ois.jl): bump each MAR21 node by GIRR_SHIFT, amount is
#   the one-sided difference quotient dV/dr per unit rate.
# - girr_vega: one bucket, amount = dV/dsigma * sigma (value change per unit relative change of vol).
# - girr_curvature: UNCONFIRMED. The shock size (0.017, a rate shift in units of the rate) and the
#   exact MAR21 curvature formula are NOT confirmed against the primary text; owner to confirm.
#   Here CVR(h) = -(V(r + h) - V(r) - Delta * h) for h = +shock and -shock, where Delta is the sum
#   of girr_delta amounts; the result is the larger CVR, floored at zero.

const SQRT_PI = sqrt(pi)
const CF_TERMS = 60

# erfc without a special-functions dependency: Taylor series for z < 2, continued fraction for
# z >= 2. Written with generic arithmetic so that ForwardDiff numbers pass through.
function erfc_generic(z::Real)
    z < 0 && return 2 - erfc_generic(-z)
    if z < 2
        term = z
        total = z
        for n in 1:CF_TERMS
            term *= -z * z / n
            total += term / (2n + 1)
        end
        return 1 - 2 / SQRT_PI * total
    end
    f = z
    for k in CF_TERMS:-1:1
        f = z + (k / 2) / f
    end
    return exp(-z * z) / (SQRT_PI * f)
end

normal_cdf(x::Real) = erfc_generic(-x / sqrt(2)) / 2
normal_pdf(x::Real) = exp(-x * x / 2) / sqrt(2pi)

# Annuity of the underlying's fixed leg: sum of N * alpha * df(payment) over its own schedule.
function fixed_annuity(swap::OisSwap, curve::ZeroCurve, calendars::Vector{Calendar})
    periods = schedule(swap.effective_date, swap.maturity_date, find_calendar(calendars, swap.payment_calendar))
    notional = abs(swap.fixed.notional.amount)
    return sum(notional * accrual(swap.fixed.day_count, s, e) * discount_factor(curve, e) for (s, e) in periods)
end

# Everything the payer and receiver values share, for one swaption, curve and volatility.
function swaption_terms(
        swaption::Swaption{OisSwap}, volatility::NormalVolatility, curve::ZeroCurve,
        fixings::FixingSeries, calendars::Vector{Calendar}
    )
    swaption.expiry_date > curve.as_of || throw(
        ArgumentError(
            "expiry_date $(swaption.expiry_date) is not after curve as_of $(curve.as_of) of swaption " *
                "$(swaption.trade_id); an expired swaption is not priced"
        )
    )
    violated = validate(swaption)
    isempty(violated) || throw(ArgumentError("swaption fails validation: " * join(violated, ", ")))
    sigma = volatility.sigma
    sigma > 0 || throw(ArgumentError("volatility sigma must be positive, got $sigma"))
    underlying = swaption.underlying
    is_payer = underlying.direction == pay_fixed
    pv_underlying = present_value(underlying, curve, fixings, calendars).amount
    pv_payer = is_payer ? pv_underlying : -pv_underlying
    annuity = fixed_annuity(underlying, curve, calendars)
    strike = underlying.fixed.rate
    forward = strike + pv_payer / annuity
    years = Dates.value(swaption.expiry_date - curve.as_of) / 365
    stdev = sigma * sqrt(years)
    d = (forward - strike) / stdev
    return (
        is_payer = is_payer, annuity = annuity, strike = strike, forward = forward,
        years = years, sigma = sigma, stdev = stdev, d = d, currency = underlying.fixed.notional.currency,
    )
end

function swaption_value(t)
    if t.is_payer
        return t.annuity * ((t.forward - t.strike) * normal_cdf(t.d) + t.stdev * normal_pdf(t.d))
    end
    return t.annuity * ((t.strike - t.forward) * normal_cdf(-t.d) + t.stdev * normal_pdf(t.d))
end

"""
    present_value(swaption::Swaption{OisSwap}, volatility::NormalVolatility, curve::ZeroCurve, fixings::FixingSeries, calendars::Vector{Calendar})::Money

Normal-model value of the European swaption to its holder. A pay_fixed underlying is a payer
swaption, a receive_fixed underlying a receiver swaption.
"""
function present_value(
        swaption::Swaption{OisSwap}, volatility::NormalVolatility, curve::ZeroCurve,
        fixings::FixingSeries, calendars::Vector{Calendar}
    )
    terms = swaption_terms(swaption, volatility, curve, fixings, calendars)
    value = swaption_value(terms)
    return Money{typeof(value)}(value, terms.currency)
end

"""
    girr_delta(swaption::Swaption{OisSwap}, volatility::NormalVolatility, curve::ZeroCurve, fixings::FixingSeries, calendars::Vector{Calendar})::Vector{TenorSensitivity}

One-sided GIRR delta at the MAR21.8 tenors, bumping one node of the curve by GIRR_SHIFT at a time,
the same as the swap's girr_delta. The curve must have exactly those tenors.
"""
function girr_delta(
        swaption::Swaption{OisSwap}, volatility::NormalVolatility, curve::ZeroCurve{T},
        fixings::FixingSeries, calendars::Vector{Calendar}
    ) where {T}
    curve.tenor_years == MAR21_TENORS ||
        error("girr_delta needs curve.tenor_years equal to the MAR21.8 tenors $(MAR21_TENORS)")
    base = present_value(swaption, volatility, curve, fixings, calendars).amount
    currency = swaption.underlying.fixed.notional.currency
    sensitivities = TenorSensitivity{T}[]
    for k in eachindex(MAR21_TENORS)
        rates = copy(curve.zero_rates)
        rates[k] += GIRR_SHIFT
        bumped = ZeroCurve(curve.as_of, curve.currency, curve.tenor_years, rates)
        delta = (present_value(swaption, volatility, bumped, fixings, calendars).amount - base) / GIRR_SHIFT
        push!(sensitivities, TenorSensitivity{T}(curve.tenor_years[k], Money{T}(delta, currency)))
    end
    return sensitivities
end

"""
    girr_vega(swaption::Swaption{OisSwap}, volatility::NormalVolatility, curve::ZeroCurve, fixings::FixingSeries, calendars::Vector{Calendar})::Vector{VegaSensitivity}

One vega bucket: amount = A sqrt(T) phi(d) sigma, that is dV/dsigma * sigma. The bucket keys are
those of `vega_key`.
"""
function girr_vega(
        swaption::Swaption{OisSwap}, volatility::NormalVolatility, curve::ZeroCurve{T},
        fixings::FixingSeries, calendars::Vector{Calendar}
    ) where {T}
    terms = swaption_terms(swaption, volatility, curve, fixings, calendars)
    key = vega_key(swaption, curve.as_of)
    amount = terms.annuity * sqrt(terms.years) * normal_pdf(terms.d) * terms.sigma
    return [
        VegaSensitivity{T}(
            key.option_maturity_years, key.residual_maturity_years,
            Money{T}(amount, terms.currency)
        ),
    ]
end

"""
    girr_curvature(swaption::Swaption{OisSwap}, volatility::NormalVolatility, curve::ZeroCurve, fixings::FixingSeries, calendars::Vector{Calendar}; shock = 0.017)::Money

Prototype curvature charge: the larger of the two parallel-shock CVRs, floored at zero. The shock
size and the MAR21 formula are NOT confirmed against the primary text (owner to confirm).
"""
function girr_curvature(
        swaption::Swaption{OisSwap}, volatility::NormalVolatility, curve::ZeroCurve{T},
        fixings::FixingSeries, calendars::Vector{Calendar}; shock::Real = 0.017
    ) where {T}
    base = present_value(swaption, volatility, curve, fixings, calendars).amount
    delta_sum = sum(d.amount.amount for d in girr_delta(swaption, volatility, curve, fixings, calendars))
    worst = zero(T)
    for h in (shock, -shock)
        shifted = ZeroCurve(curve.as_of, curve.currency, curve.tenor_years, curve.zero_rates .+ h)
        shifted_value = present_value(swaption, volatility, shifted, fixings, calendars).amount
        cvr = -(shifted_value - base - delta_sum * h)
        worst = max(worst, cvr)
    end
    return Money{T}(worst, swaption.underlying.fixed.notional.currency)
end
