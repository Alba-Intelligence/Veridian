defmodule Veridian.LedgerBundleModelTest do
  @moduledoc """
  The bundle engine (D-078) against the pure graph. A bundle reads and writes
  whole tables at a time; this checks that it still means exactly "apply the
  graph's step to each item in order, all or nothing": after every random
  bundle operation the database, read back as a graph, equals the pure graph
  folded over the same items, and both accept or refuse the same operations.

  Commit and crash bundles (the recomputation paths included) skip the items
  the graph refuses and report each item's outcome; the per-item results must
  equal the pure side too. The single-node calls cool, purge and rerun are in
  the model as well, so the recomputation paths are reachable.
  """
  use Veridian.DataCase, async: false
  use ExUnitProperties

  import Veridian.LedgerBundleModel

  alias Veridian.{Graph, Ledger}

  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @answers [:same, :different, :rejected, :lost, :lost_requeued]

  test "bundle operations equal the pure graph folded over their items" do
    max_attempts = Application.get_env(:veridian, :max_attempts, 3)

    # Every run starts with the scenario, so its operations are checked against
    # the database in every run; the random operations follow it for variety.
    check all(ops <- StreamData.map(ops_gen(), &(scenario() ++ &1)), max_runs: 80) do
      Ecto.Adapters.SQL.query!(
        Veridian.Repo,
        "TRUNCATE ledger_steps, ledger_requests, ledger_nodes",
        []
      )

      {ids, prereqs} = plan()
      req = Ecto.UUID.generate()
      {:ok, :ok} = Ledger.submit(req, prereqs)
      {:ok, model} = Graph.submit(Graph.new(max_attempts), req, prereqs)

      Enum.reduce(ops, model, fn op, model ->
        expected = pure(model, ids, op)
        actual = ledger(ids, op)

        model2 =
          case {expected, actual} do
            {{:ok, g2, want}, {:ok, got}} ->
              if result_op?(op), do: assert(got == want, "results after #{inspect(op)}")
              g2

            {{:error, _}, {:error, _}} ->
              model

            other ->
              flunk("#{inspect(op)}: pure and ledger disagree: #{inspect(other)}")
          end

        snap = Ledger.snapshot()
        assert snap.requests == model2.requests, "requests after #{inspect(op)}"
        assert snap.steps == model2.steps, "steps after #{inspect(op)}"
        assert snap.nodes == model2.nodes, "nodes after #{inspect(op)}"
        model2
      end)
    end
  end

  # The reachability guarantee, without randomness: the fixed scenario, on fresh
  # graphs with fresh step ids, reaches every outcome the generators are for.
  @outcome_names [
    :dispatch_skipped,
    :crash_requeued,
    :crash_failed_last_attempt,
    :remat_requeued,
    :remat_cycle_ended,
    :remat_cycle_abandoned_step
  ]

  test "the fixed scenario reaches every outcome on a fresh graph, for any step ids" do
    max_attempts = Application.get_env(:veridian, :max_attempts, 3)

    for _ <- 1..20 do
      found = scenario_outcomes(max_attempts)

      for outcome <- @outcome_names do
        assert outcome in found, "a fresh scenario never reaches #{outcome}"
      end
    end
  end

  # The generated rounds must get as far as the answer, or the property says
  # nothing about recomputation. (The last step_done may rightly be refused.)
  test "every recomputation round reaches its answer" do
    for answer <- @answers, c <- 0..3, s <- 0..2 do
      {ids, prereqs} = plan()
      {:ok, g} = Graph.submit(Graph.new(2), :req, prereqs)

      c
      |> recompute_round(s, answer)
      |> Enum.drop(-1)
      |> Enum.reduce(g, fn op, g ->
        assert {:ok, g2, value} = pure(g, ids, op)

        # The mixed commit and the answers apply every item.
        # Requeue answers are :requeue or :settled; none of the items may be skipped.
        if result_op?(op),
          do: assert(Enum.all?(value, &(&1 in [:ok, :requeue, :settled])), inspect({answer, op}))

        g2
      end)
    end
  end

  test "dispatch_each of nothing answers nothing" do
    assert {:ok, []} = Ledger.dispatch_each([])
    assert {:ok, []} = Ledger.commit_bundle([], requeue: true)
    assert {:ok, []} = Ledger.crash_bundle([], requeue: true)
  end

  test "dispatch_each skips the nodes the graph refuses and dispatches the others" do
    [s1, s2] = steps_of(2)

    {:ok, [:created, :created]} =
      Ledger.bind_bundle([{s1, calc(1), @as_of}, {s2, calc(2), @as_of}])

    assert {:ok, [:ok]} = Ledger.dispatch_each([calc(1)])

    assert {:ok, [{:skipped, :node_not_pending}, :ok]} =
             Ledger.dispatch_each([calc(1), calc(2)])

    snap = Ledger.snapshot()
    assert snap.nodes[calc(1)].attempts == 1
    assert snap.nodes[calc(2)].status == :computing
  end

  test "dispatch_each refuses a duplicate, unknown or malformed node and changes nothing" do
    [s1, s2] = steps_of(2)

    {:ok, [:created, :created]} =
      Ledger.bind_bundle([{s1, calc(1), @as_of}, {s2, calc(2), @as_of}])

    before = Ledger.snapshot()

    # The first node is valid and would be dispatched if the bundle went through.
    assert {:error, :duplicate_node} = Ledger.dispatch_each([calc(1), calc(2), calc(1)])
    assert {:error, :unknown_node} = Ledger.dispatch_each([calc(1), calc(99)])
    assert {:error, :malformed_item} = Ledger.dispatch_each([calc(1), result(1)])
    assert Ledger.snapshot() == before
  end

  test "a requeued crash is dispatched again in the same transaction, then settles" do
    [s1] = steps_of(1)
    {:ok, [:created]} = Ledger.bind_bundle([{s1, calc(1), @as_of}])
    {:ok, [:ok]} = Ledger.dispatch_each([calc(1)])

    assert {:ok, [:requeue]} = Ledger.crash_bundle([{:computation, calc(1)}], requeue: true)
    snap = Ledger.snapshot()
    assert snap.nodes[calc(1)].status == :computing
    assert snap.nodes[calc(1)].attempts == 2

    assert {:ok, [:settled]} = Ledger.crash_bundle([{:computation, calc(1)}], requeue: true)
    assert Ledger.snapshot().nodes[calc(1)].status == :failed
  end

  test "an unknown option raises" do
    assert_raise ArgumentError, fn -> Ledger.commit_bundle([], requeu: true) end
    assert_raise ArgumentError, fn -> Ledger.crash_bundle([], bogus: 1) end
    assert_raise ArgumentError, fn -> Ledger.crash_bundle([], requeue: :yes) end
    assert_raise ArgumentError, fn -> Ledger.commit_bundle([], requeue: nil) end

    assert_raise ArgumentError, fn ->
      Ledger.crash_bundle([{:computation, calc(1)}], requeue: true, bogus: 1)
    end
  end

  # Deterministic cases, under the test config (max_attempts 2).

  test "one crashed node is skipped by a commit bundle, the other still completes" do
    [s1, s2] = steps_of(2)

    {:ok, [:created, :created]} =
      Ledger.bind_bundle([{s1, calc(1), @as_of}, {s2, calc(2), @as_of}])

    {:ok, :ok} = Ledger.dispatch_bundle([calc(1), calc(2)])
    {:ok, :ok} = Ledger.crash(calc(1))

    assert {:ok, [{:skipped, :node_not_computing}, :ok]} =
             Ledger.commit_bundle([
               {:succeeded, calc(1), result(1)},
               {:succeeded, calc(2), result(2)}
             ])

    snap = Ledger.snapshot()
    assert snap.nodes[calc(1)].status == :pending
    assert snap.nodes[calc(2)].status == :complete
    assert snap.nodes[calc(2)].result_hash == result(2)
    assert snap.nodes[calc(2)].tier == :hot
  end

  test "an unknown node, a repeated node or a malformed item rolls the whole bundle back" do
    [s1] = steps_of(1)
    {:ok, [:created]} = Ledger.bind_bundle([{s1, calc(1), @as_of}])
    {:ok, :ok} = Ledger.dispatch(calc(1))
    before = Ledger.snapshot()

    assert {:error, :unknown_node} =
             Ledger.commit_bundle([{:succeeded, calc(1), result(1)}, {:rejected, calc(99)}])

    assert {:error, :duplicate_node} =
             Ledger.commit_bundle([{:succeeded, calc(1), result(1)}, {:rejected, calc(1)}])

    assert {:error, :duplicate_node} =
             Ledger.crash_bundle([{:computation, calc(1)}, {:computation, calc(1)}])

    assert {:error, :unknown_node} =
             Ledger.crash_bundle([{:computation, calc(1)}, {:computation, calc(99)}])

    assert {:error, :malformed_item} = Ledger.commit_bundle([{:succeeded, calc(1), calc(1)}])
    assert {:error, :malformed_item} = Ledger.crash_bundle([{:rejected, calc(1)}])

    assert Ledger.snapshot() == before
  end

  test "a lost recomputation at the attempt cap abandons the step waiting for it" do
    {s1, s2, s3} = purged_with_three_steps()

    # First loss: retried while attempts remain.
    assert {:ok, [:ok]} = Ledger.commit_bundle([{:recomputation_rejected, calc(1)}])
    # Second loss: the cap is reached, the cycle ends and s2 is abandoned.
    assert {:ok, [:ok]} = Ledger.crash_bundle([{:recomputation, calc(1)}])

    snap = Ledger.snapshot()
    assert snap.steps[s1].status == :done
    assert snap.steps[s2].status == :abandoned
    assert snap.steps[s3].status == :waiting

    assert snap.nodes[calc(1)] == %{
             status: :complete,
             attempts: 1,
             result_hash: result(1),
             reproducible: true,
             tier: :purged,
             remat_in_flight: 0,
             remat_attempts: 0
           }
  end

  test "a recomputation answered with another hash marks the node irreproducible" do
    purged_with_three_steps()

    assert {:ok, [:ok]} = Ledger.commit_bundle([{:recomputed, calc(1), result(99)}])

    node = Ledger.snapshot().nodes[calc(1)]
    assert node.reproducible == false
    assert node.tier == :purged
    assert node.remat_in_flight == 0
  end
end
