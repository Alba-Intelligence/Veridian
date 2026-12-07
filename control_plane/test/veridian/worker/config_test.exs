defmodule Veridian.Worker.ConfigTest do
  # Pure: the worker environment and the test flag are passed in, so no
  # application environment is read or mutated.
  use ExUnit.Case, async: true

  alias Veridian.Worker.Config

  @app_env [
    julia_project: "/app/julia",
    build: "app-build",
    result_dir: "/app/results",
    log_dir: "/app/logs"
  ]

  test "an explicit option wins over the application environment" do
    opts = [julia_project: "/opt/p", build: "opt-build", result_dir: "/opt/r", log_dir: "/opt/l"]

    assert Config.fetch!(opts, @app_env, false) == %{
             julia_project: "/opt/p",
             build: "opt-build",
             result_dir: "/opt/r",
             log_dir: "/opt/l"
           }
  end

  test "the application environment is used when no option is given" do
    assert Config.fetch!([], @app_env, false) == %{
             julia_project: "/app/julia",
             build: "app-build",
             result_dir: "/app/results",
             log_dir: "/app/logs"
           }
  end

  test "options and the application environment combine key by key" do
    assert Config.fetch!([build: "opt-build"], @app_env, false) == %{
             julia_project: "/app/julia",
             build: "opt-build",
             result_dir: "/app/results",
             log_dir: "/app/logs"
           }
  end

  test "a nil option counts as not given" do
    assert Config.fetch!([build: nil], @app_env, false).build == "app-build"
  end

  test "a missing build outside the test environment raises, naming the key and the variable" do
    env = Keyword.delete(@app_env, :build)

    assert_raise ArgumentError, ~r/:build.*VERIDIAN_BUILD/s, fn ->
      Config.fetch!([], env, false)
    end
  end

  test "a missing result_dir outside the test environment raises, naming the key and the variable" do
    env = Keyword.delete(@app_env, :result_dir)

    assert_raise ArgumentError, ~r/:result_dir.*VERIDIAN_RESULT_DIR/s, fn ->
      Config.fetch!([], env, false)
    end
  end

  test "a missing log_dir outside the test environment raises, naming the key and the variable" do
    env = Keyword.delete(@app_env, :log_dir)

    assert_raise ArgumentError, ~r/:log_dir.*VERIDIAN_WORKER_LOG_DIR/s, fn ->
      Config.fetch!([], env, false)
    end
  end

  test "a missing julia_project outside the test environment raises, naming the key and the variable" do
    env = Keyword.delete(@app_env, :julia_project)

    assert_raise ArgumentError, ~r/:julia_project.*VERIDIAN_JULIA_PROJECT/s, fn ->
      Config.fetch!([], env, false)
    end
  end

  test "the test environment keeps the defaults when nothing is configured" do
    config = Config.fetch!([], [], true)

    assert String.ends_with?(config.julia_project, "julia/VeridianWorker")
    assert File.dir?(config.julia_project)
    assert config.build == "veridian-worker-test"
    assert config.result_dir == Path.join(System.tmp_dir!(), "veridian-results-test")

    assert config.log_dir ==
             Path.join(
               System.tmp_dir!(),
               "veridian-worker-logs-#{System.get_env("USER") || "user"}"
             )
  end

  test "the test environment still prefers configured values over the defaults" do
    assert Config.fetch!([], [build: "configured"], true).build == "configured"
  end

  # config.exs is read for each environment: a compile-time path (the build
  # machine's checkout) must not be the default of a release.
  @config_file Path.expand("../../../config/config.exs", __DIR__)

  defp worker_config(env) do
    Elixir.Config.Reader.read!(@config_file, env: env)[:veridian][:worker]
  end

  test "the julia_project default exists in dev (the test environment's default comes from Worker.Config)" do
    assert is_binary(worker_config(:dev)[:julia_project])
  end

  test "the julia_project default does not exist in prod: a release needs VERIDIAN_JULIA_PROJECT" do
    refute Keyword.has_key?(worker_config(:prod), :julia_project)
  end
end
