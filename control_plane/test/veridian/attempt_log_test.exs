defmodule Veridian.AttemptLogTest do
  @moduledoc """
  The ComputationAttempt log (D-104; specs 02b, 02c, 02d). Opening an attempt
  when a work item is assigned, closing it inside the keyed commit and crash
  transactions, and the bounded log excerpt. Unkeyed writes change no attempt.
  """
  use Veridian.DataCase, async: false
  require Ash.Query

  alias Veridian.{Id, CalcStore, Repo}
  alias Veridian.CalcStore.Attempts
  alias Veridian.Store.Attempt

  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @t0 ~U[2026-12-08 10:00:00.000000Z]
  @env %{
    release: "2026.12",
    build_hash: "build-7",
    julia_version: "1.12.0",
    threads: 4,
    reduction_order: "fixed-1"
  }

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "attempt-calc-#{n}"))
  defp result(n), do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "attempt-result-#{n}"))

  # One step per name, all in one request, each bound to its calc.
  defp bind_calc_nodes(names) do
    steps = Map.new(names, &{&1, Ecto.UUID.generate()})
    {:ok, :ok} = CalcStore.submit(Ecto.UUID.generate(), Map.new(steps, fn {_, s} -> {s, []} end))
    {:ok, _} = CalcStore.bind_bundle(Enum.map(names, &{steps[&1], calc(&1), @as_of}))
    steps
  end

  defp work_item(c, purpose, key, worker) do
    %{calc_id: c, purpose: purpose, key: key, worker: worker, environment: @env, started_at: @t0}
  end

  defp attempts(c) do
    Attempt
    |> Ash.Query.filter(calc_node_digest == ^c.digest)
    |> Ash.Query.sort(sequence: :asc)
    |> Ash.read!()
  end

  # A complete, purged calculation node whose recomputation is in flight. Returns the calculation node,
  # its computation key and the recomputation key.
  defp recomputing_calc_node do
    steps = bind_calc_nodes([:a])
    c = calc(:a)
    [k0] = CalcStore.new_keys(1)
    {:ok, [:ok]} = CalcStore.dispatch_each([{c, k0}])
    {:ok, [:opened]} = Attempts.open([work_item(c, :computation, k0, "h1/1")])
    {:ok, [:ok]} = CalcStore.commit_bundle([{:succeeded, c, result(:a), k0}])
    {:ok, :ok} = CalcStore.step_done(steps[:a])
    {:ok, :ok} = CalcStore.cool(c)
    {:ok, :ok} = CalcStore.purge(c)
    {:ok, :ok} = CalcStore.rerun(c)
    {c, k0, Ash.get!(Veridian.Store.CalcNode, c.digest).remat_key}
  end

  # A computing calculation node with a current work item `k1`, and its opened attempt.
  defp computing_calc_node(worker \\ "h1/1") do
    bind_calc_nodes([:a])
    c = calc(:a)
    [k1] = CalcStore.new_keys(1)
    {:ok, [:ok]} = CalcStore.dispatch_each([{c, k1}])
    {:ok, [:opened]} = Attempts.open([work_item(c, :computation, k1, worker)])
    {c, k1}
  end

  defp raw_insert(c, sequence, key, worker) do
    Repo.insert_all("calc_attempts", [
      %{
        id: Ecto.UUID.bingenerate(),
        calc_node_digest: c.digest,
        sequence: sequence,
        purpose: "computation",
        key: key,
        worker: worker,
        release: "r",
        build_hash: "b",
        julia_version: "j",
        threads: 1,
        reduction_order: "o",
        started_at: @t0,
        ended_at: nil,
        outcome: "running",
        result_hash: nil,
        reason: nil,
        log_excerpt: nil
      }
    ])
  end

  describe "opening attempts" do
    # obligation: rule-success.ComputationStartsOnWorker
    test "a current computation work item opens one running attempt" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k1] = CalcStore.new_keys(1)
      {:ok, [:ok]} = CalcStore.dispatch_each([{c, k1}])

      assert {:ok, [:opened]} = Attempts.open([work_item(c, :computation, k1, "h1/1")])

      assert [a] = attempts(c)
      assert a.sequence == 0
      assert a.purpose == :computation
      assert a.key == k1
      assert a.worker == "h1/1"
      assert a.outcome == :running
      assert a.ended_at == nil
      assert DateTime.compare(a.started_at, @t0) == :eq
      assert a.release == "2026.12"
      assert a.build_hash == "build-7"
      assert a.julia_version == "1.12.0"
      assert a.threads == 4
      assert a.reduction_order == "fixed-1"
    end

    test "the same work item on the same worker again is a replay and inserts nothing" do
      {c, k1} = computing_calc_node("h1/1")

      assert {:ok, [:replayed]} = Attempts.open([work_item(c, :computation, k1, "h1/1")])

      assert [%{outcome: :running, sequence: 0}] = attempts(c)
    end

    test "a new worker for the same work item closes the earlier attempt as requeued" do
      {c, k1} = computing_calc_node("h1/1")

      assert {:ok, [:opened]} = Attempts.open([work_item(c, :computation, k1, "h1/2")])

      assert [first, second] = attempts(c)
      assert first.outcome == :crashed
      assert first.reason == "requeued"
      assert %DateTime{} = first.ended_at
      assert second.sequence == 1
      assert second.worker == "h1/2"
      assert second.outcome == :running
    end

    # obligation: rule-failure.ComputationStartsOnWorker.2
    test "a work item whose key is not current opens nothing" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k0, k1] = CalcStore.new_keys(2)
      {:ok, [:ok]} = CalcStore.dispatch_each([{c, k1}])

      assert {:ok, [:stale]} = Attempts.open([work_item(c, :computation, k0, "h1/1")])
      assert attempts(c) == []
    end

    test "a recomputation work item opens when its remat_key is current, and not otherwise" do
      {c, old_key, rk} = recomputing_calc_node()

      assert {:ok, [:stale]} = Attempts.open([work_item(c, :recomputation, old_key, "h2/1")])
      assert [%{purpose: :computation, outcome: :succeeded}] = attempts(c)

      assert {:ok, [:opened]} = Attempts.open([work_item(c, :recomputation, rk, "h2/1")])
      assert [first, second] = attempts(c)
      assert first.purpose == :computation
      assert second.purpose == :recomputation
      assert second.key == rk
      assert second.outcome == :running
    end

    test "several work items open in one call" do
      bind_calc_nodes([:a, :b])
      [ca, cb] = [calc(:a), calc(:b)]
      [ka, kb] = CalcStore.new_keys(2)
      {:ok, [:ok, :ok]} = CalcStore.dispatch_each([{ca, ka}, {cb, kb}])

      assert {:ok, [:opened, :opened]} =
               Attempts.open([
                 work_item(ca, :computation, ka, "h1/1"),
                 work_item(cb, :computation, kb, "h1/2")
               ])

      assert [%{outcome: :running}] = attempts(ca)
      assert [%{outcome: :running}] = attempts(cb)
    end

    test "an unknown calculation node rolls back the whole call" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k1] = CalcStore.new_keys(1)
      {:ok, [:ok]} = CalcStore.dispatch_each([{c, k1}])

      assert {:error, :unknown_calc_node} =
               Attempts.open([
                 work_item(c, :computation, k1, "h1/1"),
                 work_item(calc(:missing), :computation, 99, "h1/2")
               ])

      assert attempts(c) == []
    end

    test "a calculation node twice in one call is refused" do
      {c, k1} = computing_calc_node("h1/1")

      assert {:error, :duplicate_calc_node} =
               Attempts.open([
                 work_item(c, :computation, k1, "h1/2"),
                 work_item(c, :computation, k1, "h1/3")
               ])

      assert [%{worker: "h1/1", outcome: :running}] = attempts(c)
    end

    test "opening and replaying attempts leaves the graph snapshot unchanged" do
      bind_calc_nodes([:a])
      c = calc(:a)
      [k1] = CalcStore.new_keys(1)
      {:ok, [:ok]} = CalcStore.dispatch_each([{c, k1}])
      before = CalcStore.snapshot()

      {:ok, [:opened]} = Attempts.open([work_item(c, :computation, k1, "h1/1")])
      {:ok, [:replayed]} = Attempts.open([work_item(c, :computation, k1, "h1/1")])

      assert CalcStore.snapshot() == before
    end
  end

  describe "one running attempt per calculation node" do
    test "the partial unique index refuses a second running attempt" do
      {c, _k1} = computing_calc_node("h1/1")

      assert_raise Postgrex.Error, fn ->
        Repo.transaction(fn -> raw_insert(c, 2, 12_345, "h1/2") end)
      end

      assert [%{outcome: :running}] = attempts(c)
    end
  end

  describe "closing attempts in keyed writes" do
    test "a keyed success closes its attempt as succeeded with the result hash" do
      {c, k1} = computing_calc_node()
      r = result(:a)

      assert {:ok, [:ok]} = CalcStore.commit_bundle([{:succeeded, c, r, k1}])

      assert [a] = attempts(c)
      assert a.outcome == :succeeded
      assert a.result_hash == Id.to_string(r)
      assert %DateTime{} = a.ended_at
      assert a.reason == nil
      assert a.log_excerpt == nil
    end

    test "a keyed rejection records its reason and log excerpt" do
      {c, k1} = computing_calc_node()

      assert {:ok, [:ok]} =
               CalcStore.commit_bundle([{:rejected, c, k1}],
                 details: %{c => %{reason: "bad inputs", log_excerpt: "trace line"}}
               )

      assert [%{outcome: :rejected, reason: "bad inputs", log_excerpt: "trace line"}] =
               attempts(c)
    end

    test "a keyed crash records its reason; its replay changes no attempt" do
      {c, k1} = computing_calc_node()
      [k2] = CalcStore.new_keys(1)
      details = %{c => %{reason: "oom", log_excerpt: "killed"}}

      assert {:ok, [:requeue]} =
               CalcStore.crash_bundle([{:computation, c, k1, k2}],
                 requeue: true,
                 details: details
               )

      assert [a] = attempts(c)
      assert a.outcome == :crashed
      assert a.reason == "oom"
      assert a.log_excerpt == "killed"
      ended = a.ended_at

      assert {:ok, [{:replayed, :requeue}]} =
               CalcStore.crash_bundle([{:computation, c, k1, k2}],
                 requeue: true,
                 details: details
               )

      assert [b] = attempts(c)
      assert b.outcome == :crashed
      assert DateTime.compare(b.ended_at, ended) == :eq
    end

    test "a replayed success changes no attempt" do
      {c, k1} = computing_calc_node()
      r = result(:a)
      {:ok, [:ok]} = CalcStore.commit_bundle([{:succeeded, c, r, k1}])
      [before] = attempts(c)

      assert {:ok, [{:replayed, :settled}]} = CalcStore.commit_bundle([{:succeeded, c, r, k1}])

      assert [after_replay] = attempts(c)
      assert after_replay.outcome == :succeeded
      assert DateTime.compare(after_replay.ended_at, before.ended_at) == :eq
    end

    test "a stale success changes no attempt" do
      {c, _k1} = computing_calc_node()
      [k9] = CalcStore.new_keys(1)

      assert {:ok, [{:stale, :computing}]} =
               CalcStore.commit_bundle([{:succeeded, c, result(:a), k9}])

      assert [%{outcome: :running, ended_at: nil}] = attempts(c)
    end

    test "unkeyed writes close no attempt" do
      {c, k1} = computing_calc_node()

      assert {:ok, [:ok]} = CalcStore.commit_bundle([{:succeeded, c, result(:a)}])
      assert [%{outcome: :running}] = attempts(c)

      assert {:ok, [_]} = CalcStore.crash_bundle([{:computation, c}], requeue: true)
      assert [%{outcome: :running, key: ^k1}] = attempts(c)
    end

    test "a matching recomputation closes its attempt as succeeded" do
      {c, _k0, rk} = recomputing_calc_node()
      {:ok, [:opened]} = Attempts.open([work_item(c, :recomputation, rk, "h2/1")])

      assert {:ok, [:ok]} = CalcStore.commit_bundle([{:recomputed, c, result(:a), rk}])

      assert [_computation, %{purpose: :recomputation, outcome: :succeeded} = a] = attempts(c)
      assert a.result_hash == Id.to_string(result(:a))
    end

    test "a different recomputation hash closes its attempt as mismatched with the observed hash" do
      {c, _k0, rk} = recomputing_calc_node()
      {:ok, [:opened]} = Attempts.open([work_item(c, :recomputation, rk, "h2/1")])

      assert {:ok, [:ok]} = CalcStore.commit_bundle([{:recomputed, c, result(:other), rk}])

      assert [_computation, %{outcome: :mismatched} = a] = attempts(c)
      assert a.result_hash == Id.to_string(result(:other))
    end

    test "a lost recomputation closes its attempt as crashed" do
      {c, _k0, rk} = recomputing_calc_node()
      {:ok, [:opened]} = Attempts.open([work_item(c, :recomputation, rk, "h2/1")])
      [rk2] = CalcStore.new_keys(1)

      assert {:ok, [_]} =
               CalcStore.crash_bundle([{:recomputation, c, rk, rk2}],
                 requeue: true,
                 details: %{c => %{reason: "lost"}}
               )

      assert [_computation, %{outcome: :crashed, reason: "lost"}] = attempts(c)
    end

    test "an excerpt over 8192 bytes keeps its end and valid UTF-8" do
      {c, k1} = computing_calc_node()
      [k2] = CalcStore.new_keys(1)
      # 12003 bytes; the 8192-byte tail starts inside a two-byte character, which is dropped.
      long = String.duplicate("é", 6000) <> "END"

      assert {:ok, [:requeue]} =
               CalcStore.crash_bundle([{:computation, c, k1, k2}],
                 requeue: true,
                 details: %{c => %{reason: "oom", log_excerpt: long}}
               )

      assert [%{log_excerpt: excerpt}] = attempts(c)
      assert String.valid?(excerpt)
      assert String.ends_with?(excerpt, "END")
      assert byte_size(excerpt) == 8191
      assert String.ends_with?(long, excerpt)
    end
  end

  describe "Attempts.cut_excerpt/1" do
    test "keeps a short excerpt whole and nil as nil" do
      assert Attempts.cut_excerpt("short") == "short"
      assert Attempts.cut_excerpt(nil) == nil
    end

    test "cuts an excerpt to 8192 bytes from its end" do
      text = String.duplicate("a", 10_000) <> "tail"
      cut = Attempts.cut_excerpt(text)

      assert byte_size(cut) == 8192
      assert String.ends_with?(cut, "tail")
    end
  end
end
