import Config

# The test database is devenv's postgres service (code-check.nix), reached over
# a unix socket (no TCP port, no password); devenv sets PGHOST and PGPORT.
# Pool settings follow the spike (docs/design/local-measurements.md): durable
# commits can stall for seconds under I/O pressure, so the pool must not shed
# load on a 50 ms queue target.
config :veridian, Veridian.Repo,
  socket_dir: System.get_env("PGHOST", "/tmp"),
  port: String.to_integer(System.get_env("PGPORT", "5432")),
  username: System.get_env("USER", "postgres"),
  database: "veridian_test",
  pool_size: 10,
  timeout: 300_000,
  queue_target: 60_000,
  queue_interval: 120_000

# Matches the Quint model's instance (calc_graph_fixed: MAX_ATTEMPTS = 2);
# production defaults to 3 (spec 02 config).
config :veridian, max_attempts: 2

config :logger, level: :warning

# Oban in manual testing mode: no queue runs; tests use Oban.Testing.perform_job/3.
config :veridian, Oban, testing: :manual

# The worker tests launch the scripted fake worker, so these values are only the
# defaults the default launch would use.
config :veridian, :worker,
  build: "veridian-worker-test",
  result_dir: Path.join(System.tmp_dir!(), "veridian-results-test"),
  test_models: true
