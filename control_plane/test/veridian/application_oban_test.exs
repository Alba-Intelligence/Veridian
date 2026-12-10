defmodule Veridian.ApplicationObanTest do
  # Oban runs on the control-plane node only (D-111): a host-role start has no Oban
  # process, the control-plane role has one. Restarts the application with its own
  # settings and restores the old ones afterwards (as ApplicationControlPlaneTest).
  use ExUnit.Case, async: false

  @fake_worker Path.expand("../support/fake_worker.exs", __DIR__)
  @build "app-oban-build"

  @ready_script [
    %{
      "send" => %{
        "v" => 1,
        "type" => "ready",
        "build" => @build,
        "julia" => "fake",
        "threads" => 1,
        "models" => []
      }
    },
    %{"hang" => true}
  ]

  setup do
    original = Application.get_env(:veridian, :control_plane)
    on_exit(fn -> restore(original) end)
    :ok
  end

  test "a host-role start has no Oban process" do
    start_with(start_group: false)

    assert Oban.whereis(Oban) == nil
  end

  test "the control-plane role starts Oban" do
    start_with(
      start_group: true,
      max_workers: 1,
      heartbeat_interval: 1_000,
      heartbeat_timeout: 5_000,
      worker_command: [
        executable: System.find_executable("elixir"),
        args: ["-pa", Path.dirname(List.to_string(:code.which(Jason))), @fake_worker],
        env: [{"FAKE_WORKER_SCRIPT", Jason.encode!(@ready_script)}],
        build: @build,
        worker_start_timeout_ms: 60_000
      ]
    )

    assert is_pid(Oban.whereis(Oban))
  end

  defp start_with(settings) do
    Application.stop(:veridian)
    Application.put_env(:veridian, :control_plane, settings)
    {:ok, _} = Application.ensure_all_started(:veridian)
  end

  defp restore(original) do
    Application.stop(:veridian)
    Application.put_env(:veridian, :control_plane, original)
    {:ok, _} = Application.ensure_all_started(:veridian)
  end
end
