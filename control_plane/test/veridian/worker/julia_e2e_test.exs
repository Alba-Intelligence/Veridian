defmodule Veridian.Worker.JuliaE2ETest do
  @moduledoc """
  The worker link end to end: a real Julia worker (bin/worker.jl, with the test
  models registered), the real Port process, the real PortTransport and a real
  Dispatcher on the database (docs/design/worker-wire.md).

  Each test starts its own worker, with a fresh result directory, and stops its
  OS processes in `on_exit`. Every wait is a bounded poll. The helpers are in
  `Veridian.Test.JuliaE2E` (test/support), shared with
  `Veridian.Worker.JuliaE2EFailuresTest`.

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

  import Veridian.Test.JuliaE2E

  alias Veridian.Dispatcher
  alias Veridian.Id
  alias Veridian.Worker.{Port, PortTransport}

  @long 60_000

  setup do
    worker_dirs()
  end

  # Tests -----------------------------------------------------------------------

  test "a bundle of two echo jobs and a rejection: calculation nodes settle, results are written, the worker is idle again",
       %{dir: dir, result_dir: result_dir} do
    [a, b, r] = pending_calc_nodes(1, 3)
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

    calc_node_a = db_calc_node(a)
    calc_node_b = db_calc_node(b)
    assert calc_node_a.status == :complete
    assert calc_node_b.status == :complete
    assert db_calc_node(r).status == :failed

    # The result files are named by the result digest, non-empty, and reported with
    # that name.
    paths = for calc_node <- [calc_node_a, calc_node_b], do: result_path(result_dir, calc_node)

    for path <- paths do
      assert File.regular?(path), "missing result file #{path}"
      assert File.stat!(path).size > 0
    end

    assert Enum.sort(reported_results(ref)) == Enum.sort(Enum.map(paths, &("file://" <> &1)))
    assert calc_node_a.result_digest != calc_node_b.result_digest

    assert poll(fn -> no_work_items?(d) end),
           "work items not gone: #{inspect(core(d).work_items)}"

    assert lifecycle(d, ref) == :idle
    refute_received {:wire, {:worker_exited, ^ref, _}}
  end

  test "a crash (exit 70) counts an attempt against the held work item and requeues it; a second crash exhausts the attempts" do
    [c] = pending_calc_nodes(10, 1)
    {d, proxy} = start_dispatcher(bundle_size: 1)
    ref1 = new_ref(:crash_first)
    ready_worker(proxy, ref1)

    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{c, 0, spec("test:crash")}])

    assert_receive {:wire, {:worker_exited, ^ref1, "exit 70"}}, @long

    # Counted and requeued in one calculation store transaction (Graph.retry_crash: the crash,
    # then the dispatch of the retry): the calculation node is computing again with attempts 2,
    # and a new work item is queued.
    assert poll(fn -> db_calc_node(c).status == :computing and queued_work_items(d) == 1 end),
           "after the crash: calculation node #{inspect(Map.take(db_calc_node(c), [:status, :attempts]))}, " <>
             "work items #{inspect(core(d).work_items)}"

    assert db_calc_node(c).attempts == 2
    assert Process.alive?(d)

    # A second worker takes the requeued work item and crashes too: the attempts are
    # exhausted (max_attempts 2), the calculation node fails and nothing is requeued.
    ref2 = new_ref(:crash_second)
    ready_worker(proxy, ref2)
    assert_receive {:wire, {:worker_exited, ^ref2, "exit 70"}}, @long

    assert poll(fn -> db_calc_node(c).status == :failed end)
    assert db_calc_node(c).attempts == 2
    assert queued_work_items(d) == 0
    assert poll(fn -> no_work_items?(d) end)
    assert Process.alive?(d)
  end

  test "a job that hangs past the compute timeout gets its worker killed, and is requeued" do
    [h] = pending_calc_nodes(20, 1)
    {d, proxy} = start_dispatcher(bundle_size: 1, compute_timeout_ms: 1_500)
    ref = new_ref(:hang)
    pid = ready_worker(proxy, ref)
    os_pid = Port.os_pid(pid)
    assert is_integer(os_pid)

    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{h, 0, spec("test:hang")}])

    assert_receive {:wire, {:worker_exited, ^ref, _reason}}, @long
    assert poll(fn -> not os_alive?(os_pid) end), "worker OS process #{os_pid} still alive"

    # Counted and requeued as for a crash: computing again, attempts 2, one queued.
    assert poll(fn -> db_calc_node(h).status == :computing and queued_work_items(d) == 1 end),
           "after the timeout: calculation node #{inspect(Map.take(db_calc_node(h), [:status, :attempts]))}, " <>
             "work items #{inspect(core(d).work_items)}"

    assert db_calc_node(h).attempts == 2
    assert Process.alive?(d)
  end

  test "a job that prints still delivers its result: stdout redirection keeps the wire clean",
       %{dir: dir, result_dir: result_dir} do
    [p] = pending_calc_nodes(30, 1)
    input = input_file(dir, "print.bin", "print-bytes")
    {d, proxy} = start_dispatcher(bundle_size: 1)
    ref = new_ref(:print)
    ready_worker(proxy, ref)

    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{p, 0, spec("test:print", [input])}])
    assert_receive {:settled, {^p, :settled}}, @long

    calc_node = db_calc_node(p)
    assert calc_node.status == :complete
    assert File.stat!(result_path(result_dir, calc_node)).size > 0
    assert_received {:wire, {:report_success, ^ref, _work_item, result_ref, _}}
    assert result_ref == "file://" <> result_path(result_dir, calc_node)
    refute_received {:wire, {:worker_exited, ^ref, _}}
    assert poll(fn -> lifecycle(d, ref) == :idle end)
  end

  test "a recycled worker is stopped after its bundle commits: it exits 0, reported once",
       %{dir: dir, result_dir: result_dir} do
    [a, b] = pending_calc_nodes(40, 2)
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
    assert poll(fn -> no_work_items?(d) end)
    assert db_calc_node(a).status == :complete and db_calc_node(b).status == :complete
    assert File.regular?(result_path(result_dir, db_calc_node(a)))

    assert :ok = PortTransport.stop_worker(handle(), ref, "recycled")

    assert_receive {:wire, {:worker_exited, ^ref, "exit 0"}}, @long
    assert_receive {:DOWN, ^mon, :process, ^pid, :normal}, @long
    refute_receive {:wire, {:worker_exited, ^ref, _}}, 300
    assert Process.alive?(d)
  end

  test "a worker whose build differs from the expected one is stopped before any bundle reaches it" do
    [x] = pending_calc_nodes(50, 1)
    {d, proxy} = start_dispatcher(bundle_size: 1)
    ref = new_ref(:bad_build)
    start_julia_worker(proxy, ref, expected_build: "other")

    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{x, 0, spec("test:echo")}])

    # The worker reports its real build in `ready`, which is refused: one terminal
    # event, and the process is killed and reaped.
    assert_receive {:wire, {:worker_exited, ^ref, "build mismatch"}}, ready()
    refute_receive {:wire, {:worker_exited, ^ref, _}}, 500

    # No bundle was ever sent: the work item is still queued, the calculation node is untouched by
    # any report, and the worker never became idle or started a job.
    assert queued_work_items(d) == 1
    assert db_calc_node(x).status == :computing
    assert db_calc_node(x).attempts == 1
    refute_received {:wire, {:worker_ready, ^ref, _handshake}}
    refute_received {:wire, {:report_started, ^ref, _}}
    assert Process.alive?(d)
  end

  test "a missing input file fails the load as an I/O crash (exit 70): the work item is counted and requeued",
       %{dir: dir} do
    [m] = pending_calc_nodes(60, 1)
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

    # Counted and requeued exactly as the crash test: computing again, attempts 2,
    # one queued work item, and no rejection (the load is a crash, not a rejection).
    assert poll(fn -> db_calc_node(m).status == :computing and queued_work_items(d) == 1 end),
           "after the failed load: calculation node #{inspect(Map.take(db_calc_node(m), [:status, :attempts]))}, " <>
             "work items #{inspect(core(d).work_items)}"

    assert db_calc_node(m).attempts == 2
    refute_received {:wire, {:report_rejection, ^ref, _, _}}
    assert Process.alive?(d)
  end

  test "a SIGKILL in the middle of a job is reported once (exit 137): the work item is counted and requeued" do
    [k] = pending_calc_nodes(70, 1)
    {d, proxy} = start_dispatcher(bundle_size: 1, compute_timeout_ms: 120_000)
    ref = new_ref(:sigkill)
    pid = ready_worker(proxy, ref)
    os_pid = Port.os_pid(pid)
    assert is_integer(os_pid)
    mon = Process.monitor(pid)

    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{k, 0, spec("test:hang")}])
    assert_receive {:wire, {:report_started, ^ref, _work_item}}, @long

    # The job is running (it hangs): kill the worker from outside.
    assert {_, 0} = System.cmd("kill", ["-KILL", Integer.to_string(os_pid)])

    assert_receive {:wire, {:worker_exited, ^ref, "exit 137"}}, @long
    refute_receive {:wire, {:worker_exited, ^ref, _}}, 300
    assert_receive {:DOWN, ^mon, :process, ^pid, :normal}, @long
    assert poll(fn -> not os_alive?(os_pid) end), "worker OS process #{os_pid} still alive"

    assert poll(fn -> db_calc_node(k).status == :computing and queued_work_items(d) == 1 end),
           "after the kill: calculation node #{inspect(Map.take(db_calc_node(k), [:status, :attempts]))}, " <>
             "work items #{inspect(core(d).work_items)}"

    assert db_calc_node(k).attempts == 2
    assert Process.alive?(d)
  end

  test "stderr goes to the log file: a job's print is in the tail, and the OS process is the worker",
       %{dir: dir} do
    [p] = pending_calc_nodes(80, 1)
    input = input_file(dir, "print-tail.bin", "print-tail-bytes")
    # No recycle after the job: a clean recycle removes the stderr file, by design.
    {d, proxy} = start_dispatcher(bundle_size: 1, max_jobs_per_worker: 10)
    ref = new_ref(:stderr_tail)
    pid = ready_worker(proxy, ref)

    # The default launch execs the worker through the stderr wrapper: same pid.
    assert {:ok, cmdline} = File.read("/proc/#{Port.os_pid(pid)}/cmdline")
    assert cmdline =~ "worker.jl"

    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{p, 0, spec("test:print", [input])}])
    assert_receive {:settled, {^p, :settled}}, @long

    file = Veridian.Worker.StderrLog.path(Path.join(dir, "logs"), ref)
    tail = Port.log_tail(pid)

    assert to_string(tail) =~ "printed by test:print",
           "tail #{inspect(tail)}; file #{file}: #{inspect(File.read(file))}"
  end
end
