defmodule Veridian.DispatcherTest.FlakyLedger do
  @moduledoc """
  `Veridian.Ledger` with failures on demand. `fail_next/2` makes the next n calls
  of an operation answer `{:error, :ledger_down}` without touching the database.
  Every call is recorded with its arguments, so a test can see what was sent.
  """
  alias Veridian.Ledger

  def start_link, do: Agent.start_link(fn -> %{forced: %{}, calls: []} end, name: __MODULE__)

  @doc "The next n calls of `op` answer `{:error, :ledger_down}`."
  def fail_next(op, n), do: force(op, List.duplicate({:error, :ledger_down}, n))

  @doc "The next n calls of `op` answer `{:error, reason}`, a whole-bundle refusal."
  def refuse_next(op, n, reason), do: force(op, List.duplicate({:error, reason}, n))

  defp force(op, answers) do
    Agent.update(__MODULE__, fn s ->
      %{s | forced: Map.update(s.forced, op, answers, &(&1 ++ answers))}
    end)
  end

  def calls(op) do
    Agent.get(__MODULE__, fn s -> for {^op, args} <- Enum.reverse(s.calls), do: args end)
  end

  def dispatch_each(ids), do: call(:dispatch_each, [ids], fn -> Ledger.dispatch_each(ids) end)

  def recovery_set, do: call(:recovery_set, [], fn -> Ledger.recovery_set() end)

  # Fencing keys and the node read (D-104): passed through, recorded, never forced
  # unless a test asks.
  def new_keys(n), do: call(:new_keys, [n], fn -> Ledger.new_keys(n) end)

  def lookup(calc_id), do: call(:lookup, [calc_id], fn -> Ledger.lookup(calc_id) end)

  def start_ticket(calc_id, purpose, key, at),
    do: Ledger.start_ticket(calc_id, purpose, key, at)

  def clear_start(calc_id, purpose, key), do: Ledger.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: Ledger.clear_recovered_starts()

  def crash_bundle(items, opts),
    do: call(:crash_bundle, [items, opts], fn -> Ledger.crash_bundle(items, opts) end)

  def commit_bundle(items, opts),
    do: call(:commit_bundle, [items, opts], fn -> Ledger.commit_bundle(items, opts) end)

  # The attempt log (D-104): passed through, recorded.
  def open_attempts(assignments),
    do: call(:open_attempts, [assignments], fn -> Ledger.open_attempts(assignments) end)

  # A forced answer is taken first, in order; otherwise the real ledger answers.
  defp call(op, args, real) do
    forced =
      Agent.get_and_update(__MODULE__, fn s ->
        s = %{s | calls: [{op, args} | s.calls]}

        case Map.get(s.forced, op, []) do
          [answer | rest] -> {answer, %{s | forced: Map.put(s.forced, op, rest)}}
          [] -> {nil, s}
        end
      end)

    forced || real.()
  end
end
