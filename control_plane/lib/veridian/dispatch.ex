defmodule Veridian.Dispatch do
  @moduledoc """
  The control plane's job dispatch as a pure state machine (spec 07d, 07; model
  `models/compute/bundled_dispatch.qnt`, D-044, D-045, D-056, D-092, D-094).

  State is plain data. Every function returns `{:ok, new}`, `{:error, reason}`,
  or, for a late or duplicate report, `{:ignored, state}`. None touches a
  database, clock or process, and a refused call never changes the state.

  A work item is a calculation node waiting for, held by, or reported to a worker. A finished
  work item is removed from the state and handed back to the caller. Workers are
  keyed by the caller's `worker_ref`.

  The caller must never reuse a work item id, even after the work item is finished: a
  late duplicate report of the old work item would be accepted for the new one.

  Deliberate departures from the spec:

    * `:draining` is passed straight through to `:stopped` with stop_reason
      `"recycled"`. This state keeps no draining phase.
    * Host retiring (walltime drain) is not modelled here; no worker is
      recycled for it.
    * Priority is the caller's integer (higher first), then age. The model
      takes the lowest calculation node id first; the replay gives calculation node n priority -n.
    * `commit_bundle/2` and `worker_gone/4` return the removed work item maps, not
      only their ids, so the caller can record each outcome.

  Ordering the caller must keep: `commit_bundle/2` returns the committed
  work items, and the caller records the calculation store transaction BEFORE it adopts the
  returned state. If the transaction fails, the caller keeps the old state and
  the bundle stays reported.

  Timers live with the caller (D-094). The compute timeout runs from
  `report_started/3` to the report of that work item. The start timeout runs from
  `take_bundle/3` (or the last report) to the next `report_started/3`.
  `compute_timeout/3` and `start_timeout/2` stop the worker, count only the
  attributed and refuse a stale timer; the caller records that count before it
  adopts the new state. Requeued work items keep their ids, so a later report from
  the stopped worker is ignored because that worker is stopped.

  The caller calls `take_bundle/3` for each idle worker after `enqueue/6`, after
  a timeout requeued work items, and when a worker becomes idle. It delivers each
  worker's messages in the order the worker sent them: a "started" that overtakes
  the previous result is ignored, and the start timeout would then stop a healthy
  worker.

  Not modelled here: time, build compatibility beyond the `can_run?` callback,
  memo hits, and retries. `worker_gone/4` hands back the one counted work item and
  requeues the others in place; whether a counted calculation node is retried belongs to the
  calculation graph.
  """

  @type worker_ref :: term()
  @type work_item_id :: term()

  @type work_item :: %{
          id: work_item_id(),
          calc_node: term(),
          purpose: :computation | :recomputation,
          payload: term(),
          priority: integer(),
          seq: non_neg_integer(),
          phase: :queued | :assigned | :reported,
          started: boolean(),
          worker: worker_ref() | nil,
          outcome: nil | :succeeded | :rejected,
          result_ref: term(),
          result_hash: term(),
          rejection_reason: term(),
          key: integer() | nil
        }

  @type worker :: %{
          lifecycle: :starting | :idle | :busy | :stopped,
          jobs_done: non_neg_integer(),
          build: term(),
          stop_reason: String.t() | nil
        }

  @type t :: %__MODULE__{
          bundle_size: pos_integer(),
          work_queue_capacity: pos_integer(),
          max_jobs_per_worker: pos_integer(),
          work_items: %{optional(work_item_id()) => work_item()},
          workers: %{optional(worker_ref()) => worker()},
          seq: non_neg_integer()
        }

  defstruct bundle_size: 50,
            work_queue_capacity: 10_000,
            max_jobs_per_worker: 500,
            work_items: %{},
            workers: %{},
            seq: 0

  @doc "An empty dispatch state. Options override the config defaults of spec 07."
  @spec new(keyword()) :: t()
  def new(opts \\ []), do: struct!(__MODULE__, opts)

  @doc "A worker process has started; it is `:starting` until it reports ready."
  @spec worker_started(t(), worker_ref(), term()) :: {:ok, t()} | {:error, :worker_exists}
  def worker_started(d, w, build) do
    if Map.has_key?(d.workers, w) do
      {:error, :worker_exists}
    else
      wk = %{lifecycle: :starting, jobs_done: 0, build: build, stop_reason: nil}
      {:ok, put_worker(d, w, wk)}
    end
  end

  @doc "WorkerBecomesReady: a starting worker is idle and can take a bundle."
  @spec worker_ready(t(), worker_ref()) ::
          {:ok, t()} | {:error, :unknown_worker | :not_starting}
  def worker_ready(d, w) do
    case Map.fetch(d.workers, w) do
      :error -> {:error, :unknown_worker}
      {:ok, %{lifecycle: :starting} = wk} -> {:ok, put_worker(d, w, %{wk | lifecycle: :idle})}
      {:ok, _} -> {:error, :not_starting}
    end
  end

  @doc """
  EnqueueJob / EnqueueRecomputation. A computation is refused when the work queue
  already holds `work_queue_capacity` queued work items; a recomputation is never
  refused for capacity. A recomputation needs its payload.

  `opts` with `retry: true` accepts a computation past the capacity: the calculation node is
  already computing in the calculation store, so a retry must not be refused. A duplicate
  work item id and a recomputation without payload are refused as before.
  `key: k` is the work item's fencing key (D-104), nil by default.
  """
  @spec enqueue(
          t(),
          work_item_id(),
          term(),
          :computation | :recomputation,
          integer(),
          term(),
          keyword()
        ) :: {:ok, t()} | {:error, :work_item_exists | :work_queue_full | :payload_required}
  def enqueue(d, id, calc_node, purpose, priority, payload \\ nil, opts \\ []) do
    retry? = Keyword.get(opts, :retry, false)

    cond do
      Map.has_key?(d.work_items, id) ->
        {:error, :work_item_exists}

      purpose == :recomputation and is_nil(payload) ->
        {:error, :payload_required}

      purpose == :computation and not retry? and queued_count(d) >= d.work_queue_capacity ->
        {:error, :work_queue_full}

      true ->
        work_item = %{
          id: id,
          calc_node: calc_node,
          purpose: purpose,
          payload: payload,
          priority: priority,
          seq: d.seq,
          phase: :queued,
          started: false,
          worker: nil,
          outcome: nil,
          result_ref: nil,
          result_hash: nil,
          rejection_reason: nil,
          key: Keyword.get(opts, :key)
        }

        {:ok, %{d | work_items: Map.put(d.work_items, id, work_item), seq: d.seq + 1}}
    end
  end

  @doc """
  AssignJob: an idle worker takes up to `bundle_size` queued work items that
  `can_run?` accepts, highest priority first, then oldest. Returns their ids in
  that order; the worker becomes busy.
  """
  @spec take_bundle(t(), worker_ref(), (work_item() -> boolean())) ::
          {:ok, t(), [work_item_id()]}
          | {:error, :unknown_worker | :not_idle | :nothing_to_assign}
  def take_bundle(d, w, can_run? \\ fn _work_item -> true end) do
    case Map.fetch(d.workers, w) do
      :error ->
        {:error, :unknown_worker}

      {:ok, %{lifecycle: lc}} when lc != :idle ->
        {:error, :not_idle}

      {:ok, wk} ->
        ids =
          d.work_items
          |> Map.values()
          |> Enum.filter(&(&1.phase == :queued and can_run?.(&1)))
          |> Enum.sort_by(&{-&1.priority, &1.seq})
          |> Enum.take(d.bundle_size)
          |> Enum.map(& &1.id)

        case ids do
          [] ->
            {:error, :nothing_to_assign}

          _ ->
            work_items =
              Enum.reduce(ids, d.work_items, fn id, acc ->
                Map.update!(acc, id, &%{&1 | phase: :assigned, worker: w})
              end)

            d =
              %{d | work_items: work_items}
              |> put_worker(w, %{wk | lifecycle: :busy})

            {:ok, d, ids}
        end
    end
  end

  @doc """
  JobSucceeds: the worker reports a result for a work item assigned to it. Counted
  in the worker's `jobs_done` now, not at commit. Late, duplicate, or foreign
  reports are `{:ignored, d}`.
  """
  @spec report_success(t(), worker_ref(), work_item_id(), term(), term()) ::
          {:ok, t()} | {:ignored, t()}
  def report_success(d, w, id, result_ref, result_hash) do
    report(
      d,
      w,
      id,
      &%{&1 | outcome: :succeeded, result_ref: result_ref, result_hash: result_hash}
    )
  end

  @doc "JobRejected: as `report_success/5`, for a rejection with its reason."
  @spec report_rejection(t(), worker_ref(), work_item_id(), term()) ::
          {:ok, t()} | {:ignored, t()}
  def report_rejection(d, w, id, reason) do
    report(d, w, id, &%{&1 | outcome: :rejected, rejection_reason: reason})
  end

  @doc """
  JobStarted: the worker says it has started work item `id`. Accepted only when the
  worker is busy, the work item is assigned to it, and none of its assigned work_items
  is started yet. Anything else, including a nil or unknown id, is `{:ignored, d}`.
  """
  @spec report_started(t(), worker_ref(), work_item_id() | nil) :: {:ok, t()} | {:ignored, t()}
  def report_started(d, w, id) do
    with %{lifecycle: :busy} <- Map.get(d.workers, w),
         %{phase: :assigned, worker: ^w} = t <- Map.get(d.work_items, id),
         false <- Enum.any?(assigned(d, w), & &1.started) do
      {:ok, %{d | work_items: Map.put(d.work_items, id, %{t | started: true})}}
    else
      _ -> {:ignored, d}
    end
  end

  @doc """
  The work item worker `w` is due to start: the first one assigned to it in
  `take_bundle/3` order, or nil. It is the attributed work item of a start timeout.
  """
  @spec next_to_start(t(), worker_ref()) :: work_item_id() | nil
  def next_to_start(d, w) do
    d.work_items
    |> Map.values()
    |> Enum.filter(&(&1.worker == w and &1.phase == :assigned))
    |> Enum.sort_by(&{-&1.priority, &1.seq})
    |> List.first()
    |> case do
      nil -> nil
      t -> t.id
    end
  end

  @doc """
  ComputationTimeoutKillsWorker: the started work item `id` of worker `w` is past
  its compute timeout (D-093, D-094). The worker stops with reason `"timeout"`.
  The attributed work item is removed and returned. Every other assigned or reported work_item
  of `w` returns to the work queue with the same id, seq and priority, its outcome
  cleared and no attempt counted; their ids come back in seq order. Work queue
  capacity does not apply to them. `{:error, :not_running}` when `id` is not a
  started work item of `w`, as for the timer of a work item already reported. A refused
  call changes nothing.
  """
  @spec compute_timeout(t(), worker_ref(), work_item_id() | nil) ::
          {:ok, t(), work_item(), [work_item_id()]}
          | {:error, :unknown_worker | :already_stopped | :not_running}
  def compute_timeout(d, w, id) do
    with {:ok, wk} <- running_worker(d, w) do
      case Map.get(d.work_items, id) do
        %{phase: :assigned, worker: ^w, started: true} = t -> stop(d, w, wk, t, "timeout")
        _ -> {:error, :not_running}
      end
    end
  end

  @doc """
  WorkerStartTimesOut: busy worker `w` has started nothing in time (D-094). It
  stops with reason `"start timeout"` and the work item `next_to_start/2` names is
  the attributed; the effect is that of `compute_timeout/3`. `{:error,
  :not_waiting}` when the worker is not busy, holds no assigned work item or has a
  started one. A refused call changes nothing.
  """
  @spec start_timeout(t(), worker_ref()) ::
          {:ok, t(), work_item(), [work_item_id()]}
          | {:error, :unknown_worker | :already_stopped | :not_waiting}
  def start_timeout(d, w) do
    with {:ok, wk} <- running_worker(d, w) do
      id = next_to_start(d, w)

      if wk.lifecycle == :busy and id != nil and not Enum.any?(assigned(d, w), & &1.started),
        do: stop(d, w, wk, Map.fetch!(d.work_items, id), "start timeout"),
        else: {:error, :not_waiting}
    end
  end

  defp running_worker(d, w) do
    case Map.fetch(d.workers, w) do
      :error -> {:error, :unknown_worker}
      {:ok, %{lifecycle: :stopped}} -> {:error, :already_stopped}
      {:ok, wk} -> {:ok, wk}
    end
  end

  # Stops the worker: the attributed work item leaves the state, its other work items are queued.
  defp stop(d, w, wk, attributed, reason) do
    others =
      d.work_items
      |> Map.values()
      |> Enum.filter(&(&1.worker == w and &1.phase in [:assigned, :reported]))
      |> Enum.reject(&(&1.id == attributed.id))
      |> Enum.sort_by(& &1.seq)

    work_items =
      Enum.reduce(others, Map.delete(d.work_items, attributed.id), fn t, acc ->
        Map.put(acc, t.id, requeue(t))
      end)

    d =
      %{d | work_items: work_items}
      |> put_worker(w, %{wk | lifecycle: :stopped, stop_reason: reason})

    {:ok, d, attributed, Enum.map(others, & &1.id)}
  end

  defp requeue(t) do
    %{
      t
      | phase: :queued,
        started: false,
        worker: nil,
        outcome: nil,
        result_ref: nil,
        result_hash: nil,
        rejection_reason: nil
    }
  end

  defp report(d, w, id, fill) do
    with %{lifecycle: :busy} = wk <- Map.get(d.workers, w),
         %{phase: :assigned, worker: ^w} = t <- Map.get(d.work_items, id) do
      work_item = %{fill.(t) | phase: :reported, started: false}

      d =
        %{d | work_items: Map.put(d.work_items, id, work_item)}
        |> put_worker(w, %{wk | jobs_done: wk.jobs_done + 1})

      {:ok, d}
    else
      _ -> {:ignored, d}
    end
  end

  @doc "True when the worker is busy, holds nothing assigned, and has reported work items to commit."
  @spec ready_to_commit?(t(), worker_ref()) :: boolean()
  def ready_to_commit?(d, w) do
    match?(%{lifecycle: :busy}, Map.get(d.workers, w)) and assigned(d, w) == [] and
      reported(d, w) != []
  end

  @doc """
  BundleCommitted / BundleFinished: removes the worker's reported work items and
  returns them in seq order. The worker then becomes `:idle`, or `:stopped`
  with stop_reason `"recycled"` once its `jobs_done` reaches the quota.
  The caller records the calculation store transaction before it adopts the new state.
  """
  @spec commit_bundle(t(), worker_ref()) ::
          {:ok, t(), [work_item()]}
          | {:error, :unknown_worker | :not_busy | :work_items_outstanding | :nothing_reported}
  def commit_bundle(d, w) do
    case Map.fetch(d.workers, w) do
      :error ->
        {:error, :unknown_worker}

      {:ok, %{lifecycle: lc}} when lc != :busy ->
        {:error, :not_busy}

      {:ok, wk} ->
        reported = reported(d, w)

        cond do
          assigned(d, w) != [] ->
            {:error, :work_items_outstanding}

          reported == [] ->
            {:error, :nothing_reported}

          true ->
            work_items = Map.drop(d.work_items, Enum.map(reported, & &1.id))

            wk =
              if wk.jobs_done >= d.max_jobs_per_worker,
                do: %{wk | lifecycle: :stopped, stop_reason: "recycled"},
                else: %{wk | lifecycle: :idle}

            {:ok, %{d | work_items: work_items} |> put_worker(w, wk), reported}
        end
    end
  end

  @doc """
  The worker is gone (any state but `:stopped`): a process exit (`mode` `:exit`)
  or a host loss (`:lost`). It becomes `:stopped` with `reason`. Only the counted
  work item leaves the state; it is returned as the only element of `counted` (or
  none). Every other assigned or reported work item is requeued in place, with its
  id, seq, priority and no attempt counted, as in `compute_timeout/3`. Nothing is
  re-enqueued with a new id here.

  The attributed (D-094):

    * `:lost`: the running work item, if one started. With nothing started, nobody.
    * `:exit`: the running work item, if one started; else the work item due to start
      next, the one `next_to_start/2` names.
  """
  @spec worker_gone(t(), worker_ref(), String.t(), :exit | :lost) ::
          {:ok, t(), [work_item()]} | {:error, :unknown_worker | :already_stopped}
  def worker_gone(d, w, reason, mode) when mode in [:exit, :lost] do
    case Map.fetch(d.workers, w) do
      :error ->
        {:error, :unknown_worker}

      {:ok, %{lifecycle: :stopped}} ->
        {:error, :already_stopped}

      {:ok, wk} ->
        held =
          d.work_items
          |> Map.values()
          |> Enum.filter(&(&1.worker == w and &1.phase in [:assigned, :reported]))
          |> Enum.sort_by(& &1.seq)

        counted = attributed_work_items(held, mode)
        counted_ids = Enum.map(counted, & &1.id)

        work_items =
          held
          |> Enum.reject(&(&1.id in counted_ids))
          |> Enum.reduce(Map.drop(d.work_items, counted_ids), fn t, acc ->
            Map.put(acc, t.id, requeue(t))
          end)

        d =
          %{d | work_items: work_items}
          |> put_worker(w, %{wk | lifecycle: :stopped, stop_reason: reason})

        {:ok, d, counted}
    end
  end

  # The counted work item of a gone worker, from its held work items in seq order.
  defp attributed_work_items(held, :lost),
    do: Enum.filter(held, &(&1.phase == :assigned and &1.started))

  defp attributed_work_items(held, :exit) do
    case attributed_work_items(held, :lost) do
      [] ->
        held
        |> Enum.filter(&(&1.phase == :assigned))
        |> Enum.sort_by(&{-&1.priority, &1.seq})
        |> Enum.take(1)

      running ->
        running
    end
  end

  defp put_worker(d, w, wk), do: %{d | workers: Map.put(d.workers, w, wk)}

  defp queued_count(d), do: Enum.count(d.work_items, fn {_, t} -> t.phase == :queued end)

  defp assigned(d, w), do: work_items_of(d, w, :assigned)
  defp reported(d, w), do: work_items_of(d, w, :reported)

  defp work_items_of(d, w, phase) do
    d.work_items
    |> Map.values()
    |> Enum.filter(&(&1.worker == w and &1.phase == phase))
    |> Enum.sort_by(& &1.seq)
  end
end
