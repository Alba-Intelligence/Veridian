defmodule Veridian.Dispatcher.Enqueue do
  @moduledoc """
  Part of `Veridian.Dispatcher`: worker registration, enqueued items, recovery after a restart, held-back items and the queue.
  """

  alias Veridian.Dispatch
  alias Veridian.Dispatcher.HostLoss
  require Logger

  # Enqueue ---------------------------------------------------------------------

  # A worker registers on a host that is not lost: it is tracked under its host.
  @doc false
  def register(s, worker, build, host) do
    case Dispatch.worker_started(s.core, worker, build) do
      {:ok, core} ->
        {:noreply, %{s | core: core, host_loss: HostLoss.track(s.host_loss, worker, host)}}

      {:error, reason} ->
        Logger.error("dispatcher: register_worker #{inspect(worker)} refused: #{inspect(reason)}")
        {:noreply, s}
    end
  end

  # Dispatches the items that have room in the ledger (one call), then queues the
  # ones it dispatched. Items without room are held back and never reach the
  # ledger. A fresh item takes no room while an older item is held back.
  @doc false
  def enqueue_items(s, items) do
    items = Enum.map(items, &normalize_item/1)
    # Recovered nodes with a spec now are queued first: the ledger has them already.
    {pre, s} = Enum.map_reduce(items, s, &attach_recovered/2)
    rest = for {item, nil} <- Enum.zip(items, pre), do: item

    room = if s.held_back == [], do: free_room(s.core), else: 0
    plan = plan_items(s, rest, room)
    now = for {:take, item} <- plan, do: item
    ids = Enum.map(now, &elem(&1, 0))

    case dispatch_each(s, ids) do
      {:ok, answers} when is_list(answers) and length(answers) == length(ids) ->
        {out, s} = queue_plan(plan, answers, s)
        {:ok, merge_answers(pre, out), s}

      {:error, _} = error ->
        error

      other ->
        {:error, {:unexpected, other}}
    end
  end

  # An item for a recovered node that has no recipe yet takes its spec here, and is
  # queued as a retry: the ledger already has the node computing, so no ledger call.
  # `nil` marks an item that goes on to the ledger.
  @doc false
  def attach_recovered({calc, priority, spec}, s) when spec != nil do
    case Map.fetch(s.needs_recipe, calc) do
      {:ok, purpose} ->
        case s.validate_spec.(spec) do
          :ok ->
            s = %{s | needs_recipe: Map.delete(s.needs_recipe, calc)}
            {:ok, queue_ticket(s, calc, priority, purpose, spec, retry: true)}

          {:error, reason} ->
            {{:invalid_spec, reason}, s}
        end

      :error ->
        {nil, s}
    end
  end

  def attach_recovered(_item, s), do: {nil, s}

  @doc false
  def merge_answers([], []), do: []
  def merge_answers([nil | pre], [answer | out]), do: [answer | merge_answers(pre, out)]
  def merge_answers([answer | pre], out), do: [answer | merge_answers(pre, out)]

  # Recovery: a node the ledger has in flight is queued again with its recipe, at no
  # charge. Without a usable recipe it waits in `needs_recipe`.
  @doc false
  def recover_node(s, calc, purpose) do
    case s.recipe.(calc, purpose) do
      {:ok, spec, priority} when spec != nil and is_integer(priority) ->
        recover_with(s, calc, purpose, spec, priority)

      :error ->
        hold_for_recipe(s, calc, purpose)

      other ->
        s
        |> hold_for_recipe(calc, purpose)
        |> Veridian.Dispatcher.Failures.alert_event({:bad_recipe, calc, other})
    end
  end

  @doc false
  def recover_with(s, calc, purpose, spec, priority) do
    case s.validate_spec.(spec) do
      :ok ->
        queue_ticket(s, calc, priority, purpose, spec, retry: true)

      {:error, reason} ->
        s
        |> hold_for_recipe(calc, purpose)
        |> Veridian.Dispatcher.Failures.alert_event({:invalid_recipe, calc, reason})
    end
  end

  @doc false
  def hold_for_recipe(s, calc, purpose),
    do: %{s | needs_recipe: Map.put(s.needs_recipe, calc, purpose)}

  # `{calc_id, priority}` has no spec; `{calc_id, priority, spec}` keeps the spec
  # as the ticket payload, the job recipe the worker runs (worker-wire.md, 7).
  @doc false
  def normalize_item({calc, priority}), do: {calc, priority, nil}
  def normalize_item({calc, priority, spec}), do: {calc, priority, spec}

  # Walks the items in order, before the ledger is called. A refused spec is
  # answered `{:invalid_spec, reason}` and takes no place; an accepted item takes a
  # place while there is room, else it is held back.
  @doc false
  def plan_items(s, items, room) do
    {plan, _left} =
      Enum.map_reduce(items, room, fn {_calc, _priority, spec} = item, left ->
        case s.validate_spec.(spec) do
          :ok when left > 0 -> {{:take, item}, left - 1}
          :ok -> {{:hold, item}, left}
          {:error, reason} -> {{:invalid, reason}, left}
        end
      end)

    plan
  end

  # Queues the taken items the ledger dispatched, and answers every item in order.
  @doc false
  def queue_plan(plan, answers, s) do
    {out, {s, []}} =
      Enum.map_reduce(plan, {s, answers}, fn
        {:take, {calc, priority, spec}}, {acc, [answer | rest]} ->
          acc =
            if answer == :ok,
              do: queue_ticket(acc, calc, priority, :computation, spec, []),
              else: acc

          {answer, {acc, rest}}

        {:hold, {calc, priority, spec}}, {acc, rest} ->
          {:held_back, {hold(acc, calc, priority, spec), rest}}

        {:invalid, reason}, st ->
          {{:invalid_spec, reason}, st}
      end)

    {out, s}
  end

  @doc false
  def dispatch_each(_s, []), do: {:ok, []}

  def dispatch_each(s, ids),
    do: Veridian.Dispatcher.Failures.ledger_call(s, :dispatch_each, [ids])

  # An item refused for capacity waits in `held_back`, behind the older ones.
  @doc false
  def hold(s, calc, priority, spec),
    do: %{s | held_back: s.held_back ++ [%{calc_id: calc, priority: priority, spec: spec}]}

  # Room that an assignment frees dispatches held-back items: the highest priority
  # first, then the oldest (HeldBackNodeDispatched). The ledger is called before a
  # ticket is queued, as for a fresh item. A refused write keeps them held and is
  # retried; a retry that finds no room or nothing held is dropped.
  @doc false
  def release_held(s) do
    key = {:release, :held_back}
    room = free_room(s.core)

    if s.held_back == [] or room == 0 do
      Veridian.Dispatcher.Failures.forget(s, key)
    else
      {taken, _rest} = s.held_back |> Enum.sort_by(&(-&1.priority)) |> Enum.split(room)
      ids = Enum.map(taken, & &1.calc_id)

      case dispatch_each(s, ids) do
        {:ok, answers} when is_list(answers) and length(answers) == length(ids) ->
          s = %{s | held_back: s.held_back -- taken} |> Veridian.Dispatcher.Failures.forget(key)
          taken |> Enum.zip(answers) |> Enum.reduce(s, &release_one/2)

        _failed ->
          Veridian.Dispatcher.Failures.ledger_failed(s, key, nil)
      end
    end
  end

  @doc false
  def release_one({entry, :ok}, s),
    do: queue_ticket(s, entry.calc_id, entry.priority, :computation, entry.spec, [])

  def release_one({entry, {:skipped, reason}}, s),
    do: Veridian.Dispatcher.Failures.alert_event(s, {:ledger_refused, entry.calc_id, reason})

  def release_one({entry, answer}, s),
    do: Veridian.Dispatcher.Failures.alert_event(s, {:ledger_refused, entry.calc_id, answer})

  # The one place where tickets get their ids. Requeued tickets come through here
  # too, with `retry: true`.
  @doc false
  def queue_ticket(s, calc, priority, purpose, payload, opts) do
    id = s.next_id + 1
    {:ok, core} = Dispatch.enqueue(s.core, id, calc, purpose, priority, payload, opts)
    %{s | core: core, next_id: id}
  end

  @doc false
  def requeue_ticket(s, t) do
    queue_ticket(s, t.node, t.priority, t.purpose, t.payload, retry: true)
  end

  @doc false
  def queued_count(core), do: Enum.count(core.tickets, fn {_, t} -> t.phase == :queued end)

  @doc false
  def free_room(core), do: max(core.queue_capacity - queued_count(core), 0)
end
