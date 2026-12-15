# Own 64-bit linear congruential generator (Knuth's MMIX multiplier and increment). Integer
# arithmetic only, wrapping modulo 2^64, so a seed gives the same book on every Julia version.
# Random (stdlib) is deliberately not used.

mutable struct Lcg
    state::UInt64
end

Lcg(seed::Integer) = Lcg(UInt64(seed))

# The next 31 high bits of the state.
function next_bits!(g::Lcg)::UInt64
    g.state = g.state * 0x5851f42d4c957f2d + 0x14057b7ef767814f
    return g.state >> 33
end

# A uniform integer in 0:(n - 1).
below!(g::Lcg, n::Integer)::Int = Int(next_bits!(g) % UInt64(n))
