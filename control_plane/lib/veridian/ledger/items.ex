defmodule Veridian.Ledger.Items do
  @moduledoc """
  Part of `Veridian.Ledger`: the commit and crash bundles, the graph step of each item in one transaction.
  """

  alias Veridian.{Graph, Id}

  @doc false
  def commit_one(g, {:succeeded, c, r}), do: Graph.succeed(g, c, r)
  def commit_one(g, {:rejected, c}), do: Graph.reject(g, c)

  def commit_one(g, {:recomputed, c, r}) do
    # Read inside the transaction: the node row is locked by this bundle.
    same? = r == g.nodes[c].result_hash
    Graph.remat_answer(g, c, same?)
  end

  def commit_one(g, {:recomputation_rejected, c}), do: Graph.remat_crash(g, c)

  @doc false
  def crash_one(g, {:computation, c}), do: Graph.crash(g, c)
  def crash_one(g, {:recomputation, c}), do: Graph.remat_crash(g, c)

  # With `requeue: true`: the retry functions decide the answer inside the
  # transaction, from the graph they just changed.
  @doc false
  def commit_requeue(g, {:recomputation_rejected, c}), do: Graph.retry_remat_crash(g, c)
  def commit_requeue(g, item), do: settled(commit_one(g, item))

  @doc false
  def crash_requeue(g, {:computation, c}), do: Graph.retry_crash(g, c)
  def crash_requeue(g, {:recomputation, c}), do: Graph.retry_remat_crash(g, c)

  @doc false
  def settled({:ok, g}), do: {:ok, g, :settled}
  def settled({:error, _} = e), do: e

  @doc false
  def requeue_option!(opts) do
    opts = Keyword.validate!(opts, requeue: false)

    case Keyword.fetch!(opts, :requeue) do
      b when is_boolean(b) -> b
      other -> raise ArgumentError, "requeue: #{inspect(other)}"
    end
  end

  # The shared shape of commit and crash bundles, and of dispatch_each.
  @doc false
  def items_bundle([], _shape, _remat_kinds, _one), do: {:ok, []}

  def items_bundle(items, shape, remat_kinds, one) do
    with :ok <- check_items(items, shape) do
      Veridian.Ledger.Bundle.bundle(
        %{
          steps: [],
          nodes: calc_ids(items),
          creates: [],
          recomputing: remat_ids(items, remat_kinds)
        },
        fn g -> fold_skipping(g, items, one) end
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
      length(Enum.uniq(calc_ids(items))) != length(items) -> {:error, :duplicate_node}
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

  def commit_item?({kind, c}) when kind in [:rejected, :recomputation_rejected], do: calc?(c)
  def commit_item?(_), do: false

  @doc false
  def crash_item?({kind, c}) when kind in [:computation, :recomputation], do: calc?(c)
  def crash_item?(_), do: false
end
