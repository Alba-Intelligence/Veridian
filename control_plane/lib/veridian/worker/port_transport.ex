defmodule Veridian.Worker.PortTransport do
  @moduledoc """
  The real `Veridian.Dispatcher.Transport` for the Julia workers (D-094, D-096).

  A worker is found by its `worker_ref` in the `Veridian.Worker.Registry`, where
  `Veridian.Worker.Port` registers each worker process. The handle is the registry
  name, or `%{registry: name}`. A map handle may also carry `grace_ms: fun`, a
  function from the stop reason to the grace in milliseconds (by default the grace
  is `grace_for/1`), and `send_timeout_ms` (5000 by default): a bundle send that
  does not answer in time is `{:error, :timeout}`, which the Dispatcher treats as a
  send failure.
  """

  @behaviour Veridian.Dispatcher.Transport

  alias Veridian.Worker.Port

  @default_registry Veridian.Worker.Registry

  # A worker on another node is reached by casts only (WP1 leftover): the Dispatcher
  # never waits on a host's link. A send or stop lost with the link is recovered as
  # a host loss (or a start timeout), so the cast's outcome needs no answer.
  @impl true
  def send_bundle(handle, worker_ref, jobs) do
    case lookup(handle, worker_ref) do
      nil -> {:error, :unknown_worker}
      pid when node(pid) != node() -> Port.send_bundle_async(pid, jobs)
      pid -> Port.send_bundle(pid, jobs, send_timeout(handle))
    end
  end

  @impl true
  def stop_worker(handle, worker_ref, reason) do
    case lookup(handle, worker_ref) do
      nil -> :ok
      pid when node(pid) != node() -> Port.stop_async(pid, reason, grace(handle, reason))
      pid -> Port.stop(pid, reason, grace(handle, reason))
    end
  end

  @doc """
  Drops the pid noted for worker `worker_ref`, once the worker has left (the pid
  table would otherwise keep every worker that ever ran). A handle without `pids`
  keeps nothing.
  """
  @impl true
  def forget_worker(%{pids: table}, worker_ref) do
    true = :ets.delete(table, worker_ref)
    :ok
  end

  def forget_worker(_handle, _worker_ref), do: :ok

  @doc """
  The grace, in milliseconds, before a stopped worker is killed. A recycled worker
  finishes its stop in 5 seconds; any other reason (a timeout, a send failure, an
  exit) kills at once.
  """
  @spec grace_for(String.t()) :: non_neg_integer()
  def grace_for("recycled"), do: 5_000
  def grace_for(_reason), do: 0

  # The send call's timeout; a timeout is a send failure for the Dispatcher.
  defp send_timeout(%{send_timeout_ms: ms}), do: ms
  defp send_timeout(_handle), do: 5_000

  defp grace(%{grace_ms: fun}, reason) when is_function(fun, 1), do: fun.(reason)
  defp grace(_handle, reason), do: grace_for(reason)

  # A worker on another node is found by the pid its Port noted (WP1); a worker on
  # this node is found in the registry.
  defp lookup(%{pids: table} = handle, worker_ref) do
    case :ets.lookup(table, worker_ref) do
      [{_ref, pid}] -> pid
      [] -> registry_lookup(handle, worker_ref)
    end
  end

  defp lookup(handle, worker_ref), do: registry_lookup(handle, worker_ref)

  defp registry_lookup(handle, worker_ref) do
    case Registry.lookup(registry(handle), worker_ref) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  @doc """
  Keeps the pid of worker `worker_ref` in the handle's `pids` table (an ETS table,
  owned by the control plane), so a worker on a host node is reached by its pid.
  A handle without `pids` keeps nothing.
  """
  @impl true
  def note_worker(%{pids: table}, worker_ref, pid) do
    true = :ets.insert(table, {worker_ref, pid})
    :ok
  end

  def note_worker(_handle, _worker_ref, _pid), do: :ok

  defp registry(%{registry: name}), do: name
  defp registry(name) when is_atom(name), do: name
  defp registry(_), do: @default_registry
end
