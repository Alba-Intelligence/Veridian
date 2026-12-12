defmodule Veridian.DispatcherAssignTimeoutsTest do
  use Veridian.DataCase, async: false

  import Veridian.DispatcherTest.Helpers

  alias Veridian.Dispatcher
  alias Veridian.DispatcherTest.FlakyCalcStore
  alias Veridian.Test.{FakeTransport, ManualClock}

  describe "assign in manual mode" do
    test "one send with the jobs in bundle order, and the start timer armed at its deadline" do
      %{d: d, transport: t, clock: c} = start_dispatcher(bundle_size: 2)
      [a, b, x] = pending_calc_nodes(1, 3)
      assert {:ok, [_, _, _]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}, {x, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert FakeTransport.sent(t) == []

      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)
      assert [{:w1, jobs}] = FakeTransport.sent(t)
      assert Enum.map(jobs, & &1.work_item_id) == [ta, tb]
      assert Enum.map(jobs, & &1.calc_id) == [a, b]
      assert Enum.all?(jobs, &(&1.purpose == :computation and is_nil(&1.payload)))

      %{armed: %{w1: %{kind: :start, token: tok}}} = Dispatcher.snapshot(d)
      assert [{1_000, _, {:dispatch_timer, :start, :w1, ^tok}}] = ManualClock.pending(c)
    end

    test "a send failure stops the worker without counting anything; work items stay queued" do
      %{d: d, transport: t, clock: c} = start_dispatcher()
      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [_, _]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)

      FakeTransport.fail_next_send(t)
      assert {:error, :unreachable} = Dispatcher.assign(d, :w1)

      assert FakeTransport.sent(t) == []
      assert FakeTransport.stopped(t) == [{:w1, "send failed"}]
      assert ManualClock.pending(c) == []

      snap = Dispatcher.snapshot(d)
      assert snap.core.workers.w1.lifecycle == :stopped
      assert snap.armed == %{}
      assert MapSet.new(queued_calc_nodes(snap)) == MapSet.new([a, b])
      assert Enum.all?(snap.core.work_items, fn {_, tk} -> tk.phase == :queued end)

      assert db_calc_node(a).status == :computing and db_calc_node(a).attempts == 1
      assert db_calc_node(b).status == :computing and db_calc_node(b).attempts == 1
    end
  end

  describe "auto mode offers" do
    test "enqueue offers the queued work items to idle workers in worker-ref order" do
      %{d: d, transport: t} = start_dispatcher(mode: :auto, bundle_size: 2)
      assert :ok = Dispatcher.register_worker(d, :w2, :build)
      assert :ok = Dispatcher.worker_ready(d, :w2)
      _ = Dispatcher.snapshot(d)
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)

      calc_nodes = pending_calc_nodes(1, 3)
      assert {:ok, [:ok, :ok, :ok]} = Dispatcher.enqueue(d, Enum.map(calc_nodes, &{&1, 0}))

      assert [{:w1, j1}, {:w2, j2}] = FakeTransport.sent(t)
      assert length(j1) == 2
      assert length(j2) == 1
      assert Enum.map(j1 ++ j2, & &1.calc_id) == calc_nodes
    end
  end

  describe "start timeout" do
    test "counts an attempt only against the attributed work item, requeues the rest, and stops the worker at capacity" do
      %{d: d, transport: t, clock: c} = start_dispatcher(bundle_size: 2, work_queue_capacity: 2)
      [a, b, x, y] = pending_calc_nodes(1, 4)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)
      # The work queue is back at capacity.
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{x, 0}, {y, 0}])

      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)

      # Attributed work item a: counted, computing again on its second attempt.
      assert db_calc_node(a).status == :computing and db_calc_node(a).attempts == 2
      # Unattributed work item b: not counted, still computing on attempt 1.
      assert db_calc_node(b).status == :computing and db_calc_node(b).attempts == 1

      assert FakeTransport.stopped(t) == [{:w1, "start timeout"}]
      assert snap.core.workers.w1.lifecycle == :stopped
      assert snap.armed == %{}

      refute Map.has_key?(snap.core.work_items, ta)
      assert snap.core.work_items[tb].phase == :queued and snap.core.work_items[tb].calc_node == b

      # x, y, b and a new work item for a: the retry ignores the capacity of 2.
      queued = for {id, tk} <- snap.core.work_items, tk.phase == :queued, do: {id, tk.calc_node}
      assert length(queued) == 4
      assert Enum.count(queued, fn {_, n} -> n == a end) == 1
      assert Enum.count(queued, fn {_, n} -> n == b end) == 1
      assert MapSet.new(Enum.map(queued, &elem(&1, 1))) == MapSet.new([a, b, x, y])
    end

    test "at the last attempt the attributed calculation node fails and gets no new work item" do
      %{d: d, transport: t, clock: c} = start_dispatcher(bundle_size: 1)
      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)

      ManualClock.advance(c, 1_000)
      # snapshot/1 returns only after the dispatcher has handled the timer.
      assert [retry_id] = queued_ids(Dispatcher.snapshot(d))
      assert db_calc_node(a).status == :computing and db_calc_node(a).attempts == 2

      assert :ok = Dispatcher.register_worker(d, :w2, :build)
      assert :ok = Dispatcher.worker_ready(d, :w2)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [^retry_id]} = Dispatcher.assign(d, :w2)

      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)
      assert db_calc_node(a).status == :failed and db_calc_node(a).attempts == 2
      assert FakeTransport.stopped(t) == [{:w1, "start timeout"}, {:w2, "start timeout"}]

      assert snap.core.work_items == %{}
      assert queued_ids(snap) == []
    end
  end

  describe "timer tokens" do
    test "a stale or foreign timer message does nothing; arming again leaves one timer" do
      %{d: d, transport: t, clock: c} = start_dispatcher(bundle_size: 1)
      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [_, _]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)

      %{armed: %{w1: %{token: tok1}}} = before = Dispatcher.snapshot(d)
      send(d, {:dispatch_timer, :start, :w1, tok1 - 1})
      send(d, {:dispatch_timer, :start, :w2, tok1})
      assert Dispatcher.snapshot(d) == before
      assert FakeTransport.stopped(t) == []

      # Test-only state change: no public call returns a worker to idle in this slice.
      :sys.replace_state(d, fn s ->
        %{
          s
          | core: %{s.core | workers: Map.update!(s.core.workers, :w1, &%{&1 | lifecycle: :idle})}
        }
      end)

      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      %{armed: %{w1: %{token: tok2}}} = Dispatcher.snapshot(d)
      assert tok2 != tok1

      # One pending start timer: the first was cancelled when the second was armed.
      assert [{1_000, _, {:dispatch_timer, :start, :w1, ^tok2}}] = ManualClock.pending(c)

      # The superseded token no longer acts.
      before_stale = Dispatcher.snapshot(d)
      send(d, {:dispatch_timer, :start, :w1, tok1})
      assert Dispatcher.snapshot(d) == before_stale
      assert FakeTransport.stopped(t) == []
    end
  end

  describe "a failing calculation store on the start timeout" do
    test "changes nothing, retries with doubling backoff, alerts, completes after recovery" do
      {:ok, _} = FlakyCalcStore.start_link()

      %{d: d, transport: t, clock: c} =
        start_dispatcher(calc_store: FlakyCalcStore, bundle_size: 1, alert_after: 2)

      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      before = Dispatcher.snapshot(d)

      # First timeout: the calculation store fails, nothing changes, a retry is due after 1000 ms.
      FlakyCalcStore.fail_next(:crash_bundle, 2)
      ManualClock.advance(c, 1_000)
      snap1 = Dispatcher.snapshot(d)
      assert snap1.core == before.core
      assert snap1.armed == %{}
      assert snap1.failures == %{{:start_timeout, :w1} => 1}
      assert FakeTransport.stopped(t) == []
      refute_received {:alert, _}
      assert [{2_000, _, {:retry, {:start_timeout, :w1}, _}}] = ManualClock.pending(c)

      # One ms short of the retry: nothing runs.
      ManualClock.advance(c, 999)
      assert Dispatcher.snapshot(d).failures == %{{:start_timeout, :w1} => 1}

      # Second failure at the retry: the alert fires at the alert_after-th failure, the next backoff doubles.
      ManualClock.advance(c, 1)
      snap2 = Dispatcher.snapshot(d)
      assert snap2.failures == %{{:start_timeout, :w1} => 2}
      assert_received {:alert, {:calc_store_failing, {:start_timeout, :w1}, 2}}
      assert [{4_000, _, {:retry, {:start_timeout, :w1}, _}}] = ManualClock.pending(c)

      # The calculation store has recovered: the retry completes the timeout.
      ManualClock.advance(c, 2_000)
      snap3 = Dispatcher.snapshot(d)
      assert snap3.failures == %{}
      assert FakeTransport.stopped(t) == [{:w1, "start timeout"}]
      assert snap3.core.workers.w1.lifecycle == :stopped
      assert db_calc_node(a).status == :computing and db_calc_node(a).attempts == 2
      assert [_] = queued_ids(snap3)
    end

    test "a retry is dropped when the worker has stopped meanwhile" do
      {:ok, _} = FlakyCalcStore.start_link()
      %{d: d, clock: c} = start_dispatcher(calc_store: FlakyCalcStore, bundle_size: 1)
      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)

      FlakyCalcStore.fail_next(:crash_bundle, 1)
      ManualClock.advance(c, 1_000)
      assert Dispatcher.snapshot(d).failures == %{{:start_timeout, :w1} => 1}

      # Test-only state change: the worker is stopped while the retry waits.
      :sys.replace_state(d, fn s ->
        {:ok, core, _counted} = Veridian.Dispatch.worker_gone(s.core, :w1, "test", :lost)
        %{s | core: core}
      end)

      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)
      assert snap.failures == %{}
      assert length(FlakyCalcStore.calls(:crash_bundle)) == 1
      refute_received {:alert, _}
    end
  end
end
