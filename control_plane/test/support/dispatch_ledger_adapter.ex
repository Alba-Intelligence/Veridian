defmodule Veridian.Test.DispatchLedgerAdapter do
  @moduledoc """
  Replays the traces of `models/dispatch_ledger.qnt` (instance `dispatch_ledger`
  and its mutants) through the real `Veridian.Dispatcher` process, with
  `Veridian.Ledger` and the PostgreSQL database, a `ManualClock`, a
  `FakeTransport` and a ledger that can fail one crash write (policy section 7,
  D-059). Test support, not production code. Needs a database (DataCase).

  Set-up: 3 nodes, 2 workers, bundle size 2, queue capacity 1, two dispatches per
  node. The dispatcher is in `:manual` mode: nothing is offered without a call.
  Node n has priority -n, so the code's highest-priority-first order is the
  model's lowest-id-first order.

  Each model action is one event of the code, so no step is owed: the code
  releases held-back nodes inside the assignment that frees room (`takeBundle`),
  commits a bundle inside the report that completes it (`reportSuccess`), and
  requeues a charged ticket in the same ledger transaction (`loseWorker`,
  `timeout`, `retryFires`).

  Mapping of the model's actions:

    * `enqueue(n)` -> `Dispatcher.enqueue/2`, answer `:ok`.
    * `refuseFresh(n)` -> the same call, answer `:held_back`.
    * `takeBundle(w)` -> `Dispatcher.assign/2`.
    * `takeBundleSendFails(w)` -> `FakeTransport.fail_next_send/1`, then assign.
    * `started(w)` -> `report_started` of the ticket the worker starts next.
    * `reportSuccess(w, n)` -> `report_success`.
    * `workerExits(w)` -> `worker_exited` (the culprit is the dispatcher's).
    * `hostLost(w)` -> `worker_lost` (the culprit is the dispatcher's).
    * `cpRestart` -> the dispatcher is stopped and a new one is started with
      `recover: true` over the same ledger, with a recipe for every node of the
      set-up; the workers register again. Recovery runs before any message.
    * `timeout(w)` -> `ManualClock.fire/2` of the worker's armed timer.
    * `timeoutWriteFails(w)` -> the next crash write fails, then the timer fires.
    * `retryFires(w)` -> `ManualClock.fire/2` of the latest retry message of `w`.

  Projection compared after every step (the model's variables the code can show):

    * `ledger` (pending, computing, complete, failed), `attempts` (ledger dispatch
      count), `blamed` (crash answers `requeue` or `settled` per node, recorded
      from the ledger calls);
    * `phase` and `holder` of each node's ticket (`:no_ticket` when it has none);
    * `life` of each worker (`idle`, `busy`, `stopped`);
    * `heldBack` (the dispatcher's held-back nodes);
    * `timer` (the timer armed for each worker: none, start, compute);
    * `retry` (whether a failed timeout write is pending for each worker).

  Not compared: `epoch`, `staleCharge`, `running` and `refused` (ghosts of the
  model; the code has no epoch, its timers carry tokens that are not in the
  model), ticket ids and result hashes, and the time at which a timer would fire.
  """

  import ExUnit.Assertions, only: [flunk: 1]

  alias Veridian.{Dispatch, Dispatcher, Id, Ledger, Repo}
  alias Veridian.Test.{FakeTransport, Itf, ManualClock, Replay, TimerContract}
  alias Veridian.Test.DispatchLedgerAdapter.FaultyLedger

  @nodes 0..2
  @workers ["w1", "w2"]
  @bundle 2
  @cap 1
  @as_of ~U[2026-11-20 00:00:00.000000Z]

  @doc "Name of the agent that records the ledger calls and the injected write failure."
  def recorder, do: __MODULE__.Recorder

  @doc """
  Replays a trace with action names (`--mbt`). Returns the actions in order, or
  raises `ExUnit.AssertionError` at the first step where the code differs from the
  model.
  """
  def replay(path, opts \\ []) do
    [init | steps] = Itf.load!(path)

    indexed =
      steps
      |> Enum.with_index(1)
      |> Enum.map(fn {st, i} -> {i, st, st["actionTaken"], Replay.picks(st)} end)

    s = start!(opts)

    try do
      check!(s, init, 0, "init")
      {_s2, acts} = drive(s, indexed, [])
      Enum.reverse(acts)
    after
      stop!(s)
    end
  end

  # Driver -----------------------------------------------------------------------

  defp drive(s, [], acts), do: {s, acts}

  defp drive(s, [{i, state, action, picks} | rest], acts) do
    s2 =
      try do
        apply_action!(s, action, picks)
      rescue
        e in RuntimeError -> fail!(i, action, [e.message])
      end

    check!(s2, state, i, action)
    drive(s2, rest, [action | acts])
  end

  defp check!(s, state, i, action) do
    want = model_view(state)
    p = project(observe(s))

    diffs = for {k, v} <- want, p[k] != v, do: "#{k}: model #{inspect(v)}, code #{inspect(p[k])}"
    reasons = diffs ++ alert_reasons()
    if reasons != [], do: fail!(i, action, reasons)
    :ok
  end

  defp fail!(i, action, reasons) do
    flunk(
      "after step #{i} (#{action || "no action"}) the code differs from the model: " <>
        Enum.join(reasons, "; ")
    )
  end

  # Actions ----------------------------------------------------------------------

  defp apply_action!(s, "init", _picks), do: s

  defp apply_action!(s, "enqueue", %{n: n}) do
    case enqueue_one(s, n) do
      :ok -> s
      other -> raise "enqueue(#{n}) answered #{inspect(other)}; the model queues it"
    end
  end

  defp apply_action!(s, "refuseFresh", %{n: n}) do
    case enqueue_one(s, n) do
      :held_back -> s
      other -> raise "refuseFresh(#{n}) answered #{inspect(other)}; the model holds it back"
    end
  end

  defp apply_action!(s, "takeBundle", %{w: w}) do
    case Dispatcher.assign(s.d, w) do
      {:ok, _ids} -> s
      other -> raise "takeBundle(#{w}) answered #{inspect(other)}; the model takes a bundle"
    end
  end

  defp apply_action!(s, "takeBundleSendFails", %{w: w}) do
    :ok = FakeTransport.fail_next_send(s.transport)

    case Dispatcher.assign(s.d, w) do
      {:error, _reason} -> s
      other -> raise "takeBundleSendFails(#{w}) answered #{inspect(other)}"
    end
  end

  defp apply_action!(s, "started", %{w: w}) do
    case Dispatch.next_to_start(Dispatcher.snapshot(s.d).core, w) do
      nil ->
        raise "started(#{w}): no ticket of #{w} is due to start"

      id ->
        Dispatcher.report_started(s.d, w, id)
        s
    end
  end

  defp apply_action!(s, "reportSuccess", %{w: w, n: n}) do
    case ticket_id(s, n) do
      nil ->
        raise "reportSuccess(#{w}, #{n}): node #{n} has no ticket"

      id ->
        Dispatcher.report_success(s.d, w, id, "r#{n}", result(n))
        # The snapshot call is answered after the report, so its effects are visible.
        _ = Dispatcher.snapshot(s.d)
        s
    end
  end

  defp apply_action!(s, "workerExits", %{w: w}) do
    Dispatcher.worker_exited(s.d, w, "exit")
    _ = Dispatcher.snapshot(s.d)
    s
  end

  defp apply_action!(s, "hostLost", %{w: w}) do
    Dispatcher.worker_lost(s.d, w)
    _ = Dispatcher.snapshot(s.d)
    s
  end

  defp apply_action!(s, "timeout", %{w: w}) do
    fire_timer!(s, w)
    s
  end

  defp apply_action!(s, "timeoutWriteFails", %{w: w}) do
    Agent.update(recorder(), &%{&1 | fail: true})
    fire_timer!(s, w)
    # Sync: the timeout's write runs inside the dispatcher's event.
    _ = Dispatcher.snapshot(s.d)

    if Agent.get(recorder(), & &1.fail),
      do: raise("timeoutWriteFails(#{w}): the timeout did not reach the ledger")

    s
  end

  defp apply_action!(s, "retryFires", %{w: w}) do
    fire_retry!(s, w)
    s
  end

  defp apply_action!(s, "cpRestart", _picks), do: restart!(s)

  defp apply_action!(_s, action, picks),
    do: raise("no mapping for #{action} #{inspect(picks)}")

  # Effects ----------------------------------------------------------------------

  defp enqueue_one(s, n) do
    {:ok, [answer]} = Dispatcher.enqueue(s.d, [{calc(n), -n}])
    answer
  end

  defp fire_timer!(s, w) do
    case Dispatcher.snapshot(s.d).armed[w] do
      %{kind: :start} ->
        fire!(s, fn m -> match?({:dispatch_timer, :start, ^w, _}, m) end, "start timer of #{w}")

      %{kind: :compute} ->
        fire!(
          s,
          fn m -> match?({:dispatch_timer, :compute, ^w, _, _}, m) end,
          "compute timer of #{w}"
        )

      nil ->
        raise "no timer is armed for #{w}"
    end
  end

  defp fire!(s, pred, what) do
    case ManualClock.fire(s.clock, pred) do
      :ok -> :ok
      {:error, :no_timer} -> raise "the #{what} is not pending"
    end
  end

  # The latest retry message of `w`: a failed timeout's retry.
  defp fire_retry!(s, w) do
    pending =
      for {_deadline, _pid, msg} <- ManualClock.pending(s.clock),
          match?({:retry, {_, ^w}, _}, msg),
          do: msg

    case List.last(pending) do
      nil -> raise "no retry message is pending for #{w}"
      msg -> :ok = ManualClock.fire(s.clock, &(&1 == msg))
    end
  end

  defp ticket_id(s, n) do
    case ticket_of(Dispatcher.snapshot(s.d), n) do
      nil -> nil
      t -> t.id
    end
  end

  # Projection -------------------------------------------------------------------

  defp observe(s) do
    %{snap: Dispatcher.snapshot(s.d), g: Ledger.snapshot(), rec: Agent.get(recorder(), & &1)}
  end

  defp project(o) do
    %{
      "ledger" => Map.new(@nodes, &{&1, ledger_atom(o.g.nodes[calc(&1)].status)}),
      "attempts" => Map.new(@nodes, &{&1, o.g.nodes[calc(&1)].attempts}),
      "phase" => Map.new(@nodes, &{&1, phase_of(o.snap, &1)}),
      "holder" => Map.new(@nodes, &{&1, holder_of(o.snap, &1)}),
      "life" => Map.new(@workers, &{&1, o.snap.core.workers[&1].lifecycle}),
      "heldBack" => MapSet.new(for(%{calc_id: c} <- o.snap.held_back, do: node_int(c))),
      "timer" => Map.new(@workers, &{&1, TimerContract.timer_of(o.snap, &1)}),
      "retry" => Map.new(@workers, &{&1, TimerContract.retry_pending?(o.snap, &1)}),
      "blamed" => Map.new(@nodes, &{&1, Map.get(o.rec.blamed, calc(&1), 0)})
    }
  end

  # The model's variables the projection covers, in the same shape.
  defp model_view(state) do
    %{
      "ledger" => state["ledger"],
      "attempts" => state["attempts"],
      "phase" => state["phase"],
      "holder" => state["holder"],
      "life" => state["life"],
      "heldBack" => state["heldBack"],
      "timer" => state["timer"],
      "retry" => Map.new(state["retry"], fn {w, v} -> {w, v >= 0} end),
      "blamed" => state["blamed"]
    }
  end

  defp ledger_atom(:pending), do: :l_pending
  defp ledger_atom(:computing), do: :l_computing
  defp ledger_atom(:complete), do: :l_complete
  defp ledger_atom(:failed), do: :l_failed

  defp phase_of(snap, n) do
    case ticket_of(snap, n) do
      nil -> :no_ticket
      t -> t.phase
    end
  end

  defp holder_of(snap, n) do
    case ticket_of(snap, n) do
      nil -> ""
      t -> t.worker || ""
    end
  end

  defp alert_reasons do
    receive do
      {:alert, event} -> ["alert #{inspect(event)}" | alert_reasons()]
    after
      0 -> []
    end
  end

  defp ticket_of(snap, n) do
    Enum.find_value(snap.core.tickets, fn {_id, t} -> if t.node == calc(n), do: t end)
  end

  # Start and stop ---------------------------------------------------------------

  defp start!(_opts) do
    if Application.get_env(:veridian, :max_attempts) != 2,
      do: raise("the model has MAX_ATTEMPTS 2: config :veridian, max_attempts: 2")

    Ecto.Adapters.SQL.query!(Repo, "TRUNCATE ledger_steps, ledger_requests, ledger_nodes", [])

    {:ok, _} =
      Agent.start_link(fn -> %{blamed: %{}, fail: false} end, name: recorder())

    s = start_dispatcher!([])
    bind_nodes!()
    register_workers!(s.d)
    s
  end

  # A dispatcher over the shared ledger, with its own clock and transport (a
  # restart gets fresh ones, so no timer of the dead process is pending).
  defp start_dispatcher!(extra) do
    {:ok, clock} = ManualClock.start_link()
    {:ok, transport} = FakeTransport.start_link()
    test = self()

    {:ok, d} =
      Dispatcher.start_link(
        [
          clock: ManualClock.clock(clock),
          transport: FakeTransport.transport(transport),
          ledger: FaultyLedger,
          mode: :manual,
          bundle_size: @bundle,
          queue_capacity: @cap,
          max_jobs_per_worker: 1_000_000,
          start_timeout_ms: 1_000,
          compute_timeout_ms: 5_000,
          retry_backoff_ms: 1_000,
          retry_backoff_max_ms: 8_000,
          alert_after: 3,
          alert: fn event -> send(test, {:alert, event}) end
        ] ++ extra
      )

    %{d: d, clock: clock, transport: transport}
  end

  defp register_workers!(d) do
    Enum.each(@workers, fn w ->
      :ok = Dispatcher.register_worker(d, w, :build)
      :ok = Dispatcher.worker_ready(d, w)
    end)
  end

  # cpRestart: the control plane is a new process over the same ledger (DB). Its
  # recovery reads the computing nodes; the recipe covers every node of the set-up,
  # so none waits for a recipe. The workers are new processes: they register again.
  defp restart!(s) do
    Enum.each([s.d, s.clock, s.transport], &stop_pid/1)
    fresh = start_dispatcher!(recover: true, recipe: &recipe/2)
    register_workers!(fresh.d)
    fresh
  end

  # The priority is the one `enqueue` gives the node (`-n`): the model's lowest id runs first.
  defp recipe(calc, _purpose) do
    case node_int(calc) do
      nil -> :error
      n -> {:ok, %{node: n}, -n}
    end
  end

  defp stop_pid(pid) do
    GenServer.stop(pid)
  catch
    :exit, _ -> :ok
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

  # Ids --------------------------------------------------------------------------

  defp calc(n),
    do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "dispatch-ledger-replay-node-#{n}"))

  defp result(n),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "dispatch-ledger-replay-result-#{n}"))

  defp node_int(calc_id), do: Enum.find(@nodes, &(calc(&1) == calc_id))

  @doc "Every model action the replay maps."
  def actions,
    do: ~w(enqueue refuseFresh takeBundle takeBundleSendFails started reportSuccess
         workerExits hostLost timeout timeoutWriteFails retryFires cpRestart)
end

defmodule Veridian.Test.DispatchLedgerAdapter.FaultyLedger do
  @moduledoc """
  The ledger the replayed dispatcher uses: `Veridian.Ledger`, with the crash
  answers that charge a node recorded, and one crash write that can be made to
  fail. Test support.
  """

  alias Veridian.Ledger
  alias Veridian.Test.DispatchLedgerAdapter

  def dispatch_each(ids), do: Ledger.dispatch_each(ids)

  def commit_bundle(items, opts), do: Ledger.commit_bundle(items, opts)

  def open_attempts(assignments), do: Ledger.open_attempts(assignments)

  def recovery_set, do: Ledger.recovery_set()

  def new_keys(n), do: Ledger.new_keys(n)

  def lookup(calc_id), do: Ledger.lookup(calc_id)
  def start_ticket(calc_id, purpose, key, at), do: Ledger.start_ticket(calc_id, purpose, key, at)
  def clear_start(calc_id, purpose, key), do: Ledger.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: Ledger.clear_recovered_starts()

  def crash_bundle(items, opts) do
    if Agent.get_and_update(DispatchLedgerAdapter.recorder(), &{&1.fail, %{&1 | fail: false}}) do
      {:error, :simulated_write_failure}
    else
      result = Ledger.crash_bundle(items, opts)
      if match?({:ok, _}, result), do: record_crash(items, elem(result, 1))
      result
    end
  end

  defp record_crash(items, answers) do
    Agent.update(DispatchLedgerAdapter.recorder(), fn r ->
      blamed =
        items
        |> Enum.zip(answers)
        |> Enum.filter(fn {_item, answer} -> answer in [:requeue, :settled] end)
        |> Enum.reduce(r.blamed, fn {item, _answer}, acc ->
          # Keyed (D-104) or not, the node is the item's second element.
          Map.update(acc, elem(item, 1), 1, &(&1 + 1))
        end)

      %{r | blamed: blamed}
    end)
  end
end
