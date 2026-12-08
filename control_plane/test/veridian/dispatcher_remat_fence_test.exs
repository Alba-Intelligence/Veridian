defmodule Veridian.DispatcherRematFenceTest do
  # Lost ledger replies on recomputation tickets (D-104, increment 3b work package 5;
  # specs 02c RecomputationCrashWriteNotCurrent and StaleRecomputationAnswerChecked;
  # 07d TicketFollowsLedger; D-062 for the reproducibility breach). The recomputation
  # is started by the ledger (rerun, which draws its remat_key) and reaches the
  # dispatcher by recovery, so its ticket is keyed as in production. Real ledger and
  # database; the lost replies come from Veridian.Test.LostReplyLedger.
  use Veridian.DataCase, async: false

  alias Veridian.{Dispatcher, Id, Ledger}
  alias Veridian.Test.{FakeTransport, LostReplyLedger, ManualClock}

  @as_of ~U[2026-11-20 00:00:00.000000Z]

  setup do
    {:ok, _} = LostReplyLedger.start_link()
    :ok
  end

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "remat-#{n}"))

  defp result_for(calc_id),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "result:" <> calc_id.digest))

  defp other_result(calc_id),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "other:" <> calc_id.digest))

  defp valid_spec do
    %{
      model: Id.new!(:model_code, :sha256_v1, :crypto.hash(:sha256, "model")),
      as_of: @as_of,
      inputs: [],
      prerequisites: []
    }
  end

  defp recipe, do: fn _calc, _purpose -> {:ok, valid_spec(), 0} end

  defp start_dispatcher(opts) do
    {:ok, clock} = ManualClock.start_link()
    {:ok, transport} = FakeTransport.start_link()
    test = self()

    defaults = [
      clock: ManualClock.clock(clock),
      transport: FakeTransport.transport(transport),
      ledger: LostReplyLedger,
      mode: :manual,
      bundle_size: 1,
      queue_capacity: 10,
      start_timeout_ms: 60_000,
      compute_timeout_ms: 5_000,
      retry_backoff_ms: 1_000,
      retry_backoff_max_ms: 8_000,
      alert_after: 3,
      alert: fn event -> send(test, {:alert, event}) end,
      on_settled: fn event -> send(test, {:settled, event}) end
    ]

    {:ok, d} = Dispatcher.start_link(Keyword.merge(defaults, opts))
    %{d: d, clock: clock, transport: transport}
  end

  # A complete node whose payload is purged, then rerun: one recomputation in flight,
  # its remat_key drawn by the ledger.
  defp recomputing_node(n) do
    a = calc(n)
    req = Ecto.UUID.generate()
    step = Ecto.UUID.generate()
    {:ok, :ok} = Ledger.submit(req, %{step => []})
    {:ok, :created} = Ledger.bind(step, a, @as_of)
    {:ok, _} = Ledger.dispatch(a)
    {:ok, _} = Ledger.succeed(a, result_for(a))
    {:ok, _} = Ledger.step_done(step)
    {:ok, _} = Ledger.cool(a)
    {:ok, _} = Ledger.purge(a)
    {:ok, _} = Ledger.rerun(a)
    a
  end

  defp node_of(c), do: Ledger.lookup(c)

  defp remat_tickets(d, a) do
    for {_id, t} <- Dispatcher.snapshot(d).core.tickets, t.node == a, do: t
  end

  defp advance(d, c, ms) do
    ManualClock.advance(c, ms)
    _ = Dispatcher.snapshot(d)
  end

  # Once the dispatcher has settled: a node with a recomputation in flight has exactly
  # one ticket, a recomputation with its current remat_key; a node with none in flight
  # has no ticket at all (07d TicketFollowsLedger).
  defp assert_remat_ticket(d, a) do
    n = node_of(a)
    tickets = remat_tickets(d, a)

    if n.remat_in_flight > 0 do
      assert [t] = tickets
      assert t.purpose == :recomputation
      assert t.key == n.remat_key
    else
      assert tickets == []
    end
  end

  # The recomputation is recovered from the ledger as a queued ticket with its
  # remat_key; worker w1 takes it and starts it. Answers the node, the dispatcher,
  # the ticket id and the key.
  defp remat_running(opts \\ []) do
    a = recomputing_node(300)
    %{remat_key: k1, remat_in_flight: 1} = node_of(a)
    %{d: d, clock: c, transport: t} = start_dispatcher([recover: true, recipe: recipe()] ++ opts)

    assert [%{purpose: :recomputation, phase: :queued, key: ^k1}] = remat_tickets(d, a)
    assert :ok = Dispatcher.register_worker(d, :w1, :build)
    assert :ok = Dispatcher.worker_ready(d, :w1)
    assert {:ok, [tid]} = Dispatcher.assign(d, :w1)
    Dispatcher.report_started(d, :w1, tid)
    _ = Dispatcher.snapshot(d)
    %{d: d, clock: c, transport: t, calc: a, key: k1, ticket: tid}
  end

  describe "crash writes" do
    test "a lost crash reply on a process exit: the retry is replayed, charged once, next key queued" do
      %{d: d, clock: c, calc: a, key: k1} = remat_running()

      LostReplyLedger.lose_next(:crash_bundle, 1)
      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)
      assert %{remat_in_flight: 1, remat_key: k2} = node_of(a)
      assert k2 != k1

      advance(d, c, 1_000)

      assert [[[{:recomputation, ^a, ^k1, ^k2}]], [[{:recomputation, ^a, ^k1, ^k2}]]] =
               LostReplyLedger.calls(:crash_bundle)

      assert LostReplyLedger.charges() == %{k1 => 1}
      assert [%{phase: :queued, key: ^k2}] = remat_tickets(d, a)
      assert_remat_ticket(d, a)
      assert Dispatcher.snapshot(d).retries == %{}
    end

    test "a lost crash reply on a compute timeout: the retry is replayed, charged once" do
      %{d: d, clock: c, calc: a, key: k1, transport: t} = remat_running()

      LostReplyLedger.lose_next(:crash_bundle, 1)
      advance(d, c, 5_000)
      assert %{remat_in_flight: 1, remat_key: k2} = node_of(a)
      assert k2 != k1

      advance(d, c, 1_000)

      assert [[[{:recomputation, ^a, ^k1, ^k2}]], [[{:recomputation, ^a, ^k1, ^k2}]]] =
               LostReplyLedger.calls(:crash_bundle)

      assert LostReplyLedger.charges() == %{k1 => 1}
      assert [%{phase: :queued, key: ^k2}] = remat_tickets(d, a)
      assert_remat_ticket(d, a)
      assert FakeTransport.stopped(t) == [{:w1, "timeout"}]
    end
  end

  describe "commit writes" do
    test "a lost commit reply on a success: the retry is replayed and settles once" do
      %{d: d, clock: c, calc: a, key: k1, ticket: tid} = remat_running()

      LostReplyLedger.lose_next(:commit_bundle, 1)
      Dispatcher.report_success(d, :w1, tid, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      refute_received {:settled, _}
      assert %{status: :complete, remat_in_flight: 0} = node_of(a)

      advance(d, c, 1_000)
      r = result_for(a)

      assert [[[{:recomputed, ^a, ^r, ^k1}]], [[{:recomputed, ^a, ^r, ^k1}]]] =
               LostReplyLedger.calls(:commit_bundle)

      assert_received {:settled, {^a, :settled}}
      refute_received {:settled, _}
      assert %{status: :complete, remat_in_flight: 0, reproducible: true} = node_of(a)
      assert LostReplyLedger.charges() == %{}
      assert remat_tickets(d, a) == []
      assert Dispatcher.snapshot(d).core.workers.w1.lifecycle == :idle
    end

    test "a lost commit reply on a rejection: the retry is replayed, the next key queued, charged once" do
      %{d: d, clock: c, calc: a, key: k1, ticket: tid} = remat_running()

      LostReplyLedger.lose_next(:commit_bundle, 1)
      Dispatcher.report_rejection(d, :w1, tid, "bad")
      _ = Dispatcher.snapshot(d)
      assert %{remat_in_flight: 1, remat_key: k2} = node_of(a)
      assert k2 != k1
      attempts_after_lost = node_of(a).remat_attempts

      advance(d, c, 1_000)

      assert [
               [[{:recomputation_rejected, ^a, ^k1, ^k2}]],
               [[{:recomputation_rejected, ^a, ^k1, ^k2}]]
             ] =
               LostReplyLedger.calls(:commit_bundle)

      # The lost write charged the attempt once; its replay charges nothing more.
      assert node_of(a).remat_attempts == attempts_after_lost
      assert [%{phase: :queued, key: ^k2, purpose: :recomputation}] = remat_tickets(d, a)
      assert_remat_ticket(d, a)
      assert Dispatcher.snapshot(d).retries == %{}
    end
  end

  describe "late answers of a replaced recomputation ticket" do
    test "a late answer with the same hash is discarded; the flight keeps its ticket with the current key" do
      %{d: d, clock: c, calc: a, key: k1, ticket: ta, transport: t} =
        remat_running(retry_backoff_ms: 10_000)

      LostReplyLedger.lose_next(:crash_bundle, 1)
      advance(d, c, 5_000)
      assert %{remat_in_flight: 1, remat_key: k2} = node_of(a)

      # The old worker answers before the retry: the answer is stale.
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      snap = Dispatcher.snapshot(d)
      assert snap.core.workers.w1.lifecycle == :stopped
      assert FakeTransport.stopped(t) == [{:w1, "stale ticket"}]
      assert %{remat_in_flight: 1, reproducible: true, remat_key: ^k2} = node_of(a)
      refute_received {:settled, _}
      assert [%{phase: :queued, key: ^k2}] = remat_tickets(d, a)
      assert_remat_ticket(d, a)

      # No second crash write: the old retry finds its ticket gone.
      advance(d, c, 10_000)
      assert length(LostReplyLedger.calls(:crash_bundle)) == 1
      assert LostReplyLedger.charges() == %{k1 => 1}

      # The queued ticket completes on another worker.
      assert :ok = Dispatcher.register_worker(d, :w2, :build)
      assert :ok = Dispatcher.worker_ready(d, :w2)
      assert {:ok, [tb]} = Dispatcher.assign(d, :w2)
      Dispatcher.report_started(d, :w2, tb)
      Dispatcher.report_success(d, :w2, tb, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert %{remat_in_flight: 0, status: :complete, reproducible: true} = node_of(a)
      assert_received {:settled, {^a, :settled}}
      assert remat_tickets(d, a) == []
    end

    test "a late answer with another hash is a reproducibility breach: the flight ends, no ticket is left" do
      %{d: d, clock: c, calc: a, key: k1, ticket: ta} = remat_running(retry_backoff_ms: 10_000)

      LostReplyLedger.lose_next(:crash_bundle, 1)
      advance(d, c, 5_000)
      assert %{remat_in_flight: 1} = node_of(a)

      Dispatcher.report_success(d, :w1, ta, :ref, other_result(a))
      _ = Dispatcher.snapshot(d)

      assert %{remat_in_flight: 0, reproducible: false, status: :complete} = node_of(a)
      assert_received {:settled, {^a, :settled}}
      assert remat_tickets(d, a) == []
      assert_remat_ticket(d, a)

      advance(d, c, 10_000)
      assert length(LostReplyLedger.calls(:crash_bundle)) == 1
      assert LostReplyLedger.charges() == %{k1 => 1}
      assert remat_tickets(d, a) == []
      assert_remat_ticket(d, a)
    end
  end
end
