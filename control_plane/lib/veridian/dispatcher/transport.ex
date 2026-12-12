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
  @type job :: %{work_item_id: term(), calc_id: term(), purpose: atom(), payload: term()}
  @type t :: {module(), handle()}

  @callback send_bundle(handle(), worker_ref(), [job()]) :: :ok | {:error, term()}
  @callback stop_worker(handle(), worker_ref(), reason :: String.t()) :: :ok | {:error, term()}

  # The log tail of a worker, for the attempt log (D-104). Optional: a transport
  # without it has no tails, and `log_tail/2` answers `{:ok, nil}` for it.
  @callback log_tail(handle(), worker_ref()) :: {:ok, String.t() | nil} | {:error, term()}

  # The pid of a worker, noted when it registers (WP1). Optional: a transport that
  # finds its workers another way (a registry on this node) has no use for it.
  @callback note_worker(handle(), worker_ref(), pid()) :: :ok

  # Drops what was noted for a worker that has left the dispatcher (the pid table
  # would otherwise keep it). Optional, like note_worker.
  @callback forget_worker(handle(), worker_ref()) :: :ok
  @optional_callbacks log_tail: 2, note_worker: 3, forget_worker: 2

  @doc "Notes the pid of worker `worker_ref`, when the transport keeps pids. A no-op otherwise."
  @spec note_worker(t(), worker_ref(), pid()) :: :ok
  def note_worker({mod, handle}, worker_ref, pid) do
    if Code.ensure_loaded?(mod) and function_exported?(mod, :note_worker, 3),
      do: mod.note_worker(handle, worker_ref, pid),
      else: :ok
  end

  @doc "Forgets worker `worker_ref` once it has left the dispatcher. A no-op otherwise."
  @spec forget_worker(t(), worker_ref()) :: :ok
  def forget_worker({mod, handle}, worker_ref) do
    if Code.ensure_loaded?(mod) and function_exported?(mod, :forget_worker, 2),
      do: mod.forget_worker(handle, worker_ref),
      else: :ok
  end

  @doc "Sends the bundle `jobs` to worker `worker_ref`."
  @spec send_bundle(t(), worker_ref(), [job()]) :: :ok | {:error, term()}
  def send_bundle({mod, handle}, worker_ref, jobs), do: mod.send_bundle(handle, worker_ref, jobs)

  @doc """
  The log tail of worker `worker_ref`, `{:ok, text_or_nil}`. Any failure of the
  transport (a raise or an exit) answers `{:error, reason}`; it is never raised
  here, since the attempt log must not change dispatch.
  """
  @spec log_tail(t(), worker_ref()) :: {:ok, String.t() | nil} | {:error, term()}
  def log_tail({mod, handle}, worker_ref) do
    if Code.ensure_loaded?(mod) and function_exported?(mod, :log_tail, 2) do
      try do
        mod.log_tail(handle, worker_ref)
      catch
        kind, reason -> {:error, {kind, reason}}
      end
    else
      {:ok, nil}
    end
  end

  @doc """
  Asks worker `worker_ref` to stop, with `reason`. A failure is logged and
  alerted by the dispatcher; it never undoes calculation store changes already made.
  """
  @spec stop_worker(t(), worker_ref(), String.t()) :: :ok | {:error, term()}
  def stop_worker({mod, handle}, worker_ref, reason),
    do: mod.stop_worker(handle, worker_ref, reason)
end
