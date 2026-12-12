defmodule Veridian.Test.LostReplyCalcStore do
  @moduledoc """
  `Veridian.CalcStore` with lost replies on demand (D-104). `lose_next(op, n)` makes
  the next n calls of `op` run in the database (and commit) and then answer
  `{:error, :timeout}`, as a database that commits after the client timed out.
  `lose_uncommitted_next(op, n)` answers `{:error, :timeout}` without running the
  write (not committed, reply lost).
  `fail_keys_next(n)` makes the next n `new_keys/1` calls raise. Every crash
  count the calculation store applies is counted under the work item key it carried.
  """
  alias Veridian.CalcStore

  def start_link,
    do:
      Agent.start_link(fn -> %{lose: %{}, drop: %{}, fail_keys: 0, counts: %{}, calls: []} end,
        name: __MODULE__
      )

  def lose_next(op, n),
    do: Agent.update(__MODULE__, &%{&1 | lose: Map.update(&1.lose, op, n, fn m -> m + n end)})

  def lose_uncommitted_next(op, n),
    do: Agent.update(__MODULE__, &%{&1 | drop: Map.update(&1.drop, op, n, fn m -> m + n end)})

  def fail_keys_next(n), do: Agent.update(__MODULE__, &%{&1 | fail_keys: &1.fail_keys + n})

  @doc "Applied crash counts, by the key of the counted work item."
  def counts, do: Agent.get(__MODULE__, & &1.counts)

  @doc "The arguments of every call of `op`, in order."
  def calls(op),
    do: Agent.get(__MODULE__, fn s -> for {^op, args} <- Enum.reverse(s.calls), do: args end)

  def dispatch_each(items),
    do: reply(:dispatch_each, [items], fn -> CalcStore.dispatch_each(items) end)

  def commit_bundle(items, opts),
    do: reply(:commit_bundle, [items], fn -> CalcStore.commit_bundle(items, opts) end)

  def open_attempts(assignments), do: CalcStore.open_attempts(assignments)

  def crash_bundle(items, opts) do
    reply(:crash_bundle, [items], fn ->
      result = CalcStore.crash_bundle(items, opts)

      with {:ok, answers} <- result do
        Agent.update(__MODULE__, fn s ->
          %{s | counts: items |> Enum.zip(answers) |> Enum.reduce(s.counts, &tally_attempt/2)}
        end)
      end

      result
    end)
  end

  def recovery_set, do: CalcStore.recovery_set()
  def lookup(calc_id), do: CalcStore.lookup(calc_id)

  def start_work_item(calc_id, purpose, key, at),
    do: CalcStore.start_work_item(calc_id, purpose, key, at)

  def clear_start(calc_id, purpose, key), do: CalcStore.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: CalcStore.clear_recovered_starts()

  def new_keys(n) do
    fail? =
      Agent.get_and_update(__MODULE__, fn s ->
        if s.fail_keys > 0, do: {true, %{s | fail_keys: s.fail_keys - 1}}, else: {false, s}
      end)

    if fail?, do: raise("key sequence unavailable"), else: CalcStore.new_keys(n)
  end

  defp tally_attempt({item, answer}, acc) when answer in [:requeue, :settled],
    do: Map.update(acc, count_key(item), 1, &(&1 + 1))

  defp tally_attempt(_pair, acc), do: acc

  defp count_key({_purpose, _calc, key, _next}), do: key
  defp count_key({_purpose, calc}), do: {:unkeyed, calc}

  # The call is recorded. Armed for `op`, the write runs and its reply is lost, or
  # the write does not run and the reply is lost.
  defp reply(op, args, run) do
    mode =
      Agent.get_and_update(__MODULE__, fn s ->
        s = %{s | calls: [{op, args} | s.calls]}

        cond do
          Map.get(s.drop, op, 0) > 0 ->
            {:drop, %{s | drop: Map.update!(s.drop, op, &(&1 - 1))}}

          Map.get(s.lose, op, 0) > 0 ->
            {:lose, %{s | lose: Map.update!(s.lose, op, &(&1 - 1))}}

          true ->
            {:run, s}
        end
      end)

    case mode do
      :drop ->
        {:error, :timeout}

      :lose ->
        _ = run.()
        {:error, :timeout}

      :run ->
        run.()
    end
  end
end
