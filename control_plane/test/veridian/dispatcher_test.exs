defmodule Veridian.DispatcherTest do
  use Veridian.DataCase, async: false

  import Veridian.DispatcherTest.Helpers

  alias Veridian.{Dispatcher, CalcStore}
  alias Veridian.DispatcherTest.FlakyCalcStore
  alias Veridian.Test.{FakeTransport, ManualClock, WorkItemVectors}

  @as_of ~U[2026-11-20 00:00:00.000000Z]

  describe "register, ready and auto assignment" do
    test "a ready worker takes queued work items; an empty work queue gives nothing" do
      %{d: d, transport: t} = start_dispatcher(mode: :auto, bundle_size: 2)
      [a, b, c] = pending_calc_nodes(1, 3)

      assert {:ok, [:ok, :ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}, {c, 0}])
      assert FakeTransport.sent(t) == []

      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert [{:w1, jobs}] = FakeTransport.sent(t)
      assert Enum.map(jobs, & &1.calc_id) == [a, b]
      assert length(queued_calc_nodes(Dispatcher.snapshot(d))) == 1

      assert :ok = Dispatcher.register_worker(d, :w2, :build)
      assert :ok = Dispatcher.worker_ready(d, :w2)
      _ = Dispatcher.snapshot(d)
      assert [{:w1, _}, {:w2, [%{calc_id: ^c}]}] = FakeTransport.sent(t)
      assert queued_calc_nodes(Dispatcher.snapshot(d)) == []

      assert :ok = Dispatcher.register_worker(d, :w3, :build)
      assert :ok = Dispatcher.worker_ready(d, :w3)
      _ = Dispatcher.snapshot(d)
      assert length(FakeTransport.sent(t)) == 2
    end
  end

  describe "enqueue" do
    test "the first work item has the first id (0), the next one the id after it" do
      %{d: d} = start_dispatcher(mode: :auto)
      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])

      first = WorkItemVectors.first()

      assert Dispatcher.snapshot(d).core.work_items |> Map.keys() |> Enum.sort() == [
               first,
               first + 1
             ]
    end

    # obligation: rule-success.DispatchCalculationNode
    # obligation: rule-failure.DispatchCalculationNode.2
    test "dispatches the calculation nodes with room, queues their work items, answers the rest" do
      {:ok, _} = FlakyCalcStore.start_link()
      %{d: d} = start_dispatcher(calc_store: FlakyCalcStore, work_queue_capacity: 3)
      [a, b, c, e] = pending_calc_nodes(1, 4)
      assert {:ok, _} = CalcStore.dispatch(b)

      assert {:ok, [:ok, {:skipped, _}, :ok, :held_back]} =
               Dispatcher.enqueue(d, [{a, 0}, {b, 0}, {c, 0}, {e, 0}])

      # The calculation store call carries only the items with room, each with its own key (D-104).
      assert [[[{^a, ka}, {^b, kb}, {^c, kc}]]] = FlakyCalcStore.calls(:dispatch_each)
      assert length(Enum.uniq([ka, kb, kc])) == 3

      assert db_calc_node(a).status == :computing and db_calc_node(a).attempts == 1
      assert db_calc_node(c).status == :computing and db_calc_node(c).attempts == 1
      assert db_calc_node(e).status == :pending and db_calc_node(e).attempts == 0

      snap = Dispatcher.snapshot(d)
      assert MapSet.new(queued_calc_nodes(snap)) == MapSet.new([a, c])
      assert length(queued_calc_nodes(snap)) == 2
      assert [%{calc_id: ^e}] = snap.held_back
    end

    test "a failing calculation store answers :retrying per calculation node, queues nothing, and retries the same write" do
      {:ok, _} = FlakyCalcStore.start_link()
      %{d: d, clock: c} = start_dispatcher(calc_store: FlakyCalcStore)
      [a, b] = pending_calc_nodes(1, 2)
      before = Dispatcher.snapshot(d)

      FlakyCalcStore.fail_next(:dispatch_each, 1)

      assert {:ok, [{:retrying, :calc_store_down}, {:retrying, :calc_store_down}]} =
               Dispatcher.enqueue(d, [{a, 0}, {b, 0}])

      # The write may have committed with its reply lost (D-104): nothing is queued,
      # and the dispatcher retries the same write with the same keys.
      snap = Dispatcher.snapshot(d)
      assert snap.core == before.core and snap.held_back == before.held_back
      assert [{:dispatch, _}] = Map.keys(snap.retries)
      assert db_calc_node(a).status == :pending and db_calc_node(a).attempts == 0
      assert db_calc_node(b).status == :pending and db_calc_node(b).attempts == 0

      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)
      assert [sent, sent] = FlakyCalcStore.calls(:dispatch_each)
      assert snap.retries == %{} and snap.failures == %{}
      assert MapSet.new(queued_calc_nodes(snap)) == MapSet.new([a, b])
      assert db_calc_node(a).attempts == 1 and db_calc_node(b).attempts == 1
    end
  end

  describe "held back for capacity" do
    test "a failed write still answers and keeps each calculation node by what became of it" do
      {:ok, _} = FlakyCalcStore.start_link()

      %{d: d} =
        start_dispatcher(calc_store: FlakyCalcStore, work_queue_capacity: 1, bundle_size: 1)

      [a, b] = pending_calc_nodes(1, 2)

      FlakyCalcStore.fail_next(:dispatch_each, 1)

      assert {:ok, [{:retrying, :calc_store_down}, :held_back]} =
               Dispatcher.enqueue(d, [{a, 0}, {b, 0}])

      assert [%{calc_id: ^b}] = Dispatcher.snapshot(d).held_back
    end

    test "a refused first dispatch is kept, not lost: pending in the calculation store, answered :held_back" do
      %{d: d} = start_dispatcher(work_queue_capacity: 1, bundle_size: 1)
      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{b, 3}])

      snap = Dispatcher.snapshot(d)
      assert [%{calc_id: ^b, priority: 3, spec: nil}] = snap.held_back
      assert queued_calc_nodes(snap) == [a]
      assert db_calc_node(b).status == :pending and db_calc_node(b).attempts == 0
      refute Enum.any?(snap.core.work_items, fn {_, t} -> t.calc_node == b end)
    end

    # obligation: rule-success.HeldBackCalculationNodeDispatched
    test "held items take the room an assignment frees, highest priority first, then oldest" do
      %{d: d, transport: t} = start_dispatcher(work_queue_capacity: 1, bundle_size: 1)
      [a, b, c, e] = pending_calc_nodes(1, 4)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])

      assert {:ok, [:held_back, :held_back, :held_back]} =
               Dispatcher.enqueue(d, [{b, 0}, {c, 5}, {e, 5}])

      for w <- [:w1, :w2, :w3] do
        assert :ok = Dispatcher.register_worker(d, w, :build)
        assert :ok = Dispatcher.worker_ready(d, w)
      end

      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)

      # The assignment of a freed the room: c (priority 5, arrived first) is dispatched.
      snap = Dispatcher.snapshot(d)
      assert db_calc_node(c).status == :computing and db_calc_node(c).attempts == 1
      assert db_calc_node(e).status == :pending and db_calc_node(e).attempts == 0
      assert db_calc_node(b).status == :pending and db_calc_node(b).attempts == 0
      assert queued_calc_nodes(snap) == [c]
      assert Enum.map(snap.held_back, & &1.calc_id) == [b, e]

      assert {:ok, [_]} = Dispatcher.assign(d, :w2)
      assert db_calc_node(e).status == :computing
      assert db_calc_node(b).status == :pending

      assert {:ok, [_]} = Dispatcher.assign(d, :w3)
      assert db_calc_node(b).status == :computing and db_calc_node(b).attempts == 1
      assert Dispatcher.snapshot(d).held_back == []

      assert [{:w1, [%{calc_id: ^a}]}, {:w2, [%{calc_id: ^c}]}, {:w3, [%{calc_id: ^e}]}] =
               FakeTransport.sent(t)
    end

    test "a fresh offer does not take room while an older held item waits for a failed release" do
      {:ok, _} = FlakyCalcStore.start_link()
      # The start timeout is long: it must not fire with the release retry at 1000 ms.
      %{d: d, clock: c} =
        start_dispatcher(
          calc_store: FlakyCalcStore,
          work_queue_capacity: 1,
          bundle_size: 1,
          start_timeout_ms: 60_000
        )

      [a, b, x] = pending_calc_nodes(1, 3)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)

      # The assignment frees room, but the calculation store refuses the dispatch of b.
      FlakyCalcStore.fail_next(:dispatch_each, 1)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      assert Enum.map(Dispatcher.snapshot(d).held_back, & &1.calc_id) == [b]
      assert db_calc_node(b).status == :pending

      # x has room, but b is older: x is held back too and makes no calculation store call.
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{x, 0}])
      assert db_calc_node(x).status == :pending and db_calc_node(x).attempts == 0
      assert length(FlakyCalcStore.calls(:dispatch_each)) == 2

      # The retry of the failed dispatch takes b; x keeps waiting behind it.
      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)
      assert snap.failures == %{}
      assert db_calc_node(b).status == :computing and db_calc_node(b).attempts == 1

      assert Enum.map(snap.held_back, & &1.calc_id) == [x]
      assert db_calc_node(x).status == :pending
    end

    test "a retry is requeued past the capacity and is never held back" do
      %{d: d} = start_dispatcher(work_queue_capacity: 1, bundle_size: 1)
      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)

      # The assignment takes a and dispatches b into the room it frees.
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      assert Dispatcher.snapshot(d).held_back == []

      # The worker dies holding a: a is requeued with its second attempt, past the capacity.
      Dispatcher.worker_exited(d, :w1, "killed")
      snap = Dispatcher.snapshot(d)
      assert snap.held_back == []
      assert db_calc_node(a).status == :computing and db_calc_node(a).attempts == 2
      assert Enum.sort(queued_calc_nodes(snap)) == Enum.sort([a, b])
    end
  end

  describe "enqueue with a spec" do
    test "a 3-tuple item keeps its spec as the work item payload, sent and requeued with it" do
      %{d: d, transport: t, clock: c} = start_dispatcher(bundle_size: 2, work_queue_capacity: 10)
      [a, b] = pending_calc_nodes(1, 2)
      spec = %{model: :model_a, as_of: @as_of, inputs: [], prerequisites: []}

      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0, spec}, {b, 0, spec}])
      snap = Dispatcher.snapshot(d)
      assert Enum.all?(snap.core.work_items, fn {_, tk} -> tk.payload == spec end)

      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_, _]} = Dispatcher.assign(d, :w1)
      assert [{:w1, jobs}] = FakeTransport.sent(t)
      assert Enum.all?(jobs, &(&1.payload == spec))

      # The start timeout counts an attempt against the attributed work item and requeues the rest: the requeued
      # work items keep the spec.
      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)
      queued = for {_, tk} <- snap.core.work_items, tk.phase == :queued, do: tk
      assert queued != []
      assert Enum.all?(queued, &(&1.payload == spec))
    end

    test "a 2-tuple item has no payload" do
      %{d: d} = start_dispatcher()
      [a] = pending_calc_nodes(1, 1)

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert [%{payload: nil}] = Map.values(Dispatcher.snapshot(d).core.work_items)
    end
  end

  describe "spec validation" do
    test "a refused spec is answered before the calculation store is called; its calculation node is untouched" do
      {:ok, _} = FlakyCalcStore.start_link()

      %{d: d} =
        start_dispatcher(
          calc_store: FlakyCalcStore,
          validate_spec: &Veridian.Worker.Wire.validate_spec/1
        )

      [a, b] = pending_calc_nodes(1, 2)

      assert {:ok, [{:invalid_spec, _}, :ok]} =
               Dispatcher.enqueue(d, [{a, 0, nil}, {b, 0, valid_spec()}])

      # Only the accepted item reaches the calculation store.
      assert [[[{^b, _key}]]] = FlakyCalcStore.calls(:dispatch_each)
      assert db_calc_node(a).status == :pending and db_calc_node(a).attempts == 0
      assert queued_calc_nodes(Dispatcher.snapshot(d)) == [b]
    end

    test "a valid spec is accepted by the production validator" do
      %{d: d} = start_dispatcher(validate_spec: &Veridian.Worker.Wire.validate_spec/1)
      [a] = pending_calc_nodes(1, 1)

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0, valid_spec()}])
    end

    test "the default validator accepts a nil spec" do
      %{d: d} = start_dispatcher()
      [a] = pending_calc_nodes(1, 1)

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0, nil}])
    end
  end
end
