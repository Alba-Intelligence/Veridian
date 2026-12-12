defmodule Veridian.DispatcherOrderPropertyTest do
  @moduledoc """
  A property test of the real `Veridian.Dispatcher` under arbitrary message
  orders, rogue ones included (policy section 7.4, bug class (c)).

  Each generated sequence runs against the calculation store database, a `ManualClock`, a
  `FakeTransport` and the `FlakyCalcStore` (which can fail the next call of an
  operation). Events are registrations, readiness, enqueues, assignments, started
  and success reports for the right work item, a work item not yet started, a foreign
  work item or a repeated report, worker exits and losses, clock advances and calculation store
  failures. After every step `Veridian.Test.TimerContract` checks the timer, retry,
  work item and calculation store contract, and the dispatcher must still be alive.
  """
  use Veridian.DataCase, async: false
  use ExUnitProperties

  alias Veridian.{Dispatch, Dispatcher, Id, CalcStore}
  alias Veridian.DispatcherTest.FlakyCalcStore
  alias Veridian.Test.{FakeTransport, ManualClock, TimerContract}

  @workers [:w1, :w2, :w3]
  @pool_size 40
  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @foreign_base 100_000

  @tag capture_log: true
  property "any message order keeps the timer, retry, work item and calculation store contract" do
    tails = StreamData.list_of(event_gen(), max_length: 25)

    check all(events <- StreamData.map(tails, &(warmup() ++ &1)), max_runs: 100) do
      run!(events)
    end
  end

  # Generators -------------------------------------------------------------------

  # Every sequence starts with w1 taking a full bundle and starting its first
  # work item, so the random tail can report another work item of w1 while the compute
  # timer of the running one is armed.
  defp warmup do
    [{:register, :w1}, {:enqueue, 3, 0}, {:ready, :w1}, {:started, :w1, :next, 0}]
  end

  defp event_gen do
    worker = StreamData.member_of(@workers)
    target = StreamData.member_of([:next, :assigned, :assigned, :foreign])
    pick = StreamData.integer(0..9)

    StreamData.frequency([
      {2, StreamData.tuple({StreamData.constant(:register), worker})},
      {3, StreamData.tuple({StreamData.constant(:ready), worker})},
      {3,
       StreamData.tuple({
         StreamData.constant(:enqueue),
         StreamData.integer(1..3),
         StreamData.integer(0..2)
       })},
      {2, StreamData.tuple({StreamData.constant(:assign), worker})},
      {6, StreamData.tuple({StreamData.constant(:started), worker, target, pick})},
      {6, StreamData.tuple({StreamData.constant(:success), worker, target, pick})},
      {1, StreamData.constant(:repeat_last)},
      {1, StreamData.tuple({StreamData.constant(:exited), worker})},
      {1, StreamData.tuple({StreamData.constant(:lost), worker})},
      {3,
       StreamData.tuple({
         StreamData.constant(:advance),
         StreamData.member_of([0, 999, 1_000, 6_000])
       })},
      {1,
       StreamData.tuple({
         StreamData.constant(:fail_calc_store),
         StreamData.member_of([:dispatch_each, :crash_bundle, :commit_bundle])
       })}
    ])
  end

  # Run --------------------------------------------------------------------------

  defp run!(events) do
    previous = Process.flag(:trap_exit, true)
    truncate!()
    pool = pending_calc_nodes(@pool_size)

    {:ok, clock} = ManualClock.start_link()
    {:ok, transport} = FakeTransport.start_link()
    {:ok, _} = FlakyCalcStore.start_link()

    {:ok, d} =
      Dispatcher.start_link(
        clock: ManualClock.clock(clock),
        transport: FakeTransport.transport(transport),
        calc_store: FlakyCalcStore,
        mode: :auto,
        bundle_size: 2,
        work_queue_capacity: 10,
        start_timeout_ms: 1_000,
        compute_timeout_ms: 5_000,
        retry_backoff_ms: 1_000,
        retry_backoff_max_ms: 8_000,
        alert_after: 3,
        alert: fn _event -> :ok end
      )

    st = %{
      d: d,
      clock: clock,
      pool: pool,
      last: nil,
      ids: {MapSet.new(), nil}
    }

    try do
      Enum.reduce(events, {st, []}, fn event, {st, trace} ->
        trace = trace ++ [event]
        {step(st, event, trace), trace}
      end)

      :ok
    after
      Enum.each([d, clock, transport, FlakyCalcStore], &stop_quietly/1)
      Process.flag(:trap_exit, previous)
    end
  end

  defp step(st, event, trace) do
    assert_alive!(st, trace)
    before = Dispatcher.snapshot(st.d)
    {st, report} = act(st, event, before)
    check!(st, before, report, trace)
  end

  # Actions ----------------------------------------------------------------------
  # Each returns the new test state and, for a report, the `{worker, work_item_id}`
  # it sent (nil otherwise).

  defp act(st, {:register, w}, _before) do
    Dispatcher.register_worker(st.d, w, :build)
    {st, nil}
  end

  defp act(st, {:ready, w}, _before) do
    Dispatcher.worker_ready(st.d, w)
    {st, nil}
  end

  defp act(st, {:enqueue, n, priority}, _before) do
    case Enum.split(st.pool, n) do
      {[], _rest} ->
        {st, nil}

      {items, rest} ->
        _ = Dispatcher.enqueue(st.d, Enum.map(items, &{&1, priority}))
        {%{st | pool: rest}, nil}
    end
  end

  defp act(st, {:assign, w}, _before) do
    _ = Dispatcher.assign(st.d, w)
    {st, nil}
  end

  defp act(st, {:started, w, target, pick}, before) do
    id = resolve(before.core, w, target, pick)
    Dispatcher.report_started(st.d, w, id)
    {%{st | last: {:started, w, id}}, {w, id}}
  end

  defp act(st, {:success, w, target, pick}, before) do
    id = resolve(before.core, w, target, pick)
    hash = result_hash(before.core, id)
    Dispatcher.report_success(st.d, w, id, :ref, hash)
    {%{st | last: {:success, w, id, hash}}, {w, id}}
  end

  defp act(st, :repeat_last, _before) do
    case st.last do
      nil ->
        {st, nil}

      {:started, w, id} ->
        Dispatcher.report_started(st.d, w, id)
        {st, {w, id}}

      {:success, w, id, hash} ->
        Dispatcher.report_success(st.d, w, id, :ref, hash)
        {st, {w, id}}
    end
  end

  defp act(st, {:exited, w}, _before) do
    Dispatcher.worker_exited(st.d, w, "exit")
    {st, nil}
  end

  defp act(st, {:lost, w}, _before) do
    Dispatcher.worker_lost(st.d, w)
    {st, nil}
  end

  defp act(st, {:advance, ms}, _before) do
    :ok = ManualClock.advance(st.clock, ms)
    {st, nil}
  end

  defp act(st, {:fail_calc_store, op}, _before) do
    FlakyCalcStore.fail_next(op, 1)
    {st, nil}
  end

  # The work item a report names: the next one the worker is due to start, one of
  # its assigned work items, or an id no work item has.
  defp resolve(core, w, :next, pick), do: Dispatch.next_to_start(core, w) || foreign(pick)

  defp resolve(core, w, :assigned, pick) do
    case assigned_ids(core, w) do
      [] -> foreign(pick)
      ids -> Enum.at(ids, rem(pick, length(ids)))
    end
  end

  defp resolve(_core, _w, :foreign, pick), do: foreign(pick)

  defp foreign(pick), do: @foreign_base + pick

  defp assigned_ids(core, w) do
    core.work_items
    |> Enum.filter(fn {_id, t} -> t.phase == :assigned and t.worker == w end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort()
  end

  defp result_hash(core, id) do
    digest =
      case Map.get(core.work_items, id) do
        %{calc_node: calc_node} -> calc_node.digest
        _ -> "no-work_item"
      end

    Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "result:" <> digest))
  end

  # Checks -----------------------------------------------------------------------

  defp check!(st, before, report, trace) do
    assert_alive!(st, trace)
    snap = Dispatcher.snapshot(st.d)
    pending = for {_deadline, _pid, msg} <- ManualClock.pending(st.clock), do: msg
    calc_nodes = CalcStore.snapshot().calc_nodes

    {id_reasons, ids} = TimerContract.id_reasons(snap.core, st.ids)

    reasons =
      TimerContract.presence_reasons(snap) ++
        TimerContract.pending_reasons(snap, pending) ++
        TimerContract.calc_store_reasons(snap.core, calc_nodes) ++
        id_reasons ++
        compute_reasons(before, snap, report)

    if reasons != [] do
      flunk(
        "after #{length(trace)} events (last #{inspect(List.last(trace))}) the contract breaks: " <>
          Enum.join(reasons, "; ")
      )
    end

    %{st | ids: ids}
  end

  # A report for a work item that is not the running one never replaces the compute
  # timer of the worker: its token and work item stay as they were.
  defp compute_reasons(_before, _snap, nil), do: []

  defp compute_reasons(before, snap, {w, id}) do
    case {before.armed[w], TimerContract.running_work_item(before.core, w)} do
      {%{kind: :compute} = armed, running} when running != id ->
        if snap.armed[w] == armed,
          do: [],
          else: [
            "#{w}: a report for work item #{inspect(id)} (running: #{inspect(running)}) " <>
              "replaced the compute timer"
          ]

      _ ->
        []
    end
  end

  defp assert_alive!(st, trace) do
    unless Process.alive?(st.d),
      do: flunk("the dispatcher died; events: #{inspect(trace)}")
  end

  # Helpers ----------------------------------------------------------------------

  defp truncate! do
    Ecto.Adapters.SQL.query!(
      Veridian.Repo,
      "TRUNCATE calc_steps, calc_requests, calc_nodes, input_versions, input_series",
      []
    )
  end

  # Creates `count` pending calculation nodes, each bound to its own step; returns their ids.
  defp pending_calc_nodes(count) do
    req = Ecto.UUID.generate()
    steps = for i <- 1..count, do: {Ecto.UUID.generate(), i}
    {:ok, :ok} = CalcStore.submit(req, Map.new(steps, fn {s, _} -> {s, []} end))
    Enum.each(steps, fn {s, i} -> {:ok, :created} = CalcStore.bind(s, calc(i), @as_of) end)
    for i <- 1..count, do: calc(i)
  end

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "order-#{n}"))

  defp stop_quietly(server) do
    case GenServer.whereis(server) do
      nil ->
        :ok

      pid ->
        Process.unlink(pid)

        try do
          GenServer.stop(pid)
        catch
          :exit, _ -> :ok
        end
    end
  end
end
