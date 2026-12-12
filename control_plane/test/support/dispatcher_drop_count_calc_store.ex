defmodule Veridian.Test.DispatcherCalcStoreAdapter.DropCountCalcStore do
  @moduledoc """
  A planted bug for the negative control: the calculation store answers a crash bundle
  `:requeue` without counting the calculation node. The work item comes back, the attempt does
  not, so the replay must diverge on `attempts` at the first count.
  """

  alias Veridian.Test.DispatcherCalcStoreAdapter
  alias Veridian.Test.DispatcherCalcStoreAdapter.RecordingCalcStore

  def dispatch_each(ids), do: RecordingCalcStore.dispatch_each(ids)
  def recovery_set, do: RecordingCalcStore.recovery_set()
  def new_keys(n), do: RecordingCalcStore.new_keys(n)
  def lookup(calc_id), do: RecordingCalcStore.lookup(calc_id)

  def start_work_item(calc_id, purpose, key, at),
    do: RecordingCalcStore.start_work_item(calc_id, purpose, key, at)

  def clear_start(calc_id, purpose, key),
    do: RecordingCalcStore.clear_start(calc_id, purpose, key)

  def clear_recovered_starts, do: RecordingCalcStore.clear_recovered_starts()
  def open_attempts(assignments), do: RecordingCalcStore.open_attempts(assignments)
  def commit_bundle(items, opts), do: RecordingCalcStore.commit_bundle(items, opts)

  def crash_bundle(items, _opts) do
    answers = Enum.map(items, fn _ -> :requeue end)
    DispatcherCalcStoreAdapter.record_crash(items, answers)
    {:ok, answers}
  end
end
