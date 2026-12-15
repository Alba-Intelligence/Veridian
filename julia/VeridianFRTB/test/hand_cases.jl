# Hand-computed cases. Every expected value is written out below from the formulas
# (MAR21.4, 21.6, 21.42, 21.46, 21.50), not computed by the package.
#
# Weighted sensitivities per 1,000,000 of net sensitivity (RW times amount):
#   0.25y 17000, 0.5y 17000, 1y 16000, 2y 13000, 3y 12000, 5y..30y 11000.

@testset "Hand case: single sensitivity, 1,000,000 at 10y" begin
    # WS = 0.011 * 1e6 = 11000; K = 11000 in every scenario; charge = 11000.
    b = full_bucket("EUR", [0, 0, 0, 0, 0, 0, 1.0e6, 0, 0, 0])
    s = girr_delta_scenarios([b])
    @test keys(s) == (:medium, :high, :low)
    @test s.medium ≈ 11000 rtol = 1e-12
    @test s.high ≈ 11000 rtol = 1e-12
    @test s.low ≈ 11000 rtol = 1e-12
    @test girr_delta_charge([b]) ≈ 11000 rtol = 1e-12
end

@testset "Hand case: 1y and 2y, same sign" begin
    # WS = (16000, 13000), rho(1y, 2y) = exp(-0.03 * 1 / 1) = exp(-0.03).
    # medium: sqrt(16000^2 + 13000^2 + 2 rho 16000 13000)
    # high:   rho -> min(1.25 rho, 1) = 1, so the root is 16000 + 13000 = 29000
    # low:    rho -> max(2 rho - 1, 0.75 rho)
    b = full_bucket("EUR", [0, 0, 1.0e6, 1.0e6, 0, 0, 0, 0, 0, 0])
    rho = exp(-0.03)
    exp_medium = sqrt(16000.0^2 + 13000.0^2 + 2 * rho * 16000.0 * 13000.0)
    exp_high = 29000.0
    exp_low = sqrt(16000.0^2 + 13000.0^2 + 2 * max(2 * rho - 1, 0.75 * rho) * 16000.0 * 13000.0)
    s = girr_delta_scenarios([b])
    @test s.medium ≈ exp_medium rtol = 1e-12
    @test s.high ≈ exp_high rtol = 1e-12
    @test s.low ≈ exp_low rtol = 1e-12
    @test girr_delta_charge([b]) ≈ exp_high rtol = 1e-12   # high is the largest here
end

@testset "Hand case: 1y and 2y, opposite sign" begin
    # WS = (16000, -13000). high: rho = 1, root = |16000 - 13000| = 3000.
    # medium: 16000^2 + 13000^2 - 2 rho 16000 13000 with rho = exp(-0.03).
    # low wins: the largest scenario.
    b = full_bucket("EUR", [0, 0, 1.0e6, -1.0e6, 0, 0, 0, 0, 0, 0])
    rho = exp(-0.03)
    exp_medium = sqrt(16000.0^2 + 13000.0^2 - 2 * rho * 16000.0 * 13000.0)
    exp_low = sqrt(16000.0^2 + 13000.0^2 - 2 * max(2 * rho - 1, 0.75 * rho) * 16000.0 * 13000.0)
    s = girr_delta_scenarios([b])
    @test s.medium ≈ exp_medium rtol = 1e-12
    @test s.high ≈ 3000.0 rtol = 1e-12
    @test s.low ≈ exp_low rtol = 1e-12
    @test girr_delta_charge([b]) ≈ exp_low rtol = 1e-12
    @test exp_low > exp_medium > 3000.0
end

@testset "Hand case: netting is the caller's job" begin
    # Caller nets +1,000,000 and -1,000,000 at 10y to a net sensitivity of 0.
    net = 1.0e6 + (-1.0e6)
    b = full_bucket("EUR", [0, 0, 0, 0, 0, 0, net, 0, 0, 0])
    s = girr_delta_scenarios([b])
    @test s.medium == 0.0
    @test s.high == 0.0
    @test s.low == 0.0
    @test girr_delta_charge([b]) == 0.0
end

@testset "Hand case: within-bucket quantity floored at zero" begin
    # WS = (-17000 at 0.5y, 26000 at 2y, -11000 at 10y), i.e. amounts -1e6, 2e6, -1e6.
    # rho(0.5,2) = exp(-0.09), rho(0.5,10) = exp(-0.57), rho(2,10) = exp(-0.12).
    # medium quantity: 1086e6 + 2 (rho12 * (-442e6) + rho13 * 187e6 + rho23 * (-286e6))
    #   = 1086e6 - 808.0e6 + 211.5e6 - 507.3e6 = -17.8e6 < 0, so K = 0.
    # high: rho12 = 1, rho13 = min(1.25 exp(-0.57), 1), rho23 = 1: quantity -105.6e6 < 0, K = 0.
    # low: the quantity is positive and K = sqrt of it.
    amounts = [0, -1.0e6, 0, 2.0e6, 0, 0, -1.0e6, 0, 0, 0]
    b = full_bucket("EUR", amounts)
    r12 = exp(-0.09)
    r13 = exp(-0.57)
    r23 = exp(-0.12)
    q_med = 17000.0^2 + 26000.0^2 + 11000.0^2 +
        2 * (r12 * (-17000.0 * 26000.0) + r13 * (-17000.0 * -11000.0) + r23 * (26000.0 * -11000.0))
    @test q_med < 0
    q_high = 17000.0^2 + 26000.0^2 + 11000.0^2 +
        2 * (1.0 * (-17000.0 * 26000.0) + min(1.25 * r13, 1.0) * (-17000.0 * -11000.0) + 1.0 * (26000.0 * -11000.0))
    @test q_high < 0
    f(r) = max(2 * r - 1, 0.75 * r)
    q_low = 17000.0^2 + 26000.0^2 + 11000.0^2 +
        2 * (f(r12) * (-17000.0 * 26000.0) + f(r13) * (-17000.0 * -11000.0) + f(r23) * (26000.0 * -11000.0))
    @test q_low > 0
    s = girr_delta_scenarios([b])
    @test s.medium == 0.0
    @test s.high == 0.0
    @test s.low ≈ sqrt(q_low) rtol = 1e-12
    @test girr_delta_charge([b]) ≈ sqrt(q_low) rtol = 1e-12
end

@testset "Hand case: two buckets, gamma 0.5, same sign" begin
    # EUR +1,000,000 and USD +1,000,000 at 10y: K = 11000 each, S = 11000 each.
    # Across: Q = 121e6 + 121e6 + 2 gamma 121e6 with gamma = 0.5, 0.625, 0.375.
    eur = full_bucket("EUR", [0, 0, 0, 0, 0, 0, 1.0e6, 0, 0, 0])
    usd = full_bucket("USD", [0, 0, 0, 0, 0, 0, 1.0e6, 0, 0, 0])
    s = girr_delta_scenarios([eur, usd])
    @test s.medium ≈ sqrt(242e6 + 1.0 * 121e6) rtol = 1e-12
    @test s.high ≈ sqrt(242e6 + 2 * 0.625 * 121e6) rtol = 1e-12
    @test s.low ≈ sqrt(242e6 + 2 * 0.375 * 121e6) rtol = 1e-12
    @test girr_delta_charge([eur, usd]) ≈ s.high rtol = 1e-12
end

@testset "Hand case: two buckets, gamma 0.5, opposite sign" begin
    # EUR +1,000,000 and USD -1,000,000 at 10y: S_EUR = 11000, S_USD = -11000.
    # Q = 242e6 + 2 gamma (-121e6): medium 121e6, high 90.75e6, low 151.25e6.
    # Largest is low: sqrt(151.25e6).
    eur = full_bucket("EUR", [0, 0, 0, 0, 0, 0, 1.0e6, 0, 0, 0])
    usd = full_bucket("USD", [0, 0, 0, 0, 0, 0, -1.0e6, 0, 0, 0])
    s = girr_delta_scenarios([eur, usd])
    @test s.medium ≈ 11000.0 rtol = 1e-12
    @test s.high ≈ sqrt(90.75e6) rtol = 1e-12
    @test s.low ≈ sqrt(151.25e6) rtol = 1e-12
    @test girr_delta_charge([eur, usd]) ≈ sqrt(151.25e6) rtol = 1e-12
end

@testset "Hand case: alternative specification (S_b clamped to [-K_b, K_b])" begin
    # B1: EUR, 1,000,000 at 10y: WS = 11000, K1 = 11000, S1 = 11000 (all scenarios).
    # B2: USD, amounts -6e6 (0.5y), +12e6 (2y), -6e6 (10y): WS = (-102000, 156000, -66000),
    #     S2 = -12000. Its quantity is 36 times the unit bucket of the within-bucket test,
    #     so K2 = 0 in medium and high (floored), K2 = 6 sqrt(q_low) in low.
    # Medium: Q = K1^2 + K2^2 + 2 * 0.5 * S1 S2 = 121e6 + 0 - 132e6 = -11e6 < 0.
    #   Alternative: S1' = clamp(11000, [-11000, 11000]) = 11000, S2' = clamp(-12000, [0, 0]) = 0.
    #   Q' = 121e6, charge 11000. (The floor alone would give 0.)
    # High: gamma = 0.625, Q = 121e6 - 165e6 = -44e6 < 0, alternative gives 11000.
    # Low: gamma = 0.375, Q = 121e6 + 36 q_low - 99e6 > 0, no alternative.
    eur = full_bucket("EUR", [0, 0, 0, 0, 0, 0, 1.0e6, 0, 0, 0])
    usd = full_bucket("USD", [0, -6.0e6, 0, 12.0e6, 0, 0, -6.0e6, 0, 0, 0])
    r12 = exp(-0.09)
    r13 = exp(-0.57)
    r23 = exp(-0.12)
    f(r) = max(2 * r - 1, 0.75 * r)
    q_low_unit = 17000.0^2 + 26000.0^2 + 11000.0^2 +
        2 * (f(r12) * (-17000.0 * 26000.0) + f(r13) * (-17000.0 * -11000.0) + f(r23) * (26000.0 * -11000.0))
    s = girr_delta_scenarios([eur, usd])
    @test s.medium ≈ 11000.0 rtol = 1e-12
    @test s.high ≈ 11000.0 rtol = 1e-12
    @test s.low ≈ sqrt(121e6 + 36 * q_low_unit - 99e6) rtol = 1e-12
    @test s.low > s.medium
    @test girr_delta_charge([eur, usd]) == s.low
end
