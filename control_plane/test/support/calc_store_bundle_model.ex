defmodule Veridian.CalcStoreBundleModel do
  @moduledoc """
  The pure graph and the calculation store, side by side, for the bundle model tests: the
  random operation generators, the pure and calculation store interpreters, and the outcome
  bookkeeping. Test-only.
  """

  use ExUnitProperties

  alias Veridian.{Graph, Id, CalcStore}

  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @steps 6

  def calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "model-calc-#{n}"))
  def result(n), do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "model-result-#{n}"))

  # Six steps of one request; step i >= 3 waits for step i - 3.
  def plan do
    ids = for _ <- 1..@steps, do: Ecto.UUID.generate()

    prereqs =
      for {id, i} <- Enum.with_index(ids), into: %{} do
        {id, if(i >= 3, do: [Enum.at(ids, i - 3)], else: [])}
      end

    {ids, prereqs}
  end

  # Commit items over calculation node indices. A recomputed answer carries the calculation node's own
  # result half the time (same) and another result otherwise (different).
  def commit_item_gen do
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

  def crash_item_gen do
    cid = StreamData.integer(0..3)

    StreamData.one_of([
      StreamData.map(cid, &{:computation, &1}),
      StreamData.map(cid, &{:recomputation, &1})
    ])
  end

  def op_gen do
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

  # A coherent round: bind some steps, dispatch and complete their calculation nodes, finish
  # the steps. Random operation lists seldom get that far on their own.
  def round_gen do
    step = StreamData.integer(0..(@steps - 1))
    cid = StreamData.integer(0..3)

    StreamData.bind(
      StreamData.list_of(StreamData.tuple({step, cid}), min_length: 1, max_length: 6),
      fn items ->
        cs = items |> Enum.map(&elem(&1, 1)) |> Enum.uniq()
        ss = items |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
        # Other steps then meet the calculation nodes that now exist (memo hits).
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

  # A recomputation round: bind two calculation nodes, dispatch, a mixed commit (one completion
  # and one rejection), finish, cool, purge, then bind again, which starts a
  # recomputation, answered or lost. Steps 0..2 have no prerequisites.
  def recompute_round(c, s, answer) do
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

  def recompute_round_gen do
    StreamData.map(
      StreamData.tuple(
        {StreamData.integer(0..3), StreamData.integer(0..2), StreamData.member_of(@answers)}
      ),
      fn {c, s, answer} -> recompute_round(c, s, answer) end
    )
  end

  # A computation that crashes twice (max_attempts 2): requeued once, then failed
  # at the last attempt. The second dispatch of the same calculation node is refused.
  def crash_round(c, s) do
    [
      {:bind, [{s, c}]},
      {:dispatch_each, [c]},
      {:dispatch_each, [c]},
      {:crash_requeue, [{:computation, c}]},
      {:crash_requeue, [{:computation, c}]}
    ]
  end

  def crash_round_gen do
    StreamData.map(
      StreamData.tuple({StreamData.integer(0..3), StreamData.integer(0..(@steps - 1))}),
      fn {c, s} -> crash_round(c, s) end
    )
  end

  def ops_gen do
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
  # only for commit and crash, whose per-item results the calculation store reports too.
  def pure(g, ids, {:bind, items}),
    do: fold(g, items, fn g, {s, c} -> Graph.bind(g, Enum.at(ids, s), calc(c)) end)

  def pure(g, _ids, {:dispatch, cs}), do: fold(g, cs, fn g, c -> Graph.dispatch(g, calc(c)) end)

  def pure(g, _ids, {:complete, cs}),
    do: fold(g, cs, fn g, c -> Graph.succeed(g, calc(c), result(c)) end)

  def pure(g, ids, {:done, ss}),
    do: fold(g, ss, fn g, s -> Graph.step_done(g, Enum.at(ids, s)) end)

  def pure(g, ids, {:abandon, ss}),
    do: fold(g, ss, fn g, s -> Graph.step_abandon(g, Enum.at(ids, s)) end)

  def pure(g, _ids, {:dispatch_each, cs}),
    do: pure_items(g, Enum.map(cs, &{:dispatch, &1}), &dispatch_step/2)

  def pure(g, _ids, {:commit_requeue, items}), do: pure_items(g, items, &commit_requeue_step/2)
  def pure(g, _ids, {:crash_requeue, items}), do: pure_items(g, items, &crash_requeue_step/2)
  def pure(g, _ids, {:commit, items}), do: pure_items(g, items, &commit_step/2)
  def pure(g, _ids, {:crash, items}), do: pure_items(g, items, &crash_step/2)
  def pure(g, _ids, {:cool, c}), do: single(Graph.cool(g, calc(c)))
  def pure(g, _ids, {:purge, c}), do: single(Graph.purge(g, calc(c)))
  def pure(g, _ids, {:rerun, c}), do: single(Graph.rerun(g, calc(c)))

  def fold(g, items, fun) do
    Enum.reduce_while(items, {:ok, g, :ignored}, fn item, {:ok, g, _} ->
      case fun.(g, item) do
        {:ok, g2} -> {:cont, {:ok, g2, :ignored}}
        {:ok, g2, _} -> {:cont, {:ok, g2, :ignored}}
        {:error, _} = e -> {:halt, e}
      end
    end)
  end

  def single({:ok, g}), do: {:ok, g, :ignored}
  def single({:error, _} = e), do: e

  # Commit and crash: a caller mistake refuses the whole bundle; a refused item
  # changes nothing and is reported as skipped, the others still apply.
  def pure_items(g, items, step) do
    cids = Enum.map(items, &elem(&1, 1))

    cond do
      length(Enum.uniq(cids)) != length(cids) ->
        {:error, :duplicate_calc_node}

      Enum.any?(cids, &(not Map.has_key?(g.calc_nodes, calc(&1)))) ->
        {:error, :unknown_calc_node}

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

  def commit_step(g, {:succeeded, c, r}), do: Graph.succeed(g, calc(c), result(r))
  def commit_step(g, {:rejected, c}), do: Graph.reject(g, calc(c))

  def commit_step(g, {:recomputed, c, r}) do
    calc_node = g.calc_nodes[calc(c)]
    Graph.remat_answer(g, calc(c), result(r) == calc_node.result_hash)
  end

  def commit_step(g, {:recomputation_rejected, c}), do: Graph.remat_crash(g, calc(c))

  def crash_step(g, {:computation, c}), do: Graph.crash(g, calc(c))
  def crash_step(g, {:recomputation, c}), do: Graph.remat_crash(g, calc(c))

  def dispatch_step(g, {:dispatch, c}), do: Graph.dispatch(g, calc(c))

  # The requeue answers, from the basic graph functions: a computation that is
  # pending again after its crash is dispatched at once and answers :requeue.
  def commit_requeue_step(g, {:recomputation_rejected, c}), do: remat_requeue_step(g, c)
  def commit_requeue_step(g, item), do: settled(commit_step(g, item))

  def crash_requeue_step(g, {:computation, c}) do
    with {:ok, g2} <- Graph.crash(g, calc(c)) do
      case g2.calc_nodes[calc(c)].status do
        :pending -> with {:ok, g3} <- Graph.dispatch(g2, calc(c)), do: {:ok, g3, :requeue}
        :failed -> {:ok, g2, :settled}
      end
    end
  end

  def crash_requeue_step(g, {:recomputation, c}), do: remat_requeue_step(g, c)

  # A lost recomputation is retried while its attempts remain (spec 02c); the
  # attempt that reaches the cap ends the cycle. The answer comes from the attempts
  # before the call, not from the state the graph function changed.
  def remat_requeue_step(g, c) do
    retry? = g.calc_nodes[calc(c)].remat_attempts < g.max_attempts

    with {:ok, g2} <- Graph.remat_crash(g, calc(c)),
         do: {:ok, g2, if(retry?, do: :requeue, else: :settled)}
  end

  def settled({:ok, g}), do: {:ok, g, :settled}
  def settled({:error, _} = e), do: e

  def calc_store(ids, {:bind, items}),
    do: CalcStore.bind_bundle(for {s, c} <- items, do: {Enum.at(ids, s), calc(c), @as_of})

  def calc_store(_ids, {:dispatch, cs}), do: CalcStore.dispatch_bundle(Enum.map(cs, &calc/1))

  def calc_store(_ids, {:complete, cs}),
    do: CalcStore.complete_bundle(for c <- cs, do: {calc(c), result(c)})

  def calc_store(ids, {:done, ss}),
    do: CalcStore.step_done_bundle(Enum.map(ss, &Enum.at(ids, &1)))

  def calc_store(ids, {:abandon, ss}),
    do: CalcStore.step_abandon_bundle(Enum.map(ss, &Enum.at(ids, &1)))

  def calc_store(_ids, {:dispatch_each, cs}), do: CalcStore.dispatch_each(Enum.map(cs, &calc/1))

  def calc_store(_ids, {:commit_requeue, items}),
    do: CalcStore.commit_bundle(Enum.map(items, &calc_store_commit_item/1), requeue: true)

  def calc_store(_ids, {:crash_requeue, items}),
    do: CalcStore.crash_bundle(Enum.map(items, &calc_store_crash_item/1), requeue: true)

  def calc_store(_ids, {:commit, items}),
    do: CalcStore.commit_bundle(Enum.map(items, &calc_store_commit_item/1))

  def calc_store(_ids, {:crash, items}),
    do: CalcStore.crash_bundle(Enum.map(items, &calc_store_crash_item/1))

  def calc_store(_ids, {:cool, c}), do: CalcStore.cool(calc(c))
  def calc_store(_ids, {:purge, c}), do: CalcStore.purge(calc(c))
  def calc_store(_ids, {:rerun, c}), do: CalcStore.rerun(calc(c))

  def calc_store_commit_item({:succeeded, c, r}), do: {:succeeded, calc(c), result(r)}
  def calc_store_commit_item({:rejected, c}), do: {:rejected, calc(c)}
  def calc_store_commit_item({:recomputed, c, r}), do: {:recomputed, calc(c), result(r)}
  def calc_store_commit_item({:recomputation_rejected, c}), do: {:recomputation_rejected, calc(c)}

  def calc_store_crash_item({:computation, c}), do: {:computation, calc(c)}
  def calc_store_crash_item({:recomputation, c}), do: {:recomputation, calc(c)}

  def result_op?({kind, _}),
    do: kind in [:commit, :crash, :dispatch_each, :commit_requeue, :crash_requeue]

  # Reaches every outcome on a fresh graph. The recomputation round finishes step 0
  # (calculation node 1, then calculation nodes 1 and 2 are used), which makes step 3 ready (its prerequisite
  # is step 0) for the crash round on calculation node 0. Binding step 3 before step 0 is done is
  # refused (`Veridian.Graph.bind/3` needs ready prerequisites), so the order matters.
  def scenario, do: recompute_round(1, 0, :lost_requeued) ++ crash_round(0, 3)

  def scenario_outcomes(max_attempts) do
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

  # Outcomes one operation produced on the pure graph. The property records them
  # over its runs, so each generator is shown to reach its case.
  def outcomes({:dispatch_each, _}, {:ok, _, results}, _before),
    do: for({:skipped, _} <- results, do: :dispatch_skipped)

  def outcomes({kind, items}, {:ok, after_g, results}, before)
      when kind in [:commit_requeue, :crash_requeue] do
    # Only the recomputation items of this operation can abandon steps.
    cycle_abandoned? = abandoned(after_g) > abandoned(before)

    for {item, answer} <- Enum.zip(items, results),
        outcome <- item_outcomes(item, answer, cycle_abandoned?),
        do: outcome
  end

  def outcomes(_op, _result, _before), do: []

  def item_outcomes({:computation, _}, :requeue, _), do: [:crash_requeued]
  def item_outcomes({:computation, _}, :settled, _), do: [:crash_failed_last_attempt]
  def item_outcomes({:recomputation, _}, :requeue, _), do: [:remat_requeued]
  def item_outcomes({:recomputation_rejected, _}, :requeue, _), do: [:remat_requeued]

  def item_outcomes({kind, _}, :settled, cycle_abandoned?)
      when kind in [:recomputation, :recomputation_rejected] do
    if cycle_abandoned?,
      do: [:remat_cycle_ended, :remat_cycle_abandoned_step],
      else: [:remat_cycle_ended]
  end

  def item_outcomes(_item, _answer, _abandoned?), do: []

  def abandoned(g), do: Enum.count(g.steps, fn {_, s} -> s.status == :abandoned end)

  def steps_of(n) do
    ids = for _ <- 1..n, do: Ecto.UUID.generate()
    {:ok, :ok} = CalcStore.submit(Ecto.UUID.generate(), Map.new(ids, &{&1, []}))
    ids
  end

  # Calculation node 1 complete, then cooled and purged after step s1 finished; step s2 binds
  # it, which starts a recomputation. Returns {s1, s2, s3}.
  def purged_with_three_steps do
    [s1, s2, s3] = steps_of(3)
    {:ok, [:created]} = CalcStore.bind_bundle([{s1, calc(1), @as_of}])
    {:ok, :ok} = CalcStore.dispatch(calc(1))
    {:ok, [:ok]} = CalcStore.commit_bundle([{:succeeded, calc(1), result(1)}])
    {:ok, :ok} = CalcStore.step_done(s1)
    {:ok, :ok} = CalcStore.cool(calc(1))
    {:ok, :ok} = CalcStore.purge(calc(1))
    {:ok, :existing} = CalcStore.bind(s2, calc(1), @as_of)
    {s1, s2, s3}
  end
end
