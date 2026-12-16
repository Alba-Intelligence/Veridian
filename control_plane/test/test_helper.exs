# Test workers start without the warm-up (julia/VeridianWorker/src/WarmUp.jl): it costs about 30 s a
# worker. The scaling measurement turns it on again.
System.put_env("VERIDIAN_WARM_UP", "0")

# The :julia tests run a real VeridianWorker; without the julia executable they are
# excluded rather than failing.
if System.find_executable("julia") == nil, do: ExUnit.configure(exclude: [julia: true])

ExUnit.start()
