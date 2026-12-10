defmodule Veridian.Test.DispatchLedgerAdapter.FaultyLedger do
  @moduledoc """
  The ledger the replayed dispatcher uses: `Veridian.Ledger`, with the crash
  answers that count a node recorded, and one crash write that can be made to
  fail. Test support.
  """

  alias Veridian.Ledger
  alias Veridian.Test.DispatchLedgerAdapter

  def dispatch_each(ids), do: Ledger.dispatch_each(ids)

  def commit_bundle(items, opts), do: Ledger.commit_bundle(items, opts)

  def open_attempts(assignments), do: Ledger.open_attempts(assignments)

  def recovery_set, do: Ledger.recovery_set()

  def new_keys(n), do: Ledger.new_keys(n)

  def lookup(calc_id), do: Ledger.lookup(calc_id)
  def start_ticket(calc_id, purpose, key, at), do: Ledger.start_ticket(calc_id, purpose, key, at)
  def clear_start(calc_id, purpose, key), do: Ledger.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: Ledger.clear_recovered_starts()

  def crash_bundle(items, opts) do
    if Agent.get_and_update(DispatchLedgerAdapter.recorder(), &{&1.fail, %{&1 | fail: false}}) do
      {:error, :simulated_write_failure}
    else
      result = Ledger.crash_bundle(items, opts)
      if match?({:ok, _}, result), do: record_crash(items, elem(result, 1))
      result
    end
  end

  defp record_crash(items, answers) do
    Agent.update(DispatchLedgerAdapter.recorder(), fn r ->
      attributedStops =
        items
        |> Enum.zip(answers)
        |> Enum.filter(fn {_item, answer} -> answer in [:requeue, :settled] end)
        |> Enum.reduce(r.attributedStops, fn {item, _answer}, acc ->
          # Keyed (D-104) or not, the node is the item's second element.
          Map.update(acc, elem(item, 1), 1, &(&1 + 1))
        end)

      %{r | attributedStops: attributedStops}
    end)
  end
end
