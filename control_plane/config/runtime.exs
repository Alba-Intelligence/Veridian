import Config

# The worker launch settings from the environment (Veridian.Worker.Config). Each is
# set only when its variable is set; otherwise config.exs, the test defaults or an
# explicit option applies.
worker_from_env =
  for {key, var} <- [
        julia_project: "VERIDIAN_JULIA_PROJECT",
        build: "VERIDIAN_BUILD",
        result_dir: "VERIDIAN_RESULT_DIR",
        log_dir: "VERIDIAN_WORKER_LOG_DIR"
      ],
      value = System.get_env(var),
      do: {key, value}

if worker_from_env != [], do: config(:veridian, :worker, worker_from_env)
