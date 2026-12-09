defmodule Veridian.Dispatcher.Failures do
  @moduledoc """
  Part of `Veridian.Dispatcher`: timeouts, worker exits and losses, and the failure framework (ledger retries, alerts, forgetting a worker).
  """

  alias Veridian.{Clock, Dispatch}
  alias Veridian.Dispatcher.{Attempts, Fence, HostLoss, Transport}
  require Logger

  # Timeouts --------------------------------------------------------------------

  # Runs the start timeout of `worker` against the current state. The ledger is
  # written before the state is adopted; a failed write changes nothing and is
  # retried with the same keys (`known`: the next keys drawn, by ticket id).
  @doc false
  def start_timeout_event(s, worker, known) do
    key = {:start_timeout, worker}

    case Dispatch.start_timeout(s.core, worker) do
      {:error, _} ->
        forget(s, key)

      {:ok, core, culprit, _requeued} ->
        crash_culprit(s, key, worker, core, culprit, known, & &1, "start timeout")
    end
  end

  # Runs the compute timeout of ticket `ticket_id` of `worker`. A ticket that is
  # not the worker's running ticket is refused: the timer does nothing.
  @doc false
  def compute_timeout_event(s, worker, {ticket_id, known}) do
    key = {:compute_timeout, worker}

    case Dispatch.compute_timeout(s.core, worker, ticket_id) do
      {:error, _} ->
        forget(s, key)

      {:ok, core, culprit, _requeued} ->
        s = Veridian.Dispatcher.disarm(s, worker)
        crash_culprit(s, key, worker, core, culprit, known, &{ticket_id, &1}, "timeout")
    end
  end

  # The culprit's crash write, with its key and the next key (D-104). `arg` builds
  # the retry argument from the next keys.
  defp crash_culprit(s, key, worker, core, culprit, known, arg, reason) do
    case Fence.next_keys(s, [culprit], known) do
      {:ok, next} ->
        item = Fence.crash_item(culprit, next[culprit.id])
        {details, s} = Attempts.details(s, key, worker, fn -> entries([culprit], reason) end)

        case ledger_call(s, :crash_bundle, [[item], [requeue: true, details: details]]) do
          {:ok, [answer]} ->
            s
            |> forget(key)
            |> stop_culprit(worker, core, {culprit, next[culprit.id]}, answer, reason)

          _failed ->
            s |> Attempts.keep(key, details) |> ledger_failed(key, arg.(next))
        end

      {:error, _} ->
        ledger_failed(s, key, arg.(known))
    end
  end

  # The culprit's answer is applied and the worker is stopped; the bystanders were
  # requeued by the core, without a ledger call.
  @doc false
  def stop_culprit(s, worker, core, {culprit, next}, answer, reason) do
    s = %{s | core: core}
    s = stop_worker_or_alert(s, worker, reason)

    s
    |> Veridian.Dispatcher.Work.apply_answers([{culprit, next, answer}])
    |> Veridian.Dispatcher.Work.offer_work()
  end

  # Exit ------------------------------------------------------------------------

  # The worker is gone. The core charges the culprit only (`mode`: :exit or :lost,
  # D-094) and requeues the other held tickets in place, uncharged. The charged
  # ticket is written in one ledger call, then requeued or failed. With nothing
  # charged there is no ledger call. An unknown or stopped worker is ignored.
  @doc false
  def exit_event(s, worker, reason, mode),
    do: exit_one(s, worker, reason, mode, &Veridian.Dispatcher.Work.offer_work/1)

  # `then_fun` runs on the new state after a successful charge (offer, or nothing).
  # The gone worker's kept log text is freed here, for every path that ends it
  # (exit, loss, host loss), after the charge has read what it needs (D-104).
  @doc false
  def exit_one(s, worker, reason, mode, then_fun) do
    key = {:exit, worker}
    s = %{s | host_loss: HostLoss.untrack(s.host_loss, worker)}
    # The worker has left: the transport drops its pid (WP1 leftover).
    :ok = Transport.forget_worker(s.transport, worker)
    pending = pending_timeout(s, worker)
    # D-106: the reported tickets of a worker whose commit is in doubt follow the ledger.
    in_doubt = if Map.has_key?(s.retries, {:commit, worker}), do: reported_of(s, worker), else: []

    case Dispatch.worker_gone(s.core, worker, reason_text(reason), mode) do
      {:error, _} ->
        # A pending charge of this worker stays: its retry runs alone.
        s = if Map.has_key?(s.retries, key), do: s, else: forget(s, key)
        Attempts.drop_logs(s, worker)

      {:ok, core, charged} ->
        {core, charged, known} = adopt_pending(s, core, charged, pending)

        # The details of a timeout write that failed are kept under its key: its
        # charge sends them again, as its own retry would have.
        {details, s} =
          Attempts.details(s, details_key(pending, key), worker, fn ->
            entries(charged, reason_text(reason))
          end)

        # Stopped at once, whether or not the charge is written: its reports are
        # refused and it takes no work. Only the charge is retried, with what it held.
        s =
          s
          |> forget_worker(worker)
          |> Veridian.Dispatcher.disarm(worker)
          |> Veridian.Dispatcher.adopt(core)
          |> stop_exited(worker, reason)

        s =
          case charge_exit(s, charged, known, details) do
            {:ok, triples} ->
              Veridian.Dispatcher.Work.apply_answers(s, triples)

            {:failed, next} ->
              s
              |> park(charged)
              |> Attempts.keep(key, details)
              |> ledger_failed(key, {:charge, charged, next})
          end

        s = follow_in_doubt(s, in_doubt)
        s |> Attempts.drop_logs(worker) |> then_fun.()
    end
  end

  # The timeout write of `worker` that failed, and may have committed (D-104): its
  # key, the culprit's ticket id and the keys it sent. Its culprit is still assigned
  # to the worker, since the timeout's stop is adopted only once the write is.
  @doc false
  def pending_timeout(s, worker) do
    Enum.find_value([{:start_timeout, worker}, {:compute_timeout, worker}], fn key ->
      with {:ok, {_token, arg}} <- Map.fetch(s.retries, key),
           {id, known} <- timeout_culprit(key, arg),
           %{worker: ^worker, phase: :assigned} <- Map.get(s.core.tickets, id) do
        {key, id, known}
      else
        _ -> nil
      end
    end)
  end

  # A start timeout keeps the keys of its one culprit; a compute timeout keeps
  # `{ticket_id, keys}`. Nothing keyed (a node from before D-104): no culprit.
  defp timeout_culprit({:start_timeout, _}, %{} = known) when map_size(known) == 1,
    do: {known |> Map.keys() |> hd(), known}

  defp timeout_culprit({:compute_timeout, _}, {id, %{} = known}) do
    if Map.has_key?(known, id), do: {id, known}, else: nil
  end

  defp timeout_culprit(_key, _arg), do: nil

  defp details_key(nil, key), do: key
  defp details_key({timeout_key, _id, _known}, _key), do: timeout_key

  # The charge of a gone worker with a pending timeout write is that write's
  # ticket, with the keys it sent: the ledger replays it, or applies it if the
  # first write never committed. The core requeues the culprit in place when it
  # charges nobody (a loss with nothing started), with the key it replaced; that
  # requeue is taken back here (D-104).
  defp adopt_pending(_s, core, charged, nil), do: {core, charged, nil}

  defp adopt_pending(s, core, charged, {_key, id, known}) do
    if Enum.any?(charged, &(&1.id == id)) do
      {core, charged, known}
    else
      ticket = Map.fetch!(s.core.tickets, id)
      {%{core | tickets: Map.delete(core.tickets, id)}, [ticket | charged], known}
    end
  end

  # Until its charge is written, a charged node is still computing in the ledger, so
  # its ticket stays: held by the stopped worker, where no report or offer reaches it.
  @doc false
  def park(s, charged),
    do: %{
      s
      | core: %{s.core | tickets: Map.merge(s.core.tickets, Map.new(charged, &{&1.id, &1}))}
    }

  @doc false
  def unpark(s, charged),
    do: %{s | core: %{s.core | tickets: Map.drop(s.core.tickets, Enum.map(charged, & &1.id))}}

  # The charged tickets' crash write, each with its key and the next key (D-104).
  # Answers `{:ok, [{ticket, next_key, answer}]}`, or `{:failed, next_keys}` with
  # the next keys to re-send (`known` when none could be drawn).
  @doc false
  def charge_exit(_s, [], _known, _details), do: {:ok, []}

  def charge_exit(s, charged, known, details) do
    case Fence.next_keys(s, charged, known) do
      {:ok, next} ->
        items = Enum.map(charged, &Fence.crash_item(&1, next[&1.id]))

        case ledger_call(s, :crash_bundle, [items, [requeue: true, details: details]]) do
          {:ok, answers} when is_list(answers) and length(answers) == length(charged) ->
            {:ok, Enum.zip_with(charged, answers, &{&1, next[&1.id], &2})}

          _failed ->
            {:failed, next}
        end

      {:error, _} ->
        {:failed, known}
    end
  end

  # The worker's reported tickets (its commit is not yet answered).
  @doc false
  def reported_of(s, worker),
    do: for(t <- Map.values(s.core.tickets), t.worker == worker, t.phase == :reported, do: t)

  # D-106: a reported ticket whose commit is in doubt is taken out of the core (the
  # core requeued it in place) and follows the ledger, as a stale answer does.
  @doc false
  def follow_in_doubt(s, []), do: s

  def follow_in_doubt(s, tickets) do
    ids = Enum.map(tickets, & &1.id)
    s = %{s | core: %{s.core | tickets: Map.drop(s.core.tickets, ids)}}
    Enum.reduce(tickets, s, &Fence.follow(&2, &1))
  end

  @doc false
  def stop_exited(s, worker, reason), do: stop_worker_or_alert(s, worker, reason_text(reason))

  @doc false
  def reason_text(reason) when is_binary(reason), do: reason
  def reason_text(reason), do: inspect(reason)

  # A stop that the transport refuses is logged and alerted; the state is kept, so
  # the ledger changes and the requeues stand. The worker is already :stopped here.
  @doc false
  def stop_worker_or_alert(s, worker, reason) do
    # A comparison, not a clause: the transport's callback type names only :ok.
    result = Transport.stop_worker(s.transport, worker, reason)

    if result == :ok do
      s
    else
      Logger.error(
        "dispatcher: stop_worker #{inspect(worker)} (#{reason}) answered #{inspect(result)}"
      )

      alert_event(s, {:stop_worker_failed, worker, result})
    end
  end

  # Failure framework -----------------------------------------------------------

  @doc false
  # A retry re-sends the keys of the write it repeats (D-104).
  def retry_event(s, {:start_timeout, worker}, known), do: start_timeout_event(s, worker, known)

  def retry_event(s, {:compute_timeout, worker}, arg), do: compute_timeout_event(s, worker, arg)

  def retry_event(s, {:commit, worker}, known),
    do: Veridian.Dispatcher.Work.commit_event(s, worker, known)

  # A lost worker's charge that failed: the charge alone is written again. The worker
  # is already stopped; its charged tickets are parked until the write succeeds.
  def retry_event(s, {:exit, worker} = key, {:charge, charged, known}) do
    # The details were kept when the charge failed: the retry sends them again.
    {details, s} = Attempts.details(s, key, worker, fn -> [] end)

    case charge_exit(s, charged, known, details) do
      {:ok, triples} ->
        s
        |> forget(key)
        |> unpark(charged)
        |> Veridian.Dispatcher.Work.apply_answers(triples)
        |> Veridian.Dispatcher.Work.offer_work()

      {:failed, next} ->
        s |> Attempts.keep(key, details) |> ledger_failed(key, {:charge, charged, next})
    end
  end

  def retry_event(s, {:release, :held_back}, nil), do: Veridian.Dispatcher.Enqueue.release_held(s)

  def retry_event(s, {:dispatch, _} = key, entries),
    do:
      s
      |> Veridian.Dispatcher.Enqueue.retry_dispatch(key, entries)
      |> Veridian.Dispatcher.Work.offer_work()

  def retry_event(s, {:follow, _}, ticket),
    do: s |> Fence.follow(ticket) |> Veridian.Dispatcher.Work.offer_work()

  # Records a failed ledger write under `key`, with `arg` to run it again.
  @doc false
  def ledger_failed(s, key, arg) do
    count = Map.get(s.failures, key, 0) + 1
    token = s.next_token + 1
    Clock.send_after(s.clock, self(), {:retry, key, token}, backoff(s, count))

    s = %{
      s
      | next_token: token,
        failures: Map.put(s.failures, key, count),
        retries: Map.put(s.retries, key, {token, arg})
    }

    if count >= s.alert_after, do: alert_event(s, {:ledger_failing, key, count}), else: s
  end

  @doc false
  def forget(s, key) do
    %{
      s
      | failures: Map.delete(s.failures, key),
        retries: Map.delete(s.retries, key),
        attempt_details: Map.delete(s.attempt_details, key)
    }
  end

  # The `{reason, log_excerpt}` entries of the keyed `tickets` that a crash charged.
  @doc false
  def entries(tickets, reason) do
    for t <- tickets, t.key != nil, do: {t.node, reason}
  end

  # A failed timeout of a worker that has made progress must not run later: a new
  # report or a new timer supersedes it.
  @doc false
  def forget_timeouts(s, worker) do
    s |> forget({:start_timeout, worker}) |> forget({:compute_timeout, worker})
  end

  # Once a worker is gone, no failure or retry of any kind stays pending for it.
  @doc false
  def forget_worker(s, worker) do
    keep = fn {key, _} -> elem(key, 1) != worker end

    %{
      s
      | failures: Map.filter(s.failures, keep),
        retries: Map.filter(s.retries, keep),
        attempt_details: Map.filter(s.attempt_details, keep),
        environments: Map.delete(s.environments, worker)
    }
  end

  @doc false
  def backoff(s, count) do
    min(s.retry_backoff_ms * Integer.pow(2, count - 1), s.retry_backoff_max_ms)
  end

  @doc false
  def alert_event(s, event) do
    s.alert.(event)
    s
  end

  @doc false
  def ledger_call(s, fun, args) do
    apply(s.ledger, fun, args)
  rescue
    e -> {:error, {:raised, e}}
  end
end
