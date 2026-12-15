# ForwardDiff: the gradient of the charge with respect to every sensitivity agrees
# with a central difference, at a point where no floor is active.

@testset "ForwardDiff gradient agrees with central difference" begin
    x0 = [1.0e6 * (1 + 0.1 * i) * (isodd(i) ? 1 : -1) for i in 1:20]
    # Two currencies, ten tenors each: x[1:10] EUR, x[11:20] USD.
    function charge_of(x)
        eur = GirrBucket("EUR", [TENORS[i] => x[i] for i in 1:10])
        usd = GirrBucket("USD", [TENORS[i] => x[10 + i] for i in 1:10])
        return girr_delta_charge([eur, usd])
    end
    g = ForwardDiff.gradient(charge_of, x0)
    @test length(g) == 20
    @test all(isfinite, g)
    h = 1.0   # amounts are in units of currency; the charge is smooth here
    for j in 1:20
        xp = copy(x0); xp[j] += h
        xm = copy(x0); xm[j] -= h
        fd = (charge_of(xp) - charge_of(xm)) / (2h)
        @test g[j] ≈ fd rtol = 1e-6 atol = 1e-8
    end
    # The value of the Dual-valued charge equals the Float64 charge.
    @test ForwardDiff.value(charge_of(ForwardDiff.Dual.(x0, 0.0))) ≈ charge_of(x0) rtol = 1e-12
end
