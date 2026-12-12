defmodule Veridian.DispatcherFenceTest do
  # Fencing keys in the dispatcher (D-104, increment 3b work package 5; model
  # calc_store_fence.qnt; 07d BundleCommitted, WorkItemFollowsCalcStore, WorkerDies,
  # WorkerStoppedForTimeout, ControlPlaneRecovered). Each write site loses a reply
  # that committed; the retry re-sends the same keys and the dispatcher follows
  # the calculation store. Real calculation store and database.
  use Veridian.DataCase, async: false

  alias Veridian.{Dispatcher, Id, CalcStore}
  alias Veridian.Test.LostReplyCalcStore
  alias Veridian.Test.{FakeTransport, ManualClock}

  @as_of ~U[2026-11-20 00:00:00.000000Z]

  setup do
    {:ok, _} = LostReplyCalcStore.start_link()
    :ok
  end

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "fence-#{n}"))

  defp result_for(calc_id),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "result:" <> calc_id.digest))

  defp pending_calc_nodes(from, count) do
    req = Ecto.UUID.generate()
    steps = for i <- from..(from + count - 1), do: {Ecto.UUID.generate(), i}
    {:ok, :ok} = CalcStore.submit(req, Map.new(steps, fn {s, _} -> {s, []} end))
    Enum.each(steps, fn {s, i} -> {:ok, :created} = CalcStore.bind(s, calc(i), @as_of) end)
    for i <- from..(from + count - 1), do: calc(i)
  end

  defp start_dispatcher(opts \\ []) do
    {:ok, clock} = ManualClock.start_link()
    {:ok, transport} = FakeTransport.start_link()
    test = self()

    defaults = [
      clock: ManualClock.clock(clock),
      transport: FakeTransport.transport(transport),
      calc_store: LostReplyCalcStore,
      mode: :manual,
      bundle_size: 1,
      work_queue_capacity: 10,
      start_timeout_ms: 60_000,
      compute_timeout_ms: 5_000,
      retry_backoff_ms: 1_000,
      retry_backoff_max_ms: 8_000,
      alert_after: 3,
      alert: fn event -> send(test, {:alert, event}) end,
      on_settled: fn event -> send(test, {:settled, event}) end
    ]

    {:ok, d} = Dispatcher.start_link(Keyword.merge(defaults, opts))
    %{d: d, clock: clock, transport: transport}
  end

  defp calc_node_of(c), do: CalcStore.lookup(c)
  defp dispatch_key(c), do: Map.get(calc_node_of(c), :dispatch_key)

  defp work_items_of(d, c) do
    for {_id, t} <- Dispatcher.snapshot(d).core.work_items, t.calc_node == c, do: t
  end

  # 07d WorkItemFollowsCalcStore: each computing calculation node has exactly one work item, with the
  # calculation node's current key; a calculation node that is not computing has none.
  defp assert_one_work_item_each(d, calcs) do
    for c <- calcs do
      case calc_node_of(c) do
        %{status: :computing} = n ->
          assert [t] = work_items_of(d, c),
                 "calculation node #{c.digest} computing with #{length(work_items_of(d, c))} work items"

          assert t.key == Map.get(n, :dispatch_key)

        _ ->
          assert work_items_of(d, c) == []
      end
    end
  end

  defp ready(d, w) do
    assert :ok = Dispatcher.register_worker(d, w, :build)
    assert :ok = Dispatcher.worker_ready(d, w)
    _ = Dispatcher.snapshot(d)
  end

  # Advances the clock, then waits until the dispatcher has handled what fired.
  defp advance(d, c, ms) do
    ManualClock.advance(c, ms)
    _ = Dispatcher.snapshot(d)
  end

  # Enqueues `a`, gives it to `w` and starts it. Answers the work item id and its key.
  defp running(d, a, w) do
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
    ready(d, w)
    assert {:ok, [ta]} = Dispatcher.assign(d, w)
    Dispatcher.report_started(d, w, ta)
    _ = Dispatcher.snapshot(d)
    {ta, dispatch_key(a)}
  end

  describe "first dispatch" do
    test "a lost enqueue reply: a repeated enqueue and the retry re-send the same key, one work item" do
      %{d: d, clock: c} = start_dispatcher()
      [a] = pending_calc_nodes(1, 1)

      LostReplyCalcStore.lose_next(:dispatch_each, 1)
      assert {:ok, [{:retrying, :timeout}]} = Dispatcher.enqueue(d, [{a, 0}])
      # The write committed: the calculation node computes with the key the dispatcher drew.
      assert %{status: :computing, attempts: 1, dispatch_key: k} = calc_node_of(a)
      assert is_integer(k)

      # The caller enqueues again: the same key, a replay, one work item.
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert [[[{^a, ^k}]], [[{^a, ^k}]]] = LostReplyCalcStore.calls(:dispatch_each)
      assert_one_work_item_each(d, [a])

      # The dispatcher's own retry finds the calculation node answered: still one work item.
      advance(d, c, 1_000)
      snap = Dispatcher.snapshot(d)
      assert snap.retries == %{} and snap.failures == %{}
      assert_one_work_item_each(d, [a])
      assert calc_node_of(a).attempts == 1
    end

    test "a lost enqueue reply with no repeat: the retry queues the work item with the same key" do
      %{d: d, clock: c} = start_dispatcher()
      [a] = pending_calc_nodes(1, 1)

      LostReplyCalcStore.lose_next(:dispatch_each, 1)
      assert {:ok, [{:retrying, :timeout}]} = Dispatcher.enqueue(d, [{a, 0}])
      k = dispatch_key(a)

      advance(d, c, 1_000)
      assert [[[{^a, ^k}]], [[{^a, ^k}]]] = LostReplyCalcStore.calls(:dispatch_each)
      assert_one_work_item_each(d, [a])
      assert Dispatcher.snapshot(d).retries == %{}
      assert calc_node_of(a).attempts == 1
    end

    test "a lost release reply: the held calculation node is sent again with the same key, one work item" do
      %{d: d, clock: c} = start_dispatcher(work_queue_capacity: 1)
      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{b, 0}])
      ready(d, :w1)

      # The assignment frees room; the release of b commits and its reply is lost.
      LostReplyCalcStore.lose_next(:dispatch_each, 1)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      assert %{status: :computing, dispatch_key: kb} = calc_node_of(b)
      assert [%{calc_id: ^b}] = Dispatcher.snapshot(d).held_back

      advance(d, c, 1_000)
      assert [_, [[{^b, ^kb}]], [[{^b, ^kb}]]] = LostReplyCalcStore.calls(:dispatch_each)
      assert Dispatcher.snapshot(d).held_back == []
      assert_one_work_item_each(d, [a, b])
      assert calc_node_of(b).attempts == 1
    end

    test "keys that cannot be drawn: enqueue is not accepted and writes nothing" do
      %{d: d} = start_dispatcher()
      [a] = pending_calc_nodes(1, 1)

      LostReplyCalcStore.fail_keys_next(1)
      assert {:error, {:not_accepted, _}} = Dispatcher.enqueue(d, [{a, 0}])
      assert LostReplyCalcStore.calls(:dispatch_each) == []
      assert calc_node_of(a).status == :pending
      assert work_items_of(d, a) == []

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert_one_work_item_each(d, [a])
    end
  end

  describe "crash writes" do
    test "a lost crash reply on a process exit: the retry is replayed, counted once, next key queued" do
      %{d: d, clock: c} = start_dispatcher()
      [a] = pending_calc_nodes(1, 1)
      {_ta, k1} = running(d, a, :w1)

      LostReplyCalcStore.lose_next(:crash_bundle, 1)
      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)
      assert %{status: :computing, attempts: 2, dispatch_key: k2} = calc_node_of(a)
      assert k2 != k1

      advance(d, c, 1_000)

      assert [[[{:computation, ^a, ^k1, ^k2}]], [[{:computation, ^a, ^k1, ^k2}]]] =
               LostReplyCalcStore.calls(:crash_bundle)

      assert LostReplyCalcStore.counts() == %{k1 => 1}
      assert calc_node_of(a).attempts == 2
      assert [%{phase: :queued, key: ^k2}] = work_items_of(d, a)
      assert_one_work_item_each(d, [a])
      assert Dispatcher.snapshot(d).retries == %{}
    end

    test "a lost crash reply on a compute timeout: the retry is replayed, counted once" do
      %{d: d, clock: c, transport: t} = start_dispatcher()
      [a] = pending_calc_nodes(1, 1)
      {_ta, k1} = running(d, a, :w1)

      LostReplyCalcStore.lose_next(:crash_bundle, 1)
      advance(d, c, 5_000)
      assert %{status: :computing, attempts: 2, dispatch_key: k2} = calc_node_of(a)

      advance(d, c, 1_000)

      assert [[[{:computation, ^a, ^k1, ^k2}]], [[{:computation, ^a, ^k1, ^k2}]]] =
               LostReplyCalcStore.calls(:crash_bundle)

      assert LostReplyCalcStore.counts() == %{k1 => 1}
      assert [%{phase: :queued, key: ^k2}] = work_items_of(d, a)
      assert_one_work_item_each(d, [a])
      assert FakeTransport.stopped(t) == [{:w1, "timeout"}]
    end

    test "keys that cannot be drawn at a timeout: retried like a calculation store failure, written once" do
      %{d: d, clock: c} = start_dispatcher()
      [a] = pending_calc_nodes(1, 1)
      {_ta, k1} = running(d, a, :w1)

      LostReplyCalcStore.fail_keys_next(1)
      advance(d, c, 5_000)
      assert LostReplyCalcStore.calls(:crash_bundle) == []
      assert Dispatcher.snapshot(d).failures == %{{:compute_timeout, :w1} => 1}

      advance(d, c, 1_000)
      assert [[[{:computation, ^a, ^k1, _k2}]]] = LostReplyCalcStore.calls(:crash_bundle)
      assert LostReplyCalcStore.counts() == %{k1 => 1}
      assert_one_work_item_each(d, [a])
    end
  end

  describe "bundle commit" do
    test "a lost commit reply: the retry is replayed and settles once" do
      %{d: d, clock: c} = start_dispatcher()
      [a] = pending_calc_nodes(1, 1)
      {ta, k1} = running(d, a, :w1)

      LostReplyCalcStore.lose_next(:commit_bundle, 1)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert calc_node_of(a).status == :complete
      refute_received {:settled, _}

      advance(d, c, 1_000)
      r = result_for(a)

      assert [[[{:succeeded, ^a, ^r, ^k1}]], [[{:succeeded, ^a, ^r, ^k1}]]] =
               LostReplyCalcStore.calls(:commit_bundle)

      assert_received {:settled, {^a, :settled}}
      refute_received {:settled, _}
      snap = Dispatcher.snapshot(d)
      assert snap.core.work_items == %{} and snap.retries == %{}
      assert snap.core.workers.w1.lifecycle == :idle
    end

    test "a late success after a committed timeout crash whose reply was lost is discarded" do
      %{d: d, clock: c, transport: t} = start_dispatcher(retry_backoff_ms: 10_000)
      [a] = pending_calc_nodes(1, 1)
      {ta, k1} = running(d, a, :w1)

      LostReplyCalcStore.lose_next(:crash_bundle, 1)
      advance(d, c, 5_000)
      assert %{status: :computing, attempts: 2, dispatch_key: k2} = calc_node_of(a)

      # The old worker reports before the retry: its commit is stale.
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      snap = Dispatcher.snapshot(d)
      assert calc_node_of(a).status == :computing and calc_node_of(a).attempts == 2
      assert snap.core.workers.w1.lifecycle == :stopped
      assert FakeTransport.stopped(t) == [{:w1, "stale work item"}]
      assert [%{phase: :queued, key: ^k2}] = work_items_of(d, a)
      assert_one_work_item_each(d, [a])
      refute_received {:settled, _}

      # The old retry was superseded by the report: no second crash write.
      advance(d, c, 10_000)
      assert length(LostReplyCalcStore.calls(:crash_bundle)) == 1
      assert LostReplyCalcStore.counts() == %{k1 => 1}

      # The requeued work item completes on another worker.
      ready(d, :w2)
      assert {:ok, [tb]} = Dispatcher.assign(d, :w2)
      Dispatcher.report_started(d, :w2, tb)
      Dispatcher.report_success(d, :w2, tb, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert %{status: :complete, attempts: 2} = calc_node_of(a)
      assert_received {:settled, {^a, :settled}}
      assert_one_work_item_each(d, [a])
    end
  end

  defp recipe, do: fn _calc, _purpose -> {:ok, %{spec: 1}, 0} end

  describe "recovery" do
    test "a recovered calculation node is queued with its stored key" do
      %{d: d0} = start_dispatcher()
      [a] = pending_calc_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d0, [{a, 0}])
      k = dispatch_key(a)
      GenServer.stop(d0)

      %{d: d} = start_dispatcher(recover: true, recipe: recipe())
      assert [%{key: ^k}] = work_items_of(d, a)
      assert_one_work_item_each(d, [a])
    end

    test "a recovered calculation node with no stored key is handled with unkeyed writes" do
      [a] = pending_calc_nodes(1, 1)
      {:ok, _} = CalcStore.dispatch(a)
      assert dispatch_key(a) == nil

      %{d: d} = start_dispatcher(recover: true, recipe: recipe())
      assert [%{key: nil}] = work_items_of(d, a)
      ready(d, :w1)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)
      _ = Dispatcher.snapshot(d)

      assert [[[{:computation, ^a}]]] = LostReplyCalcStore.calls(:crash_bundle)
      assert %{status: :computing, attempts: 2} = calc_node_of(a)
      assert [%{key: nil, phase: :queued}] = work_items_of(d, a)
    end
  end
end
