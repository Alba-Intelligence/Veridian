# The :julia tests run a real VeridianWorker; without the julia executable they are
# excluded rather than failing.
if System.find_executable("julia") == nil, do: ExUnit.configure(exclude: [julia: true])

ExUnit.start()
