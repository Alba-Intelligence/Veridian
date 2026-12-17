defmodule Veridian.DispatcherWorkerExitTest do
  use Veridian.DataCase, async: false

  import Veridian.DispatcherTest.Helpers

  alias Veridian.{Dispatcher, CalcStore}
  alias Veridian.DispatcherTest.FlakyCalcStore
  alias Veridian.Test.{FakeTransport, ManualClock}

  describe "worker exit" do
    test "worker_exited counts an attempt only against the next work item due when nothing runs; the reported one is requeued uncounted" do
      %{d: d, transport: t} = start_dispatcher(bundle_size: 2)
      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      # ta is reported (an unattributed work item, uncounted), tb is only assigned and nothing is
      # running: tb is the work item due next, so it is the one counted.
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)

      snap = Dispatcher.snapshot(d)
      assert db_calc_node(a).status == :computing and db_calc_node(a).attempts == 1
      assert db_calc_node(b).status == :computing and db_calc_node(b).attempts == 2

      # The unattributed work item keeps its work item and is queued; the counted work item is replaced.
      assert %{phase: :queued, calc_node: ^a} = Map.fetch!(snap.core.work_items, ta)
      refute Map.has_key?(snap.core.work_items, tb)
      queued = for {_id, tk} <- snap.core.work_items, tk.phase == :queued, do: tk.calc_node
      assert Enum.sort(queued) == Enum.sort([a, b])
      assert FakeTransport.stopped(t) == [{:w1, "killed"}]
      assert snap.core.workers.w1.lifecycle == :stopped
      assert snap.armed == %{}
    end

    # obligation: rule-success.ComputationCrashes
    test "a process exit counts an attempt against the running work item only and requeues the others uncounted" do
      %{d: d, transport: t} = start_dispatcher(bundle_size: 2)
      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)
      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)

      snap = Dispatcher.snapshot(d)
      assert db_calc_node(a).status == :computing and db_calc_node(a).attempts == 2
      assert db_calc_node(b).status == :computing and db_calc_node(b).attempts == 1
      refute Map.has_key?(snap.core.work_items, ta)
      assert %{phase: :queued, calc_node: ^b} = Map.fetch!(snap.core.work_items, tb)
      assert FakeTransport.stopped(t) == [{:w1, "killed"}]
    end

    test "a process exit with nothing started counts an attempt against the work item due next and no other" do
      %{d: d, transport: t} = start_dispatcher(bundle_size: 2)
      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)

      snap = Dispatcher.snapshot(d)
      assert db_calc_node(a).attempts == 2
      assert db_calc_node(b).attempts == 1
      refute Map.has_key?(snap.core.work_items, ta)
      assert %{phase: :queued, calc_node: ^b} = Map.fetch!(snap.core.work_items, tb)
      assert FakeTransport.stopped(t) == [{:w1, "killed"}]
    end

    test "a calculation node at its last attempt fails with no work item when its worker exits" do
      %{d: d, transport: t} = start_dispatcher(bundle_size: 1)
      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)

      assert [retry_id] = queued_ids(Dispatcher.snapshot(d))
      assert :ok = Dispatcher.register_worker(d, :w2, :build)
      assert :ok = Dispatcher.worker_ready(d, :w2)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [^retry_id]} = Dispatcher.assign(d, :w2)

      Dispatcher.worker_exited(d, :w2, "killed")
      _ = Dispatcher.snapshot(d)
      snap = Dispatcher.snapshot(d)
      assert db_calc_node(a).status == :failed and db_calc_node(a).attempts == 2
      assert snap.core.work_items == %{}
      assert FakeTransport.stopped(t) == [{:w1, "killed"}, {:w2, "killed"}]
    end

    test "a host loss with nothing started counts no attempt and makes no calculation store call" do
      {:ok, _} = FlakyCalcStore.start_link()
      %{d: d, transport: t} = start_dispatcher(calc_store: FlakyCalcStore, bundle_size: 2)
      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      Dispatcher.worker_lost(d, :w1)
      _ = Dispatcher.snapshot(d)

      snap = Dispatcher.snapshot(d)
      assert db_calc_node(a).attempts == 1 and db_calc_node(b).attempts == 1
      assert Enum.sort(queued_ids(snap)) == Enum.sort([ta, tb])
      assert FlakyCalcStore.calls(:crash_bundle) == []
      assert FakeTransport.stopped(t) == [{:w1, "lost"}]
      assert snap.core.workers.w1.lifecycle == :stopped
    end

    test "a host loss with a running work item counts that work item only" do
      %{d: d, transport: t} = start_dispatcher(bundle_size: 2)
      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)
      Dispatcher.worker_lost(d, :w1)
      _ = Dispatcher.snapshot(d)

      snap = Dispatcher.snapshot(d)
      assert db_calc_node(a).attempts == 2
      assert db_calc_node(b).attempts == 1
      assert %{phase: :queued, calc_node: ^b} = Map.fetch!(snap.core.work_items, tb)
      refute Map.has_key?(snap.core.work_items, ta)
      assert FakeTransport.stopped(t) == [{:w1, "lost"}]
    end

    test "an unknown or already gone worker is ignored" do
      %{d: d, transport: t} = start_dispatcher(bundle_size: 1)
      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      before = Dispatcher.snapshot(d)

      Dispatcher.worker_exited(d, :ghost, "x")
      _ = Dispatcher.snapshot(d)
      assert Dispatcher.snapshot(d) == before

      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)
      after_first = Dispatcher.snapshot(d)
      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)
      assert Dispatcher.snapshot(d) == after_first
      assert FakeTransport.stopped(t) == [{:w1, "killed"}]
    end
  end

  describe "a failing calculation store on commit" do
    test "state keeps the report, backoff doubles, alerts, commits after recovery" do
      {:ok, _} = FlakyCalcStore.start_link()

      %{d: d, clock: c} =
        start_dispatcher(calc_store: FlakyCalcStore, bundle_size: 1, alert_after: 2)

      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      FlakyCalcStore.fail_next(:commit_bundle, 2)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)

      snap1 = Dispatcher.snapshot(d)
      assert snap1.core.work_items[ta].phase == :reported
      assert snap1.core.workers.w1.lifecycle == :busy
      assert db_calc_node(a).status == :computing
      assert snap1.failures == %{{:commit, :w1} => 1}
      assert [{1_000, _, {:retry, {:commit, :w1}, _}}] = ManualClock.pending(c)
      refute_received {:alert, _}

      ManualClock.advance(c, 999)
      assert Dispatcher.snapshot(d).failures == %{{:commit, :w1} => 1}

      ManualClock.advance(c, 1)
      assert Dispatcher.snapshot(d).failures == %{{:commit, :w1} => 2}
      assert_received {:alert, {:calc_store_failing, {:commit, :w1}, 2}}
      assert [{3_000, _, {:retry, {:commit, :w1}, _}}] = ManualClock.pending(c)

      ManualClock.advance(c, 2_000)
      snap3 = Dispatcher.snapshot(d)
      assert snap3.failures == %{}
      assert db_calc_node(a).status == :complete
      assert snap3.core.work_items == %{}
      assert snap3.core.workers.w1.lifecycle == :idle
      assert length(FlakyCalcStore.calls(:commit_bundle)) == 3
    end

    test "a whole-bundle refusal is retried at the maximum backoff and alerted at the third failure" do
      {:ok, _} = FlakyCalcStore.start_link()

      %{d: d, clock: c} =
        start_dispatcher(
          calc_store: FlakyCalcStore,
          bundle_size: 1,
          retry_backoff_ms: 1_000,
          retry_backoff_max_ms: 2_000,
          alert_after: 3
        )

      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      FlakyCalcStore.refuse_next(:commit_bundle, 3, :unknown_calc_node)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert [{1_000, _, {:retry, {:commit, :w1}, _}}] = ManualClock.pending(c)

      # Second failure at 1000: backoff doubles to 2000.
      ManualClock.advance(c, 1_000)
      _ = Dispatcher.snapshot(d)
      assert [{3_000, _, {:retry, {:commit, :w1}, _}}] = ManualClock.pending(c)
      refute_received {:alert, _}

      # Third failure at 3000: the alert fires, the backoff is capped at 2000.
      ManualClock.advance(c, 2_000)
      _ = Dispatcher.snapshot(d)
      assert_received {:alert, {:calc_store_failing, {:commit, :w1}, 3}}
      assert [{5_000, _, {:retry, {:commit, :w1}, _}}] = ManualClock.pending(c)
      assert db_calc_node(a).status == :computing

      ManualClock.advance(c, 2_000)
      _ = Dispatcher.snapshot(d)
      assert db_calc_node(a).status == :complete
      assert Dispatcher.snapshot(d).core.work_items == %{}
      assert length(FlakyCalcStore.calls(:commit_bundle)) == 4
    end
  end

  describe "skipped answers and on_settled" do
    # D-104: a calculation node already complete under the work item's own key is a replay of a
    # committed write, so it settles like one (it was alerted as skipped before).
    test "a calculation node already settled under the work item's key: adopted, settled, not requeued" do
      me = self()

      %{d: d} =
        start_dispatcher(bundle_size: 1, on_settled: fn event -> send(me, {:settled, event}) end)

      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      # The test settles the calculation node in the calculation store before the worker reports.
      assert db_calc_node(a).status == :computing
      CalcStore.succeed(a, result_for(a))
      assert db_calc_node(a).status == :complete

      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)

      assert_received {:settled, {^a, :settled}}
      refute_received {:alert, _}
      snap = Dispatcher.snapshot(d)
      assert snap.core.work_items == %{}
      assert snap.core.workers.w1.lifecycle == :idle
      assert queued_ids(snap) == []
    end

    test "on_settled is called with each settled answer after the commit" do
      me = self()

      %{d: d} =
        start_dispatcher(bundle_size: 2, on_settled: fn event -> send(me, {:settled, event}) end)

      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      refute_received {:settled, _}
      Dispatcher.report_success(d, :w1, tb, :ref, result_for(b))
      _ = Dispatcher.snapshot(d)

      assert_received {:settled, {^a, :settled}}
      assert_received {:settled, {^b, :settled}}
      refute_received {:settled, _}
    end
  end
end
