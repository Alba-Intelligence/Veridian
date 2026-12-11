# The only place where a 0-based ordinal (D-121) becomes a Julia index (1-based).
# Every use of a position from the wire or from Arrow (a DenseUnion type id or
# offset, a result row, a list element) passes through these two functions; no
# other code adds or subtracts 1 on an ordinal. Enforced by test/ordinal_lint_test.jl.

"The Julia index of the 0-based ordinal `i`. Refuses a negative ordinal: none is a named constant, never an ordinal."
function ordinal_to_index(i::Integer)
    i >= 0 || throw(ArgumentError("ordinal must be 0 or more, got $i"))
    return Int(i) + 1
end

"The 0-based ordinal of the Julia index `j` (1-based). Refuses an index below 1."
function index_to_ordinal(j::Integer)
    j >= 1 || throw(ArgumentError("index must be 1 or more, got $j"))
    return Int(j) - 1
end
