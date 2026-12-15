# Properties of the charge on fixed, non-trivial inputs (three currencies).

const EUR_AMOUNTS = [2e5, -1e5, 3e6, 4.5e5, -2e5, 1e6, -3e6, 7e5, 1.2e6, -4e5]
const USD_AMOUNTS = [1e5, 4e5, -5e5, 2e6, 0.0, -1e6, 5e5, 3e5, -2e5, 6e5]
const GBP_AMOUNTS = [-3e5, 2e5, 1e5, -6e5, 8e5, 0.0, 4e5, -1e6, 2e5, 9e5]

function portfolio(c; sign = 1)
    return [
        full_bucket("EUR", sign * c .* EUR_AMOUNTS),
        full_bucket("USD", sign * c .* USD_AMOUNTS),
        full_bucket("GBP", sign * c .* GBP_AMOUNTS),
    ]
end

@testset "Properties: non-negativity and the largest scenario" begin
    s = girr_delta_scenarios(portfolio(1.0))
    @test all(x >= 0 for x in values(s))
    @test girr_delta_charge(portfolio(1.0)) >= 0
    @test girr_delta_charge(portfolio(1.0)) == max(s.medium, s.high, s.low)
end

@testset "Properties: homogeneity in the sensitivities" begin
    base = girr_delta_charge(portfolio(1.0))
    @test base > 0
    for c in (-2.5, 0.3, 7.0)
        @test girr_delta_charge(portfolio(c)) ≈ abs(c) * base rtol = 1e-12
    end
end

@testset "Properties: sign flip leaves the charge unchanged" begin
    @test girr_delta_charge(portfolio(1.0; sign = -1)) ≈ girr_delta_charge(portfolio(1.0)) rtol = 1e-12
    s1 = girr_delta_scenarios(portfolio(1.0))
    s2 = girr_delta_scenarios(portfolio(1.0; sign = -1))
    @test s1.medium ≈ s2.medium rtol = 1e-12
    @test s1.high ≈ s2.high rtol = 1e-12
    @test s1.low ≈ s2.low rtol = 1e-12
end

@testset "Properties: scenario ordering for same-sign sensitivities" begin
    pos = [
        full_bucket("EUR", abs.(EUR_AMOUNTS)),
        full_bucket("USD", abs.(USD_AMOUNTS)),
        full_bucket("GBP", abs.(GBP_AMOUNTS)),
    ]
    neg = [GirrBucket(b.currency, [t => -a for (t, a) in b.sensitivities]) for b in pos]
    for group in (pos, neg)
        s = girr_delta_scenarios(group)
        @test s.high >= s.medium
        @test s.low <= s.medium
        @test girr_delta_charge(group) == s.high
    end
end

@testset "Properties: single bucket charge equals K_b of the largest scenario" begin
    # Independent K_b per scenario from the formula, using the test helpers.
    amounts = EUR_AMOUNTS
    w = ws_of(amounts)
    ks = Float64[]
    for sc in (Val(:medium), Val(:high), Val(:low))
        q = quadratic(w, (k, l) -> scenario_rho(sc, base_rho(TENOR_LIST[k], TENOR_LIST[l])))
        push!(ks, sqrt(max(0.0, q)))
    end
    b = full_bucket("EUR", amounts)
    s = girr_delta_scenarios([b])
    @test s.medium ≈ ks[1] rtol = 1e-12
    @test s.high ≈ ks[2] rtol = 1e-12
    @test s.low ≈ ks[3] rtol = 1e-12
    @test girr_delta_charge([b]) ≈ maximum(ks) rtol = 1e-12
end
