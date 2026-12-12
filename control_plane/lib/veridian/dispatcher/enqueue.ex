defmodule Veridian.Dispatcher.Enqueue do
  @moduledoc """
  Part of `Veridian.Dispatcher`: worker registration, enqueued items, recovery after a restart, held-back items and the work queue.

  First dispatches are keyed (D-104). The key of a calculation node is drawn before its
  dispatch write and kept in `dispatch_keys` until the calculation store has answered for
  it; every write of that calculation node (a repeated enqueue, a release, a retry) re-sends
  the same key, so a write that committed with its reply lost is answered as a
  replay. A failed enqueue write is retried by the dispatcher itself
  (`{:dispatch, {:enqueue, token}}`), and each calculation node sent in it is answered
  `{:retrying, reason}` (D-105).
  """

  alias Veridian.Dispatch
  alias Veridian.Dispatcher.{Failures, Fence, HostLoss}
  require Logger

  # Refusals that no retry can fix (D-105): the calculation store rolled the write back.
  @refused [:duplicate_calc_node, :unknown_calc_node, :malformed_item]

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

  # Dispatches the items that have room in the calculation store (one call), then queues the
  # ones it dispatched. Items without room are held back and never reach the
  # calculation store. A fresh item takes no room while an older item is held back.
  # When no key can be drawn, nothing is sent or kept: `{:error, {:not_accepted,
  # reason}, s0}`. A write that was sent and failed answers each calculation node (D-105).
  @doc false
  def enqueue_items(s0, items) do
    items = Enum.map(items, &normalize_item/1)

    # Recovered calculation nodes with a spec now are queued first: the calculation store has them already.
    {pre, s} = Enum.map_reduce(items, s0, &attach_recovered/2)
    rest = for {item, nil} <- Enum.zip(items, pre), do: item

    room = if s.held_back == [], do: free_room(s.core), else: 0
    plan = plan_items(s, rest, room)
    now = for {:take, item} <- plan, do: item
    ids = Enum.map(now, &elem(&1, 0))

    case take_keys(s, ids) do
      {:ok, s} -> write_plan(s0, s, pre, plan, now, ids)
      {:error, reason} -> {:error, {:not_accepted, reason}, s0}
    end
  end

  defp write_plan(s0, s, pre, plan, now, ids) do
    case dispatch_each(s, ids) do
      {:ok, answers} ->
        keys = Map.take(s.dispatch_keys, ids)
        {out, s} = work_queue_plan(plan, answers, keys, settle_keys(s, ids))
        {:ok, merge_answers(pre, out), s}

      # Refused and rolled back: nothing written, nothing kept, no retry (D-105).
      {:error, reason} when reason in @refused ->
        {:error, {:not_accepted, reason}, s0}

      # The write may or may not have committed: the sent calculation nodes are the
      # dispatcher's to retry; nothing is queued for them until it answers.
      {:error, reason} ->
        entries = for {calc, priority, spec} <- now, do: entry(calc, priority, spec)
        retry_key = {:dispatch, {:enqueue, s.next_token + 1}}
        retrying = List.duplicate({:retrying, reason}, length(now))
        {out, s} = work_queue_plan(plan, retrying, %{}, s)
        {:ok, merge_answers(pre, out), Failures.calc_store_failed(s, retry_key, entries)}
    end
  end

  # The retry of a failed enqueue write: the items still waiting for their answer
  # are sent again with their keys. One that has been answered since is dropped.
  @doc false
  def retry_dispatch(s, key, entries) do
    live = Enum.filter(entries, &Map.has_key?(s.dispatch_keys, &1.calc_id))
    ids = Enum.map(live, & &1.calc_id)

    case dispatch_each(s, ids) do
      {:ok, answers} ->
        keys = Map.take(s.dispatch_keys, ids)
        s = s |> Failures.forget(key) |> settle_keys(ids)
        live |> Enum.zip(answers) |> Enum.reduce(s, &release_one(&1, &2, keys))

      # A refusal no retry can fix: the calculation nodes are sent one at a time (D-105).
      {:error, reason} when reason in @refused ->
        case send_singly(s, live) do
          {:done, s} -> Failures.forget(s, key)
          {:failed, s, rest} -> Failures.calc_store_failed(s, key, rest)
        end

      {:error, _} ->
        Failures.calc_store_failed(s, key, live)
    end
  end

  # Sends each entry alone, in order, with its own key (D-105). Its answer is
  # applied as a batch's would be. An entry the calculation store refuses for good is dropped,
  # its key forgotten, and alerted. A failed write stops here: the entries from
  # it on are returned for a retry.
  defp send_singly(s, []), do: {:done, s}

  defp send_singly(s, [entry | rest] = entries) do
    calc = entry.calc_id
    keys = Map.take(s.dispatch_keys, [calc])

    case dispatch_each(s, [calc]) do
      {:ok, [answer]} ->
        s = s |> remove_held([calc]) |> settle_keys([calc])
        {entry, answer} |> release_one(s, keys) |> send_singly(rest)

      {:error, reason} when reason in @refused ->
        s
        |> remove_held([calc])
        |> settle_keys([calc])
        |> Failures.alert_event({:calc_store_refused, calc, reason})
        |> send_singly(rest)

      {:error, _} ->
        {:failed, s, entries}
    end
  end

  defp remove_held(s, calcs),
    do: %{s | held_back: Enum.reject(s.held_back, &(&1.calc_id in calcs))}

  # Draws a key for each calculation node that has none waiting for an answer.
  defp take_keys(s, ids) do
    missing = Enum.reject(ids, &Map.has_key?(s.dispatch_keys, &1))

    with {:ok, keys} <- Fence.new_keys(s, length(missing)),
         do:
           {:ok,
            %{s | dispatch_keys: Map.merge(s.dispatch_keys, Map.new(Enum.zip(missing, keys)))}}
  end

  # The calculation store has answered for these calculation nodes: their keys are no longer pending.
  defp settle_keys(s, ids), do: %{s | dispatch_keys: Map.drop(s.dispatch_keys, ids)}

  defp entry(calc, priority, spec), do: %{calc_id: calc, priority: priority, spec: spec}

  # An item for a recovered calculation node that has no recipe yet takes its spec here, and is
  # queued as a retry: the calculation store already has the calculation node computing, so no calculation store call.
  # `nil` marks an item that goes on to the calculation store.
  @doc false
  def attach_recovered({calc, priority, spec}, s) when spec != nil do
    case Map.fetch(s.needs_recipe, calc) do
      {:ok, purpose} ->
        case s.validate_spec.(spec) do
          :ok ->
            key = Map.get(s.recovered_keys, calc)

            s = %{
              s
              | needs_recipe: Map.delete(s.needs_recipe, calc),
                recovered_keys: Map.delete(s.recovered_keys, calc)
            }

            {:ok, queue_work_item(s, calc, priority, purpose, spec, retry: true, key: key)}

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

  # Recovery: a calculation node the calculation store has in flight is queued again with its recipe, at no
  # count, with the key the calculation store keeps for it (nil for a calculation node from before D-104).
  # Without a usable recipe it waits in `needs_recipe`. A failed read raises, as a
  # failed `recovery_set/0` does.
  @doc false
  def recover_calc_node(s, calc, purpose) do
    key = recovered_key(s, calc, purpose)

    case s.recipe.(calc, purpose) do
      {:ok, spec, priority} when spec != nil and is_integer(priority) ->
        recover_with(s, calc, purpose, spec, priority, key)

      :error ->
        hold_for_recipe(s, calc, purpose, key)

      other ->
        s
        |> hold_for_recipe(calc, purpose, key)
        |> Failures.alert_event({:bad_recipe, calc, other})
    end
  end

  defp recovered_key(s, calc, purpose) do
    case Failures.calc_store_call(s, :lookup, [calc]) do
      %{status: _} = calc_node when purpose == :computation -> Map.get(calc_node, :dispatch_key)
      %{status: _} = calc_node -> Map.get(calc_node, :remat_key)
      other -> raise "dispatcher recovery: lookup of #{inspect(calc)} answered #{inspect(other)}"
    end
  end

  @doc false
  def recover_with(s, calc, purpose, spec, priority, key) do
    case s.validate_spec.(spec) do
      :ok ->
        queue_work_item(s, calc, priority, purpose, spec, retry: true, key: key)

      {:error, reason} ->
        s
        |> hold_for_recipe(calc, purpose, key)
        |> Failures.alert_event({:invalid_recipe, calc, reason})
    end
  end

  @doc false
  def hold_for_recipe(s, calc, purpose, key),
    do: %{
      s
      | needs_recipe: Map.put(s.needs_recipe, calc, purpose),
        recovered_keys: Map.put(s.recovered_keys, calc, key)
    }

  # `{calc_id, priority}` has no spec; `{calc_id, priority, spec}` keeps the spec
  # as the work item payload, the job recipe the worker runs (worker-wire.md, 7).
  @doc false
  def normalize_item({calc, priority}), do: {calc, priority, nil}
  def normalize_item({calc, priority, spec}), do: {calc, priority, spec}

  # Walks the items in order, before the calculation store is called. A refused spec is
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

  # Queues the taken items the calculation store dispatched, each with its key, and answers
  # every item in order.
  @doc false
  def work_queue_plan(plan, answers, keys, s) do
    {out, {s, []}} =
      Enum.map_reduce(plan, {s, answers}, fn
        {:take, {calc, priority, spec}}, {acc, [answer | rest]} ->
          acc =
            if answer == :ok,
              do: work_queue_first(acc, calc, priority, spec, Map.get(keys, calc)),
              else: acc

          {answer, {acc, rest}}

        {:hold, {calc, priority, spec}}, {acc, rest} ->
          {:held_back, {hold(acc, calc, priority, spec), rest}}

        {:invalid, reason}, st ->
          {{:invalid_spec, reason}, st}
      end)

    {out, s}
  end

  # A first dispatch the calculation store answered :ok (applied or replayed). A work item with
  # that key that is already open stands: no duplicate.
  defp work_queue_first(s, calc, priority, spec, key) do
    t = %{calc_node: calc, purpose: :computation, priority: priority, payload: spec}

    if Fence.open?(s.core, t, &(&1.key == key)),
      do: s,
      else: queue_work_item(s, calc, priority, :computation, spec, key: key, retry: true)
  end

  # The keyed dispatch write of `ids` (their keys are in `dispatch_keys`).
  @doc false
  def dispatch_each(_s, []), do: {:ok, []}

  def dispatch_each(s, ids) do
    items = Enum.map(ids, &{&1, Map.fetch!(s.dispatch_keys, &1)})

    case Failures.calc_store_call(s, :dispatch_each, [items]) do
      {:ok, answers} when is_list(answers) and length(answers) == length(ids) -> {:ok, answers}
      {:error, _} = error -> error
      other -> {:error, {:unexpected, other}}
    end
  end

  # An item refused for capacity waits in `held_back`, behind the older ones.
  @doc false
  def hold(s, calc, priority, spec),
    do: %{s | held_back: s.held_back ++ [entry(calc, priority, spec)]}

  # Room that an assignment frees dispatches held-back items: the highest priority
  # first, then the oldest (HeldBackCalcNodeDispatched). The calculation store is called before a
  # work item is queued, as for a fresh item. A refused write keeps them held and is
  # retried; a retry that finds no room or nothing held is dropped. An item whose
  # release may have committed (its key is still pending) is sent again first,
  # whatever the room, so that its calculation node does not compute without a work item.
  @doc false
  def release_held(s) do
    key = {:release, :held_back}
    {pending, fresh} = Enum.split_with(s.held_back, &Map.has_key?(s.dispatch_keys, &1.calc_id))
    room = max(free_room(s.core) - length(pending), 0)

    # One entry per calculation node: a calculation node held twice is sent once (its other entries go with it).
    pending = pending |> Enum.sort_by(&(-&1.priority)) |> Enum.uniq_by(& &1.calc_id)

    {more, _rest} =
      fresh
      |> Enum.sort_by(&(-&1.priority))
      |> Enum.uniq_by(& &1.calc_id)
      |> Enum.split(room)

    taken = pending ++ more
    ids = Enum.map(taken, & &1.calc_id)

    cond do
      taken == [] ->
        Failures.forget(s, key)

      true ->
        case take_keys(s, ids) do
          {:ok, s} -> release_taken(s, key, taken, ids)
          {:error, _} -> Failures.calc_store_failed(s, key, nil)
        end
    end
  end

  # A failed release keeps the keys drawn for it, so its retry re-sends them.
  defp release_taken(s, key, taken, ids) do
    case dispatch_each(s, ids) do
      {:ok, answers} ->
        keys = Map.take(s.dispatch_keys, ids)
        s = s |> remove_held(ids) |> settle_keys(ids) |> Failures.forget(key)
        taken |> Enum.zip(answers) |> Enum.reduce(s, &release_one(&1, &2, keys))

      # A refused held item does not hold up the others (D-105): they are sent
      # one at a time, and the room the dropped ones leave is released again.
      {:error, reason} when reason in @refused ->
        case send_singly(Failures.forget(s, key), taken) do
          {:done, s} -> release_held(s)
          {:failed, s, _rest} -> Failures.calc_store_failed(s, key, nil)
        end

      {:error, _} ->
        Failures.calc_store_failed(s, key, nil)
    end
  end

  @doc false
  def release_one({entry, :ok}, s, keys),
    do:
      work_queue_first(s, entry.calc_id, entry.priority, entry.spec, Map.get(keys, entry.calc_id))

  def release_one({entry, {:skipped, reason}}, s, _keys),
    do: Failures.alert_event(s, {:calc_store_refused, entry.calc_id, reason})

  def release_one({entry, answer}, s, _keys),
    do: Failures.alert_event(s, {:calc_store_refused, entry.calc_id, answer})

  # The one place where work items get their ids. Requeued work items come through here
  # too, with `retry: true`.
  @doc false
  # `next_id` is the id the next work item gets: hand it out, then count up. The first
  # work item of a dispatcher that does not recover is 0 (see `Veridian.Dispatcher`).
  def queue_work_item(s, calc, priority, purpose, payload, opts) do
    id = s.next_id
    {:ok, core} = Dispatch.enqueue(s.core, id, calc, purpose, priority, payload, opts)
    %{s | core: core, next_id: id + 1}
  end

  # A work item like `t` (calculation node, priority, purpose, payload) with `key`, as a retry. A
  # keyed work item is not queued twice: an open work item with that key stands.
  @doc false
  def work_queue_like(s, t, key) do
    if key != nil and Fence.open?(s.core, t, &(&1.key == key)),
      do: s,
      else:
        queue_work_item(s, t.calc_node, t.priority, t.purpose, t.payload, retry: true, key: key)
  end

  # The work item that replaces `t` after a requeue answer: the next key, or none for
  # an unkeyed work item.
  @doc false
  def requeue_work_item(s, t, next),
    do: work_queue_like(s, t, if(t.key == nil, do: nil, else: next))

  @doc false
  def queued_count(core), do: Enum.count(core.work_items, fn {_, t} -> t.phase == :queued end)

  @doc false
  def free_room(core), do: max(core.work_queue_capacity - queued_count(core), 0)
end
