defmodule Veridian.CalcStoreFenceTest do
  @moduledoc """
  Fencing keys (D-104): keyed items of the dispatch, commit and crash bundles.
  A committed write stands; a retry with the same key changes nothing and
  answers `{:replayed, _}`; a write whose key is not the calculation node's current one
  answers `{:stale, status}`.
  """
  use Veridian.DataCase, async: false

  alias Veridian.{Id, CalcStore}
  alias Veridian.Store.CalcNode

  @as_of ~U[2026-11-20 00:00:00.000000Z]

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "fence-calc-#{n}"))
  defp result(n), do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "fence-result-#{n}"))

  # One step per name, all in one request, each bound to its calc. Returns the
  # step id of each name.
  defp bind_calc_nodes(names) do
    steps = Map.new(names, &{&1, Ecto.UUID.generate()})
    {:ok, :ok} = CalcStore.submit(Ecto.UUID.generate(), Map.new(steps, fn {_, s} -> {s, []} end))
    {:ok, _} = CalcStore.bind_bundle(Enum.map(names, &{steps[&1], calc(&1), @as_of}))
    steps
  end

  defp row(c), do: Ash.get!(CalcNode, c.digest)

  describe "dispatch {calc_id, key}" do
    test "a replayed dispatch with the same key answers :ok and changes nothing" do
      bind_calc_nodes([:a])
      [k] = CalcStore.new_keys(1)

      assert {:ok, [:ok]} = CalcStore.dispatch_each([{calc(:a), k}])
      assert {:ok, [:ok]} = CalcStore.dispatch_each([{calc(:a), k}])

      row = row(calc(:a))
      assert row.status == :computing
      assert row.attempts == 1
      assert row.dispatch_key == k
    end

    test "a dispatch with another key on a computing calculation node is skipped" do
      bind_calc_nodes([:a])
      [k1, k2] = CalcStore.new_keys(2)

      assert {:ok, [:ok]} = CalcStore.dispatch_each([{calc(:a), k1}])

      assert {:ok, [{:skipped, :calc_node_not_pending}]} =
               CalcStore.dispatch_each([{calc(:a), k2}])

      assert row(calc(:a)).dispatch_key == k1
    end

    test "unkeyed calc_ids still dispatch as before" do
      bind_calc_nodes([:a])
      assert {:ok, [:ok]} = CalcStore.dispatch_each([calc(:a)])
      assert row(calc(:a)).dispatch_key == nil
    end

    test "a non-integer key is a malformed item" do
      bind_calc_nodes([:a])
      assert {:error, :malformed_item} = CalcStore.dispatch_each([{calc(:a), "7"}])
      assert row(calc(:a)).status == :pending
    end
  end

  describe "computation crash" do
    # obligation: rule-success.CrashWriteNotCurrent
    # obligation: rule-failure.ComputationCrashes.2
    test "a replayed crash counts one attempt, also at the last attempt" do
      bind_calc_nodes([:a])
      c = calc(:a)
      # The test environment has max_attempts 2 (config/test.exs): the second
      # attempt is the last one, and its crash fails the calculation node.
      [k1, k2, k3] = CalcStore.new_keys(3)

      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k1}])

      assert {:ok, [:requeue]} =
               CalcStore.crash_bundle([{:computation, c, k1, k2}], requeue: true)

      assert row(c).attempts == 2
      assert row(c).dispatch_key == k2

      # The same write again: committed already, so nothing is counted.
      assert {:ok, [{:replayed, :requeue}]} =
               CalcStore.crash_bundle([{:computation, c, k1, k2}], requeue: true)

      assert row(c).attempts == 2
      assert row(c).status == :computing

      # Last attempt: the crash fails the calculation node. Its retry must not fail it
      # a second time or count again.
      assert {:ok, [:settled]} =
               CalcStore.crash_bundle([{:computation, c, k2, k3}], requeue: true)

      assert %{status: :failed, attempts: 2, dispatch_key: ^k3} = row(c)

      assert {:ok, [{:replayed, :settled}]} =
               CalcStore.crash_bundle([{:computation, c, k2, k3}], requeue: true)

      assert %{status: :failed, attempts: 2} = row(c)
    end

    # obligation: rule-success.CrashWriteNotCurrent
    test "a crash with a key that is not current is stale" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k1, k2, other] = CalcStore.new_keys(3)

      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k1}])

      assert {:ok, [{:stale, :computing}]} =
               CalcStore.crash_bundle([{:computation, c, other, k2}])

      assert row(c).dispatch_key == k1
      assert row(c).status == :computing
    end

    test "a malformed key is a malformed item" do
      bind_calc_nodes([:a])
      c = calc(:a)
      assert {:error, :malformed_item} = CalcStore.crash_bundle([{:computation, c, "x", 2}])
    end
  end

  describe "commit" do
    # obligation: rule-failure.ComputationSucceeds.2
    test "a late success after a replaced key is stale" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k1, k2] = CalcStore.new_keys(2)

      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k1}])
      assert {:ok, [:ok]} = CalcStore.crash_bundle([{:computation, c, k1, k2}])
      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k2}])

      assert {:ok, [{:stale, :computing}]} =
               CalcStore.commit_bundle([{:succeeded, c, result(:a), k1}])

      row = row(c)
      assert row.status == :computing
      assert row.result_digest == nil
    end

    test "a replayed success answers replayed and keeps the result" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k] = CalcStore.new_keys(1)

      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k}])
      assert {:ok, [:ok]} = CalcStore.commit_bundle([{:succeeded, c, result(:a), k}])

      assert {:ok, [{:replayed, :settled}]} =
               CalcStore.commit_bundle([{:succeeded, c, result(:a), k}])

      row = row(c)
      assert row.status == :complete
      assert row.result_digest == result(:a).digest
    end

    test "a replayed rejection answers replayed" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k] = CalcStore.new_keys(1)

      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k}])
      assert {:ok, [:ok]} = CalcStore.commit_bundle([{:rejected, c, k}])
      assert {:ok, [{:replayed, :settled}]} = CalcStore.commit_bundle([{:rejected, c, k}])
      assert row(c).status == :failed
    end

    test "a malformed key in a commit is a malformed item" do
      bind_calc_nodes([:a])
      c = calc(:a)

      assert {:error, :malformed_item} =
               CalcStore.commit_bundle([{:succeeded, c, result(:a), 1.5}])
    end

    test "a mixed bundle: the stale item does not stop the others" do
      bind_calc_nodes([:a, :b])
      a = calc(:a)
      b = calc(:b)
      [ka, kb, wrong] = CalcStore.new_keys(3)

      assert {:ok, [:ok, :ok]} = CalcStore.dispatch_each([{a, ka}, {b, kb}])

      assert {:ok, [:ok, {:stale, :computing}]} =
               CalcStore.commit_bundle([
                 {:succeeded, a, result(:a), ka},
                 {:succeeded, b, result(:b), wrong}
               ])

      assert row(a).status == :complete
      assert row(b).status == :computing
      assert row(b).result_digest == nil
    end
  end

  describe "failure rules (spec 02b)" do
    # obligation: rule-failure.ComputationRejects.2
    test "a rejection with a replaced key changes nothing" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k1, k2] = CalcStore.new_keys(2)

      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k1}])
      assert {:ok, [:ok]} = CalcStore.crash_bundle([{:computation, c, k1, k2}])
      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k2}])
      attempts = row(c).attempts

      assert {:ok, [{:stale, :computing}]} = CalcStore.commit_bundle([{:rejected, c, k1}])

      row = row(c)
      assert row.status == :computing
      assert row.attempts == attempts
      assert row.dispatch_key == k2
    end

    # obligation: rule-failure.ComputationCrashes.1
    test "a crash with the current key on a complete calculation node changes nothing" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k, k2] = CalcStore.new_keys(2)

      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k}])
      assert {:ok, [:ok]} = CalcStore.commit_bundle([{:succeeded, c, result(:a), k}])
      before = row(c)
      assert before.status == :complete

      assert {:ok, [reply]} = CalcStore.crash_bundle([{:computation, c, k, k2}])
      refute reply == :requeue

      row = row(c)
      assert row.status == :complete
      assert row.result_digest == before.result_digest
      assert row.attempts == before.attempts
    end
  end

  describe "recomputation crash" do
    test "a replayed recomputation crash does not count a second attempt" do
      steps = bind_calc_nodes([:a])
      c = calc(:a)
      [k0] = CalcStore.new_keys(1)

      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k0}])
      assert {:ok, [:ok]} = CalcStore.commit_bundle([{:succeeded, c, result(:a), k0}])
      assert {:ok, :ok} = CalcStore.step_done(steps[:a])
      assert {:ok, :ok} = CalcStore.cool(c)
      assert {:ok, :ok} = CalcStore.purge(c)
      assert {:ok, :ok} = CalcStore.rerun(c)

      # The recomputation that starts gets its own key in the same write.
      rk = row(c).remat_key
      assert is_integer(rk) and rk > k0
      [rk2] = CalcStore.new_keys(1)

      assert {:ok, [:ok]} = CalcStore.crash_bundle([{:recomputation, c, rk, rk2}])
      assert %{remat_in_flight: 1, remat_attempts: 2, remat_key: ^rk2} = row(c)

      assert {:ok, [{:replayed, :requeue}]} =
               CalcStore.crash_bundle([{:recomputation, c, rk, rk2}], requeue: true)

      assert %{remat_in_flight: 1, remat_attempts: 2, remat_key: ^rk2} = row(c)
    end
  end

  describe "stale recomputation answer (D-104)" do
    # A complete, purged calculation node whose recomputation is in flight. Returns the key of
    # the replaced (stale) work item.
    defp recomputing_calc_node do
      steps = bind_calc_nodes([:a])
      c = calc(:a)
      [k0] = CalcStore.new_keys(1)
      {:ok, [:ok]} = CalcStore.dispatch_each([{c, k0}])
      {:ok, [:ok]} = CalcStore.commit_bundle([{:succeeded, c, result(:a), k0}])
      {:ok, :ok} = CalcStore.step_done(steps[:a])
      {:ok, :ok} = CalcStore.cool(c)
      {:ok, :ok} = CalcStore.purge(c)
      {:ok, :ok} = CalcStore.rerun(c)
      {c, k0}
    end

    test "a matching hash changes nothing" do
      {c, old} = recomputing_calc_node()
      before = row(c)

      assert {:ok, [{:stale, :complete}]} =
               CalcStore.commit_bundle([{:recomputed, c, result(:a), old}])

      assert %{reproducible: true, remat_in_flight: 1, tier: :purged} = row(c)
      assert row(c).remat_key == before.remat_key
    end

    test "a different hash is a breach and ends the recomputation in flight" do
      {c, old} = recomputing_calc_node()

      assert {:ok, [{:stale, :complete}]} =
               CalcStore.commit_bundle([{:recomputed, c, result(:other), old}])

      assert %{reproducible: false, remat_in_flight: 0, tier: :purged} = row(c)
      assert row(c).result_digest == result(:a).digest
    end
  end

  describe "persistence" do
    test "keys are persisted and read back after reload" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k1, k2] = CalcStore.new_keys(2)

      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k1}])
      assert CalcStore.lookup(c).dispatch_key == k1
      assert {:ok, [:ok]} = CalcStore.crash_bundle([{:computation, c, k1, k2}])
      assert CalcStore.lookup(c).dispatch_key == k2
      assert row(c).dispatch_key == k2
    end

    test "a later unkeyed write does not erase stored keys" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k] = CalcStore.new_keys(1)

      assert {:ok, [:ok]} = CalcStore.dispatch_each([{c, k}])

      # Single-calculation node path: the crash is unkeyed.
      assert {:ok, :ok} = CalcStore.crash(c)
      assert row(c).status == :pending
      assert row(c).dispatch_key == k

      # Bulk path: an unkeyed dispatch.
      assert {:ok, :ok} = CalcStore.dispatch_bundle([c])
      row = row(c)
      assert row.status == :computing
      assert row.dispatch_key == k
      assert CalcStore.lookup(c).dispatch_key == k
    end
  end
end
