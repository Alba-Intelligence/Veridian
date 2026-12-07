defmodule Veridian.Dispatcher.Work do
  @moduledoc """
  Part of `Veridian.Dispatcher`: assignment of bundles to workers, worker reports, commit of bundles and answers from the ledger.
  """

  alias Veridian.Dispatch
  alias Veridian.Dispatcher.Transport

  # Assign ----------------------------------------------------------------------

  @doc false
  def assign_worker(s, worker) do
    case Dispatch.take_bundle(s.core, worker) do
      {:ok, taken, ids} ->
        case Transport.send_bundle(s.transport, worker, build_jobs(taken, ids)) do
          :ok ->
            s = Veridian.Dispatcher.arm(%{s | core: taken}, :start, worker, s.start_timeout_ms)
            {{:ok, ids}, Veridian.Dispatcher.Enqueue.release_held(s)}

          {:error, reason} ->
            {{:error, reason}, send_failed(s, worker)}
        end

      {:error, reason} ->
        {{:error, reason}, s}
    end
  end

  # The bundle never reached the worker: the old state is kept, the worker is
  # stopped, and nothing is charged (it held nothing in the old state).
  @doc false
  def send_failed(s, worker) do
    {:ok, core, _charged} = Dispatch.worker_gone(s.core, worker, "send failed", :lost)
    s = %{s | core: core}
    Veridian.Dispatcher.Failures.stop_worker_or_alert(s, worker, "send failed")
  end

  @doc false
  def build_jobs(core, ids) do
    Enum.map(ids, fn id ->
      t = Map.fetch!(core.tickets, id)
      %{ticket_id: id, calc_id: t.node, purpose: t.purpose, payload: t.payload}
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

  # The worker has started ticket `ticket_id`: the start timer gives way to the
  # compute timer of that ticket.
  @doc false
  def report_started_event(s, worker, ticket_id) do
    case Dispatch.report_started(s.core, worker, ticket_id) do
      {:ok, core} ->
        s
        |> Veridian.Dispatcher.adopt(core)
        |> Veridian.Dispatcher.arm(:compute, worker, s.compute_timeout_ms, ticket_id)

      {:ignored, _} ->
        s
    end
  end

  # A result or a rejection is adopted at once; the ledger waits for the commit.
  @doc false
  def report_event(s, worker, {:ok, core}) do
    s = Veridian.Dispatcher.adopt(s, core)
    # Only progress on the running ticket supersedes a failed timeout of it.
    s =
      if running_ticket?(s.core, worker),
        do: s,
        else: Veridian.Dispatcher.Failures.forget_timeouts(s, worker)

    after_report(s, worker)
  end

  def report_event(s, _worker, {:ignored, _core}), do: s

  # A started ticket that is still assigned keeps its compute timer. Otherwise the
  # start timer waits for the next ticket, or the bundle is committed.
  @doc false
  def after_report(s, worker) do
    cond do
      running_ticket?(s.core, worker) ->
        s

      Dispatch.next_to_start(s.core, worker) != nil ->
        Veridian.Dispatcher.arm(s, :start, worker, s.start_timeout_ms)

      true ->
        s = Veridian.Dispatcher.disarm(s, worker)
        if Dispatch.ready_to_commit?(s.core, worker), do: commit(s, worker), else: s
    end
  end

  @doc false
  def running_ticket?(core, worker) do
    Enum.any?(core.tickets, fn {_id, t} ->
      t.worker == worker and t.phase == :assigned and t.started
    end)
  end

  # Commit -----------------------------------------------------------------------

  @doc false
  def commit_event(s, worker) do
    key = {:commit, worker}

    if Dispatch.ready_to_commit?(s.core, worker),
      do: commit(s, worker),
      else: Veridian.Dispatcher.Failures.forget(s, key)
  end

  # The bundle's outcomes go to the ledger in one transaction. The state is
  # adopted only after the ledger has answered, so a failed write changes nothing.
  @doc false
  def commit(s, worker) do
    case Dispatch.commit_bundle(s.core, worker) do
      {:ok, core, tickets} ->
        items = Enum.map(tickets, &commit_item/1)

        case Veridian.Dispatcher.Failures.ledger_call(s, :commit_bundle, [items, [requeue: true]]) do
          {:ok, answers} when is_list(answers) and length(answers) == length(tickets) ->
            s
            |> Veridian.Dispatcher.Failures.forget({:commit, worker})
            |> Veridian.Dispatcher.disarm(worker)
            |> Veridian.Dispatcher.adopt(core)
            |> stop_if_recycled(worker)
            |> apply_answers(Enum.zip(tickets, answers))
            |> offer_work()

          _failed ->
            Veridian.Dispatcher.Failures.ledger_failed(s, {:commit, worker}, nil)
        end

      {:error, _} ->
        s
    end
  end

  @doc false
  def commit_item(%{purpose: :computation, outcome: :succeeded} = t),
    do: {:succeeded, t.node, t.result_hash}

  def commit_item(%{purpose: :computation, outcome: :rejected} = t), do: {:rejected, t.node}

  def commit_item(%{purpose: :recomputation, outcome: :succeeded} = t),
    do: {:recomputed, t.node, t.result_hash}

  def commit_item(%{purpose: :recomputation, outcome: :rejected} = t),
    do: {:recomputation_rejected, t.node}

  @doc false
  def stop_if_recycled(s, worker) do
    case s.core.workers do
      %{^worker => %{lifecycle: :stopped, stop_reason: reason}} ->
        Veridian.Dispatcher.Failures.stop_worker_or_alert(s, worker, reason)

      _ ->
        s
    end
  end

  # Charged items -----------------------------------------------------------------

  # The ledger item that charges a lost ticket: its node, by its purpose.
  @doc false
  def charge_item(%{purpose: purpose, node: node}), do: {purpose, node}

  # Answers ----------------------------------------------------------------------

  # Applies the ledger's answer to each ticket of a finished event. A requeue is a
  # new ticket; a settled node is reported to `:on_settled`; a skipped item is
  # alerted and never requeued.
  @doc false
  def apply_answers(s, pairs), do: Enum.reduce(pairs, s, &answer_one/2)

  @doc false
  def answer_one({t, :requeue}, s), do: Veridian.Dispatcher.Enqueue.requeue_ticket(s, t)

  def answer_one({t, :settled}, s) do
    s.on_settled.({t.node, :settled})
    s
  end

  def answer_one({t, {:skipped, reason}}, s),
    do: Veridian.Dispatcher.Failures.alert_event(s, {:ledger_refused, t.node, reason})
end
