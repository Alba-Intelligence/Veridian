defmodule Veridian.DispatcherRecoveryTest do
  use Veridian.DataCase, async: false

  import Veridian.DispatcherTest.Helpers

  alias Veridian.{Dispatcher, Ledger}
  alias Veridian.DispatcherTest.FlakyLedger
  alias Veridian.Test.FakeTransport

  describe "recovery after a restart (open question b)" do
    test "a restart requeues the computing nodes uncounted, with no ledger write; a worker takes them" do
      {:ok, _} = FlakyLedger.start_link()
      [a, b] = computing_nodes(90, 2)

      %{d: d, transport: t} =
        start_dispatcher(ledger: FlakyLedger, recover: true, recipe: recipe())

      snap = Dispatcher.snapshot(d)
      assert MapSet.new(queued_nodes(snap)) == MapSet.new([a, b])
      assert snap.needs_recipe == %{}

      assert FlakyLedger.calls(:recovery_set) == [[]]
      assert FlakyLedger.calls(:dispatch_each) == []
      assert FlakyLedger.calls(:crash_bundle) == []
      assert FlakyLedger.calls(:commit_bundle) == []

      assert db_node(a).status == :computing and db_node(a).attempts == 1
      assert db_node(b).status == :computing and db_node(b).attempts == 1

      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      assert {:ok, [_, _]} = Dispatcher.assign(d, :w1)
      assert [{:w1, jobs}] = FakeTransport.sent(t)
      assert MapSet.new(Enum.map(jobs, & &1.calc_id)) == MapSet.new([a, b])
      assert db_node(a).attempts == 1 and db_node(b).attempts == 1
    end

    test "a node without a recipe waits in needs_recipe; enqueue with its spec queues it as a retry" do
      {:ok, _} = FlakyLedger.start_link()
      [a, b] = computing_nodes(100, 2)
      %{d: d} = start_dispatcher(ledger: FlakyLedger, recover: true)

      snap = Dispatcher.snapshot(d)
      assert snap.core.tickets == %{}
      assert snap.needs_recipe == %{a => :computation, b => :computation}

      # The enqueue is answered without the ledger: the node is already computing.
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0, valid_spec()}])
      snap = Dispatcher.snapshot(d)
      assert queued_nodes(snap) == [a]
      assert snap.needs_recipe == %{b => :computation}
      assert FlakyLedger.calls(:dispatch_each) == []
      assert FlakyLedger.calls(:commit_bundle) == []
      assert FlakyLedger.calls(:crash_bundle) == []

      assert db_node(a).status == :computing and db_node(a).attempts == 1
      assert db_node(b).status == :computing and db_node(b).attempts == 1
    end

    test "pending, complete and failed nodes are not requeued" do
      {:ok, _} = FlakyLedger.start_link()
      [pending] = pending_nodes(110, 1)
      [done] = computing_nodes(111, 1)
      {:ok, _} = Ledger.succeed(done, result_for(done))
      [failed] = computing_nodes(112, 1)
      {:ok, _} = Ledger.reject(failed)
      [running] = computing_nodes(113, 1)

      %{d: d} = start_dispatcher(ledger: FlakyLedger, recover: true, recipe: recipe())

      snap = Dispatcher.snapshot(d)
      assert queued_nodes(snap) == [running]
      assert snap.needs_recipe == %{}
      assert db_node(pending).status == :pending
      assert db_node(done).status == :complete
      assert db_node(failed).status == :failed
    end

    test "ticket ids after a restart are greater than the ids before it" do
      [a] = pending_nodes(120, 1)
      %{d: d1} = start_dispatcher()
      assert {:ok, [:ok]} = Dispatcher.enqueue(d1, [{a, 0}])
      before = Map.keys(Dispatcher.snapshot(d1).core.tickets)
      GenServer.stop(d1)

      %{d: d2} = start_dispatcher(recover: true, recipe: recipe())
      [recovered] = Map.keys(Dispatcher.snapshot(d2).core.tickets)
      assert recovered > Enum.max(before)

      [b] = pending_nodes(121, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d2, [{b, 0}])

      fresh =
        Dispatcher.snapshot(d2).core.tickets |> Map.keys() |> Enum.reject(&(&1 == recovered))

      assert [newest] = fresh
      assert newest > recovered
    end

    test "recovery queues by the recipe's priority, not by the digest order of the nodes" do
      {:ok, _} = FlakyLedger.start_link()
      [a, b] = computing_nodes(160, 2)
      [lo, hi] = Enum.sort_by([a, b], & &1.digest)
      recipe = fn calc, _purpose -> {:ok, valid_spec(), if(calc == hi, do: 5, else: 1)} end

      %{d: d, transport: t} =
        start_dispatcher(ledger: FlakyLedger, recover: true, recipe: recipe, bundle_size: 1)

      snap = Dispatcher.snapshot(d)
      priorities = for {_id, tk} <- snap.core.tickets, into: %{}, do: {tk.node, tk.priority}
      assert priorities == %{hi => 5, lo => 1}

      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      assert [{:w1, [job]}] = FakeTransport.sent(t)
      assert job.calc_id == hi
    end

    test "a malformed recipe answer is held in needs_recipe and alerted; a later enqueue still attaches" do
      {:ok, _} = FlakyLedger.start_link()
      [a, b] = computing_nodes(170, 2)
      recipe = fn calc, _purpose -> if calc == a, do: :bogus, else: {:ok, valid_spec(), 0} end
      %{d: d} = start_dispatcher(ledger: FlakyLedger, recover: true, recipe: recipe)

      snap = Dispatcher.snapshot(d)
      assert queued_nodes(snap) == [b]
      assert snap.needs_recipe == %{a => :computation}
      assert_received {:alert, {:bad_recipe, ^a, :bogus}}

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0, valid_spec()}])
      snap = Dispatcher.snapshot(d)
      assert MapSet.new(queued_nodes(snap)) == MapSet.new([a, b])
      assert snap.needs_recipe == %{}
      assert FlakyLedger.calls(:dispatch_each) == []
    end

    test "recover: false (the default) requeues nothing and asks the ledger nothing" do
      {:ok, _} = FlakyLedger.start_link()
      [_a] = computing_nodes(130, 1)
      %{d: d} = start_dispatcher(ledger: FlakyLedger)

      snap = Dispatcher.snapshot(d)
      assert snap.core.tickets == %{}
      assert snap.needs_recipe == %{}
      assert FlakyLedger.calls(:recovery_set) == []
    end

    test "a recomputation in flight is requeued as a recomputation, and its answer commits" do
      {:ok, _} = FlakyLedger.start_link()
      a = recomputing_node(140)

      %{d: d, transport: t} =
        start_dispatcher(ledger: FlakyLedger, recover: true, recipe: recipe())

      snap = Dispatcher.snapshot(d)
      assert [ticket] = Map.values(snap.core.tickets)
      assert ticket.purpose == :recomputation and ticket.node == a
      assert ticket.payload == valid_spec()
      assert db_node(a).remat_in_flight == 1

      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      assert {:ok, [tid]} = Dispatcher.assign(d, :w1)
      assert [{:w1, [%{purpose: :recomputation}]}] = FakeTransport.sent(t)

      Dispatcher.report_started(d, :w1, tid)
      Dispatcher.report_success(d, :w1, tid, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)

      # The same result hash: the recomputation answers "same", the flight ends.
      assert db_node(a).remat_in_flight == 0
      assert db_node(a).status == :complete
      assert length(FlakyLedger.calls(:commit_bundle)) == 1
    end
  end
end
