# The collateral call statements of the demo book, both sides, as one Markdown document (TASK J9):
#   julia --project=julia/VeridianReport/test julia/VeridianReport/bin/demo_vm.jl [n_positions] [output.md]
# Book A: the bank receives collateral (the mirror book). Book B: the bank posts collateral (the book as priced).
# Byte-stable: the same arguments give the same bytes. Every term is an ASSUMED term, not a real agreement.
using VeridianReport

n = length(ARGS) >= 1 ? parse(Int, ARGS[1]) : 1000
out = length(ARGS) >= 2 ? ARGS[2] : nothing

intro = """
# Collateral call demonstration

This document shows the variation margin check of the demonstration book of $n trades, for two sides of one
netting set (NS-1) with one counterparty (CP-1). Every term is an ASSUMED term, not a real agreement. Each
statement is computed by the same arithmetic as the worker models (irs:pv_chunk, collateral:exposure and
collateral:vm_collateral_call), in one process. The inputs are the demonstration fixtures of the package.
"""

text = join(
    [
        intro,
        vm_statement_single(:receive; n = n, heading_level = 2),
        vm_statement_single(:post; n = n, heading_level = 2),
    ], "\n"
)

out === nothing ? print(text) : (write(out, text); println("statements written to ", out))
