defmodule Veridian.Dispatcher.Fence do
  @moduledoc """
  Part of `Veridian.Dispatcher`: fencing keys (D-104; model `calc_store_fence.qnt`;
  07d BundleCommitted, TicketFollowsCalcStore).

  Every ticket carries the key of its calculation node (`dispatch_key`, or `remat_key` for a
  recomputation). Keys are drawn from the calculation store before the write that needs
  them, and a retry re-sends the keys of the write it repeats. A ticket with no
  key (a calculation node recovered from before D-104, which has none stored) is written
  unkeyed, as before D-104: it has no fence, so a lost reply can still count it
  twice.

  After a stale answer the dispatcher follows the calculation store: it reads the calculation node and,
  if it still computes (or its recomputation is in flight), queues a ticket with
  the calculation node's current key unless one is open; a settled calculation node is reported to
  `:on_settled`, as the lost answer would have been.
  """

  alias Veridian.Dispatcher.{Enqueue, Failures}

  @doc false
  # `n` fresh keys, `{:ok, keys}` or `{:error, reason}`. No call for none.
  def new_keys(_s, 0), do: {:ok, []}

  def new_keys(s, n) do
    case Failures.calc_store_call(s, :new_keys, [n]) do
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
  # The crash item of a counted ticket (WorkerDies, WorkerStoppedForTimeout).
  def crash_item(%{key: nil} = t, _next), do: {t.purpose, t.calc_node}
  def crash_item(t, next), do: {t.purpose, t.calc_node, t.key, next}

  @doc false
  # The commit item of a reported ticket (BundleCommitted).
  def commit_item(%{purpose: :computation, outcome: :succeeded, key: nil} = t, _next),
    do: {:succeeded, t.calc_node, t.result_hash}

  def commit_item(%{purpose: :computation, outcome: :succeeded} = t, _next),
    do: {:succeeded, t.calc_node, t.result_hash, t.key}

  def commit_item(%{purpose: :computation, outcome: :rejected, key: nil} = t, _next),
    do: {:rejected, t.calc_node}

  def commit_item(%{purpose: :computation, outcome: :rejected} = t, _next),
    do: {:rejected, t.calc_node, t.key}

  def commit_item(%{purpose: :recomputation, outcome: :succeeded, key: nil} = t, _next),
    do: {:recomputed, t.calc_node, t.result_hash}

  def commit_item(%{purpose: :recomputation, outcome: :succeeded} = t, _next),
    do: {:recomputed, t.calc_node, t.result_hash, t.key}

  def commit_item(%{purpose: :recomputation, outcome: :rejected, key: nil} = t, _next),
    do: {:recomputation_rejected, t.calc_node}

  def commit_item(%{purpose: :recomputation, outcome: :rejected} = t, next),
    do: {:recomputation_rejected, t.calc_node, t.key, next}

  @doc false
  # A commit item that moves the key: a lost recomputation.
  def commit_needs_key?(t), do: t.purpose == :recomputation and t.outcome == :rejected

  @doc false
  def stale?({:stale, _}), do: true
  def stale?(_answer), do: false

  # Following the calculation store -------------------------------------------------------------

  @doc false
  # TicketFollowsCalcStore for the replaced ticket `t`. A failed read is retried as a
  # calculation store failure under `{:follow, {:ticket, id}}`: until then no ticket is lost,
  # since the read is retried.
  def follow(s, t) do
    key = {:follow, {:ticket, t.id}}

    case Failures.calc_store_call(s, :lookup, [t.calc_node]) do
      %{status: _} = calc_node -> s |> Failures.forget(key) |> follow_calc_node(t, calc_node)
      _ -> Failures.calc_store_failed(s, key, t)
    end
  end

  defp follow_calc_node(s, %{purpose: :computation} = t, %{status: :computing} = calc_node),
    do: queue_current(s, t, Map.get(calc_node, :dispatch_key))

  defp follow_calc_node(s, %{purpose: :recomputation} = t, %{remat_in_flight: n} = calc_node)
       when n > 0,
       do: queue_current(s, t, Map.get(calc_node, :remat_key))

  defp follow_calc_node(s, %{purpose: :computation} = t, %{status: status})
       when status not in [:complete, :failed],
       do: Failures.alert_event(s, {:calc_store_refused, t.calc_node, {:stale, status}})

  defp follow_calc_node(s, t, _calc_node) do
    s.on_settled.({t.calc_node, :settled})
    s
  end

  # A ticket with the calculation node's current key, unless one is open. A calculation node with no key
  # (from before D-104) gets one unless any ticket of it is open.
  defp queue_current(s, t, nil) do
    if open?(s.core, t, fn _ -> true end), do: s, else: Enqueue.queue_like(s, t, nil)
  end

  defp queue_current(s, t, key), do: Enqueue.queue_like(s, t, key)

  @doc false
  # An open ticket of `t`'s calculation node and purpose that `pred` accepts.
  def open?(core, t, pred) do
    Enum.any?(core.tickets, fn {_id, o} ->
      o.calc_node == t.calc_node and o.purpose == t.purpose and pred.(o)
    end)
  end
end
