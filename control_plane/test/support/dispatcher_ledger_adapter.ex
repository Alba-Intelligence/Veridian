defmodule Veridian.Test.DispatcherLedgerAdapter do
  @moduledoc """
  Replays the traces of `models/bundled_dispatch.qnt` (instance `dispatch`)
  through the real `Veridian.Dispatcher` process, with `Veridian.Ledger` and the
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

  Projection after every step: node status from the ticket phase, else the
  ledger; `attempts` is the ledger's attempts less one, unless the node failed
  (the ledger counts every dispatch, the model every charge, and a failed node's
  last dispatch was charged); `commits`, `everComplete` and `blamed` come from
  `RecordingLedger`; `nodeWorker` is the ticket's worker, or for a node without a
  ticket the worker that took it last (a ghost, as in `DispatchAdapter`).

  Excluded interleaving: the model lets `declareLost(w)` happen between the
  `receive` that completes a bundle and that bundle's `commitBundle(w)`. The
  dispatcher commits inside the report, so this interleaving has no counterpart
  in the code. A trace that contains it is not replayed to the end: the replay
  reports a divergence at the `receive`, and the adjacency guard in the test
  flags the trace before the replay.
  """

  import ExUnit.Assertions

  alias Veridian.{Dispatcher, Id, Ledger, Repo}
  alias Veridian.Test.{DispatchAdapter, FakeTransport, Itf, ManualClock, Replay}

  @nodes 0..4
  @workers ["w1", "w2"]
  @bundle 2
  @as_of ~U[2026-11-20 00:00:00.000000Z]

  @doc "Name of the agent that records what the ledger was asked to do."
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

    Ecto.Adapters.SQL.query!(Repo, "TRUNCATE ledger_steps, ledger_requests, ledger_nodes", [])

    {:ok, _} =
      Agent.start_link(fn -> %{commits: %{}, blamed: %{}, ever: MapSet.new(), log: []} end,
        name: recorder()
      )

    {:ok, clock} = ManualClock.start_link()
    {:ok, transport} = FakeTransport.start_link()
    test = self()
    ledger = Keyword.get(opts, :ledger, __MODULE__.RecordingLedger)

    {:ok, d} =
      Dispatcher.start_link(
        clock: ManualClock.clock(clock),
        transport: FakeTransport.transport(transport),
        ledger: ledger,
        mode: :manual,
        bundle_size: @bundle,
        queue_capacity: 10,
        max_jobs_per_worker: 1_000_000,
        start_timeout_ms: 1_000,
        compute_timeout_ms: 5_000,
        retry_backoff_ms: 1_000,
        retry_backoff_max_ms: 8_000,
        alert_after: 3,
        alert: fn event -> send(test, {:alert, event}) end
      )

    bind_nodes!()
    {:ok, answers} = Dispatcher.enqueue(d, Enum.map(@nodes, fn n -> {calc(n), -n} end))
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

  # One request of independent steps, one pending node per step.
  defp bind_nodes! do
    steps = Map.new(@nodes, fn n -> {Ecto.UUID.generate(), n} end)
    {:ok, :ok} = Ledger.submit(Ecto.UUID.generate(), Map.new(steps, fn {sid, _} -> {sid, []} end))

    Enum.each(steps, fn {sid, n} ->
      {:ok, :created} = Ledger.bind(sid, calc(n), @as_of)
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

  # Ids ---------------------------------------------------------------------------

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "dispatch-replay-node-#{n}"))

  defp result(n),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "dispatch-replay-result-#{n}"))

  defp node_int(calc_id), do: Enum.find(@nodes, &(calc(&1) == calc_id))

  defp ticket_of(snap, n) do
    Enum.find_value(snap.core.tickets, fn {_id, t} -> if t.node == calc(n), do: t end)
  end

  defp ticket_id(s, n) do
    case ticket_of(Dispatcher.snapshot(s.d), n) do
      nil -> nil
      t -> t.id
    end
  end

  # Actions -----------------------------------------------------------------------

  @doc "Applies one model action with its picks, for real where the code has an effect."
  def apply_action!(s, "init", _picks), do: s

  def apply_action!(s, "takeBundle", %{w: w}) do
    case Dispatcher.assign(s.d, w) do
      {:ok, ids} ->
        snap = Dispatcher.snapshot(s.d)
        nodes = Enum.map(ids, fn id -> node_int(snap.core.tickets[id].node) end)

        %{
          s
          | held: Map.put(s.held, w, MapSet.new(nodes)),
            nw: Enum.reduce(nodes, s.nw, &Map.put(&2, &1, w))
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
      do: raise("receiveStarted(#{w}, #{n}) before the result of an earlier node")

    Dispatcher.report_started(s.d, w, ticket_id(s, n))
    %{s | start_msgs: MapSet.delete(s.start_msgs, {w, n})}
  end

  def apply_action!(s, "computeTimeout", %{w: w, n: n}) do
    tid = ticket_id(s, n)

    fired =
      ManualClock.fire(s.clock, fn msg ->
        match?({:dispatch_timer, :compute, ^w, _token, ^tid}, msg)
      end)

    if fired != :ok, do: raise("computeTimeout(#{w}, #{n}) has no compute timer to fire")
    s
  end

  def apply_action!(s, "startTimeout", %{w: w, n: n}) do
    assigned =
      for {_id, t} <- Dispatcher.snapshot(s.d).core.tickets,
          t.worker == w and t.phase == :assigned,
          do: node_int(t.node)

    if assigned == [] or n != Enum.min(assigned),
      do: raise("startTimeout(#{w}, #{n}) is not the ticket due next")

    fired = ManualClock.fire(s.clock, fn msg -> match?({:dispatch_timer, :start, ^w, _}, msg) end)
    if fired != :ok, do: raise("startTimeout(#{w}, #{n}) has no start timer to fire")
    s
  end

  def apply_action!(s, "receive", %{w: w, n: n}) do
    if not MapSet.member?(s.inflight, {w, n}),
      do: raise("receive(#{w}, #{n}) with nothing in flight")

    if Enum.any?(s.start_msgs, fn {w2, p} -> w2 == w and p <= n end),
      do: raise("receive(#{w}, #{n}) before the start message of an earlier node")

    Dispatcher.report_success(s.d, w, ticket_id(s, n), "r#{n}", result(n))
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
  # worker side is cleared here, the charge is the dispatcher's.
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

  # Observation and projection -----------------------------------------------------

  defp observe(s) do
    %{snap: Dispatcher.snapshot(s.d), g: Ledger.snapshot(), rec: Agent.get(recorder(), & &1)}
  end

  defp ledger_status(g, n) do
    case g.nodes[calc(n)] do
      nil -> nil
      node -> node.status
    end
  end

  defp project_obs(s, o) do
    snap = o.snap
    g = o.g
    rec = o.rec

    %{
      "nodeSt" => Map.new(@nodes, &{&1, node_st(snap, g, &1)}),
      "nodeWorker" => Map.new(@nodes, &{&1, node_worker(s, snap, g, &1)}),
      "attempts" => Map.new(@nodes, &{&1, attempts_of(g, &1)}),
      "life" => Map.new(@workers, &{&1, snap.core.workers[&1].lifecycle}),
      "cpLive" => Map.new(@workers, &{&1, snap.core.workers[&1].lifecycle != :stopped}),
      "commits" => Map.new(@nodes, &{&1, Map.get(rec.commits, calc(&1), 0)}),
      "everComplete" => MapSet.new(Enum.filter(@nodes, &MapSet.member?(rec.ever, calc(&1)))),
      "procAlive" => s.alive,
      "wHeld" => s.held,
      "inflight" => s.inflight,
      "cpStarted" => Map.new(@nodes, &{&1, cp_started?(snap, &1)}),
      "blamed" => Map.new(@nodes, &{&1, Map.get(rec.blamed, calc(&1), 0)}),
      "wRun" => s.run,
      "startMsgs" => s.start_msgs
    }
  end

  defp node_st(snap, g, n) do
    case ticket_of(snap, n) do
      nil ->
        case ledger_status(g, n) do
          :complete -> :complete
          :failed -> :failed
          _ -> :no_ticket
        end

      t ->
        t.phase
    end
  end

  defp node_worker(s, snap, g, n) do
    case ticket_of(snap, n) do
      nil -> if ledger_status(g, n) == :failed, do: "", else: Map.get(s.nw, n, "")
      t -> t.worker || ""
    end
  end

  defp attempts_of(g, n) do
    node = g.nodes[calc(n)]
    if node.status == :failed, do: node.attempts, else: node.attempts - 1
  end

  defp cp_started?(snap, n) do
    case ticket_of(snap, n) do
      %{phase: :assigned, started: true} -> true
      _ -> false
    end
  end

  @doc "The model's variables the code gives, as the replay compares them (for `DispatchAdapter.model_view/1`)."
  def project(s), do: project_obs(s, observe(s))

  # All the differences between the code and the model state, empty when they agree.
  defp mismatches(s, state) do
    o = observe(s)
    p = project_obs(s, o)
    want = DispatchAdapter.model_view(state)

    # The projection compares exactly these 14 variables. A changed key format
    # must fail here, not pass on a comparison of nothing.
    assert map_size(want) == 14,
           "the model state has #{map_size(want)} compared variables, not 14"

    diffs =
      for {k, v} <- want, p[k] != v, do: "#{k}: model #{inspect(v)}, code #{inspect(p[k])}"

    diffs ++ timer_reasons(s, state, o) ++ computing_reasons(o) ++ alert_reasons()
  end

  defp computing_reasons(o) do
    Enum.flat_map(o.snap.core.tickets, fn {_id, t} ->
      n = node_int(t.node)
      status = ledger_status(o.g, n)

      if status == :computing,
        do: [],
        else: ["node #{n} has a ticket but is #{status} in the ledger"]
    end)
  end

  defp alert_reasons do
    receive do
      {:alert, event} -> ["alert #{inspect(event)}" | alert_reasons()]
    after
      0 -> []
    end
  end

  # The timer each worker must have, from the model state: a start timer while a
  # busy worker waits for its first ticket, a compute timer while one runs.
  defp timer_reasons(s, state, o) do
    pending = for {_deadline, _pid, msg} <- ManualClock.pending(s.clock), do: msg

    per_worker =
      Enum.flat_map(@workers, fn w ->
        exp = expected_timer(state, o.snap, w)
        act = o.snap.armed[w]

        case {exp, act} do
          {nil, nil} ->
            []

          {nil, a} ->
            ["#{w}: a #{a.kind} timer is armed, the model implies none"]

          {_, nil} ->
            ["#{w}: no timer armed, the model implies #{inspect(exp)}"]

          {{:start}, %{kind: :start, token: tok}} ->
            if {:dispatch_timer, :start, w, tok} in pending,
              do: [],
              else: ["#{w}: start timer #{tok} is not pending"]

          {{:compute, tid}, %{kind: :compute, token: tok}} ->
            if {:dispatch_timer, :compute, w, tok, tid} in pending,
              do: [],
              else: ["#{w}: compute timer #{tok} for ticket #{tid} is not pending"]

          {_, a} ->
            ["#{w}: a #{a.kind} timer is armed, the model implies #{inspect(exp)}"]
        end
      end)

    stray = length(pending) - map_size(o.snap.armed)
    if stray == 0, do: per_worker, else: per_worker ++ ["#{stray} stray timer(s) pending"]
  end

  defp expected_timer(state, snap, w) do
    assigned =
      for n <- @nodes,
          state["nodeSt"][n] == :assigned and state["nodeWorker"][n] == w,
          do: n

    started = Enum.find(assigned, &state["cpStarted"][&1])

    cond do
      state["life"][w] != :busy or assigned == [] -> nil
      started != nil -> {:compute, ticket_of(snap, started).id}
      true -> {:start}
    end
  end

  # Recording ledger ----------------------------------------------------------------

  @doc false
  def record_commit(items, answers) do
    Agent.update(recorder(), fn r ->
      r =
        items
        |> Enum.zip(answers)
        |> Enum.filter(fn {_item, answer} -> answer in [:ok, :settled] end)
        |> Enum.reduce(r, fn {item, _answer}, acc ->
          node = elem(item, 1)

          %{
            acc
            | commits: Map.update(acc.commits, node, 1, &(&1 + 1)),
              ever: MapSet.put(acc.ever, node)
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
          # Keyed (D-104) or not, the node is the item's second element.
          node = elem(item, 1)

          %{acc | blamed: Map.update(acc.blamed, node, 1, &(&1 + 1))}
        end)

      %{r | log: [{:crash, items, answers} | r.log]}
    end)
  end
end

defmodule Veridian.Test.DispatcherLedgerAdapter.RecordingLedger do
  @moduledoc """
  `Veridian.Ledger` for the dispatcher, logging every committed or crashed item
  and its answer. A call that the ledger refuses is not logged: the dispatcher
  retries it, and it is not a commit.
  """

  alias Veridian.Ledger
  alias Veridian.Test.DispatcherLedgerAdapter

  def dispatch_each(ids), do: Ledger.dispatch_each(ids)
  def recovery_set, do: Ledger.recovery_set()
  def new_keys(n), do: Ledger.new_keys(n)
  def lookup(calc_id), do: Ledger.lookup(calc_id)
  def start_ticket(calc_id, purpose, key, at), do: Ledger.start_ticket(calc_id, purpose, key, at)
  def clear_start(calc_id, purpose, key), do: Ledger.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: Ledger.clear_recovered_starts()
  def open_attempts(assignments), do: Ledger.open_attempts(assignments)

  def commit_bundle(items, opts) do
    result = Ledger.commit_bundle(items, opts)

    if match?({:ok, _}, result),
      do: DispatcherLedgerAdapter.record_commit(items, elem(result, 1))

    result
  end

  def crash_bundle(items, opts) do
    result = Ledger.crash_bundle(items, opts)

    if match?({:ok, _}, result),
      do: DispatcherLedgerAdapter.record_crash(items, elem(result, 1))

    result
  end
end

defmodule Veridian.Test.DispatcherLedgerAdapter.DropChargeLedger do
  @moduledoc """
  A planted bug for the negative control: the ledger answers a crash bundle
  `:requeue` without charging the node. The ticket comes back, the attempt does
  not, so the replay must diverge on `attempts` at the first charge.
  """

  alias Veridian.Test.DispatcherLedgerAdapter
  alias Veridian.Test.DispatcherLedgerAdapter.RecordingLedger

  def dispatch_each(ids), do: RecordingLedger.dispatch_each(ids)
  def recovery_set, do: RecordingLedger.recovery_set()
  def new_keys(n), do: RecordingLedger.new_keys(n)
  def lookup(calc_id), do: RecordingLedger.lookup(calc_id)

  def start_ticket(calc_id, purpose, key, at),
    do: RecordingLedger.start_ticket(calc_id, purpose, key, at)

  def clear_start(calc_id, purpose, key), do: RecordingLedger.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: RecordingLedger.clear_recovered_starts()
  def open_attempts(assignments), do: RecordingLedger.open_attempts(assignments)
  def commit_bundle(items, opts), do: RecordingLedger.commit_bundle(items, opts)

  def crash_bundle(items, _opts) do
    answers = Enum.map(items, fn _ -> :requeue end)
    DispatcherLedgerAdapter.record_crash(items, answers)
    {:ok, answers}
  end
end
