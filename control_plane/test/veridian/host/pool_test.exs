defmodule Veridian.Host.PoolTest do
  # Each test starts its own registry, worker supervisor, manual clock and pool.
  # Workers are test/support/fake_worker.exs processes; a test kills only the OS
  # processes of workers it started.
  use ExUnit.Case, async: false

  alias Veridian.Clock
  alias Veridian.Host.Pool
  alias Veridian.Test.ManualClock
  alias Veridian.Worker.Port, as: WorkerPort

  @build "pool-test-build"
  @start_timeout 60_000
  # Bound on waiting for a message from a real OS worker; not a sleep.
  @wait 10_000
  @fake_worker Path.expand("../../support/fake_worker.exs", __DIR__)

  # Sends a ready frame, then hangs until it is killed.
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

  # Halts at once, before any ready frame: every spawn is a failed start.
  @exit_script [%{"exit" => 3}]

  setup do
    n = System.unique_integer([:positive])
    registry = :"pool_test_registry_#{n}"
    supervisor = :"pool_test_supervisor_#{n}"
    start_supervised!({Registry, keys: :unique, name: registry})
    start_supervised!({DynamicSupervisor, strategy: :one_for_one, name: supervisor})
    {:ok, clock_pid} = ManualClock.start_link()

    %{
      clock_pid: clock_pid,
      clock: ManualClock.clock(clock_pid),
      registry: registry,
      supervisor: supervisor,
      host_id: "host-#{n}",
      owner: self()
    }
  end

  test "fills to max_workers and spawns nothing more", ctx do
    pool = start_pool(ctx, 3, @ready_script)

    # Worker refs are 0-based: the first worker of a host is "host/0".
    for n <- 0..2, do: assert_spawned(ctx, n)

    assert %{live: 3, max_workers: 3, refs: refs} = Pool.status(pool)
    assert refs == Enum.map(0..2, &worker_ref(ctx, &1))
    refute_received {:"$gen_cast", {:worker_spawned, _, _}}
  end

  test "workers/1 lists each live worker's ref and Port pid, without a call to any Port", ctx do
    pool = start_pool(ctx, 2, @ready_script)
    assert_spawned(ctx, 0)
    assert_spawned(ctx, 1)

    workers = pool |> Pool.workers() |> Enum.sort_by(& &1.ref)

    assert Enum.map(workers, & &1.ref) == [worker_ref(ctx, 0), worker_ref(ctx, 1)]
    assert Enum.map(workers, & &1.pid) == [port_of(ctx, pool, 0), port_of(ctx, pool, 1)]
  end

  test "a killed worker is replaced under a new ref", ctx do
    pool = start_pool(ctx, 2, @ready_script)
    assert_spawned(ctx, 0)
    assert_spawned(ctx, 1)

    # Both workers survive the start timeout, so their deaths are not failed starts.
    ManualClock.advance(ctx.clock_pid, @start_timeout)
    kill_port(ctx, pool, 0)

    assert_spawned(ctx, 2)
    assert %{live: 2, refs: refs} = Pool.status(pool)
    assert refs == [worker_ref(ctx, 1), worker_ref(ctx, 2)]
  end

  test "the count never exceeds max_workers while a killed Port has not stopped", ctx do
    pool = start_pool(ctx, 2, @ready_script)
    assert_spawned(ctx, 0)
    assert_spawned(ctx, 1)
    ManualClock.advance(ctx.clock_pid, @start_timeout)

    port = port_of(ctx, pool, 0)
    os = WorkerPort.os_pid(port)
    # Suspended, the Port cannot read its exit status, so it has not stopped.
    :sys.suspend(port)
    kill_os(os)

    assert %{live: 2} = Pool.status(pool)
    assert Process.alive?(port)
    assert alive_ports(ctx, pool) <= 2

    :sys.resume(port)
    await_down(port)

    assert_spawned(ctx, 2)
    assert %{live: 2} = Pool.status(pool)
    assert alive_ports(ctx, pool) <= 2
  end

  test "failed starts back off from 1 s doubling to 60 s and alert once at 5", ctx do
    pool = start_pool(ctx, 1, @exit_script)

    crash_cycle(ctx, pool, 1, 7)

    assert [{:start_failures, _, 5}] = collect_alerts()
  end

  test "a worker that survives the start timeout resets the backoff", ctx do
    pool = start_pool(ctx, 1, @ready_script)
    assert_spawned(ctx, 0)

    # Killed inside the start timeout: a failed start, so a 1 s backoff.
    kill_port(ctx, pool, 0)
    assert %{failures: 1, not_before: 1_000} = Pool.status(pool)

    ManualClock.advance(ctx.clock_pid, 1_000)
    assert_spawned(ctx, 1)

    # Survives the start timeout, then dies: replaced at once.
    ManualClock.advance(ctx.clock_pid, @start_timeout)
    kill_port(ctx, pool, 1)

    now = Clock.now_ms(ctx.clock)
    assert %{failures: 0, not_before: ^now} = Pool.status(pool)
    assert_spawned(ctx, 2)
  end

  test "fence stops every OS process and nothing is respawned", ctx do
    pool = start_pool(ctx, 2, @ready_script)
    assert_spawned(ctx, 0)
    assert_spawned(ctx, 1)

    ports = [port_of(ctx, pool, 0), port_of(ctx, pool, 1)]
    oses = Enum.map(ports, &WorkerPort.os_pid/1)
    pool_mon = Process.monitor(pool)

    assert :ok = Pool.fence(pool)
    assert_receive {:DOWN, ^pool_mon, :process, ^pool, :normal}, @wait

    # A Port stops only after its OS process has exited, so each DOWN means reaped.
    Enum.each(ports, &await_down/1)
    refute Enum.any?(oses, &os_alive?/1)
    refute_received {:"$gen_cast", {:worker_spawned, _, _}}
    assert [] = Registry.lookup(ctx.registry, worker_ref(ctx, 2))
  end

  # Helpers ----------------------------------------------------------------------

  defp start_pool(ctx, max, script) do
    opts = [
      host_id: ctx.host_id,
      max_workers: max,
      port_opts: port_opts(ctx, script),
      registry: ctx.registry,
      supervisor: ctx.supervisor,
      monitor: ctx.owner,
      clock: ctx.clock,
      alert: fn event -> send(ctx.owner, {:alert, event}) end
    ]

    start_supervised!({Pool, opts})
  end

  defp port_opts(ctx, script) do
    [
      dispatcher: ctx.owner,
      build: @build,
      executable: System.find_executable("elixir"),
      args: ["-pa", jason_ebin(), @fake_worker],
      env: [{"FAKE_WORKER_SCRIPT", Jason.encode!(script)}],
      worker_start_timeout_ms: @start_timeout
    ]
  end

  defp jason_ebin, do: Path.dirname(List.to_string(:code.which(Jason)))

  defp worker_ref(ctx, n), do: "#{ctx.host_id}/#{n}"

  defp assert_spawned(ctx, n) do
    host = ctx.host_id
    ref = worker_ref(ctx, n)
    assert_receive {:"$gen_cast", {:worker_spawned, ^host, ^ref}}, @wait
  end

  # The cast precedes the spawn, so a status call (answered after the spawn) makes
  # the worker's registration visible.
  defp port_of(ctx, pool, n) do
    _ = Pool.status(pool)
    [{port, _}] = Registry.lookup(ctx.registry, worker_ref(ctx, n))
    port
  end

  defp kill_port(ctx, pool, n) do
    port = port_of(ctx, pool, n)
    kill_os(WorkerPort.os_pid(port))
    await_down(port)
  end

  defp await_down(pid) do
    mon = Process.monitor(pid)
    assert_receive {:DOWN, ^mon, :process, ^pid, _reason}, @wait
  end

  defp alive_ports(ctx, pool) do
    %{refs: refs} = Pool.status(pool)

    Enum.count(refs, fn ref ->
      case Registry.lookup(ctx.registry, ref) do
        [{port, _}] -> Process.alive?(port)
        [] -> false
      end
    end)
  end

  # One failed start: the attempt's worker dies at once, the status is read after
  # the pool handled its DOWN, and the next spawn is due at the backoff deadline.
  defp crash_cycle(ctx, pool, attempt, last) do
    # `attempt` counts the failures (1-based); the worker of attempt k is ref k - 1.
    assert_spawned(ctx, attempt - 1)
    port = port_of(ctx, pool, attempt - 1)
    await_down(port)

    st = Pool.status(pool)
    delay = min(1_000 * Integer.pow(2, attempt - 1), 60_000)
    assert %{failures: ^attempt, live: 0} = st
    assert st.not_before == Clock.now_ms(ctx.clock) + delay
    assert [{deadline, _pid, :fill}] = ManualClock.pending(ctx.clock_pid)
    assert deadline == st.not_before

    unless attempt == last do
      ManualClock.advance(ctx.clock_pid, delay - 1)
      _ = Pool.status(pool)
      refute_received {:"$gen_cast", {:worker_spawned, _, _}}

      ManualClock.advance(ctx.clock_pid, 1)
      crash_cycle(ctx, pool, attempt + 1, last)
    end
  end

  defp collect_alerts do
    receive do
      {:alert, event} -> [event | collect_alerts()]
    after
      0 -> []
    end
  end

  defp kill_os(os_pid) do
    {_out, 0} = System.cmd("kill", ["-KILL", Integer.to_string(os_pid)], stderr_to_stdout: true)
  end

  defp os_alive?(os_pid) do
    {_out, status} = System.cmd("kill", ["-0", Integer.to_string(os_pid)], stderr_to_stdout: true)
    status == 0
  end
end
