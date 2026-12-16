defmodule Veridian.Obligations02bCalcStoreTest do
  @moduledoc """
  Spec 02b rules enforced by the calculation store (Postgres): attempt opening on
  assignment, the start writes, and the crash fence. Real calculation store and database.
  """
  use Veridian.DataCase, async: false
  require Ash.Query

  alias Veridian.{Id, CalcStore}
  alias Veridian.CalcStore.Attempts
  alias Veridian.Store.Attempt

  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @at ~U[2026-11-20 10:00:00.000000Z]
  @t0 ~U[2026-12-08 10:00:00.000000Z]
  @env %{
    release: "2026.12",
    build_hash: "build-7",
    julia_version: "1.12.0",
    threads: 4,
    reduction_order: "fixed-1"
  }

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "obl02b-calc-#{n}"))

  defp row(c), do: Ash.get!(Veridian.Store.CalcNode, c.digest)

  # One step per name, all in one request, each bound to its calc.
  defp bind_calc_nodes(names) do
    steps = Map.new(names, &{&1, Ecto.UUID.generate()})
    {:ok, :ok} = CalcStore.submit(Ecto.UUID.generate(), Map.new(steps, fn {_, s} -> {s, []} end))
    {:ok, _} = CalcStore.bind_bundle(Enum.map(names, &{steps[&1], calc(&1), @as_of}))
    steps
  end

  defp work_item(c, key, worker) do
    %{
      calc_id: c,
      purpose: :computation,
      key: key,
      worker: worker,
      environment: @env,
      started_at: @t0
    }
  end

  defp attempts(c) do
    Attempt
    |> Ash.Query.filter(calc_node_digest == ^c.digest)
    |> Ash.Query.sort(sequence: :asc)
    |> Ash.read!()
  end

  # A calculation node computing with key k1, crashed once so that it is pending with
  # key k2. Returns {c, k1, k2}.
  defp pending_after_crash(n) do
    bind_calc_nodes([n])
    c = calc(n)
    [k1, k2] = CalcStore.new_keys(2)
    assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k1}])
    assert {:ok, [:ok]} = CalcStore.crash_bundle([{:computation, c, k1, k2}])
    assert %{status: :pending, dispatch_key: ^k2} = row(c)
    {c, k1, k2}
  end

  describe "assignment opens an attempt (02b ComputationStartsOnWorker)" do
    # obligation: rule-failure.ComputationStartsOnWorker.1
    test "an assignment to a calculation node that is not computing opens nothing" do
      {c, _k1, k2} = pending_after_crash(:a)

      assert {:ok, [:stale]} = Attempts.open([work_item(c, k2, "h1/1")])
      assert attempts(c) == []
      assert row(c).status == :pending
    end

    # obligation: rule-entity-creation.ComputationStartsOnWorker.1
    test "the attempt carries started_at, environment, purpose and key of the assignment" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k1] = CalcStore.new_keys(1)
      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k1}])

      assert {:ok, [:opened]} = Attempts.open([work_item(c, k1, "h1/1")])

      assert [a] = attempts(c)
      assert DateTime.compare(a.started_at, @t0) == :eq
      assert a.release == "2026.12"
      assert a.build_hash == "build-7"
      assert a.julia_version == "1.12.0"
      assert a.threads == 4
      assert a.reduction_order == "fixed-1"
      assert a.purpose == :computation
      assert a.key == k1
      assert a.outcome == :running
    end
  end

  describe "start writes (02b ComputationStartsRunning)" do
    # obligation: rule-failure.ComputationStartsRunning.1
    test "a start on a calculation node that is not computing changes nothing" do
      {c, _k1, k2} = pending_after_crash(:a)

      # Pending node, its current key: the start is refused because the node is not computing.
      assert {:ok, 0} = CalcStore.start_work_item(c, :computation, k2, @at)
      assert row(c).dispatched_at == nil

      # A complete node, its key: refused too.
      [k3] = CalcStore.new_keys(1)
      bind_calc_nodes([:b])
      cb = calc(:b)
      assert {:ok, [:ok]} = CalcStore.dispatch_each([{cb, k3}])
      assert {:ok, [:ok]} = CalcStore.commit_bundle([{:succeeded, cb, result(:b), k3}])
      assert row(cb).status == :complete

      assert {:ok, 0} = CalcStore.start_work_item(cb, :computation, k3, @at)
      assert row(cb).dispatched_at == nil
    end

    # obligation: rule-failure.ComputationStartsRunning.2
    test "a start of a replaced work item (old key) leaves dispatched_at nil" do
      {c, k1, k2} = pending_after_crash(:a)
      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k2}])
      assert row(c).status == :computing

      assert {:ok, 0} = CalcStore.start_work_item(c, :computation, k1, @at)
      assert row(c).dispatched_at == nil

      assert {:ok, 1} = CalcStore.start_work_item(c, :computation, k2, @at)
      assert row(c).dispatched_at == @at
    end
  end

  describe "crash fence (02b CrashWriteNotCurrent)" do
    # obligation: rule-failure.CrashWriteNotCurrent.1
    # The current key on a computing node is not the stale or replayed case: the crash
    # applies, the calculation node moves to the next key and is pending.
    test "a crash with the current key on a computing calculation node is applied, not answered stale" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k1, k2] = CalcStore.new_keys(2)
      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k1}])
      attempts_before = row(c).attempts

      assert {:ok, [:ok]} = CalcStore.crash_bundle([{:computation, c, k1, k2}])

      assert %{status: :pending, dispatch_key: ^k2, attempts: ^attempts_before} = row(c)
    end
  end

  defp result(n), do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "obl02b-result-#{n}"))
end
