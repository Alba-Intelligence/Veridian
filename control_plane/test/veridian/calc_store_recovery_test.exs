defmodule Veridian.CalcStoreRecoveryTest do
  @moduledoc """
  `Veridian.CalcStore.recovery_set/0`: the calculation nodes a restarted dispatcher requeues
  (computing calculation nodes, and calculation nodes with a recomputation in flight). Read only.
  """
  use Veridian.DataCase, async: false

  alias Veridian.{Id, CalcStore}

  @as_of ~U[2026-11-20 00:00:00.000000Z]

  defp calc(tag), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "recovery-#{tag}"))

  defp result(tag),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "recovery-result-#{tag}"))

  # One request with one step per tag, each step bound to the calculation node of its tag.
  # Returns the step ids by tag.
  defp bound(tags) do
    steps = Enum.map(tags, &{&1, Ecto.UUID.generate()})
    {:ok, :ok} = CalcStore.submit(Ecto.UUID.generate(), Map.new(steps, &{elem(&1, 1), []}))

    Enum.each(steps, fn {tag, step} ->
      {:ok, :created} = CalcStore.bind(step, calc(tag), @as_of)
    end)

    Map.new(steps)
  end

  test "empty when no calculation node is computing or recomputing" do
    bound([:a, :b])
    assert CalcStore.recovery_set() == %{computing: [], recomputing: []}
  end

  test "lists exactly the computing calculation nodes; pending, complete and failed calculation nodes are left out" do
    bound([:pending, :computing, :done, :failed])
    {:ok, _} = CalcStore.dispatch(calc(:computing))
    {:ok, _} = CalcStore.dispatch(calc(:done))
    {:ok, _} = CalcStore.succeed(calc(:done), result(:done))
    {:ok, _} = CalcStore.dispatch(calc(:failed))
    {:ok, _} = CalcStore.reject(calc(:failed))

    assert CalcStore.recovery_set() == %{computing: [calc(:computing)], recomputing: []}
  end

  test "lists the calculation nodes with a recomputation in flight, and no computing calculation node as recomputing" do
    steps = bound([:remat, :computing])
    {:ok, _} = CalcStore.dispatch(calc(:remat))
    {:ok, _} = CalcStore.succeed(calc(:remat), result(:remat))
    # The step bound to the calculation node must be done before its payload can be purged.
    {:ok, _} = CalcStore.step_done(steps[:remat])
    {:ok, _} = CalcStore.cool(calc(:remat))
    {:ok, _} = CalcStore.purge(calc(:remat))
    {:ok, _} = CalcStore.rerun(calc(:remat))
    {:ok, _} = CalcStore.dispatch(calc(:computing))

    assert CalcStore.recovery_set() == %{
             computing: [calc(:computing)],
             recomputing: [calc(:remat)]
           }
  end

  test "reads nothing back into the calculation store: attempts and status are unchanged" do
    bound([:a])
    {:ok, _} = CalcStore.dispatch(calc(:a))
    before = CalcStore.snapshot()

    _ = CalcStore.recovery_set()

    assert CalcStore.snapshot() == before
  end
end
