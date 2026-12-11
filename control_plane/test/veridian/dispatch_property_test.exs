defmodule Veridian.DispatchPropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Veridian.Dispatch

  # ------------------------------------------------------------------
  # Property: random operation sequences keep the invariants.
  # ------------------------------------------------------------------

  @workers ["w1", "w2", "w3"]

  defp op_gen do
    worker = StreamData.member_of(@workers)

    StreamData.one_of([
      StreamData.tuple({StreamData.constant(:start), worker}),
      StreamData.tuple({StreamData.constant(:ready), worker}),
      StreamData.tuple({
        StreamData.constant(:enqueue),
        StreamData.integer(0..11),
        StreamData.integer(0..4),
        StreamData.member_of([:computation, :recomputation]),
        StreamData.integer(-2..2)
      }),
      StreamData.tuple({StreamData.constant(:take), worker}),
      StreamData.tuple({StreamData.constant(:succeed), worker, StreamData.integer(0..11)}),
      StreamData.tuple({StreamData.constant(:reject), worker, StreamData.integer(0..11)}),
      StreamData.tuple({StreamData.constant(:started), worker, StreamData.integer(0..11)}),
      StreamData.tuple({StreamData.constant(:timeout), worker}),
      StreamData.tuple({StreamData.constant(:commit), worker}),
      StreamData.tuple({StreamData.constant(:gone), worker})
    ])
  end

  # Applies one operation; returns the new state and the ticket ids the call handed back.
  defp apply_op(d, {:start, w}), do: keep(d, Dispatch.worker_started(d, w, :build))
  defp apply_op(d, {:ready, w}), do: keep(d, Dispatch.worker_ready(d, w))

  defp apply_op(d, {:enqueue, id, calc_node, purpose, prio}) do
    payload = if purpose == :recomputation, do: "p#{id}"
    keep(d, Dispatch.enqueue(d, id, calc_node, purpose, prio, payload))
  end

  defp apply_op(d, {:take, w}) do
    case Dispatch.take_bundle(d, w) do
      {:ok, d2, _ids} -> {d2, []}
      {:error, _} -> {d, []}
    end
  end

  defp apply_op(d, {:succeed, w, id}),
    do: keep(d, Dispatch.report_success(d, w, id, "r#{id}", "h#{id}"))

  defp apply_op(d, {:reject, w, id}), do: keep(d, Dispatch.report_rejection(d, w, id, :bad))

  defp apply_op(d, {:started, w, id}), do: keep(d, Dispatch.report_started(d, w, id))

  # A timeout removes exactly one ticket: the attributed ticket. The others are requeued
  # in place, so they stay in the state. A started ticket is a compute timeout;
  # otherwise the worker is waiting to start its first ticket.
  defp apply_op(d, {:timeout, w}) do
    result =
      case started_of(d, w) do
        nil -> Dispatch.start_timeout(d, w)
        id -> Dispatch.compute_timeout(d, w, id)
      end

    case result do
      {:ok, d2, attributed, _requeued} ->
        assert map_size(d2.tickets) == map_size(d.tickets) - 1
        {d2, [attributed.id]}

      {:error, _} ->
        {d, []}
    end
  end

  defp apply_op(d, {:commit, w}) do
    case Dispatch.commit_bundle(d, w) do
      {:ok, d2, tickets} -> {d2, Enum.map(tickets, & &1.id)}
      {:error, _} -> {d, []}
    end
  end

  defp apply_op(d, {:gone, w}) do
    case Dispatch.worker_gone(d, w, "lost", :lost) do
      {:ok, d2, tickets} -> {d2, Enum.map(tickets, & &1.id)}
      {:error, _} -> {d, []}
    end
  end

  # The started ticket of w, or nil: the ticket a compute timeout names.
  defp started_of(d, w) do
    case Enum.find(
           Map.values(d.tickets),
           &(&1.worker == w and &1.phase == :assigned and &1.started)
         ) do
      nil -> nil
      t -> t.id
    end
  end

  defp keep(_d, {:ok, d2}), do: {d2, []}
  defp keep(d, {:ignored, _}), do: {d, []}
  defp keep(d, {:error, _}), do: {d, []}

  defp assert_invariants(d) do
    for w <- Map.keys(d.workers) do
      assigned = Enum.count(d.tickets, fn {_, t} -> t.phase == :assigned and t.worker == w end)
      assert assigned <= d.bundle_size, "#{w} holds #{assigned} assigned tickets"
    end

    for {_, t} <- d.tickets, t.phase in [:assigned, :reported] do
      assert match?(%{lifecycle: :busy}, Map.get(d.workers, t.worker)),
             "ticket #{inspect(t.id)} is #{t.phase} but its worker is not busy"
    end
  end

  property "random operation sequences keep the dispatch invariants" do
    check all(ops <- StreamData.list_of(op_gen(), max_length: 80)) do
      initial = Dispatch.new(bundle_size: 2, queue_capacity: 4, max_jobs_per_worker: 3)

      Enum.reduce(ops, {initial, MapSet.new()}, fn op, {d, returned} ->
        {d2, ids} = apply_op(d, op)

        Enum.each(ids, fn id ->
          refute MapSet.member?(returned, id),
                 "ticket #{inspect(id)} returned twice without being re-enqueued"

          refute Map.has_key?(d2.tickets, id)
        end)

        re_enqueued = for {id, _} <- d2.tickets, not Map.has_key?(d.tickets, id), do: id

        returned =
          returned
          |> MapSet.union(MapSet.new(ids))
          |> MapSet.difference(MapSet.new(re_enqueued))

        assert_invariants(d2)
        {d2, returned}
      end)
    end
  end
end
