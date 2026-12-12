defmodule Veridian.Test.DispatchCalcStoreAdapter.FaultyCalcStore do
  @moduledoc """
  The calculation store the replayed dispatcher uses: `Veridian.CalcStore`, with the crash
  answers that count a calculation node recorded, and one crash write that can be made to
  fail. Test support.
  """

  alias Veridian.CalcStore
  alias Veridian.Test.DispatchCalcStoreAdapter

  def dispatch_each(ids), do: CalcStore.dispatch_each(ids)

  def commit_bundle(items, opts), do: CalcStore.commit_bundle(items, opts)

  def open_attempts(assignments), do: CalcStore.open_attempts(assignments)

  def recovery_set, do: CalcStore.recovery_set()

  def new_keys(n), do: CalcStore.new_keys(n)

  def lookup(calc_id), do: CalcStore.lookup(calc_id)

  def start_work_item(calc_id, purpose, key, at),
    do: CalcStore.start_work_item(calc_id, purpose, key, at)

  def clear_start(calc_id, purpose, key), do: CalcStore.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: CalcStore.clear_recovered_starts()

  def crash_bundle(items, opts) do
    if Agent.get_and_update(DispatchCalcStoreAdapter.recorder(), &{&1.fail, %{&1 | fail: false}}) do
      {:error, :simulated_write_failure}
    else
      result = CalcStore.crash_bundle(items, opts)
      if match?({:ok, _}, result), do: record_crash(items, elem(result, 1))
      result
    end
  end

  defp record_crash(items, answers) do
    Agent.update(DispatchCalcStoreAdapter.recorder(), fn r ->
      attributedStops =
        items
        |> Enum.zip(answers)
        |> Enum.filter(fn {_item, answer} -> answer in [:requeue, :settled] end)
        |> Enum.reduce(r.attributedStops, fn {item, _answer}, acc ->
          # Keyed (D-104) or not, the calculation node is the item's second element.
          Map.update(acc, elem(item, 1), 1, &(&1 + 1))
        end)

      %{r | attributedStops: attributedStops}
    end)
  end
end
