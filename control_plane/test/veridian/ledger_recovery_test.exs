defmodule Veridian.LedgerRecoveryTest do
  @moduledoc """
  `Veridian.Ledger.recovery_set/0`: the nodes a restarted dispatcher requeues
  (computing nodes, and nodes with a recomputation in flight). Read only.
  """
  use Veridian.DataCase, async: false

  alias Veridian.{Id, Ledger}

  @as_of ~U[2026-11-20 00:00:00.000000Z]

  defp calc(tag), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "recovery-#{tag}"))

  defp result(tag),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "recovery-result-#{tag}"))

  # One request with one step per tag, each step bound to the node of its tag.
  # Returns the step ids by tag.
  defp bound(tags) do
    steps = Enum.map(tags, &{&1, Ecto.UUID.generate()})
    {:ok, :ok} = Ledger.submit(Ecto.UUID.generate(), Map.new(steps, &{elem(&1, 1), []}))
    Enum.each(steps, fn {tag, step} -> {:ok, :created} = Ledger.bind(step, calc(tag), @as_of) end)
    Map.new(steps)
  end

  test "empty when no node is computing or recomputing" do
    bound([:a, :b])
    assert Ledger.recovery_set() == %{computing: [], recomputing: []}
  end

  test "lists exactly the computing nodes; pending, complete and failed nodes are left out" do
    bound([:pending, :computing, :done, :failed])
    {:ok, _} = Ledger.dispatch(calc(:computing))
    {:ok, _} = Ledger.dispatch(calc(:done))
    {:ok, _} = Ledger.succeed(calc(:done), result(:done))
    {:ok, _} = Ledger.dispatch(calc(:failed))
    {:ok, _} = Ledger.reject(calc(:failed))

    assert Ledger.recovery_set() == %{computing: [calc(:computing)], recomputing: []}
  end

  test "lists the nodes with a recomputation in flight, and no computing node as recomputing" do
    steps = bound([:remat, :computing])
    {:ok, _} = Ledger.dispatch(calc(:remat))
    {:ok, _} = Ledger.succeed(calc(:remat), result(:remat))
    # The step bound to the node must be done before its payload can be purged.
    {:ok, _} = Ledger.step_done(steps[:remat])
    {:ok, _} = Ledger.cool(calc(:remat))
    {:ok, _} = Ledger.purge(calc(:remat))
    {:ok, _} = Ledger.rerun(calc(:remat))
    {:ok, _} = Ledger.dispatch(calc(:computing))

    assert Ledger.recovery_set() == %{computing: [calc(:computing)], recomputing: [calc(:remat)]}
  end

  test "reads nothing back into the ledger: attempts and status are unchanged" do
    bound([:a])
    {:ok, _} = Ledger.dispatch(calc(:a))
    before = Ledger.snapshot()

    _ = Ledger.recovery_set()

    assert Ledger.snapshot() == before
  end
end
