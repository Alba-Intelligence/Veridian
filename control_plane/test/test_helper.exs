# Test workers start without the warm-up (julia/VeridianWorker/src/WarmUp.jl): it costs about 30 s a
# worker. The scaling measurement turns it on again.
System.put_env("VERIDIAN_WARM_UP", "0")

# The :julia tests run a real VeridianWorker; without the julia executable they are
# excluded rather than failing.
# The scaling measurement is not a check: it runs only with `mix test --only scaling`.
no_julia = if System.find_executable("julia"), do: [], else: [julia: true]
ExUnit.configure(exclude: [scaling: true] ++ no_julia)

ExUnit.start()
