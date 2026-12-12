defmodule Veridian.Test.CalcStoreFenceProjection do
  @moduledoc """
  The projection of the code's state that `Veridian.Test.CalcStoreFenceAdapter`
  compares with a model state after each step (D-104, the variables of
  `models/compute/calc_store_fence.qnt`). Test support.

  `project/2` gives the code's values in the model's shape; code keys are
  translated through `to` (the first-appearance binding, see `bind_keys/3`).
  """

  alias Veridian.Id

  @calc_nodes [0, 1]
  @workers ["w1", "w2"]

  @doc "The model's variables the projection covers, in the same shape as `project/2`."
  def model_view(state) do
    %{
      "status" => state["status"],
      "attempts" => state["attempts"],
      "key" => state["key"],
      "tkey" => state["tkey"],
      "phase" => state["phase"],
      "holder" => state["holder"],
      "life" => state["life"],
      "pend" =>
        state["pend"]
        |> MapSet.to_list()
        |> Enum.map(&{&1["kind"], &1["calcNode"]})
        |> Enum.sort(),
      "counts" => state["counts"],
      "attributedStops" => state["attributedStops"],
      "replayed" => state["replayed"],
      "staleDiscarded" => state["staleDiscarded"]
    }
  end

  @doc """
  Binds the code's keys of this step to the model's, by first appearance. Answers
  `{keys, reasons}`: `keys` is `%{to: code -> model, from: model -> code}`; a
  reason names a key that breaks the binding or a missing key.
  """
  def bind_keys(keys, state, o) do
    pairs =
      for n <- @calc_nodes, field <- ["key", "tkey"] do
        real =
          if field == "key",
            do: Map.get(o.calc_nodes[n], :dispatch_key),
            else: work_item_key(o, n)

        {"#{field} of calculation node #{n}", real, state[field][n]}
      end

    Enum.reduce(pairs, {keys, []}, fn {label, real, model}, {k, rs} ->
      bind(k, label, real, model, rs)
    end)
  end

  defp bind(k, _label, nil, -1, rs), do: {k, rs}
  defp bind(k, label, nil, m, rs), do: {k, ["#{label}: model #{m}, code has no key" | rs]}
  defp bind(k, label, r, -1, rs), do: {k, ["#{label}: code key #{r}, model no key (-1)" | rs]}

  defp bind(k, label, r, m, rs) do
    case {Map.fetch(k.to, r), Map.fetch(k.from, m)} do
      {{:ok, ^m}, _} ->
        {k, rs}

      {:error, :error} ->
        {%{to: Map.put(k.to, r, m), from: Map.put(k.from, m, r)}, rs}

      _ ->
        {k,
         [
           "#{label}: code key #{r} against model key #{m} breaks the first-appearance binding"
           | rs
         ]}
    end
  end

  @doc "The code's values in the model's shape. `o` is the observation of the step."
  def project(o, to) do
    %{
      "status" => Map.new(@calc_nodes, &{&1, calc_store_atom(o.calc_nodes[&1].status)}),
      "attempts" => Map.new(@calc_nodes, &{&1, o.calc_nodes[&1].attempts}),
      "key" =>
        Map.new(@calc_nodes, &{&1, translate(to, Map.get(o.calc_nodes[&1], :dispatch_key))}),
      "tkey" => Map.new(@calc_nodes, &{&1, translate(to, work_item_key(o, &1))}),
      "phase" => Map.new(@calc_nodes, &{&1, phase_of(o, &1)}),
      "holder" => Map.new(@calc_nodes, &{&1, holder_of(o, &1)}),
      "life" => Map.new(@workers, &{&1, o.snap.core.workers[o.refs[&1]].lifecycle}),
      "pend" => pend_of(o),
      "counts" => Map.new(o.rec.counts, fn {k, c} -> {translate(to, k), c} end),
      "attributedStops" =>
        Map.new(@calc_nodes, &{&1, Map.get(o.rec.attributedStops, calc(&1), 0)}),
      "replayed" => o.rec.replayed,
      "staleDiscarded" => o.rec.stale_discarded
    }
  end

  # No key is the model's NO_KEY (-1), never 0 (D-121).
  defp translate(_to, nil), do: -1
  defp translate(to, k), do: Map.get(to, k, {:unmapped, k})

  defp calc_store_atom(status), do: :"l_#{status}"

  defp work_item_key(o, n) do
    case work_item_of(o.snap, n) do
      nil -> nil
      t -> t.key
    end
  end

  defp phase_of(o, n) do
    case work_item_of(o.snap, n) do
      nil -> :no_work_item
      %{phase: :queued} -> :queued
      # A reported work item waits for its commit: the model keeps it Running until then.
      %{phase: p} when p in [:assigned, :reported] -> :running
      other -> {:unknown_phase, other}
    end
  end

  # The slot of the ref that holds the work item: a ref stays known after its slot
  # was respawned (a parked work item is still held by the old ref).
  defp holder_of(o, n) do
    case work_item_of(o.snap, n) do
      nil -> ""
      %{worker: nil} -> ""
      t -> Map.get(o.ref_slot, t.worker, {:unknown_ref, t.worker})
    end
  end

  # The retries pending, by kind and calculation node.
  defp pend_of(o) do
    o.snap.retries
    |> Enum.map(fn {key, {_token, arg}} ->
      {retry_kind(key), retry_calc_node(o.snap, key, arg)}
    end)
    |> Enum.sort()
  end

  def retry_kind({:dispatch, _}), do: "release"
  def retry_kind({:exit, _}), do: "count"
  def retry_kind({:compute_timeout, _}), do: "count"
  def retry_kind({:commit, _}), do: "commit"
  def retry_kind(other), do: {:unexpected_retry, other}

  # The calculation node a pending retry is for, from the state it keeps.
  def retry_calc_node(_snap, {:dispatch, _}, entries) when is_list(entries) do
    case entries do
      [%{calc_id: c} | _] -> node_int(c)
      _ -> nil
    end
  end

  def retry_calc_node(_snap, {:exit, _}, {:count, [t | _], _}), do: node_int(t.calc_node)

  def retry_calc_node(snap, {:compute_timeout, _}, {id, _known}) do
    case Map.get(snap.core.work_items, id) do
      nil -> nil
      t -> node_int(t.calc_node)
    end
  end

  def retry_calc_node(snap, {:commit, w}, _arg) do
    Enum.find_value(snap.core.work_items, fn {_id, t} ->
      if t.worker == w, do: node_int(t.calc_node)
    end)
  end

  def retry_calc_node(_snap, _key, _arg), do: nil

  defp work_item_of(snap, n) do
    Enum.find_value(snap.core.work_items, fn {_id, t} -> if t.calc_node == calc(n), do: t end)
  end

  # Ids (the same as the adapter's) ----------------------------------------------

  defp calc(n),
    do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "calc-store-fence-replay-node-#{n}"))

  defp node_int(calc_id), do: Enum.find(@calc_nodes, &(calc(&1) == calc_id))
end
