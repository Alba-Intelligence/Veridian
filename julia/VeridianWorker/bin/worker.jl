# The VeridianWorker process (docs/design/worker-wire.md, sections 1 and 8).
#
# stdin and stdout are the wire: frames only. Everything else printed goes to
# stderr. The wire is captured first, and stdout is redirected to stderr before
# the package is loaded, so a print at package load time or in __init__ cannot
# reach the wire.
#
# The Port that starts this process must pass the flags
#   --startup-file=no --history-file=no --color=no
# (as the package tests do), so that no startup file or history output can
# reach stdout either.
#
# Parent death (docs/design/worker-wire.md, section 6; D-099): on Linux the kernel
# sends this process SIGKILL when its parent dies, even while a model spins. The
# call comes before the package loads, to keep the window before it short. If the
# parent died before the call, the end of stdin ends the worker (section 6).
if Sys.islinux()
    rc = ccall(:prctl, Cint, (Cint, Culong, Culong, Culong, Culong), 1, 9, 0, 0, 0)  # PR_SET_PDEATHSIG, SIGKILL
    rc == 0 || error("prctl(PR_SET_PDEATHSIG, SIGKILL) failed: ", Libc.strerror(Libc.errno()))
end

const wire = stdout
redirect_stdout(stderr)
using VeridianWorker

VeridianWorker.register_production_models!()
if get(ENV, "VERIDIAN_TEST_MODELS", "") == "1"
    VeridianWorker.register_test_models!()
end

# Compile the production path before `ready` (src/WarmUp.jl). A failure ends the process before `ready`.
requested = VeridianWorker.warm_up_requested()
if requested === nothing
    println(stderr, "VERIDIAN_WARM_UP must be 0 or 1")
    exit(VeridianWorker.EXIT_PROTOCOL)
end
requested ? VeridianWorker.warm_up() : println(stderr, "warm-up skipped (VERIDIAN_WARM_UP=0)")

code = VeridianWorker.run_from_environment(wire)
flush(stderr)
exit(code)
