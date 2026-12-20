# Cross-process check (run by records_roundtrip_full.jl in a fresh Julia process): writes the
# Arrow file and the result hash of two golden cases into the directory given as ARGS[1].
# Run as: julia --project=test records_xproc_writer.jl <dir>
using VeridianCollateral
import VeridianResults as VR
import VeridianCanonical as VC

testdir = @__DIR__
include(joinpath(testdir, "helpers.jl"))
include(joinpath(testdir, "golden_cases.jl"))
include(joinpath(testdir, "golden_tests.jl"))  # run_golden

out = ARGS[1]
for id in ("G-03", "G-17")
    c = only(x for x in GOLDEN_CASES if x.id == id)
    rec = VeridianCollateral.result_record(run_golden(c))
    io = IOBuffer()
    VR.write_result(io, rec)
    write(joinpath(out, "$id.arrow"), take!(io))
    write(joinpath(out, "$id.hash"), bytes2hex(VC.result_hash(rec)) * "\n")
end
