defmodule Veridian.Test.CalcStoreFenceAdapter do
  @moduledoc """
  Replays the traces of `models/compute/calc_store_fence.qnt` (instance `calc_store_fence`, and
  the negative control `calc_store_fence_mutant_no_fence`) through the real
  `Veridian.Dispatcher`, with `Veridian.CalcStore`, PostgreSQL, a `ManualClock`, a
  `FakeTransport` and `Veridian.Test.CalcStoreFenceCalcStore` (D-104, policy section 7).
  Test support. Needs a database (DataCase).

  Set-up: calculation nodes 0 and 1, workers w1 and w2 (slots: a slot is a worker of the
  model, a ref is a process of the code), one work item per bundle,
  `config :veridian, max_attempts: 2`, alerts off, and a clock that moves only
  when an action fires a timer.

  Actions (each is one call or one timer of the code): `release(n, r)` arms the
  dispatch write with `r` and enqueues n; `take(w, n)` assigns and starts the
  work item (the model has no start event); `workerExits`, `timeout` and `report`
  arm the crash or commit write with `r` and then exit, fire the compute timer or
  report success; `reportedWorkerExits(w, n)` exits the worker of a reported
  work item whose commit is pending, with no write; `retry(wr, r)` fires the pending retry of the write's kind and
  calculation node with its reply armed; `respawn(w)` is a new process in slot w, registered
  under a new ref (`"w1#1"`, the generation counter starts at 0: the first process
  of a slot is generation 0, `"w1#0"`); the old ref stays known, since a work item it parked is
  still held by it. `cpRestart` restarts the dispatcher with `recover: true` over
  the same calculation store, with fresh refs for both slots. Every call uses the slot's
  current ref; the projection maps refs back to slots.

  Scheduling: the code takes the queued work item of highest priority (then the
  lowest sequence), and a work item's priority is the one given at its enqueue: the
  release, or the recipe after a restart. The model's `take` chooses freely.
  `schedule/1` reads a trace before it is replayed: per restart epoch, the takes
  where both calculation nodes were queued must all pick one calculation node m, which gets priority 0 in
  that epoch (the other -1); a calculation node with no such take keeps -n. A trace whose takes
  of an epoch disagree is not replayed (`schedulable?/1` is false).

  Keys are compared up to a bijection built by first appearance: the first code
  key a step shows is bound to the model key shown at that step, and later steps
  must agree. `nil` is the model's NO_KEY (-1). Not compared: `nextKey`, `restarts`, the
  timers, ids, result hashes, alerts and persisted start times.
  """
  import ExUnit.Assertions, only: [flunk: 1]

  alias Veridian.{Dispatcher, Id, CalcStore, Repo}
  alias Veridian.Test.{FakeTransport, Itf, CalcStoreFenceCalcStore, ManualClock, Replay}

  alias Veridian.Test.CalcStoreFenceProjection, as: Projection

  @calc_nodes [0, 1]
  @workers ["w1", "w2"]
  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @cur :calc_store_fence_adapter_current
  @calc_store_op %{
    "release" => :dispatch_each,
    "count" => :crash_bundle,
    "commit" => :commit_bundle
  }

  @doc "Every model action the replay maps."
  def actions,
    do: ~w(release take workerExits reportedWorkerExits timeout report retry respawn cpRestart)

  @doc """
  The calculation node priorities that make the code take the calculation node the model takes (see the
  moduledoc). `{:ok, %{epoch => %{calc_node => priority}}}` (epoch 0 before the first
  `cpRestart`; an epoch with no constraining take is absent), or `:disagree`.
  """
  def schedule(path) do
    states = path |> Path.expand() |> Itf.load!()

    epochs =
      Enum.scan(states, 0, fn st, e -> if st["actionTaken"] == "cpRestart", do: e + 1, else: e end)

    takes =
      states
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.zip(Enum.drop(epochs, 1))
      |> Enum.filter(fn {[prev, cur], _e} ->
        cur["actionTaken"] == "take" and both_queued?(prev)
      end)
      |> Enum.group_by(fn {_pair, e} -> e end, fn {[_prev, cur], _e} ->
        Replay.picks(cur)[:n]
      end)

    Enum.reduce_while(takes, {:ok, %{}}, fn {epoch, picked}, {:ok, acc} ->
      case Enum.uniq(picked) do
        [m] ->
          prio = Map.new(@calc_nodes, &{&1, if(&1 == m, do: 0, else: -1)})
          {:cont, {:ok, Map.put(acc, epoch, prio)}}

        _disagree ->
          {:halt, :disagree}
      end
    end)
  end

  @doc "False when the takes of a trace disagree on a priority (`schedule/1`)."
  def schedulable?(path), do: schedule(path) != :disagree

  defp both_queued?(prev) do
    queued = for {calc_node, :queued} <- prev["phase"], do: calc_node
    Enum.sort(queued) == @calc_nodes
  end

  @doc """
  Replays a trace. Returns the actions taken as `{action, reply}` (the reply is the
  one the step's write got, or nil). Raises `ExUnit.AssertionError` at the first
  step where the code differs from the model, and `ArgumentError` for a trace that
  `schedulable?/1` rejects.

  Options: `mode: :ignore_keys` (negative control: the calculation store ignores the keys).
  """
  def replay(path, opts \\ []) do
    prios =
      case schedule(path) do
        {:ok, prios} -> prios
        :disagree -> raise ArgumentError, "#{path}: the takes disagree on a priority"
      end

    [init | steps] = Itf.load!(path)
    s = start!(opts, prios)

    try do
      s = check!(s, init, 0, "init")

      {_s, acts} =
        steps
        |> Enum.with_index(1)
        |> Enum.reduce({s, []}, &step!/2)

      Enum.reverse(acts)
    after
      stop!()
    end
  end

  defp step!({state, i}, {s, acts}) do
    action = Map.fetch!(state, "actionTaken")
    picks = Replay.picks(state)

    s2 =
      try do
        apply_action!(s, action, picks)
      rescue
        e in RuntimeError -> fail!(i, action, [e.message])
      end

    s3 = check!(s2, state, i, action)
    {s3, [{action, Map.get(picks, :r)} | acts]}
  end

  defp check!(s, state, i, action) do
    o = observe(s)
    {keys, reasons} = Projection.bind_keys(s.keys, state, o)
    s = %{s | keys: keys}
    p = Projection.project(o, keys.to)
    want = Projection.model_view(state)

    diffs = for {k, v} <- want, p[k] != v, do: "#{k}: model #{inspect(v)}, code #{inspect(p[k])}"
    reasons = reasons ++ diffs ++ alert_reasons()
    if reasons != [], do: fail!(i, action, reasons)
    s
  end

  defp fail!(i, action, reasons) do
    flunk(
      "after step #{i} (#{action || "no action"}) the code differs from the model: " <>
        Enum.join(reasons, "; ")
    )
  end

  # Actions ----------------------------------------------------------------------

  defp apply_action!(s, "release", %{n: n, r: r}) do
    CalcStoreFenceCalcStore.arm(:dispatch_each, r)

    answer =
      case Dispatcher.enqueue(s.d, [{calc(n), prio(s, n)}]) do
        {:ok, [a]} -> a
        other -> raise "release(#{n}) answered #{inspect(other)}"
      end

    disarmed!(:dispatch_each)

    case {r, answer} do
      {:ok, :ok} -> s
      {r, {:retrying, _}} when r != :ok -> s
      _ -> raise "release(#{n}, #{r}) answered #{inspect(answer)}"
    end
  end

  defp apply_action!(s, "take", %{w: w, n: n}) do
    tid =
      case Dispatcher.assign(s.d, ref(s, w)) do
        {:ok, [tid]} -> tid
        other -> raise "take(#{w}, #{n}) answered #{inspect(other)}"
      end

    t = Map.fetch!(Dispatcher.snapshot(s.d).core.work_items, tid)

    if t.calc_node != calc(n),
      do: raise("take(#{w}, #{n}): the code assigned another calculation node")

    Dispatcher.report_started(s.d, ref(s, w), tid)
    sync(s)
  end

  defp apply_action!(s, "workerExits", %{w: w, n: n, r: r}) do
    _ = holder_work_item!(s, w, n)
    CalcStoreFenceCalcStore.arm(:crash_bundle, r)
    Dispatcher.worker_exited(s.d, ref(s, w), "exit")
    sync(s)
    disarmed!(:crash_bundle)
    s
  end

  # The worker exits after its report: no write is armed, the work item follows the
  # calculation store (D-106).
  defp apply_action!(s, "reportedWorkerExits", %{w: w, n: n}) do
    _ = holder_work_item!(s, w, n)
    Dispatcher.worker_exited(s.d, ref(s, w), "exit")
    sync(s)
  end

  defp apply_action!(s, "timeout", %{w: w, n: n, r: r}) do
    _ = holder_work_item!(s, w, n)
    CalcStoreFenceCalcStore.arm(:crash_bundle, r)
    fire_compute!(s, w)
    sync(s)
    disarmed!(:crash_bundle)
    s
  end

  defp apply_action!(s, "report", %{w: w, n: n, r: r}) do
    tid = holder_work_item!(s, w, n)
    CalcStoreFenceCalcStore.arm(:commit_bundle, r)
    Dispatcher.report_success(s.d, ref(s, w), tid, "r#{n}", result(n))
    sync(s)
    disarmed!(:commit_bundle)
    s
  end

  defp apply_action!(s, "retry", %{wr: wr, r: r}) do
    kind = wr["kind"]
    {key, token} = find_retry!(s, kind, wr["calcNode"])
    op = Map.fetch!(@calc_store_op, kind)
    CalcStoreFenceCalcStore.arm(op, r)

    case ManualClock.fire(s.clock, &(&1 == {:retry, key, token})) do
      :ok -> :ok
      {:error, _} -> raise "retry(#{kind}, #{wr["calcNode"]}): the retry timer is not pending"
    end

    sync(s)
    disarmed!(op)
    s
  end

  defp apply_action!(s, "respawn", %{w: w}) do
    s = register_fresh!(s, w)
    sync(s)
  end

  defp apply_action!(s, "cpRestart", _picks), do: restart!(s)

  defp apply_action!(_s, action, picks),
    do: raise("no mapping for #{action} #{inspect(picks)}")

  # Effects ----------------------------------------------------------------------

  defp sync(s) do
    _ = Dispatcher.snapshot(s.d)
    s
  end

  defp disarmed!(op) do
    if CalcStoreFenceCalcStore.armed?(op),
      do: raise("the #{op} write did not reach the calculation store")

    :ok
  end

  # The work item held by the current ref of slot `w` must be calculation node n's work item (the
  # model's holder).
  defp holder_work_item!(s, w, n) do
    ref = ref(s, w)
    snap = Dispatcher.snapshot(s.d)

    case Enum.find(snap.core.work_items, fn {_id, t} -> t.worker == ref end) do
      {tid, t} ->
        if t.calc_node != calc(n), do: raise("#{w} holds another calculation node than #{n}")
        tid

      nil ->
        raise "#{w} holds no work item"
    end
  end

  defp fire_compute!(s, w) do
    ref = ref(s, w)

    case Dispatcher.snapshot(s.d).armed[ref] do
      %{kind: :compute} ->
        case ManualClock.fire(s.clock, fn m ->
               match?({:dispatch_timer, :compute, ^ref, _, _}, m)
             end) do
          :ok -> :ok
          {:error, _} -> raise "the compute timer of #{w} is not pending"
        end

      other ->
        raise "timeout(#{w}): no compute timer is armed (#{inspect(other)})"
    end
  end

  defp find_retry!(s, kind, n) do
    snap = Dispatcher.snapshot(s.d)

    found =
      for {key, {token, arg}} <- snap.retries,
          Projection.retry_kind(key) == kind,
          Projection.retry_calc_node(snap, key, arg) == n,
          do: {key, token}

    case found do
      [hit | _] -> hit
      [] -> raise "retry(#{kind}, #{n}): no such write is pending"
    end
  end

  # The control plane restarts: a new dispatcher over the same calculation store, the next
  # epoch's priorities through the recipe, and a new process (ref) per slot.
  defp restart!(s) do
    Enum.each([s.d, s.clock, s.transport], &stop_pid/1)
    epoch = s.epoch + 1
    prio = Map.get(s.prios, epoch, %{})

    fresh =
      start_dispatcher!(recover: true, recipe: recipe(prio))
      |> Map.merge(%{
        keys: s.keys,
        prios: s.prios,
        epoch: epoch,
        prio: prio,
        refs: %{},
        ref_slot: s.ref_slot,
        gen: s.gen
      })

    fresh = Enum.reduce(@workers, fresh, &register_fresh!(&2, &1))
    Process.put(@cur, fresh)
    fresh
  end

  # The recipe gives the priority of the epoch (the one `enqueue` gives in it).
  defp recipe(prio) do
    fn calc, _purpose ->
      case node_int(calc) do
        nil -> :error
        n -> {:ok, %{calc_node: n}, Map.get(prio, n, -n)}
      end
    end
  end

  # The priority `enqueue` gives calculation node n in the current epoch.
  defp prio(s, n), do: Map.get(s.prio, n, -n)

  # The current ref of slot w.
  defp ref(s, w), do: Map.fetch!(s.refs, w)

  # A new process in slot w: a new ref, registered and ready.
  defp register_fresh!(s, w) do
    ref = "#{w}##{s.gen + 1}"
    register!(%{s | gen: s.gen + 1}, w, ref)
  end

  defp register!(s, w, ref) do
    :ok = Dispatcher.register_worker(s.d, ref, :build)
    :ok = Dispatcher.worker_ready(s.d, ref)
    %{s | refs: Map.put(s.refs, w, ref), ref_slot: Map.put(s.ref_slot, ref, w)}
  end

  # Observation and projection -----------------------------------------------------

  defp observe(s) do
    snap = Dispatcher.snapshot(s.d)

    %{
      snap: snap,
      calc_nodes: Map.new(@calc_nodes, &{&1, CalcStore.lookup(calc(&1))}),
      rec: CalcStoreFenceCalcStore.snapshot(),
      refs: s.refs,
      ref_slot: s.ref_slot
    }
  end

  defp alert_reasons do
    receive do
      {:alert, event} -> ["alert #{inspect(event)}" | alert_reasons()]
    after
      0 -> []
    end
  end

  # Start and stop ---------------------------------------------------------------

  defp start!(opts, prios) do
    if Application.get_env(:veridian, :max_attempts) != 2,
      do: raise("the model has MAX_ATTEMPTS 2: config :veridian, max_attempts: 2")

    Ecto.Adapters.SQL.query!(Repo, "TRUNCATE calc_steps, calc_requests, calc_nodes", [])
    {:ok, _} = CalcStoreFenceCalcStore.start_link(mode: Keyword.get(opts, :mode, :fenced))
    bind_calc_nodes!()

    s =
      start_dispatcher!([])
      |> Map.merge(%{
        keys: %{to: %{}, from: %{}},
        prios: prios,
        epoch: 0,
        prio: Map.get(prios, 0, %{}),
        refs: %{},
        ref_slot: %{},
        gen: 0
      })
      |> then(&Enum.reduce(@workers, &1, fn w, acc -> register!(acc, w, "#{w}#0") end))

    Process.put(@cur, s)
    s
  end

  defp start_dispatcher!(extra) do
    {:ok, clock} = ManualClock.start_link()
    {:ok, transport} = FakeTransport.start_link()
    test = self()

    {:ok, d} =
      Dispatcher.start_link(
        [
          clock: ManualClock.clock(clock),
          transport: FakeTransport.transport(transport),
          calc_store: CalcStoreFenceCalcStore,
          mode: :manual,
          bundle_size: 1,
          work_queue_capacity: 10,
          max_jobs_per_worker: 1_000_000,
          start_timeout_ms: 60_000,
          compute_timeout_ms: 5_000,
          retry_backoff_ms: 1_000,
          retry_backoff_max_ms: 8_000,
          alert_after: 1_000_000,
          alert: fn event -> send(test, {:alert, event}) end,
          on_settled: fn _event -> :ok end
        ] ++ extra
      )

    %{d: d, clock: clock, transport: transport}
  end

  defp bind_calc_nodes! do
    steps = Map.new(@calc_nodes, fn n -> {Ecto.UUID.generate(), n} end)

    {:ok, :ok} =
      CalcStore.submit(Ecto.UUID.generate(), Map.new(steps, fn {sid, _} -> {sid, []} end))

    Enum.each(steps, fn {sid, n} ->
      {:ok, :created} = CalcStore.bind(sid, calc(n), @as_of)
    end)
  end

  defp stop!() do
    s = Process.delete(@cur)

    pids =
      [Process.whereis(CalcStoreFenceCalcStore)] ++
        if(s, do: [s.d, s.clock, s.transport], else: [])

    Enum.each(pids, &stop_pid/1)
  end

  defp stop_pid(nil), do: :ok

  defp stop_pid(pid) do
    GenServer.stop(pid)
  catch
    :exit, _ -> :ok
  end

  # Ids --------------------------------------------------------------------------

  # Public for the bijection test (test/veridian/ordinal_bijection_test.exs, D-121).
  def calc(n),
    do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "calc-store-fence-replay-node-#{n}"))

  defp result(n),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "calc-store-fence-replay-result-#{n}"))

  defp node_int(calc_id), do: Enum.find(@calc_nodes, &(calc(&1) == calc_id))
end
