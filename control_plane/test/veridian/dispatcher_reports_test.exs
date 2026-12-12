defmodule Veridian.DispatcherReportsTest do
  use Veridian.DataCase, async: false

  import Veridian.DispatcherTest.Helpers

  alias Veridian.Dispatcher
  alias Veridian.DispatcherTest.FlakyCalcStore
  alias Veridian.Test.{FakeTransport, ManualClock}

  describe "worker reports" do
    test "started replaces the start timer by a compute timer with its deadline" do
      %{d: d, clock: c} = start_dispatcher(bundle_size: 1, compute_timeout_ms: 5_000)
      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      assert [{1_000, _, {:dispatch_timer, :start, :w1, _}}] = ManualClock.pending(c)

      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      %{armed: %{w1: %{kind: :compute, token: tok}}} = Dispatcher.snapshot(d)
      assert [{5_000, _, {:dispatch_timer, :compute, :w1, ^tok, ^ta}}] = ManualClock.pending(c)
    end

    test "happy path: each success, then one commit completes the calculation nodes and auto offers new work" do
      %{d: d, transport: t} = start_dispatcher(mode: :auto, bundle_size: 2)
      [a, b, x] = pending_calc_nodes(1, 3)
      assert {:ok, [:ok, :ok, :ok]} = Dispatcher.enqueue(d, Enum.map([a, b, x], &{&1, 0}))
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert [{:w1, [ja, jb]}] = FakeTransport.sent(t)

      for {job, calc_node} <- [{ja, a}, {jb, b}] do
        Dispatcher.report_started(d, :w1, job.work_item_id)
        _ = Dispatcher.snapshot(d)
        Dispatcher.report_success(d, :w1, job.work_item_id, :ref, result_for(calc_node))
        _ = Dispatcher.snapshot(d)
      end

      assert db_calc_node(a).status == :complete
      assert db_calc_node(b).status == :complete

      snap = Dispatcher.snapshot(d)
      assert [{tx, %{calc_node: ^x, phase: :assigned}}] = Map.to_list(snap.core.work_items)
      assert snap.core.workers.w1.lifecycle == :busy
      assert db_calc_node(x).status == :computing
      assert [{:w1, _}, {:w1, [%{calc_id: ^x, work_item_id: ^tx}]}] = FakeTransport.sent(t)
    end

    test "rejection commits the calculation node as failed and the worker is idle again" do
      %{d: d} = start_dispatcher(bundle_size: 1)
      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)

      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_rejection(d, :w1, ta, "bad input")
      _ = Dispatcher.snapshot(d)

      assert db_calc_node(a).status == :failed
      snap = Dispatcher.snapshot(d)
      assert snap.core.work_items == %{}
      assert snap.core.workers.w1.lifecycle == :idle
      assert snap.armed == %{}
    end

    test "a bundle of three: the start timer is armed again after each report, commit after the last" do
      %{d: d, clock: c} = start_dispatcher(bundle_size: 3, compute_timeout_ms: 5_000)
      [a, b, x] = pending_calc_nodes(1, 3)
      assert {:ok, [:ok, :ok, :ok]} = Dispatcher.enqueue(d, Enum.map([a, b, x], &{&1, 0}))
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [t1, t2, t3]} = Dispatcher.assign(d, :w1)

      Dispatcher.report_started(d, :w1, t1)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_success(d, :w1, t1, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert %{armed: %{w1: %{kind: :start}}} = Dispatcher.snapshot(d)
      assert [{1_000, _, {:dispatch_timer, :start, :w1, _}}] = ManualClock.pending(c)
      assert db_calc_node(a).status == :computing

      Dispatcher.report_started(d, :w1, t2)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_success(d, :w1, t2, :ref, result_for(b))
      _ = Dispatcher.snapshot(d)
      assert %{armed: %{w1: %{kind: :start}}} = Dispatcher.snapshot(d)
      assert db_calc_node(a).status == :computing
      assert db_calc_node(b).status == :computing

      Dispatcher.report_started(d, :w1, t3)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_success(d, :w1, t3, :ref, result_for(x))
      _ = Dispatcher.snapshot(d)
      assert db_calc_node(a).status == :complete
      assert db_calc_node(b).status == :complete
      assert db_calc_node(x).status == :complete
      snap = Dispatcher.snapshot(d)
      assert snap.core.work_items == %{}
      assert snap.armed == %{}
    end
  end

  describe "compute timeout" do
    test "the attributed work item is counted and requeued, unattributed work items are requeued uncounted, the worker stops" do
      %{d: d, transport: t, clock: c} =
        start_dispatcher(bundle_size: 2, work_queue_capacity: 2, compute_timeout_ms: 5_000)

      [a, b, x, y] = pending_calc_nodes(1, 4)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{x, 0}, {y, 0}])

      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)
      ManualClock.advance(c, 5_000)
      snap = Dispatcher.snapshot(d)

      assert db_calc_node(a).status == :computing and db_calc_node(a).attempts == 2
      assert db_calc_node(b).status == :computing and db_calc_node(b).attempts == 1
      assert FakeTransport.stopped(t) == [{:w1, "timeout"}]
      assert snap.core.workers.w1.lifecycle == :stopped
      assert snap.armed == %{}

      refute Map.has_key?(snap.core.work_items, ta)
      assert snap.core.work_items[tb].phase == :queued and snap.core.work_items[tb].calc_node == b

      # x, y, b and a new work item for a: the retry ignores the capacity of 2.
      queued = for {_id, tk} <- snap.core.work_items, tk.phase == :queued, do: tk.calc_node
      assert length(queued) == 4
      assert Enum.count(queued, &(&1 == a)) == 1
      assert Enum.count(queued, &(&1 == b)) == 1
    end

    test "at the last attempt the attributed calculation node fails and gets no new work item" do
      %{d: d, transport: t, clock: c} =
        start_dispatcher(bundle_size: 1, compute_timeout_ms: 5_000)

      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      ManualClock.advance(c, 5_000)
      assert [retry_id] = queued_ids(Dispatcher.snapshot(d))
      assert db_calc_node(a).status == :computing and db_calc_node(a).attempts == 2

      assert :ok = Dispatcher.register_worker(d, :w2, :build)
      assert :ok = Dispatcher.worker_ready(d, :w2)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [^retry_id]} = Dispatcher.assign(d, :w2)
      Dispatcher.report_started(d, :w2, retry_id)
      _ = Dispatcher.snapshot(d)

      ManualClock.advance(c, 5_000)
      snap = Dispatcher.snapshot(d)
      assert db_calc_node(a).status == :failed and db_calc_node(a).attempts == 2
      assert FakeTransport.stopped(t) == [{:w1, "timeout"}, {:w2, "timeout"}]
      assert snap.core.work_items == %{}
      assert queued_ids(snap) == []
    end

    test "a stale timer token or a wrong work item id does nothing" do
      %{d: d, transport: t, clock: c} =
        start_dispatcher(bundle_size: 2, compute_timeout_ms: 5_000)

      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      %{armed: %{w1: %{kind: :compute, token: tok}}} = before = Dispatcher.snapshot(d)
      send(d, {:dispatch_timer, :compute, :w1, tok - 1, ta})
      # tb is assigned but never started: it is not the running work item.
      send(d, {:dispatch_timer, :compute, :w1, tok, tb})
      assert Dispatcher.snapshot(d) == before
      assert FakeTransport.stopped(t) == []
      assert [{5_000, _, {:dispatch_timer, :compute, :w1, ^tok, ^ta}}] = ManualClock.pending(c)
    end

    test "a report for a work item that is not running keeps the failed timeout retry" do
      {:ok, _} = FlakyCalcStore.start_link()

      %{d: d, transport: t, clock: c} =
        start_dispatcher(
          calc_store: FlakyCalcStore,
          bundle_size: 2,
          compute_timeout_ms: 5_000,
          retry_backoff_ms: 1_000
        )

      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      # The compute timeout fires and its crash write fails: a retry is pending.
      FlakyCalcStore.fail_next(:crash_bundle, 1)
      ManualClock.advance(c, 5_000)
      assert Map.has_key?(Dispatcher.snapshot(d).retries, {:compute_timeout, :w1})

      # tb is assigned and not started: its report is progress, but not on the running work item.
      Dispatcher.report_success(d, :w1, tb, :ref, result_for(b))
      snap = Dispatcher.snapshot(d)

      assert Map.has_key?(snap.retries, {:compute_timeout, :w1}),
             "the report for tb dropped the pending compute timeout retry"

      # The retry runs: ta is counted and the worker stops; tb is requeued uncounted.
      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)
      assert FakeTransport.stopped(t) == [{:w1, "timeout"}]
      assert snap.core.workers.w1.lifecycle == :stopped
      assert snap.retries == %{}
      assert snap.armed == %{}
      refute Map.has_key?(snap.core.work_items, ta)
      assert db_calc_node(a).attempts == 2
      assert db_calc_node(b).attempts == 1

      # tb is back in the work queue with its calculation node; a gets a new work item, as in the test above.
      queued = for id <- queued_ids(snap), do: snap.core.work_items[id].calc_node
      assert Enum.count(queued, &(&1 == b)) == 1
      assert Enum.count(queued, &(&1 == a)) == 1
      assert length(queued) == 2
    end
  end
end
