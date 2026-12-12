defmodule Veridian.Test.TimerContract do
  @moduledoc """
  The timer, retry, work item and calculation store contract of `Veridian.Dispatcher`, as pure
  checks on the projections the tests read: `Dispatcher.snapshot/1`, the clock
  messages pending, and the calculation store's calculation nodes.

  The rules are those of `models/compute/dispatch_calc_store.qnt`:

    * `timerMatchesState`: a worker's timer is armed, or a timeout retry of it is
      pending, exactly while it is busy with work items it has not finished.
    * `computingHasWorkItem`: a calculation node is computing in the calculation store exactly when it has
      a work item.

  The checks return the reasons they fail as strings; `[]` means the contract
  holds. Nothing here touches the database or a process.
  """

  @timeout_keys [:start_timeout, :compute_timeout]

  @doc """
  Whether the clock message `msg` is the dispatch timer that `armed` (the
  `%{kind, token}` the snapshot gives for `worker`) describes.
  """
  def matches?({:dispatch_timer, :start, w, tok}, w, %{kind: :start, token: tok}), do: true

  def matches?({:dispatch_timer, :compute, w, tok, _work_item_id}, w, %{
        kind: :compute,
        token: tok
      }),
      do: true

  def matches?(_msg, _worker, _armed), do: false

  @doc "The timer armed for `worker` as the model names it: `:t_none`, `:t_start` or `:t_compute`."
  def timer_of(snap, worker) do
    case snap.armed[worker] do
      nil -> :t_none
      %{kind: :start} -> :t_start
      %{kind: :compute} -> :t_compute
    end
  end

  @doc """
  Whether a failed timeout write of `worker` is pending, as the replay projects it:
  the failure record of its start or compute timeout is present.
  """
  def retry_pending?(snap, worker) do
    Map.has_key?(snap.failures, {:start_timeout, worker}) or
      Map.has_key?(snap.failures, {:compute_timeout, worker})
  end

  @doc """
  `timerMatchesState` on a dispatcher snapshot: for every worker, an armed timer
  or a pending timeout retry (`snap.retries`) exists exactly when the worker is
  busy and holds assigned work items. An armed timer for a worker without work items is
  named as such.
  """
  def presence_reasons(snap) do
    workers =
      Enum.uniq(Map.keys(snap.core.workers) ++ Map.keys(snap.armed) ++ retry_workers(snap))

    Enum.flat_map(workers, fn w ->
      armed = Map.get(snap.armed, w)

      busy_with_work_items? =
        get_in(snap.core.workers, [w, :lifecycle]) == :busy and holds?(snap.core, w)

      retry? = timeout_retry?(snap.retries, w)

      cond do
        armed != nil and not busy_with_work_items? ->
          ["#{w}: a #{armed.kind} timer is armed but the worker holds no unfinished work items"]

        (armed != nil or retry?) != busy_with_work_items? ->
          [
            "#{w}: timer armed #{armed != nil}, timeout retry pending #{retry?}, " <>
              "busy with unfinished work items #{busy_with_work_items?}"
          ]

        true ->
          []
      end
    end)
  end

  @doc """
  The clock side of the timers: every armed timer is pending, and every pending
  dispatch timer is the armed one (no stray timer). `pending` is the list of
  clock messages, retries included; they are not dispatch timers.
  """
  def pending_reasons(snap, pending) do
    missing =
      for {w, a} <- snap.armed,
          not Enum.any?(pending, &matches?(&1, w, a)),
          do: "#{w}: armed #{a.kind} timer #{a.token} is not pending"

    stray =
      for msg <- pending,
          dispatch_timer?(msg),
          not Enum.any?(snap.armed, fn {w, a} -> matches?(msg, w, a) end),
          do: "stray dispatch timer #{inspect(msg)}"

    missing ++ stray
  end

  @doc """
  `computingHasWorkItem`: a calculation node is computing in the calculation store exactly when it has a
  work item. A work item whose calculation node is not computing is named, and so is a computing
  calculation node without a work item: no held-back or retry reason explains it, since a
  held-back calculation node is pending and a retry keeps its work item. `calc_nodes` is the calculation store's
  map from calculation node to `%{status: ...}`.
  """
  def calc_store_reasons(core, calc_nodes) do
    work_items = Enum.map(core.work_items, fn {_id, t} -> t.calc_node end)

    without_work_item =
      for {calc, %{status: :computing}} <- calc_nodes,
          calc not in work_items,
          do:
            "calculation node #{inspect(calc)} is computing in the calculation store with no work item"

    without_computing =
      Enum.flat_map(core.work_items, fn {id, t} ->
        case Map.get(calc_nodes, t.calc_node) do
          %{status: :computing} ->
            []

          other ->
            [
              "work item #{inspect(id)} for calculation node #{inspect(t.calc_node)} is #{inspect(other)} in the calculation store"
            ]
        end
      end)

    without_work_item ++ without_computing
  end

  @doc """
  Work item ids are never reused. The counter only grows, so a work item id that
  appears in this snapshot and was not in the previous one must be above every id
  seen before. Returns the reasons and the state for the next step, given as
  `{previous_ids, highest_id}`. `highest_id` is nil until a work item has been seen:
  id 0 is a valid id, so 0 cannot stand for "none" (start with `{MapSet.new(), nil}`).
  """
  def id_reasons(core, {previous, highest}) do
    ids = MapSet.new(Map.keys(core.work_items))
    appeared = MapSet.difference(ids, previous)

    reasons =
      for id <- appeared,
          not (is_integer(id) and above?(id, highest)),
          do:
            "work item id #{inspect(id)} appeared at or below the highest id " <>
              "#{inspect(highest)} (reused?)"

    ints = Enum.filter(MapSet.to_list(ids), &is_integer/1)
    {reasons, {ids, highest_of(highest, ints)}}
  end

  defp above?(_id, nil), do: true
  defp above?(id, highest), do: id > highest

  defp highest_of(highest, []), do: highest
  defp highest_of(nil, ints), do: Enum.max(ints)
  defp highest_of(highest, ints), do: Enum.max([highest | ints])

  @doc "The id of the work item that runs on `worker` (started and still assigned), or nil."
  def running_work_item(core, worker) do
    Enum.find_value(core.work_items, fn {id, t} ->
      if t.worker == worker and t.phase == :assigned and t.started, do: id
    end)
  end

  defp dispatch_timer?({:dispatch_timer, _, _, _}), do: true
  defp dispatch_timer?({:dispatch_timer, _, _, _, _}), do: true
  defp dispatch_timer?(_msg), do: false

  defp holds?(core, worker),
    do: Enum.any?(core.work_items, fn {_id, t} -> t.worker == worker and t.phase == :assigned end)

  defp timeout_retry?(retries, worker) do
    Enum.any?(retries, fn {{key, w}, _} -> w == worker and key in @timeout_keys end)
  end

  defp retry_workers(snap) do
    for {{key, w}, _} <- snap.retries, key in @timeout_keys, do: w
  end
end
