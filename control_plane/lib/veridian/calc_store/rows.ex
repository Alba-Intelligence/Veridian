defmodule Veridian.CalcStore.Rows do
  @moduledoc """
  Part of `Veridian.CalcStore`: the transaction wrapper, the rows to graph and graph to rows conversions, and the locked reads.
  """

  alias Veridian.{Graph, Id, Repo}
  alias Veridian.Store.{CalcNode, Request, Step}
  require Ash.Query

  # Internals --------------------------------------------------------------------

  @doc false
  def max_attempts, do: Application.get_env(:veridian, :max_attempts, 3)

  @doc false
  def transact(fun) do
    case Repo.transaction(fun) do
      {:ok, value} -> {:ok, value}
      {:error, reason} -> {:error, reason}
    end
  end

  # Most calculation node actions read and change only the calculation node row.
  @doc false
  def calc_node_action(calc_id, graph_fun) do
    apply_graph(%{requests: [], steps: [], calc_nodes: [lock_calc_node!(calc_id)]}, graph_fun)
  end

  @doc false
  def apply_graph(slice, graph_fun) do
    case run_graph(slice, graph_fun) do
      {:ok, g2} ->
        write_back(slice, g2)
        :ok

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  @doc false
  def run_graph(slice, graph_fun), do: graph_fun.(build_graph(slice))

  # Rows -> Graph ------------------------------------------------------------------

  @doc false
  def build_graph(slice) do
    g = Graph.new(max_attempts())

    %{
      g
      | requests: Map.new(slice.requests, &{&1.id, %{status: &1.status}}),
        steps: Map.new(slice.steps, &{&1.id, to_gstep(&1)}),
        calc_nodes: Map.new(slice.calc_nodes, &{calc_node_key(&1), to_calc_node(&1)})
    }
  end

  @doc false
  def to_gstep(%Step{} = s) do
    %{
      request: s.request_id,
      prerequisites: s.prerequisite_ids,
      status: s.status,
      calc_node:
        s.calc_node_digest && Id.new!(:calc, scheme_atom(s.calc_node_scheme), s.calc_node_digest)
    }
  end

  # The fencing keys (D-104) are carried only when stored, so a calculation node without
  # keys has the same shape as before.
  @doc false
  def to_calc_node(%CalcNode{} = n) do
    %{
      status: n.status,
      attempts: n.attempts,
      result_hash:
        n.result_digest && Id.new!(:result, scheme_atom(n.result_scheme), n.result_digest),
      reproducible: n.reproducible,
      tier: n.tier,
      remat_in_flight: n.remat_in_flight,
      remat_attempts: n.remat_attempts
    }
    |> put_key(:dispatch_key, n.dispatch_key)
    |> put_key(:remat_key, n.remat_key)
  end

  defp put_key(map, _field, nil), do: map
  defp put_key(map, field, key), do: Map.put(map, field, key)

  @doc false
  def calc_node_key(%CalcNode{} = n),
    do: Id.new!(:calc, scheme_atom(n.calc_scheme), n.calc_digest)

  # Graph -> rows: only what changed ---------------------------------------------------

  @doc false
  def write_back(slice, g2) do
    before = build_graph(slice)

    for req <- slice.requests, g2.requests[req.id] != before.requests[req.id] do
      Ash.update!(req, %{status: g2.requests[req.id].status})
    end

    for step <- slice.steps, g2.steps[step.id] != before.steps[step.id] do
      after_step = g2.steps[step.id]
      calc_node = after_step.calc_node

      Ash.update!(step, %{
        status: after_step.status,
        calc_node_digest: calc_node && calc_node.digest,
        calc_node_scheme: calc_node && scheme(calc_node)
      })
    end

    for row <- Map.get(slice, :written, []) ++ slice.calc_nodes do
      key = calc_node_key(row)
      after_calc_node = g2.calc_nodes[key]
      current = to_calc_node(row)

      if after_calc_node != nil and after_calc_node != current do
        cycled = cycle_key(current, after_calc_node)
        starts = Veridian.CalcStore.Starts.clears(current, cycled)
        Ash.update!(row, Map.merge(calc_node_attrs(cycled), starts))
      end
    end

    :ok
  end

  # A recomputation that starts gets a fresh key in the same transaction (D-104,
  # 02b new_dispatch_key).
  @doc false
  def cycle_key(%{remat_in_flight: 0}, %{remat_in_flight: n} = after_calc_node) when n > 0 do
    [key] = Veridian.CalcStore.new_keys(1)
    Map.put(after_calc_node, :remat_key, key)
  end

  def cycle_key(_before, after_calc_node), do: after_calc_node

  # The keys are written back as they are in the graph calculation node. A calculation node built from a
  # row has the keys the row holds (or none, which is nil), so an unkeyed write
  # rewrites the stored keys unchanged (D-104).
  @doc false
  def calc_node_attrs(n) do
    %{
      status: n.status,
      attempts: n.attempts,
      result_digest: n.result_hash && n.result_hash.digest,
      result_scheme: n.result_hash && scheme(n.result_hash),
      reproducible: n.reproducible,
      tier: n.tier,
      remat_in_flight: n.remat_in_flight,
      remat_attempts: n.remat_attempts,
      dispatch_key: Map.get(n, :dispatch_key),
      remat_key: Map.get(n, :remat_key)
    }
  end

  # Locked reads -------------------------------------------------------------------

  @doc false
  def request_exists?(id),
    do: Ash.read_one!(Request |> Ash.Query.filter(id == ^id)) != nil

  @doc false
  def lock_request!(id) do
    case Request
         |> Ash.Query.filter(id == ^id)
         |> Ash.Query.lock(:for_update)
         |> Ash.read_one!() do
      nil -> Repo.rollback(:unknown_request)
      req -> req
    end
  end

  @doc false
  def lock_steps_on_calc_node(%Id{digest: d}) do
    Step
    |> Ash.Query.filter(calc_node_digest == ^d and status == :running)
    |> Ash.Query.lock(:for_update)
    |> Ash.read!()
  end

  @doc false
  def lock_calc_node!(%Id{digest: d}) do
    case lock_calc_node_by_digest(d) do
      nil -> Repo.rollback(:unknown_calc_node)
      calc_node -> calc_node
    end
  end

  @doc false
  def lock_calc_node_by_digest(d) do
    CalcNode
    |> Ash.Query.filter(calc_digest == ^d)
    |> Ash.Query.lock(:for_update)
    |> Ash.read_one!()
  end

  @doc false
  def scheme(%Id{scheme: s}), do: Atom.to_string(s)

  @doc false
  def scheme_atom(text) do
    Enum.find(Id.schemes(), &(Atom.to_string(&1) == text)) ||
      raise ArgumentError, "unknown hash scheme in calculation store: #{inspect(text)}"
  end
end
