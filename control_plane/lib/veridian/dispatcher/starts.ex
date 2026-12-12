defmodule Veridian.Dispatcher.Starts do
  @moduledoc """
  Part of `Veridian.Dispatcher`: the persisted start of a work item (D-104 item 4;
  02b `dispatched_at`, 02c `recompute_started_at`; 07d ControlPlaneRecovered).

  The start is written when a worker reports its work item started, cleared when the
  work item is reported (success or rejection, before the bundle's commit), and
  cleared for every calculation node by recovery after a restart. These writes are for
  inspection only. A failed write is alerted through the dispatcher's alert path
  and nothing else changes: the state, the timers, the counts and the work queue are
  the same as without the write, and an exit or raise from the calculation store is caught
  here, so the dispatcher does not crash.
  """

  alias Veridian.Clock
  alias Veridian.Dispatcher.Failures

  @doc false
  # The accepted start of work item `work_item_id` in `core`: the calculation node's start is set.
  def started(s, core, work_item_id) do
    case core.work_items do
      %{^work_item_id => %{key: key} = t} when key != nil ->
        args = [t.calc_node, t.purpose, key, Clock.utc_now(s.clock)]
        write(s, :start_work_item, args, {:start_write_failed, t.purpose, t.calc_node})

      _ ->
        s
    end
  end

  @doc false
  # An accepted report of work item `work_item_id` (`reply` is the core's answer): its
  # start is cleared. A refused report, or a work item with no key, writes nothing.
  def reported(s, work_item_id, {:ok, _core}) do
    case s.core.work_items do
      %{^work_item_id => %{key: key} = t} when key != nil ->
        write(
          s,
          :clear_start,
          [t.calc_node, t.purpose, key],
          {:start_clear_failed, t.purpose, t.calc_node}
        )

      _ ->
        s
    end
  end

  def reported(s, _work_item_id, _refused), do: s

  @doc false
  # Control-plane recovery: clears the starts of the recovered calculation nodes.
  def recovered(s) do
    case call(s, :clear_recovered_starts, []) do
      :ok -> s
      reply -> Failures.alert_event(s, {:start_recovery_failed, reply})
    end
  end

  # Writes and alerts a failure with `event` plus the calculation store's reply. The state is
  # returned as it was: only the alert is new.
  defp write(s, fun, args, event) do
    case call(s, fun, args) do
      {:ok, _} -> s
      reply -> Failures.alert_event(s, Tuple.insert_at(event, tuple_size(event), reply))
    end
  end

  defp call(s, fun, args) do
    Failures.calc_store_call(s, fun, args)
  catch
    :exit, reason -> {:error, {:exit, reason}}
  end
end
