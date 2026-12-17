defmodule Veridian.DispatcherStaleRetriesTest do
  use Veridian.DataCase, async: false

  import Veridian.DispatcherTest.Helpers

  alias Veridian.Dispatcher
  alias Veridian.DispatcherTest.FlakyCalcStore
  alias Veridian.Test.{FakeTransport, ManualClock}

  describe "stale retries and timers (review of package 5)" do
    test "a start timeout retry left by a failed write counts no attempt once the worker has moved on" do
      {:ok, _} = FlakyCalcStore.start_link()

      %{d: d, clock: c, transport: t} =
        start_dispatcher(
          calc_store: FlakyCalcStore,
          bundle_size: 2,
          start_timeout_ms: 1_000,
          retry_backoff_ms: 1_000,
          retry_backoff_max_ms: 8_000
        )

      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      FlakyCalcStore.fail_next(:crash_bundle, 1)
      ManualClock.advance(c, 1_000)
      assert Dispatcher.snapshot(d).failures == %{{:start_timeout, :w1} => 1}

      # The worker moves on: ta is started and reported, tb is waiting again.
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert Dispatcher.snapshot(d).failures == %{}

      # The old retry is still on the clock. Running it now must do nothing.
      assert :ok = ManualClock.fire(c, &match?({:retry, {:start_timeout, :w1}, _}, &1))
      snap = Dispatcher.snapshot(d)

      assert length(FlakyCalcStore.calls(:crash_bundle)) == 1
      assert snap.core.work_items[tb].phase == :assigned
      assert snap.core.work_items[tb].started == false
      assert snap.core.workers.w1.lifecycle == :busy
      assert snap.failures == %{}
      assert FakeTransport.stopped(t) == []
      assert db_calc_node(b).status == :computing and db_calc_node(b).attempts == 1
    end

    # obligation: rule-success.ComputationTimesOut
    test "a compute timeout retry left by a failed write is dropped when the worker reports success" do
      {:ok, _} = FlakyCalcStore.start_link()

      %{d: d, clock: c, transport: t} =
        start_dispatcher(
          calc_store: FlakyCalcStore,
          bundle_size: 1,
          compute_timeout_ms: 5_000,
          retry_backoff_ms: 1_000
        )

      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      FlakyCalcStore.fail_next(:crash_bundle, 1)
      ManualClock.advance(c, 5_000)
      assert Dispatcher.snapshot(d).failures == %{{:compute_timeout, :w1} => 1}

      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert Dispatcher.snapshot(d).failures == %{}
      assert db_calc_node(a).status == :complete

      assert :ok = ManualClock.fire(c, &match?({:retry, {:compute_timeout, :w1}, _}, &1))
      _ = Dispatcher.snapshot(d)

      assert length(FlakyCalcStore.calls(:crash_bundle)) == 1
      assert db_calc_node(a).status == :complete
      assert FakeTransport.stopped(t) == []
    end

    test "a report for B while A is running keeps the compute timer of A" do
      %{d: d, clock: c} = start_dispatcher(bundle_size: 2, compute_timeout_ms: 5_000)
      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      Dispatcher.report_started(d, :w1, ta)
      %{armed: %{w1: %{kind: :compute, token: tok}}} = Dispatcher.snapshot(d)

      # The worker reports B while A is still running (the order the worker sent is not checked here).
      Dispatcher.report_success(d, :w1, tb, :ref, result_for(b))
      snap = Dispatcher.snapshot(d)

      assert %{w1: %{kind: :compute, token: ^tok}} = snap.armed
      assert [{5_000, _, {:dispatch_timer, :compute, :w1, ^tok, ^ta}}] = ManualClock.pending(c)
      assert snap.core.work_items[ta].phase == :assigned and snap.core.work_items[ta].started
    end

    test "a failed stop_worker is alerted: calculation store changes are kept, the requeue is made, no crash" do
      %{d: d, clock: c, transport: t} =
        start_dispatcher(bundle_size: 1, compute_timeout_ms: 5_000)

      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      FakeTransport.fail_next_stop(t)
      ManualClock.advance(c, 5_000)
      snap = Dispatcher.snapshot(d)

      assert_received {:alert, {:stop_worker_failed, :w1, {:error, :unreachable}}}
      assert db_calc_node(a).status == :computing and db_calc_node(a).attempts == 2
      assert snap.core.workers.w1.lifecycle == :stopped
      assert [_] = queued_ids(snap)
      assert FakeTransport.stopped(t) == [{:w1, "timeout"}]
    end

    test "a recomputation rejected in the calculation store is requeued with its payload, then its cycle ends" do
      %{d: d, calc: a} = remat_setup(bundle_size: 1)

      assert {:ok, [tr]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, tr)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_rejection(d, :w1, tr, "bad")
      snap = Dispatcher.snapshot(d)

      assert [%{calc_node: ^a, purpose: :recomputation, payload: %{rebuild: 1}}] =
               queued_work_items(snap)

      assert {:ok, [tr2]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, tr2)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_rejection(d, :w1, tr2, "bad again")
      assert Dispatcher.snapshot(d).core.work_items == %{}
    end

    test "a recomputation whose compute times out is requeued with its payload" do
      %{d: d, clock: c, calc: a} = remat_setup(bundle_size: 1, compute_timeout_ms: 5_000)

      assert {:ok, [tr]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, tr)
      _ = Dispatcher.snapshot(d)
      ManualClock.advance(c, 5_000)
      snap = Dispatcher.snapshot(d)

      assert [%{calc_node: ^a, purpose: :recomputation, payload: %{rebuild: 1}}] =
               queued_work_items(snap)

      assert snap.core.workers.w1.lifecycle == :stopped
    end

    test "a worker exit while a commit retry is pending requeues the reported work items uncounted and drops the retry" do
      {:ok, _} = FlakyCalcStore.start_link()

      %{d: d, clock: c, transport: t} =
        start_dispatcher(
          calc_store: FlakyCalcStore,
          bundle_size: 2,
          compute_timeout_ms: 5_000,
          retry_backoff_ms: 10_000
        )

      [a, b, x, y] = pending_calc_nodes(1, 4)
      assert {:ok, [:ok, :ok, :ok, :ok]} = Dispatcher.enqueue(d, Enum.map([a, b, x, y], &{&1, 0}))
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)
      assert :ok = Dispatcher.register_worker(d, :w2, :build)
      assert :ok = Dispatcher.worker_ready(d, :w2)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [tx, ty]} = Dispatcher.assign(d, :w2)

      # w1 reports both of its work items; the commit fails and waits for a retry.
      FlakyCalcStore.fail_next(:commit_bundle, 1)
      Dispatcher.report_started(d, :w1, ta)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      Dispatcher.report_started(d, :w1, tb)
      Dispatcher.report_success(d, :w1, tb, :ref, result_for(b))
      _ = Dispatcher.snapshot(d)
      assert Dispatcher.snapshot(d).failures == %{{:commit, :w1} => 1}

      # w2 times out on x: x is counted, y is an unattributed work item, requeued with no calculation store call.
      Dispatcher.report_started(d, :w2, tx)
      _ = Dispatcher.snapshot(d)
      ManualClock.advance(c, 5_000)
      _ = Dispatcher.snapshot(d)
      assert db_calc_node(y).attempts == 1 and db_calc_node(y).status == :computing

      # w1 exits while its commit retry is pending.
      Dispatcher.worker_exited(d, :w1, "killed")
      snap = Dispatcher.snapshot(d)

      # Nothing of w1 is running or assigned, so the exit counts no attempt: a and b
      # are reported unattributed work items, requeued uncounted.
      assert snap.failures == %{}
      assert db_calc_node(a).status == :computing and db_calc_node(a).attempts == 1
      assert db_calc_node(b).status == :computing and db_calc_node(b).attempts == 1
      assert db_calc_node(x).status == :computing and db_calc_node(x).attempts == 2
      assert db_calc_node(y).status == :computing and db_calc_node(y).attempts == 1

      assert Enum.sort(Enum.map(queued_work_items(snap), & &1.calc_node)) ==
               Enum.sort([a, b, x, y])

      # The old commit retry is still on the clock; it must find nothing to commit.
      assert :ok = ManualClock.fire(c, &match?({:retry, {:commit, :w1}, _}, &1))
      _ = Dispatcher.snapshot(d)
      assert length(FlakyCalcStore.calls(:commit_bundle)) == 1
      assert FakeTransport.stopped(t) == [{:w2, "timeout"}, {:w1, "killed"}]
    end
  end
end
