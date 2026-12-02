import Config

config :veridian,
  ecto_repos: [Veridian.Repo],
  ash_domains: [Veridian.Store]

# Counts unicode codepoints, as SQL data layers do (Ash's recommended setting).
config :ash, default_string_length_count: :codepoints

# The Julia workers (Veridian.Worker.Port, docs/design/worker-wire.md), launched as
#   julia --startup-file=no --history-file=no --color=no --project=<project> <project>/bin/worker.jl
# with the environment VERIDIAN_BUILD, VERIDIAN_RESULT_DIR (absolute),
# JULIA_NUM_THREADS, and VERIDIAN_TEST_MODELS when test_models is true.
#   julia:            the julia executable (a name on PATH, or a path)
#   project:          the VeridianWorker package directory
#   threads:          threads per worker (JULIA_NUM_THREADS)
#   ready_timeout_ms: how long a worker may take to send `ready` (2 minutes)
#   build:            the build identifier the worker must report; REQUIRED
#                     outside the test environment (no default)
#   result_dir:       where workers write results; REQUIRED outside the test
#                     environment (no default)
#   test_models:      register the test models (test:echo, ...)
# A launch without `build` or `result_dir` raises, naming the missing key.
config :veridian, :worker,
  julia: "julia",
  project: Path.expand("../../julia/VeridianWorker", __DIR__),
  threads: 1,
  ready_timeout_ms: 120_000,
  test_models: false

# Only the test environment has a database configuration so far.
env_config = Path.join(__DIR__, "#{config_env()}.exs")
if File.exists?(env_config), do: import_config(env_config)
