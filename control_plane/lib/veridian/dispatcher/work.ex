defmodule Veridian.Dispatcher.Work do
  @moduledoc """
  Part of `Veridian.Dispatcher`: assignment of bundles to workers, worker reports, commit of bundles and answers from the calculation store.
  """

  alias Veridian.Dispatch
  alias Veridian.Dispatcher.{Attempts, Failures, Fence, Transport}

  # Assign ----------------------------------------------------------------------

  @doc false
  def assign_worker(s, worker) do
    case Dispatch.take_bundle(s.core, worker) do
      {:ok, taken, ids} ->
        case Transport.send_bundle(s.transport, worker, build_jobs(taken, ids)) do
          :ok ->
            # The attempt log is inspection only: nothing here changes the dispatch.
            s = %{s | core: taken} |> Attempts.open_assigned(worker, ids)
            s = Veridian.Dispatcher.arm(s, :start, worker, s.start_timeout_ms)
            {{:ok, ids}, Veridian.Dispatcher.Enqueue.release_held(s)}

          {:error, reason} ->
            {{:error, reason}, send_failed(s, worker)}
        end

      {:error, reason} ->
        {{:error, reason}, s}
    end
  end

  # The bundle never reached the worker: the old state is kept, the worker is
  # stopped, and nothing is counted (it held nothing in the old state).
  @doc false
  def send_failed(s, worker) do
    {:ok, core, _counted} = Dispatch.worker_gone(s.core, worker, "send failed", :lost)
    s = %{s | core: core}
    Veridian.Dispatcher.Failures.stop_worker_or_alert(s, worker, "send failed")
  end

  @doc false
  def build_jobs(core, ids) do
    Enum.map(ids, fn id ->
      t = Map.fetch!(core.work_items, id)
      %{work_item_id: id, calc_id: t.calc_node, purpose: t.purpose, payload: t.payload}
    end)
  end

  @doc false
  def offer_work(%{mode: :manual} = s), do: s

  def offer_work(s) do
    s.core.workers
    |> Enum.filter(fn {_, wk} -> wk.lifecycle == :idle end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort()
    |> Enum.reduce(s, fn worker, acc -> elem(assign_worker(acc, worker), 1) end)
  end

  # Reports ---------------------------------------------------------------------

  # The worker has started work item `work_item_id`: the start timer gives way to the
  # compute timer of that work item.
  @doc false
  def report_started_event(s, worker, work_item_id) do
    case Dispatch.report_started(s.core, worker, work_item_id) do
      {:ok, core} ->
        s
        |> Veridian.Dispatcher.adopt(core)
        |> Veridian.Dispatcher.Starts.started(core, work_item_id)
        |> Veridian.Dispatcher.arm(:compute, worker, s.compute_timeout_ms, work_item_id)

      {:ignored, _} ->
        s
    end
  end

  # A result or a rejection is adopted at once; the calculation store waits for the commit.
  @doc false
  def report_event(s, worker, {:ok, core}) do
    s = Veridian.Dispatcher.adopt(s, core)
    # Only progress on the running work item supersedes a failed timeout of it.
    s =
      if running_work_item?(s.core, worker),
        do: s,
        else: Veridian.Dispatcher.Failures.forget_timeouts(s, worker)

    after_report(s, worker)
  end

  def report_event(s, _worker, {:ignored, _core}), do: s

  # A started work item that is still assigned keeps its compute timer. Otherwise the
  # start timer waits for the next work item, or the bundle is committed.
  @doc false
  def after_report(s, worker) do
    cond do
      running_work_item?(s.core, worker) ->
        s

      Dispatch.next_to_start(s.core, worker) != nil ->
        Veridian.Dispatcher.arm(s, :start, worker, s.start_timeout_ms)

      true ->
        s = Veridian.Dispatcher.disarm(s, worker)
        if Dispatch.ready_to_commit?(s.core, worker), do: commit(s, worker), else: s
    end
  end

  @doc false
  def running_work_item?(core, worker) do
    Enum.any?(core.work_items, fn {_id, t} ->
      t.worker == worker and t.phase == :assigned and t.started
    end)
  end

  # Commit -----------------------------------------------------------------------

  @doc false
  def commit_event(s, worker, known) do
    key = {:commit, worker}

    if Dispatch.ready_to_commit?(s.core, worker),
      do: commit(s, worker, known),
      else: Veridian.Dispatcher.Failures.forget(s, key)
  end

  # The bundle's outcomes go to the calculation store in one transaction. The state is
  # adopted only after the calculation store has answered, so a failed write changes nothing
  # but the next keys drawn for it, which its retry re-sends (`known`, D-104).
  @doc false
  def commit(s, worker, known \\ nil) do
    case Dispatch.commit_bundle(s.core, worker) do
      {:ok, core, work_items} ->
        case Fence.next_keys(s, work_items, known, &Fence.commit_needs_key?/1) do
          {:ok, next} ->
            key = {:commit, worker}

            entries = fn ->
              for t <- work_items,
                  t.key != nil,
                  t.outcome == :rejected,
                  do: {t.calc_node, t.rejection_reason}
            end

            {details, s} = Attempts.details(s, key, worker, entries)
            commit_write(s, worker, core, work_items, next, details)

          {:error, _} ->
            Failures.calc_store_failed(s, {:commit, worker}, known)
        end

      {:error, _} ->
        s
    end
  end

  defp commit_write(s, worker, core, work_items, next, details) do
    items = Enum.map(work_items, &Fence.commit_item(&1, next[&1.id]))
    opts = [requeue: true, details: details]

    case Failures.calc_store_call(s, :commit_bundle, [items, opts]) do
      {:ok, answers} when is_list(answers) and length(answers) == length(work_items) ->
        stale? = Enum.any?(answers, &Fence.stale?/1)

        s
        |> Failures.forget({:commit, worker})
        |> Veridian.Dispatcher.disarm(worker)
        |> Veridian.Dispatcher.adopt(core)
        |> stop_after_commit(worker, stale?)
        |> apply_answers(Enum.zip_with(work_items, answers, &{&1, next[&1.id], &2}))
        |> offer_work()

      _failed ->
        s
        |> Attempts.keep({:commit, worker}, details)
        |> Failures.calc_store_failed({:commit, worker}, next)
    end
  end

  # 07d BundleCommitted: a bundle with a stale work item stops its worker, which was
  # running a replaced work item. It holds nothing more, so nothing is counted.
  defp stop_after_commit(s, worker, false), do: stop_if_recycled(s, worker)

  defp stop_after_commit(s, worker, true) do
    case Dispatch.worker_gone(s.core, worker, "stale work item", :lost) do
      {:ok, core, []} ->
        s
        |> Veridian.Dispatcher.adopt(core)
        |> Failures.stop_worker_or_alert(worker, "stale work item")

      _already_stopped ->
        stop_if_recycled(s, worker)
    end
  end

  @doc false
  def stop_if_recycled(s, worker) do
    case s.core.workers do
      %{^worker => %{lifecycle: :stopped, stop_reason: reason}} ->
        Veridian.Dispatcher.Failures.stop_worker_or_alert(s, worker, reason)

      _ ->
        s
    end
  end

  # Answers ----------------------------------------------------------------------

  # Applies the calculation store's answer to each work item of a finished event, given as
  # `{work_item, next_key, answer}`. A requeue is a new work item with the next key; a
  # settled calculation node is reported to `:on_settled`; a skipped item is alerted and never
  # requeued. A replayed answer acts as the lost reply would have; a stale one is
  # discarded and the dispatcher follows the calculation store (D-104).
  @doc false
  def apply_answers(s, triples), do: Enum.reduce(triples, s, &answer_one/2)

  @doc false
  def answer_one({t, next, answer}, s) when answer in [:requeue, {:replayed, :requeue}],
    do: Veridian.Dispatcher.Enqueue.requeue_work_item(s, t, next)

  def answer_one({t, _next, answer}, s) when answer in [:settled, {:replayed, :settled}] do
    s.on_settled.({t.calc_node, :settled})
    s
  end

  def answer_one({t, _next, {:stale, _status}}, s), do: Fence.follow(s, t)

  def answer_one({t, _next, {:skipped, reason}}, s),
    do: Failures.alert_event(s, {:calc_store_refused, t.calc_node, reason})
end
