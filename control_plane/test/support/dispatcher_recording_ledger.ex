defmodule Veridian.Test.DispatcherLedgerAdapter.RecordingLedger do
  @moduledoc """
  `Veridian.Ledger` for the dispatcher, logging every committed or crashed item
  and its answer. A call that the ledger refuses is not logged: the dispatcher
  retries it, and it is not a commit.
  """

  alias Veridian.Ledger
  alias Veridian.Test.DispatcherLedgerAdapter

  def dispatch_each(ids), do: Ledger.dispatch_each(ids)
  def recovery_set, do: Ledger.recovery_set()
  def new_keys(n), do: Ledger.new_keys(n)
  def lookup(calc_id), do: Ledger.lookup(calc_id)
  def start_ticket(calc_id, purpose, key, at), do: Ledger.start_ticket(calc_id, purpose, key, at)
  def clear_start(calc_id, purpose, key), do: Ledger.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: Ledger.clear_recovered_starts()
  def open_attempts(assignments), do: Ledger.open_attempts(assignments)

  def commit_bundle(items, opts) do
    result = Ledger.commit_bundle(items, opts)

    if match?({:ok, _}, result),
      do: DispatcherLedgerAdapter.record_commit(items, elem(result, 1))

    result
  end

  def crash_bundle(items, opts) do
    result = Ledger.crash_bundle(items, opts)

    if match?({:ok, _}, result),
      do: DispatcherLedgerAdapter.record_crash(items, elem(result, 1))

    result
  end
end
