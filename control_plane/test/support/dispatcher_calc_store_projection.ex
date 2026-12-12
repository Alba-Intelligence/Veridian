defmodule Veridian.Test.DispatcherCalcStoreAdapter.Projection do
  @moduledoc """
  The observation, the projection and the differences from the model state, for
  `Veridian.Test.DispatcherCalcStoreAdapter`. Split out of the adapter for its size
  and imported by it: the functions are the adapter's own, unchanged. Test support.
  """

  import ExUnit.Assertions

  alias Veridian.{Dispatcher, Id, CalcStore}
  alias Veridian.Test.{DispatchAdapter, DispatcherCalcStoreAdapter, ManualClock}

  @calc_nodes 0..4
  @workers ["w1", "w2"]

  # Ids ---------------------------------------------------------------------------

  def calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "dispatch-replay-node-#{n}"))

  def result(n),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "dispatch-replay-result-#{n}"))

  def node_int(calc_id), do: Enum.find(@calc_nodes, &(calc(&1) == calc_id))

  def work_item_of(snap, n) do
    Enum.find_value(snap.core.work_items, fn {_id, t} -> if t.calc_node == calc(n), do: t end)
  end

  def work_item_id(s, n) do
    case work_item_of(Dispatcher.snapshot(s.d), n) do
      nil -> nil
      t -> t.id
    end
  end

  # Observation and projection -----------------------------------------------------

  def observe(s) do
    %{
      snap: Dispatcher.snapshot(s.d),
      g: CalcStore.snapshot(),
      rec: Agent.get(DispatcherCalcStoreAdapter.recorder(), & &1)
    }
  end

  def calc_store_status(g, n) do
    case g.calc_nodes[calc(n)] do
      nil -> nil
      calc_node -> calc_node.status
    end
  end

  def project_obs(s, o) do
    snap = o.snap
    g = o.g
    rec = o.rec

    %{
      "calcNodeSt" => Map.new(@calc_nodes, &{&1, calc_node_st(snap, g, &1)}),
      "calcNodeWorker" => Map.new(@calc_nodes, &{&1, calc_node_worker(s, snap, g, &1)}),
      "attempts" => Map.new(@calc_nodes, &{&1, attempts_of(g, &1)}),
      "life" => Map.new(@workers, &{&1, snap.core.workers[&1].lifecycle}),
      "cpLive" => Map.new(@workers, &{&1, snap.core.workers[&1].lifecycle != :stopped}),
      "commits" => Map.new(@calc_nodes, &{&1, Map.get(rec.commits, calc(&1), 0)}),
      "everComplete" => MapSet.new(Enum.filter(@calc_nodes, &MapSet.member?(rec.ever, calc(&1)))),
      "procAlive" => s.alive,
      "wHeld" => s.held,
      "inflight" => s.inflight,
      "cpStarted" => Map.new(@calc_nodes, &{&1, cp_started?(snap, &1)}),
      "attributedStops" => Map.new(@calc_nodes, &{&1, Map.get(rec.attributedStops, calc(&1), 0)}),
      "wRun" => s.run,
      "startMsgs" => s.start_msgs
    }
  end

  def calc_node_st(snap, g, n) do
    case work_item_of(snap, n) do
      nil ->
        case calc_store_status(g, n) do
          :complete -> :complete
          :failed -> :failed
          _ -> :no_work_item
        end

      t ->
        t.phase
    end
  end

  def calc_node_worker(s, snap, g, n) do
    case work_item_of(snap, n) do
      nil -> if calc_store_status(g, n) == :failed, do: "", else: Map.get(s.nw, n, "")
      t -> t.worker || ""
    end
  end

  def attempts_of(g, n) do
    calc_node = g.calc_nodes[calc(n)]
    if calc_node.status == :failed, do: calc_node.attempts, else: calc_node.attempts - 1
  end

  def cp_started?(snap, n) do
    case work_item_of(snap, n) do
      %{phase: :assigned, started: true} -> true
      _ -> false
    end
  end

  # All the differences between the code and the model state, empty when they agree.
  def mismatches(s, state) do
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

  def computing_reasons(o) do
    Enum.flat_map(o.snap.core.work_items, fn {_id, t} ->
      n = node_int(t.calc_node)
      status = calc_store_status(o.g, n)

      if status == :computing,
        do: [],
        else: ["calculation node #{n} has a work item but is #{status} in the calculation store"]
    end)
  end

  def alert_reasons do
    receive do
      {:alert, event} -> ["alert #{inspect(event)}" | alert_reasons()]
    after
      0 -> []
    end
  end

  # The timer each worker must have, from the model state: a start timer while a
  # busy worker waits for its first work item, a compute timer while one runs.
  def timer_reasons(s, state, o) do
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
              else: ["#{w}: compute timer #{tok} for work item #{tid} is not pending"]

          {_, a} ->
            ["#{w}: a #{a.kind} timer is armed, the model implies #{inspect(exp)}"]
        end
      end)

    stray = length(pending) - map_size(o.snap.armed)
    if stray == 0, do: per_worker, else: per_worker ++ ["#{stray} stray timer(s) pending"]
  end

  def expected_timer(state, snap, w) do
    assigned =
      for n <- @calc_nodes,
          state["calcNodeSt"][n] == :assigned and state["calcNodeWorker"][n] == w,
          do: n

    started = Enum.find(assigned, &state["cpStarted"][&1])

    cond do
      state["life"][w] != :busy or assigned == [] -> nil
      started != nil -> {:compute, work_item_of(snap, started).id}
      true -> {:start}
    end
  end
end
