defmodule Veridian.Test.DispatchAdapter do
  @moduledoc """
  Maps the actions of `models/compute/bundled_dispatch.qnt` (instance `dispatch`) to
  calls on `Veridian.Dispatch`, and projects the real state back to the model's
  variables (policy section 7, D-059). Test support, not production code.

  The worker processes and the wire are fake: `procAlive`, `wHeld` and
  `inflight` are kept here and changed only by `workerFinishes` and `procDies`
  (and `wHeld` by `takeBundle`). The graph is fake too: attempts, commits and
  the terminal state of each calculation node. The real `%Veridian.Dispatch{}` gives the
  work item phases and the worker lifecycles.

  Each calculation node has at most one work item at a time. Calculation node n is enqueued with priority
  -n, so the code's highest-priority-first order is the model's lowest-id-first.
  """

  alias Veridian.Dispatch

  @calc_nodes 0..4
  @workers ["w1", "w2"]
  @bundle 2
  @max_attempts 2

  @spec init() :: map()
  def init do
    d = Dispatch.new(bundle_size: @bundle, max_jobs_per_worker: 1_000_000)

    d =
      Enum.reduce(@workers, d, fn w, acc ->
        {:ok, acc} = Dispatch.worker_started(acc, w, :build)
        {:ok, acc} = Dispatch.worker_ready(acc, w)
        acc
      end)

    d =
      Enum.reduce(@calc_nodes, d, fn n, acc ->
        {:ok, acc} = Dispatch.enqueue(acc, n, n, :computation, -n)
        acc
      end)

    %{
      d: d,
      next_id: 100,
      alive: Map.new(@workers, &{&1, true}),
      held: Map.new(@workers, &{&1, MapSet.new()}),
      inflight: MapSet.new(),
      run: Map.new(@workers, &{&1, -1}),
      start_msgs: MapSet.new(),
      attributedStops: Map.new(@calc_nodes, &{&1, 0}),
      graph: Map.new(@calc_nodes, &{&1, %{status: nil, attempts: 0, commits: 0, worker: ""}}),
      ever: MapSet.new()
    }
  end

  @doc "Applies one model action with its picked arguments; returns the next state or raises."
  @spec apply_action!(map(), String.t(), map()) :: map()
  def apply_action!(s, "init", _picks), do: s

  # The worker starts the next calculation node of its bundle and says so (D-094).
  def apply_action!(s, "workerStarts", %{w: w, n: n}) do
    held = s.held[w]

    if not (s.alive[w] and s.run[w] == -1 and MapSet.member?(held, n) and
              Enum.all?(held, &(n <= &1))),
       do: raise("workerStarts(#{w}, #{n}) is not enabled")

    %{s | run: Map.put(s.run, w, n), start_msgs: MapSet.put(s.start_msgs, {w, n})}
  end

  # The control plane receives "started". The code ignores it for a stopped
  # worker, a work item not assigned to it, or while another work item is started.
  def apply_action!(s, "receiveStarted", %{w: w, n: n}) do
    if not MapSet.member?(s.start_msgs, {w, n}),
      do: raise("receiveStarted(#{w}, #{n}) with no start message in flight")

    # Ordered delivery: the worker's result for an earlier calculation node is not yet received.
    if Enum.any?(s.inflight, fn {w2, p} -> w2 == w and p < n end),
      do: raise("receiveStarted(#{w}, #{n}) before the result of an earlier calculation node")

    d =
      case Dispatch.report_started(s.d, w, id_of(s.d, n)) do
        {:ok, d} -> d
        {:ignored, d} -> d
      end

    %{s | d: d, start_msgs: MapSet.delete(s.start_msgs, {w, n})}
  end

  # The running work item is past compute_timeout: the worker is stopped (D-093).
  def apply_action!(s, "computeTimeout", %{w: w, n: n}) do
    t = work_item_of(s.d, n)

    if not (live?(s, w) and t != nil and t.phase == :assigned and t.worker == w and t.started),
      do: raise("computeTimeout(#{w}, #{n}) is not enabled")

    stop_for(s, w, Dispatch.compute_timeout(s.d, w, t.id))
  end

  # Nothing started within start_timeout: the work item due next is the attributed work item.
  def apply_action!(s, "startTimeout", %{w: w, n: n}) do
    assigned = assigned_work_items(s.d, w)
    calc_nodes = Enum.map(assigned, & &1.calc_node)

    if not (live?(s, w) and s.d.workers[w].lifecycle == :busy and n in calc_nodes and
              n == Enum.min(calc_nodes) and not Enum.any?(assigned, & &1.started)),
       do: raise("startTimeout(#{w}, #{n}) is not enabled")

    stop_for(s, w, Dispatch.start_timeout(s.d, w))
  end

  def apply_action!(s, "takeBundle", %{w: w}) do
    case Dispatch.take_bundle(s.d, w) do
      {:ok, d, ids} ->
        calc_nodes = Enum.map(ids, &d.work_items[&1].calc_node)

        %{
          s
          | d: d,
            held: Map.put(s.held, w, MapSet.new(calc_nodes)),
            graph:
              Enum.reduce(calc_nodes, s.graph, fn n, g ->
                Map.update!(g, n, &%{&1 | worker: w})
              end)
        }

      {:error, reason} ->
        raise "takeBundle(#{w}) refused: #{inspect(reason)}"
    end
  end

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

  # A result from a worker declared lost, or for a work item it no longer holds, is
  # ignored by the code; the model then only drops the message from the wire.
  def apply_action!(s, "receive", %{w: w, n: n}) do
    if not MapSet.member?(s.inflight, {w, n}),
      do: raise("receive(#{w}, #{n}) with nothing in flight")

    # Ordered delivery: no "started" for this calculation node or an earlier one is still due.
    if Enum.any?(s.start_msgs, fn {w2, p} -> w2 == w and p <= n end),
      do: raise("receive(#{w}, #{n}) before the start message of an earlier calculation node")

    id =
      case work_item_of(s.d, n) do
        nil -> nil
        t -> t.id
      end

    d =
      case Dispatch.report_success(s.d, w, id, "r#{n}", "h#{n}") do
        {:ok, d} -> d
        {:ignored, d} -> d
      end

    %{s | d: d, inflight: MapSet.delete(s.inflight, {w, n})}
  end

  def apply_action!(s, "commitBundle", %{w: w}) do
    case Dispatch.commit_bundle(s.d, w) do
      {:ok, d, work_items} ->
        graph =
          Enum.reduce(work_items, s.graph, fn t, g ->
            Map.update!(g, t.calc_node, &%{&1 | status: :complete, commits: &1.commits + 1})
          end)

        ever = Enum.reduce(work_items, s.ever, &MapSet.put(&2, &1.calc_node))
        %{s | d: d, graph: graph, ever: ever}

      {:error, reason} ->
        raise "commitBundle(#{w}) refused: #{inspect(reason)}"
    end
  end

  # The process exits and the control plane learns of it at once (WorkerExited).
  # The fake worker side is cleared; the core counts an attempt against the attributed work item.
  def apply_action!(s, "procDies", %{w: w}) do
    if not (s.alive[w] and live?(s, w)), do: raise("procDies(#{w}) is not enabled")

    s = %{
      s
      | alive: Map.put(s.alive, w, false),
        held: Map.put(s.held, w, MapSet.new()),
        run: Map.put(s.run, w, -1)
    }

    gone(s, w, "exit", :exit)
  end

  # Heartbeat timeout: the code declares the worker lost (the process may still
  # run). The fake worker side is left as it is.
  def apply_action!(s, "declareLost", %{w: w}) do
    gone(s, w, "lost", :lost)
  end

  # A counted work item: one counted attempt and one attributed stop for its calculation node (ghost `attributedStops`).
  defp lose(s, n) do
    s = %{s | attributedStops: Map.update!(s.attributedStops, n, &(&1 + 1))}
    g = %{s.graph[n] | attempts: s.graph[n].attempts + 1, worker: ""}

    if g.attempts >= @max_attempts do
      %{s | graph: Map.put(s.graph, n, %{g | status: :failed})}
    else
      id = s.next_id
      {:ok, d} = Dispatch.enqueue(s.d, id, n, :computation, -n)
      %{s | d: d, next_id: id + 1, graph: Map.put(s.graph, n, g)}
    end
  end

  # A process exit or a host loss: the core counts an attempt against the attributed work item only and requeues
  # the worker's other assigned and reported work items in place, uncounted (D-094).
  # Those calculation nodes lose their worker in the graph, as the model's calcNodeWorker does.
  defp gone(s, w, reason, mode) do
    held =
      for {_id, t} <- s.d.work_items,
          t.worker == w and t.phase in [:assigned, :reported],
          do: t.calc_node

    case Dispatch.worker_gone(s.d, w, reason, mode) do
      {:ok, d, counted} ->
        graph =
          Enum.reduce(held, s.graph, fn n, g ->
            Map.update!(g, n, &%{&1 | worker: ""})
          end)

        Enum.reduce(counted, %{s | d: d, graph: graph}, fn t, acc -> lose(acc, t.calc_node) end)

      {:error, error} ->
        raise "#{reason} of #{w} refused: #{inspect(error)}"
    end
  end

  # A timeout stops the worker. The attributed work item is counted; the worker's other
  # work items go back to the work queue with their attempts unchanged (D-094).
  defp stop_for(s, w, result) do
    {:ok, d, attributed, requeued} =
      case result do
        {:ok, _, _, _} = ok -> ok
        {:error, reason} -> raise "timeout stop of #{w} refused: #{inspect(reason)}"
      end

    graph =
      Enum.reduce(requeued, s.graph, fn id, g ->
        Map.update!(g, s.d.work_items[id].calc_node, &%{&1 | worker: ""})
      end)

    lose(%{s | d: d, graph: graph}, attributed.calc_node)
  end

  defp live?(s, w), do: s.d.workers[w].lifecycle != :stopped

  defp assigned_work_items(d, w) do
    d.work_items
    |> Map.values()
    |> Enum.filter(&(&1.worker == w and &1.phase == :assigned))
  end

  defp id_of(d, n) do
    case work_item_of(d, n) do
      nil -> nil
      t -> t.id
    end
  end

  defp started?(s, n) do
    case work_item_of(s.d, n) do
      nil -> false
      t -> t.started
    end
  end

  @doc "The projection an action would give (it raises when refused); the state is a value."
  @spec try_action(map(), String.t(), map()) :: {:ok, map()} | :error
  def try_action(s, action, picks) do
    {:ok, project(apply_action!(s, action, picks))}
  rescue
    RuntimeError -> :error
  end

  @doc "Every action with arguments, for traces without action names."
  @spec candidates() :: [{String.t(), map()}]
  def candidates do
    # A timeout and a host loss that count the same running work item leave the same
    # state, so the inference cannot tell them apart: the timeouts come first, so a
    # timeout is named as one (the state is the same whichever name is given).
    timeouts =
      for a <- ~w(computeTimeout startTimeout),
          w <- @workers,
          n <- @calc_nodes,
          do: {a, %{w: w, n: n}}

    per_worker =
      for a <- ~w(takeBundle commitBundle procDies declareLost), w <- @workers, do: {a, %{w: w}}

    per_calc_node =
      for a <- ~w(workerFinishes receive workerStarts receiveStarted),
          w <- @workers,
          n <- @calc_nodes,
          do: {a, %{w: w, n: n}}

    timeouts ++ per_worker ++ per_calc_node
  end

  @doc "The model's variables, projected from the real state, in the shape of a decoded ITF state."
  @spec project(map()) :: map()
  def project(s) do
    %{
      "calcNodeSt" => Map.new(@calc_nodes, &{&1, calc_node_st(s, &1)}),
      "calcNodeWorker" => Map.new(@calc_nodes, &{&1, s.graph[&1].worker}),
      "attempts" => Map.new(@calc_nodes, &{&1, s.graph[&1].attempts}),
      "life" => Map.new(@workers, &{&1, s.d.workers[&1].lifecycle}),
      "cpLive" => Map.new(@workers, &{&1, s.d.workers[&1].lifecycle != :stopped}),
      "commits" => Map.new(@calc_nodes, &{&1, s.graph[&1].commits}),
      "everComplete" => s.ever,
      "procAlive" => s.alive,
      "wHeld" => s.held,
      "inflight" => s.inflight,
      "cpStarted" => Map.new(@calc_nodes, &{&1, started?(s, &1)}),
      "attributedStops" => s.attributedStops,
      "wRun" => s.run,
      "startMsgs" => s.start_msgs
    }
  end

  @doc "The variables of a decoded model state that the projection covers."
  @spec model_view(map()) :: map()
  def model_view(state) do
    Map.take(state, [
      "calcNodeSt",
      "calcNodeWorker",
      "attempts",
      "life",
      "cpLive",
      "commits",
      "everComplete",
      "procAlive",
      "wHeld",
      "inflight",
      "cpStarted",
      "attributedStops",
      "wRun",
      "startMsgs"
    ])
  end

  # A calculation node is either in the code's work queue, held, or reported (its work item's phase),
  # or it has no work item and its graph status says complete or failed.
  defp calc_node_st(s, n) do
    case work_item_of(s.d, n) do
      nil -> s.graph[n].status || :no_work_item
      t -> t.phase
    end
  end

  defp work_item_of(d, n) do
    Enum.find_value(d.work_items, fn {_id, t} -> if t.calc_node == n, do: t end)
  end
end
