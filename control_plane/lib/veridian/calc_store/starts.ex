defmodule Veridian.CalcStore.Starts do
  @moduledoc """
  Part of `Veridian.CalcStore`: the per-calculation node start of the current work item (D-104 item
  4; 02b `dispatched_at`, 02c `recompute_started_at`; 07d ControlPlaneRecovered).

  A start is set when a worker reports its work item started, and cleared when the
  work item is reported. Each keyed write is one single-row UPDATE (the calculation node's
  digest is its key), fenced by the work item's key: a computation's `dispatch_key`
  while the calculation node computes, a recomputation's `remat_key` while its recomputation
  is in flight. A write whose key is not current changes nothing, and a work_item
  with no key writes nothing. The starts are for inspection only: no decision
  reads them, and they are not part of the graph (`Veridian.CalcStore.snapshot/0`).
  """

  alias Veridian.{Id, Repo}

  @type purpose :: :computation | :recomputation

  @doc false
  # Sets the start of the work item with `key`: `{:ok, 1}` when it is current, else `{:ok, 0}`.
  @spec start(Id.t(), purpose(), integer() | nil, DateTime.t()) :: {:ok, 0 | 1}
  def start(%Id{kind: :calc, digest: d}, :computation, key, %DateTime{} = at)
      when is_integer(key) do
    update(
      "UPDATE calc_nodes SET dispatched_at = $1 " <>
        "WHERE calc_digest = $2 AND dispatch_key = $3 AND status = 'computing'",
      [at, d, key]
    )
  end

  def start(%Id{kind: :calc, digest: d}, :recomputation, key, %DateTime{} = at)
      when is_integer(key) do
    update(
      "UPDATE calc_nodes SET recompute_started_at = $1 " <>
        "WHERE calc_digest = $2 AND remat_key = $3 AND remat_in_flight > 0",
      [at, d, key]
    )
  end

  def start(%Id{kind: :calc}, purpose, nil, _at) when purpose in [:computation, :recomputation],
    do: {:ok, 0}

  @doc false
  # Clears the start of the work item with `key`, under the same fence as `start/4`.
  @spec clear(Id.t(), purpose(), integer() | nil) :: {:ok, 0 | 1}
  def clear(%Id{kind: :calc, digest: d}, :computation, key) when is_integer(key) do
    update(
      "UPDATE calc_nodes SET dispatched_at = NULL " <>
        "WHERE calc_digest = $1 AND dispatch_key = $2 AND status = 'computing'",
      [d, key]
    )
  end

  def clear(%Id{kind: :calc, digest: d}, :recomputation, key) when is_integer(key) do
    update(
      "UPDATE calc_nodes SET recompute_started_at = NULL " <>
        "WHERE calc_digest = $1 AND remat_key = $2 AND remat_in_flight > 0",
      [d, key]
    )
  end

  def clear(%Id{kind: :calc}, purpose, nil) when purpose in [:computation, :recomputation],
    do: {:ok, 0}

  @doc false
  # Control-plane recovery (07d ControlPlaneRecovered): clears the start of every
  # computing calculation node and of every payload with a recomputation in flight, in one statement.
  @spec clear_recovered() :: :ok
  def clear_recovered do
    Repo.query!(
      "UPDATE calc_nodes SET " <>
        "dispatched_at = CASE WHEN status = 'computing' THEN NULL ELSE dispatched_at END, " <>
        "recompute_started_at = CASE WHEN remat_in_flight > 0 THEN NULL ELSE recompute_started_at END " <>
        "WHERE status = 'computing' OR remat_in_flight > 0"
    )

    :ok
  end

  @doc false
  # The start attributes a calculation node write must clear (02b, 02c): the work item's start when
  # the calculation node leaves `computing` or its dispatch key moves, the recomputation's start
  # when no recomputation is in flight or its remat key moves. `before` and `after_calc_node`
  # are graph calculation nodes; the write sets these attributes to nil in the same transaction.
  @spec clears(map(), map()) :: %{atom() => nil}
  def clears(before, after_calc_node) do
    work_item_moved? =
      after_calc_node.status != :computing or
        Map.get(before, :dispatch_key) != Map.get(after_calc_node, :dispatch_key)

    remat_moved? =
      after_calc_node.remat_in_flight == 0 or
        Map.get(before, :remat_key) != Map.get(after_calc_node, :remat_key)

    %{}
    |> put_nil(work_item_moved?, :dispatched_at)
    |> put_nil(remat_moved?, :recompute_started_at)
  end

  @doc false
  # The start attributes of a calculation node row written back in a bundle: the row's current
  # starts, with the clears of `clears/2` applied. A bulk upsert sets every field it
  # names, so an unchanged start must be sent with its current value.
  @spec write_values(map(), map(), map()) :: %{atom() => DateTime.t() | nil}
  def write_values(row, before, after_calc_node) do
    current = %{dispatched_at: row.dispatched_at, recompute_started_at: row.recompute_started_at}
    Map.merge(current, clears(before, after_calc_node))
  end

  defp put_nil(map, true, field), do: Map.put(map, field, nil)
  defp put_nil(map, false, _field), do: map

  defp update(sql, params) do
    %{num_rows: n} = Repo.query!(sql, params)
    {:ok, n}
  end
end
