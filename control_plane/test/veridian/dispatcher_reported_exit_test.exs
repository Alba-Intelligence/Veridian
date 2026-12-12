defmodule Veridian.DispatcherReportedExitTest do
  # A worker that exits after it reported its work item (D-106; model calc_store_fence.qnt
  # reportedWorkerExits; 07d WorkerDies, WorkItemFollowsCalcStore). The reported work item's
  # commit is in doubt: the dispatcher follows the calculation store instead of requeueing the
  # work item in place. Real calculation store and database.
  use Veridian.DataCase, async: false

  alias Veridian.{Dispatcher, Id, CalcStore}
  alias Veridian.Test.LostReplyCalcStore
  alias Veridian.Test.{FakeTransport, ManualClock}

  @as_of ~U[2026-11-20 00:00:00.000000Z]

  setup do
    {:ok, _} = LostReplyCalcStore.start_link()
    :ok
  end

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "reported-exit-#{n}"))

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
      alert_after: 1_000_000,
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

  describe "a worker exits after it reported its work item" do
    test "the commit committed and its reply was lost: the calculation node is complete, no work item, settled once" do
      %{d: d, clock: c} = start_dispatcher()
      [a] = pending_calc_nodes(1, 1)
      {ta, _k1} = running(d, a, :w1)

      LostReplyCalcStore.lose_next(:commit_bundle, 1)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert calc_node_of(a).status == :complete
      refute_received {:settled, _}

      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)
      assert work_items_of(d, a) == []
      assert Dispatcher.snapshot(d).retries == %{}
      assert_received {:settled, {^a, :settled}}

      advance(d, c, 10_000)
      refute_received {:settled, _}
      assert work_items_of(d, a) == []
      assert calc_node_of(a).attempts == 1
    end

    test "the commit was not committed and its reply was lost: one work item with the calculation node's current key" do
      %{d: d} = start_dispatcher()
      [a] = pending_calc_nodes(1, 1)
      {ta, k1} = running(d, a, :w1)

      LostReplyCalcStore.lose_uncommitted_next(:commit_bundle, 1)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert %{status: :computing, dispatch_key: ^k1} = calc_node_of(a)

      Dispatcher.worker_exited(d, :w1, "killed")
      snap = Dispatcher.snapshot(d)
      assert snap.retries == %{}
      assert [%{phase: :queued, key: ^k1}] = work_items_of(d, a)
      assert_one_work_item_each(d, [a])
      refute_received {:settled, _}
    end

    test "a timeout's crash write committed with its reply lost, the success reported, the commit lost: one work item with the calculation store's key, counted once" do
      %{d: d, clock: c} = start_dispatcher()
      [a] = pending_calc_nodes(1, 1)
      {ta, k1} = running(d, a, :w1)

      LostReplyCalcStore.lose_next(:crash_bundle, 1)
      advance(d, c, 5_000)
      assert %{status: :computing, attempts: 2, dispatch_key: k2} = calc_node_of(a)
      assert k2 != k1

      # The old worker reports; its commit carries the replaced key and is stale.
      LostReplyCalcStore.lose_next(:commit_bundle, 1)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert calc_node_of(a).status == :computing

      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)
      assert [%{phase: :queued, key: ^k2}] = work_items_of(d, a)
      assert_one_work_item_each(d, [a])
      assert LostReplyCalcStore.counts() == %{k1 => 1}
      assert calc_node_of(a).attempts == 2
      refute_received {:settled, _}
    end
  end
end
