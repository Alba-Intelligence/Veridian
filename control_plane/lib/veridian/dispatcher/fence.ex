defmodule Veridian.Dispatcher.Fence do
  @moduledoc """
  Part of `Veridian.Dispatcher`: fencing keys (D-104; model `ledger_fence.qnt`;
  07d BundleCommitted, TicketFollowsLedger).

  Every ticket carries the key of its node (`dispatch_key`, or `remat_key` for a
  recomputation). Keys are drawn from the ledger before the write that needs
  them, and a retry re-sends the keys of the write it repeats. A ticket with no
  key (a node recovered from before D-104, which has none stored) is written
  unkeyed, as before D-104: it has no fence, so a lost reply can still charge it
  twice.

  After a stale answer the dispatcher follows the ledger: it reads the node and,
  if it still computes (or its recomputation is in flight), queues a ticket with
  the node's current key unless one is open; a settled node is reported to
  `:on_settled`, as the lost answer would have been.
  """

  alias Veridian.Dispatcher.{Enqueue, Failures}

  @doc false
  # `n` fresh keys, `{:ok, keys}` or `{:error, reason}`. No call for none.
  def new_keys(_s, 0), do: {:ok, []}

  def new_keys(s, n) do
    case Failures.ledger_call(s, :new_keys, [n]) do
      keys when is_list(keys) and length(keys) == n ->
        if Enum.all?(keys, &is_integer/1), do: {:ok, keys}, else: {:error, {:bad_keys, keys}}

      {:error, reason} ->
        {:error, reason}

      other ->
        {:error, {:bad_keys, other}}
    end
  end

  @doc false
  # The next keys of the keyed `tickets` that `needs?` selects, by ticket id. A key
  # already in `known` is kept (a retry re-sends it); the others are drawn.
  def next_keys(s, tickets, known, needs? \\ fn _t -> true end) do
    ids = for t <- tickets, t.key != nil, needs?.(t), do: t.id
    kept = Map.take(known || %{}, ids)
    missing = Enum.reject(ids, &Map.has_key?(kept, &1))

    with {:ok, keys} <- new_keys(s, length(missing)),
         do: {:ok, Map.merge(kept, Map.new(Enum.zip(missing, keys)))}
  end

  @doc false
  # The crash item of a charged ticket (WorkerDies, WorkerStoppedForTimeout).
  def crash_item(%{key: nil} = t, _next), do: {t.purpose, t.node}
  def crash_item(t, next), do: {t.purpose, t.node, t.key, next}

  @doc false
  # The commit item of a reported ticket (BundleCommitted).
  def commit_item(%{purpose: :computation, outcome: :succeeded, key: nil} = t, _next),
    do: {:succeeded, t.node, t.result_hash}

  def commit_item(%{purpose: :computation, outcome: :succeeded} = t, _next),
    do: {:succeeded, t.node, t.result_hash, t.key}

  def commit_item(%{purpose: :computation, outcome: :rejected, key: nil} = t, _next),
    do: {:rejected, t.node}

  def commit_item(%{purpose: :computation, outcome: :rejected} = t, _next),
    do: {:rejected, t.node, t.key}

  def commit_item(%{purpose: :recomputation, outcome: :succeeded, key: nil} = t, _next),
    do: {:recomputed, t.node, t.result_hash}

  def commit_item(%{purpose: :recomputation, outcome: :succeeded} = t, _next),
    do: {:recomputed, t.node, t.result_hash, t.key}

  def commit_item(%{purpose: :recomputation, outcome: :rejected, key: nil} = t, _next),
    do: {:recomputation_rejected, t.node}

  def commit_item(%{purpose: :recomputation, outcome: :rejected} = t, next),
    do: {:recomputation_rejected, t.node, t.key, next}

  @doc false
  # A commit item that moves the key: a lost recomputation.
  def commit_needs_key?(t), do: t.purpose == :recomputation and t.outcome == :rejected

  @doc false
  def stale?({:stale, _}), do: true
  def stale?(_answer), do: false

  # Following the ledger -------------------------------------------------------------

  @doc false
  # TicketFollowsLedger for the replaced ticket `t`. A failed read is retried as a
  # ledger failure under `{:follow, {:ticket, id}}`: until then no ticket is lost,
  # since the read is retried.
  def follow(s, t) do
    key = {:follow, {:ticket, t.id}}

    case Failures.ledger_call(s, :lookup, [t.node]) do
      %{status: _} = node -> s |> Failures.forget(key) |> follow_node(t, node)
      _ -> Failures.ledger_failed(s, key, t)
    end
  end

  defp follow_node(s, %{purpose: :computation} = t, %{status: :computing} = node),
    do: queue_current(s, t, Map.get(node, :dispatch_key))

  defp follow_node(s, %{purpose: :recomputation} = t, %{remat_in_flight: n} = node)
       when n > 0,
       do: queue_current(s, t, Map.get(node, :remat_key))

  defp follow_node(s, %{purpose: :computation} = t, %{status: status})
       when status not in [:complete, :failed],
       do: Failures.alert_event(s, {:ledger_refused, t.node, {:stale, status}})

  defp follow_node(s, t, _node) do
    s.on_settled.({t.node, :settled})
    s
  end

  # A ticket with the node's current key, unless one is open. A node with no key
  # (from before D-104) gets one unless any ticket of it is open.
  defp queue_current(s, t, nil) do
    if open?(s.core, t, fn _ -> true end), do: s, else: Enqueue.queue_like(s, t, nil)
  end

  defp queue_current(s, t, key), do: Enqueue.queue_like(s, t, key)

  @doc false
  # An open ticket of `t`'s node and purpose that `pred` accepts.
  def open?(core, t, pred) do
    Enum.any?(core.tickets, fn {_id, o} ->
      o.node == t.node and o.purpose == t.purpose and pred.(o)
    end)
  end
end
