defmodule Veridian.DispatcherTest.Helpers do
  @moduledoc """
  Helpers shared by the dispatcher tests: pending and computing calculation nodes, a
  dispatcher started on fakes, and the recomputation set-up. Test-only.
  """

  import ExUnit.Assertions

  alias Veridian.{Dispatcher, Id, CalcStore}
  alias Veridian.Store.CalcNode
  alias Veridian.Test.{FakeTransport, ManualClock}

  @as_of ~U[2026-11-20 00:00:00.000000Z]

  def calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "dispatcher-#{n}"))

  # Creates pending calculation nodes `from..from+count-1`, each bound to its own step.
  def pending_calc_nodes(from, count) do
    req = Ecto.UUID.generate()
    steps = for i <- from..(from + count - 1), do: {Ecto.UUID.generate(), i}
    {:ok, :ok} = CalcStore.submit(req, Map.new(steps, fn {s, _} -> {s, []} end))
    Enum.each(steps, fn {s, i} -> {:ok, :created} = CalcStore.bind(s, calc(i), @as_of) end)
    for i <- from..(from + count - 1), do: calc(i)
  end

  def db_calc_node(calc_id),
    do: Enum.find(Ash.read!(CalcNode), &(&1.calc_digest == calc_id.digest))

  def start_dispatcher(opts \\ []) do
    {:ok, clock} = ManualClock.start_link()
    {:ok, transport} = FakeTransport.start_link()
    test = self()

    defaults = [
      clock: ManualClock.clock(clock),
      transport: FakeTransport.transport(transport),
      mode: :manual,
      bundle_size: 2,
      work_queue_capacity: 10,
      start_timeout_ms: 1_000,
      retry_backoff_ms: 1_000,
      retry_backoff_max_ms: 8_000,
      alert_after: 3,
      alert: fn event -> send(test, {:alert, event}) end
    ]

    {:ok, d} = Dispatcher.start_link(Keyword.merge(defaults, opts))
    %{d: d, clock: clock, transport: transport}
  end

  def queued_calc_nodes(snap) do
    for {_id, t} <- snap.core.work_items, t.phase == :queued, do: t.calc_node
  end

  def valid_spec do
    %{
      model: Id.new!(:model_code, :sha256_v1, :crypto.hash(:sha256, "model")),
      as_of: @as_of,
      inputs: [],
      prerequisites: []
    }
  end

  # Test-only: the public enqueue/2 queues computations only. A recomputation is put into
  # the dispatch core directly, as the calculation store's rematerialisation would hand it over.
  # The work item carries the recomputation's key, as the calculation store keeps it (D-104).
  def inject_recomputation(d, calc, payload) do
    key = Map.get(CalcStore.lookup(calc), :remat_key)

    :sys.replace_state(d, fn s ->
      id = s.next_id

      {:ok, core} =
        Veridian.Dispatch.enqueue(s.core, id, calc, :recomputation, 0, payload, key: key)

      %{s | core: core, next_id: id + 1}
    end)
  end

  # Completes one calculation node through the dispatcher, purges it, and starts its recomputation
  # in the calculation store. Worker w1 is idle afterwards.
  def remat_setup(opts) do
    %{d: d, transport: t, clock: c} = start_dispatcher(opts)
    a = calc(200)
    req = Ecto.UUID.generate()
    step = Ecto.UUID.generate()
    {:ok, :ok} = CalcStore.submit(req, %{step => []})
    {:ok, :created} = CalcStore.bind(step, a, @as_of)
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
    assert :ok = Dispatcher.register_worker(d, :w1, :build)
    assert :ok = Dispatcher.worker_ready(d, :w1)
    _ = Dispatcher.snapshot(d)
    assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
    Dispatcher.report_started(d, :w1, ta)
    Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
    _ = Dispatcher.snapshot(d)
    assert db_calc_node(a).status == :complete

    # The first request's step must be done before the payload can be purged.
    {:ok, _} = CalcStore.step_done(step)
    {:ok, _} = CalcStore.cool(a)
    {:ok, _} = CalcStore.purge(a)
    req2 = Ecto.UUID.generate()
    step2 = Ecto.UUID.generate()
    {:ok, :ok} = CalcStore.submit(req2, %{step2 => []})
    assert {:ok, :existing} = CalcStore.bind(step2, a, @as_of)

    inject_recomputation(d, a, %{rebuild: 1})
    %{d: d, transport: t, clock: c, calc: a}
  end

  def queued_work_items(snap) do
    for {_id, t} <- snap.core.work_items, t.phase == :queued, do: t
  end

  def result_for(calc_id),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "result:" <> calc_id.digest))

  def queued_ids(snap) do
    for {id, t} <- snap.core.work_items, t.phase == :queued, do: id
  end

  # Calculation nodes `from..` bound and dispatched: computing, one attempt each.
  def computing_calc_nodes(from, count) do
    calcs = pending_calc_nodes(from, count)
    Enum.each(calcs, fn c -> {:ok, _} = CalcStore.dispatch(c) end)
    calcs
  end

  # A complete calculation node whose payload is purged and recomputed: one recomputation in flight.
  def recomputing_calc_node(n) do
    a = calc(n)
    req = Ecto.UUID.generate()
    step = Ecto.UUID.generate()
    {:ok, :ok} = CalcStore.submit(req, %{step => []})
    {:ok, :created} = CalcStore.bind(step, a, @as_of)
    {:ok, _} = CalcStore.dispatch(a)
    {:ok, _} = CalcStore.succeed(a, result_for(a))
    {:ok, _} = CalcStore.step_done(step)
    {:ok, _} = CalcStore.cool(a)
    {:ok, _} = CalcStore.purge(a)
    {:ok, _} = CalcStore.rerun(a)
    a
  end

  def recipe, do: fn _calc, _purpose -> {:ok, valid_spec(), 0} end
end
