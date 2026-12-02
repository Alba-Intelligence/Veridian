defmodule Veridian.Dispatcher.Transport do
  @moduledoc """
  How the dispatcher reaches its workers (D-094). A transport is `{module, handle}`,
  like a clock: `module` implements this behaviour and `handle` is its state.

  `send_bundle/3` hands a worker its bundle; `stop_worker/3` asks a worker to
  stop, with a reason. The real transport must deliver each worker's messages to
  the dispatcher in the order sent, from one process, so that a "started" never
  overtakes the result before it (see `Veridian.Dispatch`).
  """

  @type handle :: term()
  @type worker_ref :: term()
  @type job :: %{ticket_id: term(), calc_id: term(), purpose: atom(), payload: term()}
  @type t :: {module(), handle()}

  @callback send_bundle(handle(), worker_ref(), [job()]) :: :ok | {:error, term()}
  @callback stop_worker(handle(), worker_ref(), reason :: String.t()) :: :ok | {:error, term()}

  @doc "Sends the bundle `jobs` to worker `worker_ref`."
  @spec send_bundle(t(), worker_ref(), [job()]) :: :ok | {:error, term()}
  def send_bundle({mod, handle}, worker_ref, jobs), do: mod.send_bundle(handle, worker_ref, jobs)

  @doc """
  Asks worker `worker_ref` to stop, with `reason`. A failure is logged and
  alerted by the dispatcher; it never undoes ledger changes already made.
  """
  @spec stop_worker(t(), worker_ref(), String.t()) :: :ok | {:error, term()}
  def stop_worker({mod, handle}, worker_ref, reason),
    do: mod.stop_worker(handle, worker_ref, reason)
end
