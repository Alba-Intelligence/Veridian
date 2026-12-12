defmodule Veridian.DispatcherHostLossTest do
  # Host loss (spec 07b HostLost): every worker of a lost host is handled by
  # workers_lost/3, and work is offered once, after all of them. Real calculation store,
  # fake transport, manual clock.
  use Veridian.DataCase, async: false

  alias Veridian.{Dispatcher, Id, CalcStore}
  alias Veridian.Store.CalcNode
  alias Veridian.Test.{FakeTransport, ManualClock}

  @as_of ~U[2026-11-20 00:00:00.000000Z]

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "host-loss-#{n}"))

  defp pending_calc_nodes(from, count) do
    req = Ecto.UUID.generate()
    steps = for i <- from..(from + count - 1), do: {Ecto.UUID.generate(), i}
    {:ok, :ok} = CalcStore.submit(req, Map.new(steps, fn {s, _} -> {s, []} end))
    Enum.each(steps, fn {s, i} -> {:ok, :created} = CalcStore.bind(s, calc(i), @as_of) end)
    for i <- from..(from + count - 1), do: calc(i)
  end

  defp attempts(calc_id),
    do: Enum.find(Ash.read!(CalcNode), &(&1.calc_digest == calc_id.digest)).attempts

  defp start_dispatcher(opts) do
    {:ok, clock} = ManualClock.start_link()
    {:ok, transport} = FakeTransport.start_link()

    defaults = [
      clock: ManualClock.clock(clock),
      transport: FakeTransport.transport(transport),
      mode: :auto,
      bundle_size: 2,
      work_queue_capacity: 10,
      start_timeout_ms: 1_000,
      retry_backoff_ms: 1_000,
      retry_backoff_max_ms: 8_000,
      alert_after: 3,
      alert: fn _event -> :ok end
    ]

    {:ok, d} = Dispatcher.start_link(Keyword.merge(defaults, opts))
    %{d: d, transport: transport, clock: clock}
  end

  # A worker that is registered and ready, so an idle worker is offered work.
  defp ready(d, worker) do
    assert :ok = Dispatcher.register_worker(d, worker, :build)
    assert :ok = Dispatcher.worker_ready(d, worker)
    _ = Dispatcher.snapshot(d)
  end

  defp phase(snap, id), do: Map.fetch!(snap.core.work_items, id).phase

  test "a host loss counts an attempt against the started work item only and offers nothing to a lost idle sibling" do
    %{d: d, transport: t} = start_dispatcher([])
    [a, b] = pending_calc_nodes(1, 2)
    assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])

    ready(d, :w1)
    assert [{:w1, [%{work_item_id: ta}, %{work_item_id: tb}]}] = FakeTransport.sent(t)
    ready(d, :w2)
    sent_before = FakeTransport.sent(t)

    Dispatcher.report_started(d, :w1, ta)
    _ = Dispatcher.snapshot(d)
    attempts_before = {attempts(a), attempts(b)}

    Dispatcher.workers_lost(d, "H", [:w1, :w2], "heartbeat lost")
    snap = Dispatcher.snapshot(d)

    assert FakeTransport.sent(t) == sent_before
    assert {attempts(a), attempts(b)} == {elem(attempts_before, 0) + 1, elem(attempts_before, 1)}
    assert phase(snap, tb) == :queued
    refute Map.has_key?(snap.core.work_items, ta)
    assert FakeTransport.stopped(t) == [{:w1, "heartbeat lost"}, {:w2, "heartbeat lost"}]
    assert snap.core.workers.w1.lifecycle == :stopped
    assert snap.core.workers.w2.lifecycle == :stopped
  end

  test "a lost host with a started work item on one worker and a bundle on another counts one work item" do
    %{d: d, transport: t} = start_dispatcher([])
    [a, b, c, e] = pending_calc_nodes(1, 4)
    assert {:ok, [:ok, :ok, :ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}, {c, 0}, {e, 0}])

    ready(d, :w1)
    ready(d, :w2)

    assert [{:w1, [%{work_item_id: ta}, _]}, {:w2, [%{work_item_id: tc}, %{work_item_id: te}]}] =
             FakeTransport.sent(t)

    Dispatcher.report_started(d, :w1, ta)
    _ = Dispatcher.snapshot(d)
    before = Enum.map([a, b, c, e], &attempts/1)

    Dispatcher.workers_lost(d, "H", [:w1, :w2], "heartbeat lost")
    snap = Dispatcher.snapshot(d)

    # Only the started work item is counted; a worker with nothing started counts no attempt.
    assert Enum.map([a, b, c, e], &attempts/1) == [Enum.at(before, 0) + 1 | tl(before)]
    assert phase(snap, tc) == :queued
    assert phase(snap, te) == :queued
    assert length(FakeTransport.sent(t)) == 2
  end

  test "work is offered once, after every lost worker: a surviving idle worker gets the requeued work items" do
    %{d: d, transport: t} = start_dispatcher([])
    [a, b, c, e] = pending_calc_nodes(1, 4)
    assert {:ok, [:ok, :ok, :ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}, {c, 0}, {e, 0}])

    ready(d, :w1)
    ready(d, :w2)
    assert [{:w1, [%{work_item_id: ta}, _]}, {:w2, _}] = FakeTransport.sent(t)
    ready(d, :w3)
    Dispatcher.report_started(d, :w1, ta)
    _ = Dispatcher.snapshot(d)

    Dispatcher.workers_lost(d, "H", [:w1, :w2], "heartbeat lost")
    _ = Dispatcher.snapshot(d)

    sent_to_w3 = for {:w3, jobs} <- FakeTransport.sent(t), do: jobs
    assert [jobs] = sent_to_w3
    assert length(jobs) == 2
    assert FakeTransport.stopped(t) == [{:w1, "heartbeat lost"}, {:w2, "heartbeat lost"}]
  end

  test "a worker that registers after its host was lost is refused, stopped and never given work" do
    %{d: d, transport: t} = start_dispatcher([])
    [a] = pending_calc_nodes(1, 1)

    Dispatcher.workers_lost(d, "H", [], "heartbeat lost")
    assert :ok = Dispatcher.register_worker(d, "H/1", :build, "H")
    assert :ok = Dispatcher.worker_ready(d, "H/1")
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])

    snap = Dispatcher.snapshot(d)
    refute Map.has_key?(snap.core.workers, "H/1")
    assert FakeTransport.stopped(t) == [{"H/1", "host lost"}]
    assert FakeTransport.sent(t) == []
  end

  test "a loss that names only the host finds that host's registered workers" do
    %{d: d, transport: t} = start_dispatcher([])
    [a] = pending_calc_nodes(1, 1)
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])

    assert :ok = Dispatcher.register_worker(d, "H/1", :build, "H")
    assert :ok = Dispatcher.worker_ready(d, "H/1")
    _ = Dispatcher.snapshot(d)
    assert [{"H/1", [%{work_item_id: ta}]}] = FakeTransport.sent(t)
    Dispatcher.report_started(d, "H/1", ta)
    _ = Dispatcher.snapshot(d)
    attempts_before = attempts(a)

    Dispatcher.workers_lost(d, "H", [], "heartbeat lost")
    snap = Dispatcher.snapshot(d)

    assert snap.core.workers["H/1"].lifecycle == :stopped
    assert FakeTransport.stopped(t) == [{"H/1", "heartbeat lost"}]
    assert attempts(a) == attempts_before + 1
    refute Map.has_key?(snap.core.work_items, ta)
  end

  test "a lost worker is stopped at once even when its count fails; only the count is retried" do
    Application.put_env(:veridian, :flaky_crash_calc_store, true)
    on_exit(fn -> Application.delete_env(:veridian, :flaky_crash_calc_store) end)

    calc_store = Veridian.DispatcherHostLossTest.FlakyCrashCalcStore
    %{d: d, transport: t, clock: clock} = start_dispatcher(calc_store: calc_store)
    [a, b] = pending_calc_nodes(1, 2)
    assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
    assert :ok = Dispatcher.register_worker(d, "H/1", :build, "H")
    assert :ok = Dispatcher.worker_ready(d, "H/1")
    _ = Dispatcher.snapshot(d)
    assert [{"H/1", [%{work_item_id: ta}, %{work_item_id: tb}]}] = FakeTransport.sent(t)
    Dispatcher.report_started(d, "H/1", ta)
    _ = Dispatcher.snapshot(d)
    attempts_before = attempts(a)

    Dispatcher.workers_lost(d, "H", [], "heartbeat lost")
    snap = Dispatcher.snapshot(d)

    # Stopped and fenced at once: its reports are ignored and it gets no work.
    assert snap.core.workers["H/1"].lifecycle == :stopped
    assert FakeTransport.stopped(t) == [{"H/1", "heartbeat lost"}]
    assert snap.failures == %{{:exit, "H/1"} => 1}

    Dispatcher.report_success(d, "H/1", tb, "result-ref", "result-hash")
    assert [{"H/1", _}] = FakeTransport.sent(t)
    assert phase(Dispatcher.snapshot(d), tb) == :queued

    # The count alone is retried, with what the worker held at the loss.
    Application.delete_env(:veridian, :flaky_crash_calc_store)
    :ok = ManualClock.advance(clock, 1_000)
    snap = Dispatcher.snapshot(d)
    assert snap.failures == %{}
    assert attempts(a) == attempts_before + 1
    refute Map.has_key?(snap.core.work_items, ta)
    assert [{"H/1", _}] = FakeTransport.sent(t)
  end
end

defmodule Veridian.DispatcherHostLossTest.FlakyCrashCalcStore do
  # The real calculation store, except that crash_bundle fails while :flaky_crash_calc_store is set.
  @moduledoc false
  alias Veridian.CalcStore

  def dispatch_each(calc_ids), do: CalcStore.dispatch_each(calc_ids)
  def commit_bundle(items, opts \\ []), do: CalcStore.commit_bundle(items, opts)
  def recovery_set, do: CalcStore.recovery_set()
  def new_keys(n), do: CalcStore.new_keys(n)
  def lookup(calc_id), do: CalcStore.lookup(calc_id)
  def open_attempts(assignments), do: CalcStore.open_attempts(assignments)

  def crash_bundle(items, opts \\ []) do
    if Application.get_env(:veridian, :flaky_crash_calc_store, false),
      do: {:error, :database_timeout},
      else: CalcStore.crash_bundle(items, opts)
  end
end
