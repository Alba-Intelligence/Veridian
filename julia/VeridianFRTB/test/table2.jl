# MAR21.46 Table 2, transcribed from docs/regulatory/basel-framework-chapter-MAR-21-81340.pdf
# (text extract, page 28/53), in percent. Rows and columns: 0.25, 0.5, 1, 2, 3, 5, 10, 15, 20, 30 years.
const TABLE2_PERCENT = [
    100.0 97.0 91.4 81.1 71.9 56.6 40.0 40.0 40.0 40.0
    97.0 100.0 97.0 91.4 86.1 76.3 56.6 41.9 40.0 40.0
    91.4 97.0 100.0 97.0 94.2 88.7 76.3 65.7 56.6 41.9
    81.1 91.4 97.0 100.0 98.5 95.6 88.7 82.3 76.3 65.7
    71.9 86.1 94.2 98.5 100.0 98.0 93.2 88.7 84.4 76.3
    56.6 76.3 88.7 95.6 98.0 100.0 97.0 94.2 91.4 86.1
    40.0 56.6 76.3 88.7 93.2 97.0 100.0 98.5 97.0 94.2
    40.0 41.9 65.7 82.3 88.7 94.2 98.5 100.0 99.0 97.0
    40.0 40.0 56.6 76.3 84.4 91.4 97.0 99.0 100.0 98.5
    40.0 40.0 41.9 65.7 76.3 86.1 94.2 97.0 98.5 100.0
]

# MAR21.42 Table 1, in percent, in the order of the tenors.
const TABLE1_PERCENT = (1.7, 1.7, 1.6, 1.3, 1.2, 1.1, 1.1, 1.1, 1.1, 1.1)

@testset "Tenors and Table 1 risk weights" begin
    @test TENORS == (0.25, 0.5, 1.0, 2.0, 3.0, 5.0, 10.0, 15.0, 20.0, 30.0)
    @test length(RISK_WEIGHTS) == 10
    for i in 1:10
        @test RISK_WEIGHTS[i] ≈ TABLE1_PERCENT[i] / 100 atol = 1e-15
    end
    @test RISK_WEIGHTS[1] ≈ 0.017 atol = 1e-15
    @test RISK_WEIGHTS[7] ≈ 0.011 atol = 1e-15
end

@testset "Table 2 transcription cross-check (MAR21.46, footnote 13)" begin
    @test TABLE2_PERCENT == permutedims(TABLE2_PERCENT)
    @test all(TABLE2_PERCENT[i, i] == 100.0 for i in 1:10)
    worst = 0.0
    for i in 1:10, j in 1:10
        dev = abs(100 * base_correlation(TENORS[i], TENORS[j]) - TABLE2_PERCENT[i, j])
        worst = max(worst, dev)
        @test dev <= 0.05
    end
    @info "Table 2: largest deviation of formula from transcription (percentage points)" worst
end
