# Reads a result file with the VeridianResults decoder and prints the charge rows, one
# per line: RESULT<TAB>scenario<TAB>units<TAB>currency (units are amount * 10^4).
# Run by Veridian.Test.IrsE2E.read_charge/1 with the VeridianWorker project.
using VeridianResults

path = ARGS[1]
for r in read_result(read(path))
    println("RESULT\t", r.scenario, "\t", r.amount.units, "\t", r.amount.currency)
end
