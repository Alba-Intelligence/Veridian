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

  alias Veridian.{Graph, Id, Ledger}

  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @steps 6

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "model-calc-#{n}"))
  defp result(n), do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "model-result-#{n}"))

  # Six steps of one request; step i >= 3 waits for step i - 3.
  defp plan do
    ids = for _ <- 1..@steps, do: Ecto.UUID.generate()

    prereqs =
      for {id, i} <- Enum.with_index(ids), into: %{} do
        {id, if(i >= 3, do: [Enum.at(ids, i - 3)], else: [])}
      end

    {ids, prereqs}
  end

  # Commit items over node indices. A recomputed answer carries the node's own
  # result half the time (same) and another result otherwise (different).
  defp commit_item_gen do
    cid = StreamData.integer(0..3)

    StreamData.one_of([
      StreamData.map(cid, &{:succeeded, &1, &1}),
      StreamData.map(cid, &{:rejected, &1}),
      StreamData.map(StreamData.tuple({cid, StreamData.boolean()}), fn {c, same?} ->
        {:recomputed, c, if(same?, do: c, else: c + 10)}
      end),
      StreamData.map(cid, &{:recomputation_rejected, &1})
    ])
  end

  defp crash_item_gen do
    cid = StreamData.integer(0..3)

    StreamData.one_of([
      StreamData.map(cid, &{:computation, &1}),
      StreamData.map(cid, &{:recomputation, &1})
    ])
  end

  defp op_gen do
    step = StreamData.integer(0..(@steps - 1))
    cid = StreamData.integer(0..3)
    some = fn g -> StreamData.list_of(g, max_length: 4) end

    StreamData.one_of([
      StreamData.tuple({StreamData.constant(:bind), some.(StreamData.tuple({step, cid}))}),
      StreamData.tuple({StreamData.constant(:dispatch), some.(cid)}),
      StreamData.tuple({StreamData.constant(:complete), some.(cid)}),
      StreamData.tuple({StreamData.constant(:done), some.(step)}),
      StreamData.tuple({StreamData.constant(:abandon), some.(step)}),
      StreamData.tuple({StreamData.constant(:commit), some.(commit_item_gen())}),
      StreamData.tuple({StreamData.constant(:crash), some.(crash_item_gen())}),
      StreamData.tuple({StreamData.constant(:cool), cid}),
      StreamData.tuple({StreamData.constant(:purge), cid}),
      StreamData.tuple({StreamData.constant(:rerun), cid}),
      StreamData.tuple({StreamData.constant(:dispatch_each), some.(cid)}),
      StreamData.tuple({StreamData.constant(:commit_requeue), some.(commit_item_gen())}),
      StreamData.tuple({StreamData.constant(:crash_requeue), some.(crash_item_gen())})
    ])
  end

  # A coherent round: bind some steps, dispatch and complete their nodes, finish
  # the steps. Random operation lists seldom get that far on their own.
  defp round_gen do
    step = StreamData.integer(0..(@steps - 1))
    cid = StreamData.integer(0..3)

    StreamData.bind(
      StreamData.list_of(StreamData.tuple({step, cid}), min_length: 1, max_length: 6),
      fn items ->
        cs = items |> Enum.map(&elem(&1, 1)) |> Enum.uniq()
        ss = items |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
        # Other steps then meet the nodes that now exist (memo hits).
        again = for {s, c} <- items, do: {rem(s + 1, @steps), c}

        StreamData.constant([
          {:bind, items},
          {:dispatch, cs},
          {:complete, cs},
          {:done, ss},
          {:bind, again},
          {:done, Enum.map(again, &elem(&1, 0))}
        ])
      end
    )
  end

  @answers [:same, :different, :rejected, :lost, :lost_requeued]

  # A recomputation round: bind two nodes, dispatch, a mixed commit (one completion
  # and one rejection), finish, cool, purge, then bind again, which starts a
  # recomputation, answered or lost. Steps 0..2 have no prerequisites.
  defp recompute_round(c, s, answer) do
    other = rem(c + 1, 4)
    s2 = rem(s + 1, 3)
    s3 = rem(s + 2, 3)

    answer_ops =
      case answer do
        :same ->
          [{:commit, [{:recomputed, c, c}]}]

        :different ->
          [{:commit, [{:recomputed, c, c + 10}]}]

        :rejected ->
          [{:commit, [{:recomputation_rejected, c}]}]

        :lost ->
          [{:crash, [{:recomputation, c}]}, {:crash, [{:recomputation, c}]}]

        :lost_requeued ->
          [{:crash_requeue, [{:recomputation, c}]}, {:crash_requeue, [{:recomputation, c}]}]
      end

    [
      {:bind, [{s, c}, {s3, other}]},
      {:dispatch, [c, other]},
      {:commit, [{:succeeded, c, c}, {:rejected, other}]},
      {:done, [s]},
      {:cool, c},
      {:purge, c},
      {:bind, [{s2, c}]}
    ] ++ answer_ops ++ [{:done, [s2]}]
  end

  defp recompute_round_gen do
    StreamData.map(
      StreamData.tuple(
        {StreamData.integer(0..3), StreamData.integer(0..2), StreamData.member_of(@answers)}
      ),
      fn {c, s, answer} -> recompute_round(c, s, answer) end
    )
  end

  # A computation that crashes twice (max_attempts 2): requeued once, then failed
  # at the last attempt. The second dispatch of the same node is refused.
  defp crash_round(c, s) do
    [
      {:bind, [{s, c}]},
      {:dispatch_each, [c]},
      {:dispatch_each, [c]},
      {:crash_requeue, [{:computation, c}]},
      {:crash_requeue, [{:computation, c}]}
    ]
  end

  defp crash_round_gen do
    StreamData.map(
      StreamData.tuple({StreamData.integer(0..3), StreamData.integer(0..(@steps - 1))}),
      fn {c, s} -> crash_round(c, s) end
    )
  end

  defp ops_gen do
    StreamData.one_of([
      StreamData.list_of(op_gen(), max_length: 10),
      StreamData.map(StreamData.list_of(round_gen(), max_length: 3), &Enum.concat/1),
      StreamData.map(
        StreamData.list_of(recompute_round_gen(), min_length: 1, max_length: 3),
        &Enum.concat/1
      ),
      StreamData.map(
        StreamData.list_of(crash_round_gen(), min_length: 1, max_length: 3),
        &Enum.concat/1
      )
    ])
  end

  # The same operation on the pure graph: every item in order, or nothing. Each
  # clause returns {:ok, graph, value} or {:error, reason}; the value is compared
  # only for commit and crash, whose per-item results the ledger reports too.
  defp pure(g, ids, {:bind, items}),
    do: fold(g, items, fn g, {s, c} -> Graph.bind(g, Enum.at(ids, s), calc(c)) end)

  defp pure(g, _ids, {:dispatch, cs}), do: fold(g, cs, fn g, c -> Graph.dispatch(g, calc(c)) end)

  defp pure(g, _ids, {:complete, cs}),
    do: fold(g, cs, fn g, c -> Graph.succeed(g, calc(c), result(c)) end)

  defp pure(g, ids, {:done, ss}),
    do: fold(g, ss, fn g, s -> Graph.step_done(g, Enum.at(ids, s)) end)

  defp pure(g, ids, {:abandon, ss}),
    do: fold(g, ss, fn g, s -> Graph.step_abandon(g, Enum.at(ids, s)) end)

  defp pure(g, _ids, {:dispatch_each, cs}),
    do: pure_items(g, Enum.map(cs, &{:dispatch, &1}), &dispatch_step/2)

  defp pure(g, _ids, {:commit_requeue, items}), do: pure_items(g, items, &commit_requeue_step/2)
  defp pure(g, _ids, {:crash_requeue, items}), do: pure_items(g, items, &crash_requeue_step/2)
  defp pure(g, _ids, {:commit, items}), do: pure_items(g, items, &commit_step/2)
  defp pure(g, _ids, {:crash, items}), do: pure_items(g, items, &crash_step/2)
  defp pure(g, _ids, {:cool, c}), do: single(Graph.cool(g, calc(c)))
  defp pure(g, _ids, {:purge, c}), do: single(Graph.purge(g, calc(c)))
  defp pure(g, _ids, {:rerun, c}), do: single(Graph.rerun(g, calc(c)))

  defp fold(g, items, fun) do
    Enum.reduce_while(items, {:ok, g, :ignored}, fn item, {:ok, g, _} ->
      case fun.(g, item) do
        {:ok, g2} -> {:cont, {:ok, g2, :ignored}}
        {:ok, g2, _} -> {:cont, {:ok, g2, :ignored}}
        {:error, _} = e -> {:halt, e}
      end
    end)
  end

  defp single({:ok, g}), do: {:ok, g, :ignored}
  defp single({:error, _} = e), do: e

  # Commit and crash: a caller mistake refuses the whole bundle; a refused item
  # changes nothing and is reported as skipped, the others still apply.
  defp pure_items(g, items, step) do
    cids = Enum.map(items, &elem(&1, 1))

    cond do
      length(Enum.uniq(cids)) != length(cids) ->
        {:error, :duplicate_node}

      Enum.any?(cids, &(not Map.has_key?(g.nodes, calc(&1)))) ->
        {:error, :unknown_node}

      true ->
        {g2, results} =
          Enum.reduce(items, {g, []}, fn item, {acc, results} ->
            case step.(acc, item) do
              {:ok, next} -> {next, [:ok | results]}
              {:ok, next, answer} -> {next, [answer | results]}
              {:error, reason} -> {acc, [{:skipped, reason} | results]}
            end
          end)

        {:ok, g2, Enum.reverse(results)}
    end
  end

  defp commit_step(g, {:succeeded, c, r}), do: Graph.succeed(g, calc(c), result(r))
  defp commit_step(g, {:rejected, c}), do: Graph.reject(g, calc(c))

  defp commit_step(g, {:recomputed, c, r}) do
    node = g.nodes[calc(c)]
    Graph.remat_answer(g, calc(c), result(r) == node.result_hash)
  end

  defp commit_step(g, {:recomputation_rejected, c}), do: Graph.remat_crash(g, calc(c))

  defp crash_step(g, {:computation, c}), do: Graph.crash(g, calc(c))
  defp crash_step(g, {:recomputation, c}), do: Graph.remat_crash(g, calc(c))

  defp dispatch_step(g, {:dispatch, c}), do: Graph.dispatch(g, calc(c))

  # The requeue answers, from the basic graph functions: a computation that is
  # pending again after its crash is dispatched at once and answers :requeue.
  defp commit_requeue_step(g, {:recomputation_rejected, c}), do: remat_requeue_step(g, c)
  defp commit_requeue_step(g, item), do: settled(commit_step(g, item))

  defp crash_requeue_step(g, {:computation, c}) do
    with {:ok, g2} <- Graph.crash(g, calc(c)) do
      case g2.nodes[calc(c)].status do
        :pending -> with {:ok, g3} <- Graph.dispatch(g2, calc(c)), do: {:ok, g3, :requeue}
        :failed -> {:ok, g2, :settled}
      end
    end
  end

  defp crash_requeue_step(g, {:recomputation, c}), do: remat_requeue_step(g, c)

  # A lost recomputation is retried while its attempts remain (spec 02c); the
  # attempt that reaches the cap ends the cycle. The answer comes from the attempts
  # before the call, not from the state the graph function changed.
  defp remat_requeue_step(g, c) do
    retry? = g.nodes[calc(c)].remat_attempts < g.max_attempts

    with {:ok, g2} <- Graph.remat_crash(g, calc(c)),
         do: {:ok, g2, if(retry?, do: :requeue, else: :settled)}
  end

  defp settled({:ok, g}), do: {:ok, g, :settled}
  defp settled({:error, _} = e), do: e

  defp ledger(ids, {:bind, items}),
    do: Ledger.bind_bundle(for {s, c} <- items, do: {Enum.at(ids, s), calc(c), @as_of})

  defp ledger(_ids, {:dispatch, cs}), do: Ledger.dispatch_bundle(Enum.map(cs, &calc/1))

  defp ledger(_ids, {:complete, cs}),
    do: Ledger.complete_bundle(for c <- cs, do: {calc(c), result(c)})

  defp ledger(ids, {:done, ss}), do: Ledger.step_done_bundle(Enum.map(ss, &Enum.at(ids, &1)))

  defp ledger(ids, {:abandon, ss}),
    do: Ledger.step_abandon_bundle(Enum.map(ss, &Enum.at(ids, &1)))

  defp ledger(_ids, {:dispatch_each, cs}), do: Ledger.dispatch_each(Enum.map(cs, &calc/1))

  defp ledger(_ids, {:commit_requeue, items}),
    do: Ledger.commit_bundle(Enum.map(items, &ledger_commit_item/1), requeue: true)

  defp ledger(_ids, {:crash_requeue, items}),
    do: Ledger.crash_bundle(Enum.map(items, &ledger_crash_item/1), requeue: true)

  defp ledger(_ids, {:commit, items}),
    do: Ledger.commit_bundle(Enum.map(items, &ledger_commit_item/1))

  defp ledger(_ids, {:crash, items}),
    do: Ledger.crash_bundle(Enum.map(items, &ledger_crash_item/1))

  defp ledger(_ids, {:cool, c}), do: Ledger.cool(calc(c))
  defp ledger(_ids, {:purge, c}), do: Ledger.purge(calc(c))
  defp ledger(_ids, {:rerun, c}), do: Ledger.rerun(calc(c))

  defp ledger_commit_item({:succeeded, c, r}), do: {:succeeded, calc(c), result(r)}
  defp ledger_commit_item({:rejected, c}), do: {:rejected, calc(c)}
  defp ledger_commit_item({:recomputed, c, r}), do: {:recomputed, calc(c), result(r)}
  defp ledger_commit_item({:recomputation_rejected, c}), do: {:recomputation_rejected, calc(c)}

  defp ledger_crash_item({:computation, c}), do: {:computation, calc(c)}
  defp ledger_crash_item({:recomputation, c}), do: {:recomputation, calc(c)}

  defp result_op?({kind, _}),
    do: kind in [:commit, :crash, :dispatch_each, :commit_requeue, :crash_requeue]

  # Reaches every outcome on a fresh graph. The recomputation round finishes step 0
  # (node 1, then nodes 1 and 2 are used), which makes step 3 ready (its prerequisite
  # is step 0) for the crash round on node 0. Binding step 3 before step 0 is done is
  # refused (`Veridian.Graph.bind/3` needs ready prerequisites), so the order matters.
  defp scenario, do: recompute_round(1, 0, :lost_requeued) ++ crash_round(0, 3)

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

  defp scenario_outcomes(max_attempts) do
    {ids, prereqs} = plan()
    {:ok, model} = Graph.submit(Graph.new(max_attempts), :req, prereqs)

    {_, found} =
      Enum.reduce(scenario(), {model, MapSet.new()}, fn op, {model, found} ->
        result = pure(model, ids, op)
        found = Enum.into(outcomes(op, result, model), found)

        case result do
          {:ok, g2, _} -> {g2, found}
          {:error, _} -> {model, found}
        end
      end)

    found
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

  # Outcomes one operation produced on the pure graph. The property records them
  # over its runs, so each generator is shown to reach its case.
  defp outcomes({:dispatch_each, _}, {:ok, _, results}, _before),
    do: for({:skipped, _} <- results, do: :dispatch_skipped)

  defp outcomes({kind, items}, {:ok, after_g, results}, before)
       when kind in [:commit_requeue, :crash_requeue] do
    # Only the recomputation items of this operation can abandon steps.
    cycle_abandoned? = abandoned(after_g) > abandoned(before)

    for {item, answer} <- Enum.zip(items, results),
        outcome <- item_outcomes(item, answer, cycle_abandoned?),
        do: outcome
  end

  defp outcomes(_op, _result, _before), do: []

  defp item_outcomes({:computation, _}, :requeue, _), do: [:crash_requeued]
  defp item_outcomes({:computation, _}, :settled, _), do: [:crash_failed_last_attempt]
  defp item_outcomes({:recomputation, _}, :requeue, _), do: [:remat_requeued]
  defp item_outcomes({:recomputation_rejected, _}, :requeue, _), do: [:remat_requeued]

  defp item_outcomes({kind, _}, :settled, cycle_abandoned?)
       when kind in [:recomputation, :recomputation_rejected] do
    if cycle_abandoned?,
      do: [:remat_cycle_ended, :remat_cycle_abandoned_step],
      else: [:remat_cycle_ended]
  end

  defp item_outcomes(_item, _answer, _abandoned?), do: []

  defp abandoned(g), do: Enum.count(g.steps, fn {_, s} -> s.status == :abandoned end)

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

  defp steps_of(n) do
    ids = for _ <- 1..n, do: Ecto.UUID.generate()
    {:ok, :ok} = Ledger.submit(Ecto.UUID.generate(), Map.new(ids, &{&1, []}))
    ids
  end

  # Node 1 complete, then cooled and purged after step s1 finished; step s2 binds
  # it, which starts a recomputation. Returns {s1, s2, s3}.
  defp purged_with_three_steps do
    [s1, s2, s3] = steps_of(3)
    {:ok, [:created]} = Ledger.bind_bundle([{s1, calc(1), @as_of}])
    {:ok, :ok} = Ledger.dispatch(calc(1))
    {:ok, [:ok]} = Ledger.commit_bundle([{:succeeded, calc(1), result(1)}])
    {:ok, :ok} = Ledger.step_done(s1)
    {:ok, :ok} = Ledger.cool(calc(1))
    {:ok, :ok} = Ledger.purge(calc(1))
    {:ok, :existing} = Ledger.bind(s2, calc(1), @as_of)
    {s1, s2, s3}
  end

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
