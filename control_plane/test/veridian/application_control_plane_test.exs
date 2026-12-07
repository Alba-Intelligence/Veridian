defmodule Veridian.ApplicationControlPlaneTest do
  # The application with `start_group: true`: the Dispatcher group, the monitor and
  # the local host agent start in that order, and the host's fake workers register.
  # The test restarts the application with its own settings and puts the old ones
  # back afterwards. It kills only the Dispatcher and the worker Ports it found.
  use ExUnit.Case, async: false

  alias Veridian.Dispatcher
  alias Veridian.Host.Agent

  @build "app-control-plane-build"
  @start_timeout 60_000
  # Bound on waiting for a message from a real OS process; not a sleep.
  @wait 10_000
  @fake_worker Path.expand("../support/fake_worker.exs", __DIR__)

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

    Application.stop(:veridian)

    Application.put_env(:veridian, :control_plane,
      start_group: true,
      max_workers: 2,
      heartbeat_interval: 1_000,
      heartbeat_timeout: 5_000,
      worker_command: [
        executable: System.find_executable("elixir"),
        args: ["-pa", Path.dirname(List.to_string(:code.which(Jason))), @fake_worker],
        env: [{"FAKE_WORKER_SCRIPT", Jason.encode!(@ready_script)}],
        build: @build,
        worker_start_timeout_ms: @start_timeout
      ]
    )

    {:ok, _} = Application.ensure_all_started(:veridian)

    on_exit(fn ->
      Application.stop(:veridian)
      Application.put_env(:veridian, :control_plane, original)
      {:ok, _} = Application.ensure_all_started(:veridian)
    end)

    :ok
  end

  test "the local host's workers register with the Dispatcher" do
    host_id = Agent.host_id(Veridian.Host.Agent)
    refs = ["#{host_id}/1", "#{host_id}/2"]

    for ref <- refs, do: sync_port(ref)

    assert registered(host_id) == refs
  end

  test "killing the Dispatcher recovers it, and the host runs new workers" do
    host_id = Agent.host_id(Veridian.Host.Agent)
    old_refs = ["#{host_id}/1", "#{host_id}/2"]
    for ref <- old_refs, do: sync_port(ref)

    old_dispatcher = Process.whereis(Veridian.Dispatcher)
    old_ports = for ref <- old_refs, do: port_pid(ref)
    port_monitors = for pid <- old_ports, do: Process.monitor(pid)

    Process.exit(old_dispatcher, :kill)

    # The group stops every Port before it restarts the Dispatcher.
    for mon <- port_monitors, do: assert_receive({:DOWN, ^mon, :process, _, _}, @wait)

    new_dispatcher = eventually(fn -> pid_if_new(old_dispatcher) end)
    assert is_pid(new_dispatcher)
    assert Dispatcher.snapshot(Veridian.Dispatcher).core.workers == %{}

    # The host replaces its workers under new refs; they register with the new Dispatcher.
    new_refs = ["#{host_id}/3", "#{host_id}/4"]
    eventually(fn -> if registered(host_id) == new_refs, do: {:ok, true}, else: :retry end)

    assert registered(host_id) == new_refs
    assert Enum.all?(new_refs, &(&1 not in old_refs))
  end

  test "a lost host is still lost after the monitor restarts" do
    old = Process.whereis(Veridian.Host.Monitor)
    gone = :sys.get_state(old).gone
    :ets.insert(gone, {"lost-host", System.monotonic_time(:millisecond)})

    mon = Process.monitor(old)
    Process.exit(old, :kill)
    assert_receive {:DOWN, ^mon, :process, _, _}, @wait

    new =
      eventually(fn ->
        case Process.whereis(Veridian.Host.Monitor) do
          pid when is_pid(pid) and pid != old -> {:ok, pid}
          _ -> :retry
        end
      end)

    assert %{"lost-host" => %{presence: :gone}} = Veridian.Host.Monitor.snapshot(new)
  end

  # Waits until the Port for `ref` has run its registration: a sync call to the
  # Port answers after its continue, so its cast to the Dispatcher was sent.
  defp sync_port(ref) do
    eventually(fn ->
      case port_pid(ref) do
        nil -> :retry
        pid -> {:ok, :sys.get_state(pid)}
      end
    end)
  end

  defp port_pid(ref) do
    case Registry.lookup(Veridian.Worker.Registry, ref) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  defp registered(host_id) do
    Veridian.Dispatcher
    |> Dispatcher.snapshot()
    |> Map.fetch!(:core)
    |> Map.fetch!(:workers)
    |> Enum.filter(fn {ref, wk} ->
      String.starts_with?(ref, host_id <> "/") and wk.lifecycle != :stopped
    end)
    |> Enum.map(fn {ref, _wk} -> ref end)
    |> Enum.sort()
  end

  defp pid_if_new(old) do
    case Process.whereis(Veridian.Dispatcher) do
      pid when is_pid(pid) and pid != old -> {:ok, pid}
      _ -> :retry
    end
  end

  # Bounded polling: a supervisor restart and a pool backoff have no message to
  # wait for. The bound is 10 s; the loop is a retry, not a timed guess.
  defp eventually(fun, tries \\ 500) do
    case fun.() do
      {:ok, value} ->
        value

      :retry when tries > 0 ->
        Process.sleep(20)
        eventually(fun, tries - 1)

      :retry ->
        flunk("condition not met within the bound")
    end
  end
end
