defmodule Veridian.CalcNodeFieldsTest do
  @moduledoc """
  The completion fields of a stored calculation node (spec 02b ComputationSucceeds,
  ComputationRejects, ComputationCrashes): `completed_at` and `computed_by` on success,
  `failed_at` and `failure_reason` on failure. The reason is the attempt's reason.
  Real calculation store and database.
  """
  use Veridian.DataCase, async: false
  require Ash.Query

  alias Veridian.{Id, CalcStore}
  alias Veridian.CalcStore.Attempts
  alias Veridian.Store.{Attempt, CalcNode}

  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @t0 ~U[2026-12-17 10:00:00.000000Z]
  @env %{
    release: "2026.12",
    build_hash: "build-9",
    julia_version: "1.12.0",
    threads: 4,
    reduction_order: "fixed-1"
  }

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "node-fields-calc-#{n}"))

  defp result(n),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "node-fields-result-#{n}"))

  defp row(c), do: Ash.get!(CalcNode, c.digest)

  defp attempts(c) do
    Attempt
    |> Ash.Query.filter(calc_node_digest == ^c.digest)
    |> Ash.Query.sort(sequence: :asc)
    |> Ash.read!()
  end

  # One pending calculation node, bound to its step.
  defp bind_calc_node(n) do
    step = Ecto.UUID.generate()
    {:ok, :ok} = CalcStore.submit(Ecto.UUID.generate(), %{step => []})
    {:ok, _} = CalcStore.bind_bundle([{step, calc(n), @as_of}])
    calc(n)
  end

  # Dispatches the calculation node with a fresh key and opens its attempt on worker "w1".
  defp computing(n) do
    c = bind_calc_node(n)
    [k] = CalcStore.new_keys(1)
    assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k}])

    assert {:ok, [:opened]} =
             Attempts.open([
               %{
                 calc_id: c,
                 purpose: :computation,
                 key: k,
                 worker: "w1",
                 environment: @env,
                 started_at: @t0
               }
             ])

    {c, k}
  end

  describe "a success" do
    test "sets completed_at, computed_by to the succeeded attempt's key, and no failure fields" do
      {c, k} = computing(:a)

      assert {:ok, [:ok]} = CalcStore.commit_bundle([{:succeeded, c, result(:a), k}])

      node = row(c)
      assert node.status == :complete
      assert %DateTime{} = node.completed_at
      assert node.computed_by == k
      assert node.failure_reason == nil
      assert node.failed_at == nil

      assert [att] = attempts(c)
      assert att.outcome == :succeeded
    end
  end

  describe "a rejection" do
    test "sets failure_reason to the attempt's reason and failed_at, and no completion fields" do
      {c, k} = computing(:b)
      details = %{c => %{reason: "invalid inputs", log_excerpt: "model error"}}

      assert {:ok, [:ok]} = CalcStore.commit_bundle([{:rejected, c, k}], details: details)

      node = row(c)
      assert node.status == :failed
      assert %DateTime{} = node.failed_at
      assert node.failure_reason == "invalid inputs"
      assert node.completed_at == nil
      assert node.computed_by == nil

      assert [att] = attempts(c)
      assert att.outcome == :rejected
      assert att.reason == node.failure_reason
    end
  end
end
