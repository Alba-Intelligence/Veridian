defmodule Veridian.StartTimesTest.CalcStore do
  @moduledoc """
  `Veridian.CalcStore` for the dispatcher with the start writes failable on demand
  (D-104 item 4). `fail_next(op, n)` makes the next n calls of `op` answer
  `{:error, :calc_store_down}` without touching the database.
  """

  alias Veridian.CalcStore

  def start_link, do: Agent.start_link(fn -> %{fail: %{}} end, name: __MODULE__)

  def fail_next(op, n),
    do: Agent.update(__MODULE__, fn s -> %{s | fail: Map.update(s.fail, op, n, &(&1 + n))} end)

  defp guard(op, fun) do
    fail? =
      Agent.get_and_update(__MODULE__, fn s ->
        case Map.get(s.fail, op, 0) do
          0 -> {false, s}
          n -> {true, %{s | fail: Map.put(s.fail, op, n - 1)}}
        end
      end)

    if fail?, do: {:error, :calc_store_down}, else: fun.()
  end

  def dispatch_each(items), do: CalcStore.dispatch_each(items)

  def commit_bundle(items, opts),
    do: guard(:commit_bundle, fn -> CalcStore.commit_bundle(items, opts) end)

  def crash_bundle(items, opts), do: CalcStore.crash_bundle(items, opts)
  def open_attempts(assignments), do: CalcStore.open_attempts(assignments)
  def recovery_set, do: CalcStore.recovery_set()
  def new_keys(n), do: CalcStore.new_keys(n)
  def lookup(calc_id), do: CalcStore.lookup(calc_id)

  def start_work_item(calc_id, purpose, key, at),
    do: guard(:start_work_item, fn -> CalcStore.start_work_item(calc_id, purpose, key, at) end)

  def clear_start(calc_id, purpose, key),
    do: guard(:clear_start, fn -> CalcStore.clear_start(calc_id, purpose, key) end)

  def clear_recovered_starts, do: CalcStore.clear_recovered_starts()
end

defmodule Veridian.StartTimesTest do
  # Per-calculation node start times (D-104 item 4; 02b dispatched_at, 02c recompute_started_at,
  # 07d ControlPlaneRecovered). The start is set when a worker reports a work item
  # started, cleared when the work item is reported, and cleared by every write that
  # takes the calculation node out of computing or moves its key. Real calculation store and database.
  use Veridian.DataCase, async: false

  alias Veridian.{Dispatcher, Id, CalcStore}
  alias Veridian.StartTimesTest.CalcStore, as: DoubleCalcStore
  alias Veridian.Store.CalcNode
  alias Veridian.Test.{FakeTransport, ManualClock}

  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @at ~U[2026-11-20 10:00:00.000000Z]

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "start-calc-#{n}"))
  defp result(n), do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "start-result-#{n}"))
  defp row(c), do: Ash.get!(CalcNode, c.digest)

  # One step per name, all in one request, each bound to its calc.
  defp bind_calc_nodes(names) do
    steps = Map.new(names, &{&1, Ecto.UUID.generate()})
    {:ok, :ok} = CalcStore.submit(Ecto.UUID.generate(), Map.new(steps, fn {_, s} -> {s, []} end))
    {:ok, _} = CalcStore.bind_bundle(Enum.map(names, &{steps[&1], calc(&1), @as_of}))
    steps
  end

  # A computing calculation node with key `k`.
  defp computing_calc_node(n) do
    bind_calc_nodes([n])
    [k] = CalcStore.new_keys(1)
    assert {:ok, [:ok]} = CalcStore.dispatch_each([{calc(n), k}])
    k
  end

  # A calculation node with a recomputation in flight; returns its remat_key.
  defp recomputing_calc_node(n) do
    steps = bind_calc_nodes([n])
    c = calc(n)
    [k0] = CalcStore.new_keys(1)
    assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k0}])
    assert {:ok, [:ok]} = CalcStore.commit_bundle([{:succeeded, c, result(n), k0}])
    assert {:ok, :ok} = CalcStore.step_done(steps[n])
    assert {:ok, :ok} = CalcStore.cool(c)
    assert {:ok, :ok} = CalcStore.purge(c)
    assert {:ok, :ok} = CalcStore.rerun(c)
    row(c).remat_key
  end

  describe "calculation store start writes" do
    # obligation: rule-success.ComputationStartsRunning
    test "a start is set for the current computation key only" do
      k = computing_calc_node(:a)
      c = calc(:a)

      assert {:ok, 0} = CalcStore.start_work_item(c, :computation, k + 1_000_000, @at)
      assert row(c).dispatched_at == nil

      assert {:ok, 1} = CalcStore.start_work_item(c, :computation, k, @at)
      assert row(c).dispatched_at == @at
      assert row(c).dispatch_key == k
    end

    test "a work item with no key writes nothing" do
      bind_calc_nodes([:a])
      assert {:ok, [:ok]} = CalcStore.dispatch_each([calc(:a)])

      assert {:ok, 0} = CalcStore.start_work_item(calc(:a), :computation, nil, @at)
      assert row(calc(:a)).dispatched_at == nil
    end

    test "a recomputation start is fenced by remat_key while in flight" do
      rk = recomputing_calc_node(:r)
      c = calc(:r)

      assert {:ok, 0} = CalcStore.start_work_item(c, :recomputation, rk + 1_000_000, @at)
      assert row(c).recompute_started_at == nil

      assert {:ok, 1} = CalcStore.start_work_item(c, :recomputation, rk, @at)
      assert row(c).recompute_started_at == @at
    end

    test "a report clears the start of its key; another key changes nothing" do
      k = computing_calc_node(:a)
      c = calc(:a)
      assert {:ok, 1} = CalcStore.start_work_item(c, :computation, k, @at)

      assert {:ok, 0} = CalcStore.clear_start(c, :computation, k + 1_000_000)
      assert row(c).dispatched_at == @at

      assert {:ok, 1} = CalcStore.clear_start(c, :computation, k)
      assert row(c).dispatched_at == nil
      assert row(c).status == :computing
    end

    test "a commit clears the start" do
      k = computing_calc_node(:a)
      c = calc(:a)
      assert {:ok, 1} = CalcStore.start_work_item(c, :computation, k, @at)

      assert {:ok, [:ok]} = CalcStore.commit_bundle([{:succeeded, c, result(:a), k}])
      assert %{status: :complete, dispatched_at: nil} = row(c)
    end

    test "a crash clears the start and moves the key" do
      k = computing_calc_node(:a)
      c = calc(:a)
      [next] = CalcStore.new_keys(1)
      assert {:ok, 1} = CalcStore.start_work_item(c, :computation, k, @at)

      assert {:ok, [:ok]} = CalcStore.crash_bundle([{:computation, c, k, next}])
      assert %{status: :pending, dispatched_at: nil, dispatch_key: ^next} = row(c)
    end

    test "a stale crash changes no start" do
      k = computing_calc_node(:a)
      c = calc(:a)
      [other, next] = CalcStore.new_keys(2)
      assert {:ok, 1} = CalcStore.start_work_item(c, :computation, k, @at)

      assert {:ok, [{:stale, :computing}]} =
               CalcStore.crash_bundle([{:computation, c, other, next}])

      assert row(c).dispatched_at == @at
    end

    test "recovery clears the start of every computing calculation node and recomputing payload" do
      k = computing_calc_node(:a)
      rk = recomputing_calc_node(:r)
      assert {:ok, 1} = CalcStore.start_work_item(calc(:a), :computation, k, @at)
      assert {:ok, 1} = CalcStore.start_work_item(calc(:r), :recomputation, rk, @at)

      assert :ok = CalcStore.clear_recovered_starts()

      assert %{dispatched_at: nil, dispatch_key: ^k} = row(calc(:a))
      assert %{recompute_started_at: nil, remat_key: ^rk} = row(calc(:r))
    end

    test "the start is left out of the snapshot" do
      k = computing_calc_node(:a)
      assert {:ok, 1} = CalcStore.start_work_item(calc(:a), :computation, k, @at)

      calc_node = Map.fetch!(CalcStore.snapshot().calc_nodes, calc(:a))
      refute Map.has_key?(calc_node, :dispatched_at)
      refute Map.has_key?(calc_node, :recompute_started_at)
    end
  end

  defp start_dispatcher(opts \\ []) do
    {:ok, _} = DoubleCalcStore.start_link()
    {:ok, clock} = ManualClock.start_link()
    {:ok, transport} = FakeTransport.start_link()
    test = self()

    defaults = [
      clock: ManualClock.clock(clock),
      transport: FakeTransport.transport(transport),
      calc_store: DoubleCalcStore,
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
    d
  end

  defp pending(n) do
    req = Ecto.UUID.generate()
    step = Ecto.UUID.generate()
    {:ok, :ok} = CalcStore.submit(req, %{step => []})
    {:ok, :created} = CalcStore.bind(step, calc(n), @as_of)
    calc(n)
  end

  # Enqueues `a`, gives it to worker `w` and reports it started. Answers the work item id.
  defp running(d, a, w) do
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
    assert :ok = Dispatcher.register_worker(d, w, :build)
    assert :ok = Dispatcher.worker_ready(d, w)
    assert {:ok, [work_item]} = Dispatcher.assign(d, w)
    Dispatcher.report_started(d, w, work_item)
    _ = Dispatcher.snapshot(d)
    work_item
  end

  test "a started report sets the start; the report clears it before the commit" do
    d = start_dispatcher()
    a = pending(:a)
    work_item = running(d, a, :w1)
    assert %DateTime{} = row(a).dispatched_at

    # The commit fails, so the calculation node still computes: only the report's clear ran.
    DoubleCalcStore.fail_next(:commit_bundle, 1)
    Dispatcher.report_success(d, :w1, work_item, "ref-a", result(:a))
    _ = Dispatcher.snapshot(d)

    assert %{status: :computing, dispatched_at: nil} = row(a)
  end

  test "a failing start write alerts and leaves dispatch behaviour unchanged" do
    d = start_dispatcher()
    a = pending(:a)
    DoubleCalcStore.fail_next(:start_work_item, 1)

    work_item = running(d, a, :w1)

    assert_received {:alert, {:start_write_failed, :computation, ^a, {:error, :calc_store_down}}}
    assert row(a).dispatched_at == nil

    # The work item is started and its compute timer is armed, as without the failure.
    snap = Dispatcher.snapshot(d)
    assert %{started: true, phase: :assigned} = snap.core.work_items[work_item]
    assert %{kind: :compute} = snap.armed[:w1]

    # The report and the commit go through as without the failure.
    :ok = Dispatcher.report_success(d, :w1, work_item, "ref-a", result(:a))
    _ = Dispatcher.snapshot(d)
    assert %{status: :complete} = row(a)
    assert_received {:settled, {^a, :settled}}
    assert Process.alive?(d)
  end

  test "a worker lost while computing clears the start with its crash" do
    d = start_dispatcher()
    a = pending(:a)
    _work_item = running(d, a, :w1)
    assert %DateTime{} = row(a).dispatched_at

    old_key = row(a).dispatch_key

    Dispatcher.worker_lost(d, :w1)
    _ = Dispatcher.snapshot(d)

    # The crash counted an attempt and requeued the work item under the next key:
    # the old start is gone, the calculation node has no start until the new work item starts.
    assert %{dispatched_at: nil} = row(a)
    assert row(a).dispatch_key != old_key
  end

  test "recovery clears the start of the recovered computing calculation node" do
    k = computing_calc_node(:a)
    assert {:ok, 1} = CalcStore.start_work_item(calc(:a), :computation, k, @at)

    d = start_dispatcher(recover: true)
    # Recovery runs after init, before any message: a snapshot waits for it.
    _ = Dispatcher.snapshot(d)
    assert row(calc(:a)).dispatched_at == nil
    assert row(calc(:a)).dispatch_key == k
  end
end
