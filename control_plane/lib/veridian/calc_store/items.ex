defmodule Veridian.CalcStore.Items do
  @moduledoc """
  Part of `Veridian.CalcStore`: the dispatch, commit and crash bundles, the graph step of each item in one transaction.

  Keyed items (D-104) carry the fencing key of their work item. A key is an integer
  from `Veridian.CalcStore.new_keys/1`. A computation item is compared with the
  calculation node's `dispatch_key`, a recomputation item with its `remat_key`. A committed
  write stands: a retry with the same key answers `{:replayed, _}` and changes
  nothing; a write whose key is not the current one answers `{:stale, status}`.
  """

  alias Veridian.{Graph, Id}

  # Dispatch -----------------------------------------------------------------------

  @doc false
  def dispatch_item({c, key}), do: {:dispatch, c, key}
  def dispatch_item(c), do: {:dispatch, c}

  @doc false
  def dispatch_one(g, {:dispatch, c}), do: Graph.dispatch(g, c)

  # A pending calculation node takes the key. A computing calculation node with the same key is a replay.
  # Anything else is refused as the unkeyed dispatch would refuse it.
  def dispatch_one(g, {:dispatch, c, key}) do
    case g.calc_nodes do
      %{^c => %{status: :pending}} ->
        with {:ok, g2} <- Graph.dispatch(g, c),
             do: {:ok, put_key(g2, c, :dispatch_key, key), :ok}

      %{^c => %{status: :computing, dispatch_key: ^key}} ->
        {:ok, g, :ok}

      _ ->
        Graph.dispatch(g, c)
    end
  end

  @doc false
  def dispatch_shape?({:dispatch, c}), do: calc?(c)
  def dispatch_shape?({:dispatch, c, key}), do: calc?(c) and is_integer(key)
  def dispatch_shape?(_), do: false

  # Commit -------------------------------------------------------------------------

  @doc false
  def commit_one(g, {:succeeded, c, r}), do: Graph.succeed(g, c, r)

  def commit_one(g, {:succeeded, c, r, key}),
    do: fence_done(g, c, :dispatch_key, key, &computing?/1, &done?/1, &Graph.succeed(&1, c, r))

  def commit_one(g, {:rejected, c}), do: Graph.reject(g, c)

  def commit_one(g, {:rejected, c, key}),
    do: fence_done(g, c, :dispatch_key, key, &computing?/1, &done?/1, &Graph.reject(&1, c))

  def commit_one(g, {:recomputed, c, r}), do: recomputed(g, c, r)

  def commit_one(g, {:recomputed, c, r, key}) do
    settled? = &(not in_flight?(&1))

    case fence_done(g, c, :remat_key, key, &in_flight?/1, settled?, &recomputed(&1, c, r)) do
      {:ok, g2, {:stale, _} = answer} -> {:ok, check_stale(g2, c, r), answer}
      other -> other
    end
  end

  def commit_one(g, {:recomputation_rejected, c}), do: Graph.remat_crash(g, c)

  def commit_one(g, {:recomputation_rejected, c, key, next_key}),
    do: fence_crash(g, c, :remat_key, key, next_key, &in_flight?/1, &Graph.remat_crash(&1, c))

  # Read inside the transaction: the calculation node row is locked by this bundle.
  defp recomputed(g, c, r) do
    same? = r == g.calc_nodes[c].result_hash
    Graph.remat_answer(g, c, same?)
  end

  # The answer of a replaced recomputation work item is discarded, but its hash is
  # compared first (D-104, 02c StaleRecomputationAnswerChecked): a mismatch is a
  # breach, and it ends the recomputation in flight.
  defp check_stale(g, c, r) do
    case g.calc_nodes[c] do
      %{status: :complete, result_hash: ^r} ->
        g

      %{status: :complete} = calc_node ->
        if in_flight?(calc_node) do
          {:ok, g2} = Graph.remat_answer(g, c, false)
          g2
        else
          %{g | calc_nodes: Map.put(g.calc_nodes, c, %{calc_node | reproducible: false})}
        end

      _ ->
        g
    end
  end

  # Crash --------------------------------------------------------------------------

  @doc false
  def crash_one(g, {:computation, c}), do: Graph.crash(g, c)
  def crash_one(g, {:recomputation, c}), do: Graph.remat_crash(g, c)

  def crash_one(g, {:computation, c, key, next_key}),
    do: fence_crash(g, c, :dispatch_key, key, next_key, &computing?/1, &Graph.crash(&1, c))

  def crash_one(g, {:recomputation, c, key, next_key}),
    do: fence_crash(g, c, :remat_key, key, next_key, &in_flight?/1, &Graph.remat_crash(&1, c))

  # With `requeue: true`: the retry functions decide the answer inside the
  # transaction, from the graph they just changed.
  @doc false
  def commit_requeue(g, {:recomputation_rejected, c}), do: Graph.retry_remat_crash(g, c)

  def commit_requeue(g, {:recomputation_rejected, c, key, next_key}),
    do:
      fence_crash(g, c, :remat_key, key, next_key, &in_flight?/1, &Graph.retry_remat_crash(&1, c))

  def commit_requeue(g, item), do: settled(commit_one(g, item))

  @doc false
  def crash_requeue(g, {:computation, c}), do: Graph.retry_crash(g, c)
  def crash_requeue(g, {:recomputation, c}), do: Graph.retry_remat_crash(g, c)

  def crash_requeue(g, {:computation, c, key, next_key}),
    do: fence_crash(g, c, :dispatch_key, key, next_key, &computing?/1, &Graph.retry_crash(&1, c))

  def crash_requeue(g, {:recomputation, c, key, next_key}),
    do:
      fence_crash(g, c, :remat_key, key, next_key, &in_flight?/1, &Graph.retry_remat_crash(&1, c))

  # Keyed steps (D-104) ------------------------------------------------------------

  # A success, rejection or recomputation answer. `live?` says the calculation node is still
  # in the state the write expects, `settled?` that it already left it.
  defp fence_done(g, c, field, key, live?, settled?, apply) do
    case g.calc_nodes do
      %{^c => calc_node} ->
        cond do
          Map.get(calc_node, field) == key and live?.(calc_node) ->
            with {:ok, g2} <- apply.(g), do: {:ok, g2, :ok}

          Map.get(calc_node, field) == key and settled?.(calc_node) ->
            {:ok, g, {:replayed, :settled}}

          true ->
            {:ok, g, {:stale, calc_node.status}}
        end

      _ ->
        {:error, :unknown_calc_node}
    end
  end

  # A crash or lost recomputation. The write moves the key to `next_key`, also when
  # the calculation node fails. A replay of that write (the calculation node already has `next_key`) is
  # answered `:requeue` while the calculation node is still live, `:settled` otherwise.
  defp fence_crash(g, c, field, key, next_key, live?, apply) do
    case g.calc_nodes do
      %{^c => calc_node} ->
        cond do
          Map.get(calc_node, field) == key and live?.(calc_node) ->
            with {:ok, g2, answer} <- with_answer(apply.(g)),
                 do: {:ok, put_key(g2, c, field, next_key), answer}

          Map.get(calc_node, field) == next_key ->
            {:ok, g, {:replayed, if(live?.(calc_node), do: :requeue, else: :settled)}}

          true ->
            {:ok, g, {:stale, calc_node.status}}
        end

      _ ->
        {:error, :unknown_calc_node}
    end
  end

  defp with_answer({:ok, g}), do: {:ok, g, :ok}
  defp with_answer({:ok, g, answer}), do: {:ok, g, answer}
  defp with_answer({:error, _} = e), do: e

  defp put_key(g, c, field, value),
    do: %{g | calc_nodes: Map.update!(g.calc_nodes, c, &Map.put(&1, field, value))}

  defp computing?(calc_node), do: calc_node.status == :computing
  defp done?(calc_node), do: calc_node.status in [:complete, :failed]
  defp in_flight?(calc_node), do: calc_node.remat_in_flight > 0

  # Shared --------------------------------------------------------------------------

  @doc false
  def settled({:ok, g}), do: {:ok, g, :settled}
  def settled({:ok, g, :ok}), do: {:ok, g, :settled}
  def settled({:ok, g, answer}), do: {:ok, g, answer}
  def settled({:error, _} = e), do: e

  @doc false
  def requeue_option!(opts) do
    opts = Keyword.validate!(opts, requeue: false, details: %{})

    case Keyword.fetch!(opts, :requeue) do
      b when is_boolean(b) -> b
      other -> raise ArgumentError, "requeue: #{inspect(other)}"
    end
  end

  # The shared shape of commit and crash bundles, and of dispatch_each.
  # `on_applied` (optional) runs inside the transaction, before the rows are written,
  # with the graph before the fold and each item paired with its answer.
  @doc false
  def items_bundle(items, shape, remat_kinds, one, on_applied \\ nil)
  def items_bundle([], _shape, _remat_kinds, _one, _on_applied), do: {:ok, []}

  def items_bundle(items, shape, remat_kinds, one, on_applied) do
    with :ok <- check_items(items, shape) do
      Veridian.CalcStore.Bundle.bundle(
        %{
          steps: [],
          calc_nodes: calc_ids(items),
          creates: [],
          recomputing: remat_ids(items, remat_kinds)
        },
        fn g ->
          {:ok, _, answers} = folded = fold_skipping(g, items, one)
          if on_applied, do: on_applied.(g, Enum.zip(items, answers))
          folded
        end
      )
    end
  end

  # Applies each item in order. A refused item changes nothing and is reported.
  @doc false
  def fold_skipping(graph, items, fun) do
    {g, answers} =
      Enum.reduce(items, {graph, []}, fn item, {g, answers} ->
        case fun.(g, item) do
          {:ok, g2} -> {g2, [:ok | answers]}
          {:ok, g2, answer} -> {g2, [answer | answers]}
          {:error, reason} -> {g, [{:skipped, reason} | answers]}
        end
      end)

    {:ok, g, Enum.reverse(answers)}
  end

  @doc false
  def check_items(items, shape) do
    cond do
      not Enum.all?(items, shape) -> {:error, :malformed_item}
      length(Enum.uniq(calc_ids(items))) != length(items) -> {:error, :duplicate_calc_node}
      true -> :ok
    end
  end

  @doc false
  def calc_ids(items), do: Enum.map(items, &elem(&1, 1))

  @doc false
  def remat_ids(items, kinds),
    do: for(item <- items, elem(item, 0) in kinds, do: elem(item, 1))

  @doc false
  def calc?(%Id{kind: :calc}), do: true
  def calc?(_), do: false

  @doc false
  def result?(%Id{kind: :result}), do: true
  def result?(_), do: false

  @doc false
  def commit_item?({kind, c, r}) when kind in [:succeeded, :recomputed],
    do: calc?(c) and result?(r)

  def commit_item?({kind, c, r, key}) when kind in [:succeeded, :recomputed],
    do: calc?(c) and result?(r) and is_integer(key)

  def commit_item?({:rejected, c, key}), do: calc?(c) and is_integer(key)

  def commit_item?({:recomputation_rejected, c, key, next_key}),
    do: calc?(c) and is_integer(key) and is_integer(next_key)

  def commit_item?({kind, c}) when kind in [:rejected, :recomputation_rejected], do: calc?(c)
  def commit_item?(_), do: false

  @doc false
  def crash_item?({kind, c}) when kind in [:computation, :recomputation], do: calc?(c)

  def crash_item?({kind, c, key, next_key}) when kind in [:computation, :recomputation],
    do: calc?(c) and is_integer(key) and is_integer(next_key)

  def crash_item?(_), do: false
end
