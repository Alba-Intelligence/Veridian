defmodule Veridian.Test.DispatcherCalcStoreAdapter.RecordingCalcStore do
  @moduledoc """
  `Veridian.CalcStore` for the dispatcher, logging every committed or crashed item
  and its answer. A call that the calculation store refuses is not logged: the dispatcher
  retries it, and it is not a commit.
  """

  alias Veridian.CalcStore
  alias Veridian.Test.DispatcherCalcStoreAdapter

  def dispatch_each(ids), do: CalcStore.dispatch_each(ids)
  def recovery_set, do: CalcStore.recovery_set()
  def new_keys(n), do: CalcStore.new_keys(n)
  def lookup(calc_id), do: CalcStore.lookup(calc_id)

  def start_work_item(calc_id, purpose, key, at),
    do: CalcStore.start_work_item(calc_id, purpose, key, at)

  def clear_start(calc_id, purpose, key), do: CalcStore.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: CalcStore.clear_recovered_starts()
  def open_attempts(assignments), do: CalcStore.open_attempts(assignments)

  def commit_bundle(items, opts) do
    result = CalcStore.commit_bundle(items, opts)

    if match?({:ok, _}, result),
      do: DispatcherCalcStoreAdapter.record_commit(items, elem(result, 1))

    result
  end

  def crash_bundle(items, opts) do
    result = CalcStore.crash_bundle(items, opts)

    if match?({:ok, _}, result),
      do: DispatcherCalcStoreAdapter.record_crash(items, elem(result, 1))

    result
  end
end
