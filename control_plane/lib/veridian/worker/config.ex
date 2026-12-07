defmodule Veridian.Worker.Config do
  @moduledoc """
  The launch configuration of a Julia worker: the VeridianWorker package
  directory, the build identifier the worker must report, the directory the
  worker writes results to, and the directory of the worker's stderr files
  (`Veridian.Worker.StderrLog`).

  Sources, in priority order, for each key:

    1. the explicit options (`:julia_project`, `:build`, `:result_dir`; a `nil`
       counts as not given),
    2. the `:veridian, :worker` application environment, which
       `config/runtime.exs` fills from `VERIDIAN_JULIA_PROJECT`, `VERIDIAN_BUILD`,
       `VERIDIAN_RESULT_DIR` and `VERIDIAN_WORKER_LOG_DIR` when they are set,
    3. in the test environment only, the test defaults.

  Outside the test environment a key with no value raises `ArgumentError`, naming
  the key and the environment variable that sets it. The worker environment and
  the test flag are arguments, so the function reads no global state when they are
  given.
  """

  @keys [:julia_project, :build, :result_dir, :log_dir]

  @env_vars %{
    julia_project: "VERIDIAN_JULIA_PROJECT",
    build: "VERIDIAN_BUILD",
    result_dir: "VERIDIAN_RESULT_DIR",
    log_dir: "VERIDIAN_WORKER_LOG_DIR"
  }

  @default_project Path.expand("../../../../julia/VeridianWorker", __DIR__)

  @doc """
  Resolves the launch configuration. Returns
  `%{julia_project:, build:, result_dir:, log_dir:}`.

    * `opts`: explicit options (keyword list).
    * `worker_env`: the `:veridian, :worker` application environment.
    * `test?`: whether the test defaults apply to a missing value. It defaults to
      `Application.get_env(:veridian, :env) == :test`.
  """
  @spec fetch!(keyword(), keyword(), boolean()) :: %{
          julia_project: String.t(),
          build: String.t(),
          result_dir: String.t(),
          log_dir: String.t()
        }
  def fetch!(
        opts \\ [],
        worker_env \\ Application.get_env(:veridian, :worker, []),
        test? \\ Application.get_env(:veridian, :env) == :test
      ) do
    Map.new(@keys, fn key ->
      value =
        Keyword.get(opts, key) || Keyword.get(worker_env, key) || test_default(key, test?)

      case value do
        nil -> raise ArgumentError, missing_message(key)
        value -> {key, value}
      end
    end)
  end

  defp test_default(_key, false), do: nil
  defp test_default(:julia_project, true), do: @default_project
  defp test_default(:build, true), do: "veridian-worker-test"

  defp test_default(:result_dir, true),
    do: Path.join(System.tmp_dir!(), "veridian-results-test")

  # Per user, so that one user's directory is never another's (LogDir refuses a
  # directory this user does not own).
  defp test_default(:log_dir, true),
    do: Path.join(System.tmp_dir!(), "veridian-worker-logs-#{user_name()}")

  defp user_name, do: System.get_env("USER") || "user"

  @doc """
  The worker memory limit in MB, from `:worker_memory_limit_mb` (default 16384, D-102).
  """
  @spec memory_limit_mb(keyword()) :: pos_integer()
  def memory_limit_mb(worker_env \\ Application.get_env(:veridian, :worker, [])),
    do: Keyword.get(worker_env, :worker_memory_limit_mb, 16_384)

  @doc """
  How often each host samples its workers' memory, in ms, from
  `:memory_sample_interval_ms` (default 1000).
  """
  @spec memory_sample_interval_ms(keyword()) :: pos_integer()
  def memory_sample_interval_ms(worker_env \\ Application.get_env(:veridian, :worker, [])),
    do: Keyword.get(worker_env, :memory_sample_interval_ms, 1_000)

  @doc """
  The size in bytes past which a worker's stderr file is cut, from
  `:stderr_max_bytes` (default 16 MiB).
  """
  @spec stderr_max_bytes(keyword()) :: pos_integer()
  def stderr_max_bytes(worker_env \\ Application.get_env(:veridian, :worker, [])),
    do: Keyword.get(worker_env, :stderr_max_bytes, 16 * 1024 * 1024)

  @doc "The bytes a cut stderr file keeps, from `:stderr_keep_bytes` (default 8 KiB)."
  @spec stderr_keep_bytes(keyword()) :: pos_integer()
  def stderr_keep_bytes(worker_env \\ Application.get_env(:veridian, :worker, [])),
    do: Keyword.get(worker_env, :stderr_keep_bytes, 8192)

  defp missing_message(key) do
    "worker config #{inspect(key)} is not set: set config :veridian, :worker, " <>
      "#{key}: ... or the #{@env_vars[key]} environment variable"
  end
end
