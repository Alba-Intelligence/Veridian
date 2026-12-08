defmodule Veridian.Test.DispatcherLedgerAdapter.DropChargeLedger do
  @moduledoc """
  A planted bug for the negative control: the ledger answers a crash bundle
  `:requeue` without charging the node. The ticket comes back, the attempt does
  not, so the replay must diverge on `attempts` at the first charge.
  """

  alias Veridian.Test.DispatcherLedgerAdapter
  alias Veridian.Test.DispatcherLedgerAdapter.RecordingLedger

  def dispatch_each(ids), do: RecordingLedger.dispatch_each(ids)
  def recovery_set, do: RecordingLedger.recovery_set()
  def new_keys(n), do: RecordingLedger.new_keys(n)
  def lookup(calc_id), do: RecordingLedger.lookup(calc_id)

  def start_ticket(calc_id, purpose, key, at),
    do: RecordingLedger.start_ticket(calc_id, purpose, key, at)

  def clear_start(calc_id, purpose, key), do: RecordingLedger.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: RecordingLedger.clear_recovered_starts()
  def open_attempts(assignments), do: RecordingLedger.open_attempts(assignments)
  def commit_bundle(items, opts), do: RecordingLedger.commit_bundle(items, opts)

  def crash_bundle(items, _opts) do
    answers = Enum.map(items, fn _ -> :requeue end)
    DispatcherLedgerAdapter.record_crash(items, answers)
    {:ok, answers}
  end
end
