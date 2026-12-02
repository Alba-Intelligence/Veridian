defmodule Veridian.Worker.JuliaE2ETest do
  @moduledoc """
  The worker link end to end: a real Julia worker (bin/worker.jl, with the test
  models registered), the real Port process, the real PortTransport and a real
  Dispatcher on the database (docs/design/worker-wire.md).

  Each test starts its own worker, with a fresh result directory, and stops its
  OS processes in `on_exit`. Every wait is a bounded poll.

  Run these through `veridian-test`, not a bare `mix test`: after the Julia sources
  change, each worker precompiles the VeridianWorker package while it boots, which
  can exceed the ready timeout. `veridian-test` instantiates and precompiles the
  package first.
  """
  use Veridian.DataCase, async: false

  @moduletag :julia
  # Every wait is bounded by poll/2 (up to 120 s for a worker start); the test
  # timeout sits above those bounds so that a failing poll reports its state.
  @moduletag timeout: 300_000

  alias Veridian.{Dispatcher, Id, Ledger}
  alias Veridian.Store.Node
  alias Veridian.Worker.{Port, PortTransport}

  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @registry Veridian.Worker.Registry
  @handle %{registry: @registry}
  @long 60_000
  @ready 120_000

  # Helpers: identifiers, pending nodes, job recipes ----------------------------

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "e2e-#{n}"))

  defp model(name), do: Id.new!(:model_code, :sha256_v1, :crypto.hash(:sha256, name))

  # Creates pending nodes `from..from+count-1`, each bound to its own calc id.
  defp pending_nodes(from, count) do
    req = Ecto.UUID.generate()
    steps = for i <- from..(from + count - 1), do: {Ecto.UUID.generate(), i}
    {:ok, :ok} = Ledger.submit(req, Map.new(steps, fn {s, _} -> {s, []} end))
    Enum.each(steps, fn {s, i} -> {:ok, :created} = Ledger.bind(s, calc(i), @as_of) end)
    for i <- from..(from + count - 1), do: calc(i)
  end

  defp db_node(calc_id), do: Enum.find(Ash.read!(Node), &(&1.calc_digest == calc_id.digest))

  defp spec(model_name, inputs \\ []) do
    %{model: model(model_name), as_of: @as_of, inputs: inputs, prerequisites: []}
  end

  # An input is a real file under the test's directory, with its content id.
  defp input_file(dir, name, bytes) do
    path = Path.join(dir, name)
    File.write!(path, bytes)

    %{
      name: name,
      content_id: Id.new!(:content, :sha256_v1, :crypto.hash(:sha256, bytes)),
      ref: "file://" <> path
    }
  end

  defp result_path(result_dir, node) do
    hex = Base.encode16(node.result_digest, case: :lower)
    Path.join([result_dir, "sha256_v1", hex])
  end

  # Polling (bounded): `fun` is tried every 50 ms until it holds or `timeout_ms` passes.
  defp poll(fun, timeout_ms \\ @long) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    poll_until(fun, deadline)
  end

  defp poll_until(fun, deadline) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        Process.sleep(50)
        poll_until(fun, deadline)
    end
  end

  # The state of the Dispatcher's core, and of one worker in it.
  defp core(d), do: Dispatcher.snapshot(d).core

  defp lifecycle(d, ref) do
    case core(d).workers[ref] do
      %{lifecycle: lifecycle} -> lifecycle
      nil -> nil
    end
  end

  defp no_tickets?(d), do: map_size(core(d).tickets) == 0

  defp queued_tickets(d),
    do: core(d).tickets |> Map.values() |> Enum.count(&(&1.phase == :queued))

  defp os_alive?(os_pid), do: File.dir?("/proc/#{os_pid}")

  # Setup and wiring ------------------------------------------------------------

  # Each test gets its own result directory. The worker launch is the default one
  # (config :veridian, :worker), so the directory is set in that configuration for
  # the duration of the test.
  setup do
    dir = Path.join(System.tmp_dir!(), "veridian-e2e-#{System.unique_integer([:positive])}")
    result_dir = Path.join(dir, "results")
    File.mkdir_p!(result_dir)

    previous = Application.get_env(:veridian, :worker)
    Application.put_env(:veridian, :worker, Keyword.put(previous, :result_dir, result_dir))

    on_exit(fn ->
      Application.put_env(:veridian, :worker, previous)
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir, result_dir: result_dir}
  end

  # A Dispatcher with the real transport. The Ports report to a proxy process that
  # records every cast it forwards (as `{:wire, message}` to the test) and passes it
  # on to the Dispatcher, so the test sees each worker event as it is reported.
  defp start_dispatcher(opts) do
    test = self()

    {:ok, d} =
      Dispatcher.start_link(
        Keyword.merge(
          [
            mode: :auto,
            bundle_size: 3,
            queue_capacity: 10,
            transport: {PortTransport, @handle},
            validate_spec: &Veridian.Worker.Wire.validate_spec/1,
            on_settled: fn event -> send(test, {:settled, event}) end
          ],
          opts
        )
      )

    proxy = spawn_link(fn -> proxy_loop(d, test) end)
    {d, proxy}
  end

  defp proxy_loop(dispatcher, test) do
    receive do
      {:"$gen_cast", message} ->
        send(test, {:wire, message})
        GenServer.cast(dispatcher, message)
        proxy_loop(dispatcher, test)
    end
  end

  # Starts a real Julia worker and stops its OS process when the test ends.
  defp start_julia_worker(proxy, ref, opts \\ []) do
    {:ok, pid} =
      Port.start_worker(
        Keyword.merge(
          [worker_ref: ref, dispatcher: proxy, worker_start_timeout_ms: @ready],
          opts
        )
      )

    on_exit(fn ->
      case Registry.lookup(@registry, ref) do
        [{pid, _}] -> Port.stop(pid, "test end", 0)
        [] -> :ok
      end
    end)

    pid
  end

  defp new_ref(tag), do: {tag, System.unique_integer([:positive])}

  # The result refs the Port reported for a worker, from the mailbox (no waiting:
  # the proxy forwards each report before the Dispatcher can settle it).
  defp reported_results(ref) do
    receive do
      {:wire, {:report_success, ^ref, _ticket, result_ref, _hash}} ->
        [result_ref | reported_results(ref)]
    after
      0 -> []
    end
  end

  # Starts a worker and waits for its `ready` to reach the Dispatcher (the proxy
  # forwards the cast). The Dispatcher may hand it work at once, so the test does not
  # wait for the idle state: a worker can crash before anyone looks.
  defp ready_worker(proxy, ref) do
    pid = start_julia_worker(proxy, ref)
    assert_receive {:wire, {:worker_ready, ^ref}}, @ready
    pid
  end

  # Tests -----------------------------------------------------------------------

  test "a bundle of two echo jobs and a rejection: nodes settle, results are written, the worker is idle again",
       %{dir: dir, result_dir: result_dir} do
    [a, b, r] = pending_nodes(1, 3)
    input = input_file(dir, "curve.bin", "curve-bytes")
    {d, proxy} = start_dispatcher(bundle_size: 3)
    ref = new_ref(:echo_bundle)
    ready_worker(proxy, ref)

    assert {:ok, [:ok, :ok, :ok]} =
             Dispatcher.enqueue(d, [
               {a, 0, spec("test:echo", [input])},
               {b, 0, spec("test:echo", [input])},
               {r, 0, spec("test:reject")}
             ])

    for calc_id <- [a, b, r], do: assert_receive({:settled, {^calc_id, :settled}}, @long)

    node_a = db_node(a)
    node_b = db_node(b)
    assert node_a.status == :complete
    assert node_b.status == :complete
    assert db_node(r).status == :failed

    # The result files are named by the result digest, non-empty, and reported with
    # that name.
    paths = for node <- [node_a, node_b], do: result_path(result_dir, node)

    for path <- paths do
      assert File.regular?(path), "missing result file #{path}"
      assert File.stat!(path).size > 0
    end

    assert Enum.sort(reported_results(ref)) == Enum.sort(Enum.map(paths, &("file://" <> &1)))
    assert node_a.result_digest != node_b.result_digest

    assert poll(fn -> no_tickets?(d) end), "tickets not gone: #{inspect(core(d).tickets)}"
    assert lifecycle(d, ref) == :idle
    refute_received {:wire, {:worker_exited, ^ref, _}}
  end

  test "a crash (exit 70) charges the held ticket and requeues it; a second crash exhausts the attempts" do
    [c] = pending_nodes(10, 1)
    {d, proxy} = start_dispatcher(bundle_size: 1)
    ref1 = new_ref(:crash_first)
    ready_worker(proxy, ref1)

    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{c, 0, spec("test:crash")}])

    assert_receive {:wire, {:worker_exited, ^ref1, "exit 70"}}, @long

    # Charged and requeued in one ledger transaction (Graph.retry_crash: the crash,
    # then the dispatch of the retry): the node is computing again with attempts 2,
    # and a new ticket is queued.
    assert poll(fn -> db_node(c).status == :computing and queued_tickets(d) == 1 end),
           "after the crash: node #{inspect(Map.take(db_node(c), [:status, :attempts]))}, " <>
             "tickets #{inspect(core(d).tickets)}"

    assert db_node(c).attempts == 2
    assert Process.alive?(d)

    # A second worker takes the requeued ticket and crashes too: the attempts are
    # exhausted (max_attempts 2), the node fails and nothing is requeued.
    ref2 = new_ref(:crash_second)
    ready_worker(proxy, ref2)
    assert_receive {:wire, {:worker_exited, ^ref2, "exit 70"}}, @long

    assert poll(fn -> db_node(c).status == :failed end)
    assert db_node(c).attempts == 2
    assert queued_tickets(d) == 0
    assert poll(fn -> no_tickets?(d) end)
    assert Process.alive?(d)
  end

  test "a job that hangs past the compute timeout gets its worker killed, and is requeued" do
    [h] = pending_nodes(20, 1)
    {d, proxy} = start_dispatcher(bundle_size: 1, compute_timeout_ms: 1_500)
    ref = new_ref(:hang)
    pid = ready_worker(proxy, ref)
    os_pid = Port.os_pid(pid)
    assert is_integer(os_pid)

    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{h, 0, spec("test:hang")}])

    assert_receive {:wire, {:worker_exited, ^ref, _reason}}, @long
    assert poll(fn -> not os_alive?(os_pid) end), "worker OS process #{os_pid} still alive"

    # Charged and requeued as for a crash: computing again, attempts 2, one queued.
    assert poll(fn -> db_node(h).status == :computing and queued_tickets(d) == 1 end),
           "after the timeout: node #{inspect(Map.take(db_node(h), [:status, :attempts]))}, " <>
             "tickets #{inspect(core(d).tickets)}"

    assert db_node(h).attempts == 2
    assert Process.alive?(d)
  end

  test "a job that prints still delivers its result: stdout redirection keeps the wire clean",
       %{dir: dir, result_dir: result_dir} do
    [p] = pending_nodes(30, 1)
    input = input_file(dir, "print.bin", "print-bytes")
    {d, proxy} = start_dispatcher(bundle_size: 1)
    ref = new_ref(:print)
    ready_worker(proxy, ref)

    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{p, 0, spec("test:print", [input])}])
    assert_receive {:settled, {^p, :settled}}, @long

    node = db_node(p)
    assert node.status == :complete
    assert File.stat!(result_path(result_dir, node)).size > 0
    assert_received {:wire, {:report_success, ^ref, _ticket, result_ref, _}}
    assert result_ref == "file://" <> result_path(result_dir, node)
    refute_received {:wire, {:worker_exited, ^ref, _}}
    assert poll(fn -> lifecycle(d, ref) == :idle end)
  end

  test "a recycled worker is stopped after its bundle commits: it exits 0, reported once",
       %{dir: dir, result_dir: result_dir} do
    [a, b] = pending_nodes(40, 2)
    input = input_file(dir, "recycle.bin", "recycle-bytes")
    {d, proxy} = start_dispatcher(bundle_size: 2)
    ref = new_ref(:recycle)
    pid = ready_worker(proxy, ref)
    mon = Process.monitor(pid)

    assert {:ok, [:ok, :ok]} =
             Dispatcher.enqueue(d, [
               {a, 0, spec("test:echo", [input])},
               {b, 0, spec("test:echo", [input])}
             ])

    for calc_id <- [a, b], do: assert_receive({:settled, {^calc_id, :settled}}, @long)
    assert poll(fn -> no_tickets?(d) end)
    assert db_node(a).status == :complete and db_node(b).status == :complete
    assert File.regular?(result_path(result_dir, db_node(a)))

    assert :ok = PortTransport.stop_worker(@handle, ref, "recycled")

    assert_receive {:wire, {:worker_exited, ^ref, "exit 0"}}, @long
    assert_receive {:DOWN, ^mon, :process, ^pid, :normal}, @long
    refute_receive {:wire, {:worker_exited, ^ref, _}}, 300
    assert Process.alive?(d)
  end

  test "a worker whose build differs from the expected one is stopped before any bundle reaches it" do
    [x] = pending_nodes(50, 1)
    {d, proxy} = start_dispatcher(bundle_size: 1)
    ref = new_ref(:bad_build)
    start_julia_worker(proxy, ref, expected_build: "other")

    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{x, 0, spec("test:echo")}])

    # The worker reports its real build in `ready`, which is refused: one terminal
    # event, and the process is killed and reaped.
    assert_receive {:wire, {:worker_exited, ^ref, "build mismatch"}}, @ready
    refute_receive {:wire, {:worker_exited, ^ref, _}}, 500

    # No bundle was ever sent: the ticket is still queued, the node is untouched by
    # any report, and the worker never became idle or started a job.
    assert queued_tickets(d) == 1
    assert db_node(x).status == :computing
    assert db_node(x).attempts == 1
    refute_received {:wire, {:worker_ready, ^ref}}
    refute_received {:wire, {:report_started, ^ref, _}}
    assert Process.alive?(d)
  end

  test "a missing input file fails the load as an I/O crash (exit 70): the ticket is charged and requeued",
       %{dir: dir} do
    [m] = pending_nodes(60, 1)
    {d, proxy} = start_dispatcher(bundle_size: 1)
    ref = new_ref(:missing_input)
    ready_worker(proxy, ref)

    missing = %{
      name: "absent",
      content_id: Id.new!(:content, :sha256_v1, :crypto.hash(:sha256, "absent")),
      ref: "file://" <> Path.join(dir, "does-not-exist.bin")
    }

    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{m, 0, spec("test:echo", [missing])}])

    assert_receive {:wire, {:worker_exited, ^ref, "exit 70"}}, @long
    refute_receive {:wire, {:worker_exited, ^ref, _}}, 300

    # Charged and requeued exactly as the crash test: computing again, attempts 2,
    # one queued ticket, and no rejection (the load is a crash, not a rejection).
    assert poll(fn -> db_node(m).status == :computing and queued_tickets(d) == 1 end),
           "after the failed load: node #{inspect(Map.take(db_node(m), [:status, :attempts]))}, " <>
             "tickets #{inspect(core(d).tickets)}"

    assert db_node(m).attempts == 2
    refute_received {:wire, {:report_rejection, ^ref, _, _}}
    assert Process.alive?(d)
  end

  test "a SIGKILL in the middle of a job is reported once (exit 137): the ticket is charged and requeued" do
    [k] = pending_nodes(70, 1)
    {d, proxy} = start_dispatcher(bundle_size: 1, compute_timeout_ms: 120_000)
    ref = new_ref(:sigkill)
    pid = ready_worker(proxy, ref)
    os_pid = Port.os_pid(pid)
    assert is_integer(os_pid)
    mon = Process.monitor(pid)

    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{k, 0, spec("test:hang")}])
    assert_receive {:wire, {:report_started, ^ref, _ticket}}, @long

    # The job is running (it hangs): kill the worker from outside.
    assert {_, 0} = System.cmd("kill", ["-KILL", Integer.to_string(os_pid)])

    assert_receive {:wire, {:worker_exited, ^ref, "exit 137"}}, @long
    refute_receive {:wire, {:worker_exited, ^ref, _}}, 300
    assert_receive {:DOWN, ^mon, :process, ^pid, :normal}, @long
    assert poll(fn -> not os_alive?(os_pid) end), "worker OS process #{os_pid} still alive"

    assert poll(fn -> db_node(k).status == :computing and queued_tickets(d) == 1 end),
           "after the kill: node #{inspect(Map.take(db_node(k), [:status, :attempts]))}, " <>
             "tickets #{inspect(core(d).tickets)}"

    assert db_node(k).attempts == 2
    assert Process.alive?(d)
  end
end
