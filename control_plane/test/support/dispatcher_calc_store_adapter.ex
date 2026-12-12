defmodule Veridian.Test.DispatcherCalcStoreAdapter do
  @moduledoc """
  Replays the traces of `models/compute/bundled_dispatch.qnt` (instance `dispatch`)
  through the real `Veridian.Dispatcher` process, with `Veridian.CalcStore` and the
  PostgreSQL database, a `ManualClock` and a `FakeTransport` (policy section 7,
  D-059). Test support, not production code. Needs a database (DataCase).

  Mapping of the model's actions:

    * `takeBundle` -> `Dispatcher.assign/2`.
    * `receiveStarted` -> `report_started` cast; `receive` -> `report_success`
      cast, with result hash `result(n)`.
    * `declareLost` -> `worker_lost` cast.
    * `computeTimeout` / `startTimeout` -> `ManualClock.fire/2` of the worker's
      compute or start timer (the one the model implies).
    * `procDies` -> `worker_exited` cast, and the fake worker side is cleared.
    * `workerStarts`, `workerFinishes` -> the fake worker side only (`alive`,
      `held`, `run`, `inflight`, `startMsgs`), kept in this module.
    * `commitBundle` -> no call. The dispatcher commits in the same event as the
      report that completes the bundle (see `replay/3`).

  Projection after every step: calculation node status from the work item phase, else the
  calculation store; `attempts` is the calculation store's attempts less one, unless the calculation node failed
  (the calculation store counts an attempt against every dispatch, the model every count, and a failed calculation node's
  last dispatch was counted); `commits`, `everComplete` and `attributedStops` come from
  `RecordingCalcStore`; `calcNodeWorker` is the work item's worker, or for a calculation node without a
  work item the worker that took it last (a ghost, as in `DispatchAdapter`).

  Excluded interleaving: the model lets `declareLost(w)` happen between the
  `receive` that completes a bundle and that bundle's `commitBundle(w)`. The
  dispatcher commits inside the report, so this interleaving has no counterpart
  in the code. A trace that contains it is not replayed to the end: the replay
  reports a divergence at the `receive`, and the adjacency guard in the test
  flags the trace before the replay.
  """

  import ExUnit.Assertions

  alias Veridian.{Dispatcher, CalcStore, Repo}
  alias Veridian.Test.{DispatchAdapter, FakeTransport, Itf, ManualClock, Replay}

  import Veridian.Test.DispatcherCalcStoreAdapter.Projection

  @calc_nodes 0..4
  @workers ["w1", "w2"]
  @bundle 2
  @as_of ~U[2026-11-20 00:00:00.000000Z]

  @doc "Name of the agent that records what the calculation store was asked to do."
  def recorder, do: __MODULE__.Recorder

  @doc """
  Replays a trace with action names (`--mbt`). Returns the actions in the order
  they were replayed, with a `commitBundle` that was matched with its receive.
  """
  def replay_named(path, opts \\ []) do
    [init | steps] = Itf.load!(path)

    steps =
      steps
      |> Enum.with_index(1)
      |> Enum.map(fn {st, i} -> {i, st, st["actionTaken"], Replay.picks(st)} end)

    run(init, steps, opts)
  end

  @doc "Replays a trace without action names; the steps are inferred by `DispatchAdapter`."
  def replay_inferred(path, opts \\ []) do
    [init | _] = Itf.load!(path)

    steps =
      DispatchAdapter
      |> Replay.inferred_steps(path)
      |> Enum.with_index(1)
      |> Enum.map(fn {{st, action, picks}, i} -> {i, st, action, picks} end)

    run(init, steps, opts)
  end

  # Run ---------------------------------------------------------------------------

  defp run(init, steps, opts) do
    s = start!(opts)

    try do
      check!(s, init, 0, "init")
      {_s, acts} = drive(s, steps, [])
      Enum.reverse(acts)
    after
      stop!(s)
    end
  end

  # One step per model state. A `receive` that completes a bundle is followed by
  # the model's `commitBundle`; the dispatcher has committed already, so the
  # pair is checked against the state after the commit.
  defp drive(s, [], acts), do: {s, acts}

  defp drive(s, [{i, state, nil, _} | rest], acts) do
    check!(s, state, i, nil)
    drive(s, rest, acts)
  end

  defp drive(s, [{i, state, "commitBundle", _} | rest], acts) do
    check!(s, state, i, "commitBundle")
    drive(s, rest, ["commitBundle" | acts])
  end

  defp drive(s, [{i, state, action, picks} | rest], acts) do
    s2 = apply_action!(s, action, picks)
    reasons = mismatches(s2, state)

    cond do
      reasons == [] ->
        drive(s2, rest, [action | acts])

      commit_follows?(action, picks, rest) ->
        [{j, next, _, _} | later] = rest

        case mismatches(s2, next) do
          [] -> drive(s2, later, ["commitBundle", action | acts])
          more -> fail!(j, "commitBundle", more)
        end

      true ->
        fail!(i, action, reasons)
    end
  end

  defp commit_follows?("receive", picks, [{_, _, "commitBundle", cpicks} | _]),
    do: Map.get(cpicks, :w) == Map.get(picks, :w)

  defp commit_follows?(_, _, _), do: false

  defp check!(s, state, i, action) do
    case mismatches(s, state) do
      [] -> :ok
      reasons -> fail!(i, action, reasons)
    end
  end

  defp fail!(i, action, reasons) do
    flunk(
      "after step #{i} (#{action || "no action"}) the code differs from the model: " <>
        Enum.join(reasons, "; ")
    )
  end

  # Start and stop ----------------------------------------------------------------

  defp start!(opts) do
    if Application.get_env(:veridian, :max_attempts) != 2,
      do: raise("the model has MAX_ATTEMPTS 2: config :veridian, max_attempts: 2")

    Ecto.Adapters.SQL.query!(Repo, "TRUNCATE calc_steps, calc_requests, calc_nodes", [])

    {:ok, _} =
      Agent.start_link(
        fn -> %{commits: %{}, attributedStops: %{}, ever: MapSet.new(), log: []} end,
        name: recorder()
      )

    {:ok, clock} = ManualClock.start_link()
    {:ok, transport} = FakeTransport.start_link()
    test = self()
    calc_store = Keyword.get(opts, :calc_store, __MODULE__.RecordingCalcStore)

    {:ok, d} =
      Dispatcher.start_link(
        clock: ManualClock.clock(clock),
        transport: FakeTransport.transport(transport),
        calc_store: calc_store,
        mode: :manual,
        bundle_size: @bundle,
        work_queue_capacity: 10,
        max_jobs_per_worker: 1_000_000,
        start_timeout_ms: 1_000,
        compute_timeout_ms: 5_000,
        retry_backoff_ms: 1_000,
        retry_backoff_max_ms: 8_000,
        alert_after: 3,
        alert: fn event -> send(test, {:alert, event}) end
      )

    bind_calc_nodes!()
    {:ok, answers} = Dispatcher.enqueue(d, Enum.map(@calc_nodes, fn n -> {calc(n), -n} end))
    assert Enum.all?(answers, &(&1 == :ok)), "enqueue answered #{inspect(answers)}"

    Enum.each(@workers, fn w ->
      :ok = Dispatcher.register_worker(d, w, :build)
      :ok = Dispatcher.worker_ready(d, w)
    end)

    %{
      d: d,
      clock: clock,
      transport: transport,
      alive: Map.new(@workers, &{&1, true}),
      held: Map.new(@workers, &{&1, MapSet.new()}),
      run: Map.new(@workers, &{&1, -1}),
      inflight: MapSet.new(),
      start_msgs: MapSet.new(),
      nw: %{}
    }
  end

  # One request of independent steps, one pending calculation node per step.
  defp bind_calc_nodes! do
    steps = Map.new(@calc_nodes, fn n -> {Ecto.UUID.generate(), n} end)

    {:ok, :ok} =
      CalcStore.submit(Ecto.UUID.generate(), Map.new(steps, fn {sid, _} -> {sid, []} end))

    Enum.each(steps, fn {sid, n} ->
      {:ok, :created} = CalcStore.bind(sid, calc(n), @as_of)
    end)
  end

  defp stop!(s) do
    Enum.each([s.d, s.clock, s.transport, recorder()], fn pid ->
      try do
        GenServer.stop(pid)
      catch
        :exit, _ -> :ok
      end
    end)
  end

  # Actions -----------------------------------------------------------------------

  @doc "Applies one model action with its picks, for real where the code has an effect."
  def apply_action!(s, "init", _picks), do: s

  def apply_action!(s, "takeBundle", %{w: w}) do
    case Dispatcher.assign(s.d, w) do
      {:ok, ids} ->
        snap = Dispatcher.snapshot(s.d)
        calc_nodes = Enum.map(ids, fn id -> node_int(snap.core.work_items[id].calc_node) end)

        %{
          s
          | held: Map.put(s.held, w, MapSet.new(calc_nodes)),
            nw: Enum.reduce(calc_nodes, s.nw, &Map.put(&2, &1, w))
        }

      {:error, reason} ->
        raise "takeBundle(#{w}) refused: #{inspect(reason)}"
    end
  end

  def apply_action!(s, "workerStarts", %{w: w, n: n}) do
    held = s.held[w]

    if not (s.alive[w] and s.run[w] == -1 and MapSet.member?(held, n) and
              Enum.all?(held, &(n <= &1))),
       do: raise("workerStarts(#{w}, #{n}) is not enabled")

    %{s | run: Map.put(s.run, w, n), start_msgs: MapSet.put(s.start_msgs, {w, n})}
  end

  def apply_action!(s, "receiveStarted", %{w: w, n: n}) do
    if not MapSet.member?(s.start_msgs, {w, n}),
      do: raise("receiveStarted(#{w}, #{n}) with no start message in flight")

    if Enum.any?(s.inflight, fn {w2, p} -> w2 == w and p < n end),
      do: raise("receiveStarted(#{w}, #{n}) before the result of an earlier calculation node")

    Dispatcher.report_started(s.d, w, work_item_id(s, n))
    %{s | start_msgs: MapSet.delete(s.start_msgs, {w, n})}
  end

  def apply_action!(s, "computeTimeout", %{w: w, n: n}) do
    tid = work_item_id(s, n)

    fired =
      ManualClock.fire(s.clock, fn msg ->
        match?({:dispatch_timer, :compute, ^w, _token, ^tid}, msg)
      end)

    if fired != :ok, do: raise("computeTimeout(#{w}, #{n}) has no compute timer to fire")
    s
  end

  def apply_action!(s, "startTimeout", %{w: w, n: n}) do
    assigned =
      for {_id, t} <- Dispatcher.snapshot(s.d).core.work_items,
          t.worker == w and t.phase == :assigned,
          do: node_int(t.calc_node)

    if assigned == [] or n != Enum.min(assigned),
      do: raise("startTimeout(#{w}, #{n}) is not the work item due next")

    fired = ManualClock.fire(s.clock, fn msg -> match?({:dispatch_timer, :start, ^w, _}, msg) end)
    if fired != :ok, do: raise("startTimeout(#{w}, #{n}) has no start timer to fire")
    s
  end

  def apply_action!(s, "receive", %{w: w, n: n}) do
    if not MapSet.member?(s.inflight, {w, n}),
      do: raise("receive(#{w}, #{n}) with nothing in flight")

    if Enum.any?(s.start_msgs, fn {w2, p} -> w2 == w and p <= n end),
      do: raise("receive(#{w}, #{n}) before the start message of an earlier calculation node")

    Dispatcher.report_success(s.d, w, work_item_id(s, n), "r#{n}", result(n))
    %{s | inflight: MapSet.delete(s.inflight, {w, n})}
  end

  # The dispatcher commits in the report that completes the bundle (see `drive/3`).
  def apply_action!(s, "commitBundle", _picks), do: s

  def apply_action!(s, "workerFinishes", %{w: w, n: n}) do
    if not (s.alive[w] and s.run[w] == n and MapSet.member?(s.held[w], n)),
      do: raise("workerFinishes(#{w}, #{n}) is not enabled")

    %{
      s
      | held: Map.update!(s.held, w, &MapSet.delete(&1, n)),
        inflight: MapSet.put(s.inflight, {w, n}),
        run: Map.put(s.run, w, -1)
    }
  end

  # The process exits and the dispatcher is told at once (WorkerExited): the
  # worker side is cleared here, the count is the dispatcher's.
  def apply_action!(s, "procDies", %{w: w}) do
    if not s.alive[w], do: raise("procDies(#{w}) of a dead process")

    Dispatcher.worker_exited(s.d, w, "exit")

    %{
      s
      | alive: Map.put(s.alive, w, false),
        held: Map.put(s.held, w, MapSet.new()),
        run: Map.put(s.run, w, -1)
    }
  end

  def apply_action!(s, "declareLost", %{w: w}) do
    Dispatcher.worker_lost(s.d, w)
    s
  end

  @doc "The model's variables the code gives, as the replay compares them (for `DispatchAdapter.model_view/1`)."
  def project(s), do: project_obs(s, observe(s))

  # Recording calculation store ----------------------------------------------------------------

  @doc false
  def record_commit(items, answers) do
    Agent.update(recorder(), fn r ->
      r =
        items
        |> Enum.zip(answers)
        |> Enum.filter(fn {_item, answer} -> answer in [:ok, :settled] end)
        |> Enum.reduce(r, fn {item, _answer}, acc ->
          calc_node = elem(item, 1)

          %{
            acc
            | commits: Map.update(acc.commits, calc_node, 1, &(&1 + 1)),
              ever: MapSet.put(acc.ever, calc_node)
          }
        end)

      %{r | log: [{:commit, items, answers} | r.log]}
    end)
  end

  @doc false
  def record_crash(items, answers) do
    Agent.update(recorder(), fn r ->
      r =
        items
        |> Enum.zip(answers)
        |> Enum.filter(fn {_item, answer} -> answer in [:requeue, :settled] end)
        |> Enum.reduce(r, fn {item, _answer}, acc ->
          # Keyed (D-104) or not, the calculation node is the item's second element.
          calc_node = elem(item, 1)

          %{acc | attributedStops: Map.update(acc.attributedStops, calc_node, 1, &(&1 + 1))}
        end)

      %{r | log: [{:crash, items, answers} | r.log]}
    end)
  end
end
