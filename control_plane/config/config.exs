import Config

config :veridian,
  ecto_repos: [Veridian.Repo],
  ash_domains: [Veridian.Store, Veridian.Collateral, Veridian.Reconciliation]

# Permissions (D-146 G-Q5; spec 04 is not built), as data/permitted(actor, permission,
# scope): for each permission, for each scope (for "collateral.lifecycle.record", the
# agreement's counterparty_ref), the source adapter ids allowed to exercise it:
#   %{"collateral.lifecycle.record" => %{"COUNTERPARTY-X" => ["adapter-id"]}}
# Deny by default: a permission, scope or adapter not listed is refused. Read by
# Veridian.Collateral.Intake.
config :veridian, :permissions, %{}

# The terms of each collateral agreement that the lifecycle intake needs until spec 32
# agreements are stored (Veridian.Collateral.Intake): the counterparty_ref (the scope
# of the permission), the opening balance (a decimal string, base currency, at most 4
# decimals) and the reference of the owner of the agreement's balance breaks (D-144
# G-2). An agreement not listed is refused; malformed terms are an error.
config :veridian, :collateral_agreements, %{}

# Counts unicode codepoints, as SQL data layers do (Ash's recommended setting).
config :ash, default_string_length_count: :codepoints

# Oban (WP7, D-107, D-111): started only on the control-plane node (Veridian.Application).
# Its tables come from priv/repo/migrations/20261210120000_add_oban.exs. No plugins yet;
# testing: :manual is set in config/test.exs.
config :veridian, Oban,
  repo: Veridian.Repo,
  queues: [supply: 1],
  plugins: []

# Read by Veridian.Worker.Config (the test defaults apply in the test environment).
config :veridian, env: config_env()

# The control plane's local host and its Dispatcher group (Veridian.Application).
# start_group: false keeps the worker registry and DynamicSupervisor only (the test
# environment's default); true starts the group, the monitor and the local host
# agent, which needs a configured Repo. Values are the defaults the application uses.
config :veridian, :control_plane,
  start_group: false,
  max_workers: 4,
  heartbeat_interval: 1_000,
  heartbeat_timeout: 5_000,
  previous_run_grace: 30_000

# The Julia workers (Veridian.Worker.Port, docs/design/worker-wire.md), launched as
#   julia --startup-file=no --history-file=no --color=no --project=<project> <project>/bin/worker.jl
# with the environment VERIDIAN_BUILD, VERIDIAN_RESULT_DIR (absolute),
# JULIA_NUM_THREADS, and VERIDIAN_TEST_MODELS when test_models is true. Their stderr
# goes to a file in log_dir (VERIDIAN_WORKER_LOG_DIR, absolute).
#   julia:            the julia executable (a name on PATH, or a path)
#   julia_project:    the VeridianWorker package directory (VERIDIAN_JULIA_PROJECT).
#                     No default here: a path set at compile time is the build
#                     machine's. dev.exs sets it for development; the test
#                     environment's default comes from Veridian.Worker.Config;
#                     a release sets it at run time (config/runtime.exs).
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
  threads: 1,
  ready_timeout_ms: 120_000,
  test_models: false

# Environment-specific settings: config/<env>.exs, when that file exists (dev.exs
# sets the development julia_project; test.exs sets the test database).
env_config = Path.join(__DIR__, "#{config_env()}.exs")
if File.exists?(env_config), do: import_config(env_config)
