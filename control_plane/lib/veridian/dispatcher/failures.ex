defmodule Veridian.Dispatcher.Failures do
  @moduledoc """
  Part of `Veridian.Dispatcher`: timeouts, worker exits and losses, and the failure framework (ledger retries, alerts, forgetting a worker).
  """

  alias Veridian.{Clock, Dispatch}
  alias Veridian.Dispatcher.{HostLoss, Transport}
  require Logger

  # Timeouts --------------------------------------------------------------------

  # Runs the start timeout of `worker` against the current state. The ledger is
  # written before the state is adopted; a failed write changes nothing and is
  # retried.
  @doc false
  def start_timeout_event(s, worker) do
    key = {:start_timeout, worker}

    case Dispatch.start_timeout(s.core, worker) do
      {:error, _} ->
        forget(s, key)

      {:ok, core, culprit, _requeued} ->
        case ledger_call(s, :crash_bundle, [
               [Veridian.Dispatcher.Work.charge_item(culprit)],
               [requeue: true]
             ]) do
          {:ok, [answer]} ->
            s |> forget(key) |> stop_culprit(worker, core, culprit, answer, "start timeout")

          _failed ->
            ledger_failed(s, key, nil)
        end
    end
  end

  # Runs the compute timeout of ticket `ticket_id` of `worker`. A ticket that is
  # not the worker's running ticket is refused: the timer does nothing.
  @doc false
  def compute_timeout_event(s, worker, ticket_id) do
    key = {:compute_timeout, worker}

    case Dispatch.compute_timeout(s.core, worker, ticket_id) do
      {:error, _} ->
        forget(s, key)

      {:ok, core, culprit, _requeued} ->
        s = Veridian.Dispatcher.disarm(s, worker)

        case ledger_call(s, :crash_bundle, [
               [Veridian.Dispatcher.Work.charge_item(culprit)],
               [requeue: true]
             ]) do
          {:ok, [answer]} ->
            s |> forget(key) |> stop_culprit(worker, core, culprit, answer, "timeout")

          _failed ->
            ledger_failed(s, key, ticket_id)
        end
    end
  end

  # The culprit's answer is applied and the worker is stopped; the bystanders were
  # requeued by the core, without a ledger call.
  @doc false
  def stop_culprit(s, worker, core, culprit, answer, reason) do
    s = %{s | core: core}
    s = stop_worker_or_alert(s, worker, reason)

    s
    |> Veridian.Dispatcher.Work.apply_answers([{culprit, answer}])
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
  @doc false
  def exit_one(s, worker, reason, mode, then_fun) do
    key = {:exit, worker}
    s = %{s | host_loss: HostLoss.untrack(s.host_loss, worker)}

    case Dispatch.worker_gone(s.core, worker, reason_text(reason), mode) do
      {:error, _} ->
        # A pending charge of this worker stays: its retry runs alone.
        if Map.has_key?(s.retries, key), do: s, else: forget(s, key)

      {:ok, core, charged} ->
        # Stopped at once, whether or not the charge is written: its reports are
        # refused and it takes no work. Only the charge is retried, with what it held.
        s =
          s
          |> forget_worker(worker)
          |> Veridian.Dispatcher.disarm(worker)
          |> Veridian.Dispatcher.adopt(core)
          |> stop_exited(worker, reason)

        s =
          case charge_exit(s, charged) do
            {:ok, answers} ->
              Veridian.Dispatcher.Work.apply_answers(s, Enum.zip(charged, answers))

            :failed ->
              s |> park(charged) |> ledger_failed(key, {:charge, charged})
          end

        then_fun.(s)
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

  @doc false
  def charge_exit(_s, []), do: {:ok, []}

  def charge_exit(s, charged) do
    case ledger_call(s, :crash_bundle, [
           Enum.map(charged, &Veridian.Dispatcher.Work.charge_item/1),
           [requeue: true]
         ]) do
      {:ok, answers} when is_list(answers) and length(answers) == length(charged) ->
        {:ok, answers}

      _failed ->
        :failed
    end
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
  def retry_event(s, {:start_timeout, worker}, nil), do: start_timeout_event(s, worker)

  def retry_event(s, {:compute_timeout, worker}, ticket_id),
    do: compute_timeout_event(s, worker, ticket_id)

  def retry_event(s, {:commit, worker}, nil), do: Veridian.Dispatcher.Work.commit_event(s, worker)
  # A lost worker's charge that failed: the charge alone is written again. The worker
  # is already stopped; its charged tickets are parked until the write succeeds.
  def retry_event(s, {:exit, _worker} = key, {:charge, charged}) do
    case charge_exit(s, charged) do
      {:ok, answers} ->
        s
        |> forget(key)
        |> unpark(charged)
        |> Veridian.Dispatcher.Work.apply_answers(Enum.zip(charged, answers))
        |> Veridian.Dispatcher.Work.offer_work()

      :failed ->
        ledger_failed(s, key, {:charge, charged})
    end
  end

  def retry_event(s, {:release, :held_back}, nil), do: Veridian.Dispatcher.Enqueue.release_held(s)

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
    %{s | failures: Map.delete(s.failures, key), retries: Map.delete(s.retries, key)}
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
    %{s | failures: Map.filter(s.failures, keep), retries: Map.filter(s.retries, keep)}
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
