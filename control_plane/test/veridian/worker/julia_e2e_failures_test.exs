defmodule Veridian.Worker.JuliaE2EFailuresTest do
  @moduledoc """
  Failures of a real Julia worker, end to end (docs/design/worker-wire.md, sections
  4, 6, 8 and 11): a protocol error in either direction, a start timeout, the loss
  of a host's heartbeat, and the memory limit.

  The real Port, Pool or host (Group, Monitor, Host.Agent) and a real Dispatcher on
  the database run. The OS processes are the ones these tests started; they are
  stopped when each test ends. Every wait is a message or a bounded poll. The
  helpers are in `Veridian.Test.JuliaE2E` (test/support).

  Run these through `veridian-test` (see `Veridian.Worker.JuliaE2ETest`).
  """
  use Veridian.DataCase, async: false

  @moduletag :julia
  @moduletag timeout: 300_000

  import Veridian.Test.JuliaE2E

  alias Veridian.{Dispatcher, Id}
  alias Veridian.Host.{Agent, MemoryWatch, Monitor, Pool}
  alias Veridian.Worker.{Group, Port, PortTransport, StderrLog}

  @long 60_000

  setup do
    worker_dirs()
  end

  # Protocol errors -------------------------------------------------------------

  test "a malformed frame from the worker is a protocol error: the running work item is counted, the OS process dies, the stderr is kept",
       %{dir: dir} do
    [g] = pending_calc_nodes(100, 1)
    {d, proxy} = start_dispatcher(bundle_size: 1)
    ref = new_ref(:garble)
    pid = ready_worker(proxy, ref)
    os_pid = Port.os_pid(pid)
    assert is_integer(os_pid)

    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{g, 0, spec("test:garble")}])

    assert_receive {:wire, {:worker_exited, ^ref, "protocol error"}}, @long
    refute_receive {:wire, {:worker_exited, ^ref, _}}, 300
    # The started frame came before the garbage: the job was running.
    assert_received {:wire, {:report_started, ^ref, _work_item}}
    assert poll(fn -> not os_alive?(os_pid) end), "worker OS process #{os_pid} still alive"

    # Counted and requeued as for a crash: computing again, attempts 2, one queued.
    assert poll(fn -> db_calc_node(g).status == :computing and queued_work_items(d) == 1 end),
           "after the protocol error: calculation node #{inspect(Map.take(db_calc_node(g), [:status, :attempts]))}, " <>
             "work items #{inspect(core(d).work_items)}"

    assert db_calc_node(g).attempts == 2

    # A kept stderr file (only a clean recycle removes it) holds the job's line.
    log = StderrLog.path(Path.join(dir, "logs"), ref)
    assert File.read!(log) =~ "garbling the wire on purpose"
    assert Process.alive?(d)
  end

  test "an invalid frame sent to the worker makes it exit 3" do
    {d, proxy} = start_dispatcher(bundle_size: 1)
    ref = new_ref(:bad_inbound)
    pid = ready_worker(proxy, ref)
    os_pid = Port.os_pid(pid)
    assert is_integer(os_pid)
    %{port: port} = :sys.get_state(pid)

    # The Port's {:packet, 4} framing adds the length; the body is not JSON.
    assert :erlang.port_command(port, "not json")

    assert_receive {:wire, {:worker_exited, ^ref, "exit 3"}}, @long
    refute_receive {:wire, {:worker_exited, ^ref, _}}, 300
    assert poll(fn -> not os_alive?(os_pid) end), "worker OS process #{os_pid} still alive"
    assert no_work_items?(d)
    assert Process.alive?(d)
  end

  # Start timeout ---------------------------------------------------------------

  test "a worker with no ready within its start timeout is killed: nothing is counted" do
    [t] = pending_calc_nodes(110, 1)
    {d, proxy} = start_dispatcher(bundle_size: 1, proxy_order: :cast_first)
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{t, 0, spec("test:echo")}])

    ref = new_ref(:start_timeout)
    pid = start_julia_worker(proxy, ref, worker_start_timeout_ms: 1)
    mon = Process.monitor(pid)

    assert_receive {:wire, {:worker_exited, ^ref, "start timeout"}}, @long
    refute_receive {:wire, {:worker_exited, ^ref, _}}, 300

    # The Port stops only after its OS process has exited (it kills, then reaps it),
    # so this DOWN means the process is dead. The reason is :noproc when the Port had
    # already stopped before the monitor was set up.
    assert_receive {:DOWN, ^mon, :process, ^pid, reason}, @long
    assert reason in [:normal, :noproc, {:shutdown, :start_timeout}]

    # Nothing was counted: the worker never became idle, so no bundle reached it.
    assert poll(fn -> lifecycle(d, ref) == :stopped end)
    refute_received {:wire, {:worker_ready, ^ref, _handshake}}
    refute_received {:wire, {:report_started, ^ref, _}}
    assert queued_work_items(d) == 1
    assert db_calc_node(t).status == :computing
    assert db_calc_node(t).attempts == 1
    assert Process.alive?(d)
  end

  test "the host Pool counts a worker killed by its start timeout as a failed start, and replaces it after the backoff" do
    [t] = pending_calc_nodes(120, 1)
    {d, proxy} = start_dispatcher(bundle_size: 1, proxy_order: :cast_first)
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{t, 0, spec("test:echo")}])

    n = System.unique_integer([:positive])
    host = "e2e-host-#{n}"
    registry = :"e2e_pool_registry_#{n}"
    supervisor = :"e2e_pool_sup_#{n}"
    start_supervised!({Registry, keys: :unique, name: registry})
    start_supervised!({DynamicSupervisor, strategy: :one_for_one, name: supervisor})

    # `monitor: self()`: the pool casts each spawn to the test, so the replacement is
    # a message.
    pool =
      start_supervised!(
        {Pool,
         host_id: host,
         max_workers: 1,
         monitor: self(),
         port_opts: [dispatcher: proxy, worker_start_timeout_ms: 1],
         registry: registry,
         supervisor: supervisor}
      )

    ref1 = host <> "/0"
    ref2 = host <> "/1"
    assert_receive {:"$gen_cast", {:worker_spawned, ^host, ^ref1}}, @long
    assert_receive {:wire, {:worker_exited, ^ref1, "start timeout"}}, @long

    # A start timeout is a failed start: the pool backs off (1 s) before it spawns
    # the replacement. Without the failed start the replacement would come at once.
    assert poll(fn -> Pool.status(pool).failures >= 1 end),
           "pool status after the start timeout: #{inspect(Pool.status(pool))}"

    assert_receive {:"$gen_cast", {:worker_spawned, ^host, ^ref2}}, @long
    assert poll(fn -> lifecycle(d, ref1) == :stopped end)

    # Nothing was counted to the work item, which is still queued and never started.
    refute_received {:wire, {:report_started, _, _}}
    assert queued_work_items(d) == 1
    assert db_calc_node(t).attempts == 1
    assert Process.alive?(d)
  end

  # Heartbeat loss --------------------------------------------------------------

  test "a host whose heartbeat is lost: the running work item is counted, the others requeued uncounted, the Julia process dies, late reports are ignored, and the host rejoins under a new id" do
    [h, e] = pending_calc_nodes(130, 2)
    n = System.unique_integer([:positive])
    dispatcher = :"e2e_dispatcher_#{n}"
    registry = :"e2e_registry_#{n}"
    supervisor = :"e2e_worker_sup_#{n}"
    monitor = :"e2e_monitor_#{n}"
    agent = :"e2e_agent_#{n}"
    pool = :"e2e_pool_#{n}"
    test = self()

    # The application's pieces: the Group (Dispatcher, registry, worker supervisor).
    # The proxy casts first, so a snapshot after a forwarded message sees its effect.
    proxy = start_proxy(dispatcher, test, :cast_first)

    start_supervised!(
      {Group,
       dispatcher: [
         name: dispatcher,
         mode: :auto,
         bundle_size: 2,
         work_queue_capacity: 10,
         transport: {PortTransport, %{registry: registry}},
         validate_spec: &Veridian.Worker.Wire.validate_spec/1,
         on_settled: fn event -> send(test, {:settled, event}) end
       ],
       registry: registry,
       supervisor: supervisor}
    )

    # Short heartbeats on the real clock: silence is 600 ms, checked every 100 ms.
    # The fence reaches the agent by cast; the test hears of it first.
    start_supervised!(
      {Monitor,
       name: monitor,
       dispatcher: dispatcher,
       heartbeat_interval: 100,
       heartbeat_timeout: 600,
       on_fence: fn id ->
         send(test, {:fenced, id})
         Agent.fence_ordered(agent, id)
       end}
    )

    start_supervised!(
      {Agent,
       name: agent,
       monitor: monitor,
       max_workers: 1,
       port_opts: [dispatcher: proxy, worker_start_timeout_ms: ready()],
       pool_name: pool,
       registry: registry,
       supervisor: supervisor,
       heartbeat_interval: 100}
    )

    host1 = Agent.host_id(agent)
    ref1 = host1 <> "/0"
    assert_receive {:wire, {:worker_ready, ^ref1, _handshake}}, ready()

    # The bundle runs its jobs in order: the hang starts, the echo waits behind it.
    assert {:ok, [:ok, :ok]} =
             Dispatcher.enqueue(dispatcher, [
               {h, 0, spec("test:hang")},
               {e, 0, spec("test:echo")}
             ])

    assert_receive {:wire, {:report_started, ^ref1, work_item}}, @long

    %{pid: worker_pid} = Enum.find(Pool.workers(pool), &(&1.ref == ref1))
    os_pid = Port.os_pid(worker_pid)
    assert is_integer(os_pid)

    # Suspend the heartbeat of this host (the only one it has: the host's own
    # supervisor, reached through the agent).
    %{sup: sup} = :sys.get_state(agent)
    {:heartbeat, heartbeat, _, _} = List.keyfind(Supervisor.which_children(sup), :heartbeat, 0)
    :sys.suspend(heartbeat)

    assert_receive {:fenced, ^host1}, 10_000

    # The monitor's cast (the loss) reached the Dispatcher before this message; the
    # snapshot is a call, so it runs after the loss is handled. The running work item is
    # counted; the echo, held but not started, is requeued uncounted.
    _ = Dispatcher.snapshot(dispatcher)
    assert db_calc_node(h).attempts == 2
    assert db_calc_node(e).attempts == 1
    assert queued_work_items(dispatcher) == 2
    assert db_calc_node(h).status == :computing

    # A late report from the lost worker, for the work item it held, is ignored.
    late = Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "late-report"))
    Dispatcher.report_success(dispatcher, ref1, work_item, "file:///late", late)
    _ = Dispatcher.snapshot(dispatcher)
    assert db_calc_node(h).status == :computing
    assert db_calc_node(h).attempts == 2
    assert queued_work_items(dispatcher) == 2

    # The fence stops the worker's OS process; its exit is reported too, and the
    # Dispatcher ignores it (the worker is already gone).
    assert poll(fn -> not os_alive?(os_pid) end), "worker OS process #{os_pid} still alive"
    assert lifecycle(dispatcher, ref1) == :stopped
    assert db_calc_node(h).attempts == 2
    assert queued_work_items(dispatcher) == 2

    # The host rejoins as a new incarnation: a new id, serving; the old one is gone.
    assert poll(fn -> rejoined_host(agent, monitor, host1) != nil end),
           "no rejoin: agent #{inspect(Agent.host_id(agent))}, hosts #{inspect(Monitor.snapshot(monitor))}"

    host2 = rejoined_host(agent, monitor, host1)
    assert host2 != host1
    assert %{presence: :gone} = Monitor.snapshot(monitor)[host1]
    assert %{presence: :serving} = Monitor.snapshot(monitor)[host2]
  end

  defp rejoined_host(agent, monitor, lost) do
    id = Agent.host_id(agent)

    case Monitor.snapshot(monitor)[id] do
      %{presence: :serving} when id != lost -> id
      _ -> nil
    end
  end

  # Memory limit ----------------------------------------------------------------

  defp cmdline(os_pid) do
    case File.read("/proc/#{os_pid}/cmdline") do
      {:ok, bytes} -> String.replace(bytes, <<0>>, " ")
      _ -> ""
    end
  end

  test "a worker over the memory limit is killed and reported as memory limit (Julia accepts --heap-size-hint)",
       %{dir: dir} do
    # A 64 MB limit: an idle Julia worker is far above it. The launch's heap hint is
    # 80% of the limit (51 MB), and the watch samples every 500 ms. Both are read when
    # the worker and the watch start, so they are set before either.
    prev = Application.get_env(:veridian, :worker)

    Application.put_env(
      :veridian,
      :worker,
      Keyword.merge(prev, worker_memory_limit_mb: 64, memory_sample_interval_ms: 3_000)
    )

    on_exit(fn -> Application.put_env(:veridian, :worker, prev) end)

    n = System.unique_integer([:positive])
    host = "e2e-mem-#{n}"
    registry = :"e2e_mem_registry_#{n}"
    supervisor = :"e2e_mem_sup_#{n}"
    pool_name = :"e2e_mem_pool_#{n}"
    start_supervised!({Registry, keys: :unique, name: registry})
    start_supervised!({DynamicSupervisor, strategy: :one_for_one, name: supervisor})
    {_d, proxy} = start_dispatcher(bundle_size: 1)

    start_supervised!(
      {Pool,
       name: pool_name,
       host_id: host,
       max_workers: 1,
       port_opts: [dispatcher: proxy, worker_start_timeout_ms: ready()],
       registry: registry,
       supervisor: supervisor}
    )

    # The watch of the host, as the host supervisor starts it (the default limit and
    # interval of the worker configuration).
    start_supervised!({MemoryWatch, pool: pool_name, log_dir: Path.join(dir, "logs")})

    ref = host <> "/0"
    %{pid: worker_pid} = Enum.find(Pool.workers(pool_name), &(&1.ref == ref))
    os_pid = Port.os_pid(worker_pid)
    assert is_integer(os_pid)

    # The launch carries the heap hint of 80% of the limit. The child is forked before
    # it execs Julia, so its command line is the BEAM's until the exec: poll for it
    # (bounded). Julia then starts with the hint, and is alive long enough for the watch
    # to kill it (an exit at start would be reported as "exit n", not "memory limit").
    assert poll(fn -> cmdline(os_pid) =~ "worker.jl" end), "no worker command line"
    assert cmdline(os_pid) =~ "--heap-size-hint=51M"

    assert_receive {:wire, {:worker_exited, ^ref, "memory limit"}}, @long
    assert poll(fn -> not os_alive?(os_pid) end), "worker OS process #{os_pid} still alive"
  end
end
