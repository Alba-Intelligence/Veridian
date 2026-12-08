defmodule Veridian.DispatcherFenceTest.LostReplyLedger do
  @moduledoc """
  `Veridian.Ledger` with lost replies on demand (D-104). `lose_next(op, n)` makes
  the next n calls of `op` run in the database (and commit) and then answer
  `{:error, :timeout}`, as a database that commits after the client timed out.
  `fail_keys_next(n)` makes the next n `new_keys/1` calls raise. Every crash
  charge the ledger applies is counted under the ticket key it carried.
  """
  alias Veridian.Ledger

  def start_link,
    do:
      Agent.start_link(fn -> %{lose: %{}, fail_keys: 0, charges: %{}, calls: []} end,
        name: __MODULE__
      )

  def lose_next(op, n),
    do: Agent.update(__MODULE__, &%{&1 | lose: Map.update(&1.lose, op, n, fn m -> m + n end)})

  def fail_keys_next(n), do: Agent.update(__MODULE__, &%{&1 | fail_keys: &1.fail_keys + n})

  @doc "Applied crash charges, by the key of the charged ticket."
  def charges, do: Agent.get(__MODULE__, & &1.charges)

  @doc "The arguments of every call of `op`, in order."
  def calls(op),
    do: Agent.get(__MODULE__, fn s -> for {^op, args} <- Enum.reverse(s.calls), do: args end)

  def dispatch_each(items),
    do: reply(:dispatch_each, [items], Ledger.dispatch_each(items))

  def commit_bundle(items, opts),
    do: reply(:commit_bundle, [items], Ledger.commit_bundle(items, opts))

  def open_attempts(assignments), do: Ledger.open_attempts(assignments)

  def crash_bundle(items, opts) do
    result = Ledger.crash_bundle(items, opts)

    with {:ok, answers} <- result do
      Agent.update(__MODULE__, fn s ->
        %{s | charges: items |> Enum.zip(answers) |> Enum.reduce(s.charges, &count_charge/2)}
      end)
    end

    reply(:crash_bundle, [items], result)
  end

  def recovery_set, do: Ledger.recovery_set()
  def lookup(calc_id), do: Ledger.lookup(calc_id)
  def start_ticket(calc_id, purpose, key, at), do: Ledger.start_ticket(calc_id, purpose, key, at)
  def clear_start(calc_id, purpose, key), do: Ledger.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: Ledger.clear_recovered_starts()

  def new_keys(n) do
    fail? =
      Agent.get_and_update(__MODULE__, fn s ->
        if s.fail_keys > 0, do: {true, %{s | fail_keys: s.fail_keys - 1}}, else: {false, s}
      end)

    if fail?, do: raise("key sequence unavailable"), else: Ledger.new_keys(n)
  end

  defp count_charge({item, answer}, acc) when answer in [:requeue, :settled],
    do: Map.update(acc, charge_key(item), 1, &(&1 + 1))

  defp count_charge(_pair, acc), do: acc

  defp charge_key({_purpose, _calc, key, _next}), do: key
  defp charge_key({_purpose, calc}), do: {:unkeyed, calc}

  # The write has run; its reply is lost when a loss is armed for `op`.
  defp reply(op, args, result) do
    lose? =
      Agent.get_and_update(__MODULE__, fn s ->
        s = %{s | calls: [{op, args} | s.calls]}

        case Map.get(s.lose, op, 0) do
          0 -> {false, s}
          n -> {true, %{s | lose: Map.put(s.lose, op, n - 1)}}
        end
      end)

    if lose?, do: {:error, :timeout}, else: result
  end
end

defmodule Veridian.DispatcherFenceTest do
  # Fencing keys in the dispatcher (D-104, increment 3b work package 5; model
  # ledger_fence.qnt; 07d BundleCommitted, TicketFollowsLedger, WorkerDies,
  # WorkerStoppedForTimeout, ControlPlaneRecovered). Each write site loses a reply
  # that committed; the retry re-sends the same keys and the dispatcher follows
  # the ledger. Real ledger and database.
  use Veridian.DataCase, async: false

  alias Veridian.{Dispatcher, Id, Ledger}
  alias Veridian.DispatcherFenceTest.LostReplyLedger
  alias Veridian.Test.{FakeTransport, ManualClock}

  @as_of ~U[2026-11-20 00:00:00.000000Z]

  setup do
    {:ok, _} = LostReplyLedger.start_link()
    :ok
  end

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "fence-#{n}"))

  defp result_for(calc_id),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "result:" <> calc_id.digest))

  defp pending_nodes(from, count) do
    req = Ecto.UUID.generate()
    steps = for i <- from..(from + count - 1), do: {Ecto.UUID.generate(), i}
    {:ok, :ok} = Ledger.submit(req, Map.new(steps, fn {s, _} -> {s, []} end))
    Enum.each(steps, fn {s, i} -> {:ok, :created} = Ledger.bind(s, calc(i), @as_of) end)
    for i <- from..(from + count - 1), do: calc(i)
  end

  defp start_dispatcher(opts \\ []) do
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

  defp node_of(c), do: Ledger.lookup(c)
  defp dispatch_key(c), do: Map.get(node_of(c), :dispatch_key)

  defp tickets_of(d, c) do
    for {_id, t} <- Dispatcher.snapshot(d).core.tickets, t.node == c, do: t
  end

  # 07d TicketFollowsLedger: each computing node has exactly one ticket, with the
  # node's current key; a node that is not computing has none.
  defp assert_one_ticket_each(d, calcs) do
    for c <- calcs do
      case node_of(c) do
        %{status: :computing} = n ->
          assert [t] = tickets_of(d, c),
                 "node #{c.digest} computing with #{length(tickets_of(d, c))} tickets"

          assert t.key == Map.get(n, :dispatch_key)

        _ ->
          assert tickets_of(d, c) == []
      end
    end
  end

  defp ready(d, w) do
    assert :ok = Dispatcher.register_worker(d, w, :build)
    assert :ok = Dispatcher.worker_ready(d, w)
    _ = Dispatcher.snapshot(d)
  end

  # Advances the clock, then waits until the dispatcher has handled what fired.
  defp advance(d, c, ms) do
    ManualClock.advance(c, ms)
    _ = Dispatcher.snapshot(d)
  end

  # Enqueues `a`, gives it to `w` and starts it. Answers the ticket id and its key.
  defp running(d, a, w) do
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
    ready(d, w)
    assert {:ok, [ta]} = Dispatcher.assign(d, w)
    Dispatcher.report_started(d, w, ta)
    _ = Dispatcher.snapshot(d)
    {ta, dispatch_key(a)}
  end

  describe "first dispatch" do
    test "a lost enqueue reply: a repeated enqueue and the retry re-send the same key, one ticket" do
      %{d: d, clock: c} = start_dispatcher()
      [a] = pending_nodes(1, 1)

      LostReplyLedger.lose_next(:dispatch_each, 1)
      assert {:ok, [{:retrying, :timeout}]} = Dispatcher.enqueue(d, [{a, 0}])
      # The write committed: the node computes with the key the dispatcher drew.
      assert %{status: :computing, attempts: 1, dispatch_key: k} = node_of(a)
      assert is_integer(k)

      # The caller enqueues again: the same key, a replay, one ticket.
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert [[[{^a, ^k}]], [[{^a, ^k}]]] = LostReplyLedger.calls(:dispatch_each)
      assert_one_ticket_each(d, [a])

      # The dispatcher's own retry finds the node answered: still one ticket.
      advance(d, c, 1_000)
      snap = Dispatcher.snapshot(d)
      assert snap.retries == %{} and snap.failures == %{}
      assert_one_ticket_each(d, [a])
      assert node_of(a).attempts == 1
    end

    test "a lost enqueue reply with no repeat: the retry queues the ticket with the same key" do
      %{d: d, clock: c} = start_dispatcher()
      [a] = pending_nodes(1, 1)

      LostReplyLedger.lose_next(:dispatch_each, 1)
      assert {:ok, [{:retrying, :timeout}]} = Dispatcher.enqueue(d, [{a, 0}])
      k = dispatch_key(a)

      advance(d, c, 1_000)
      assert [[[{^a, ^k}]], [[{^a, ^k}]]] = LostReplyLedger.calls(:dispatch_each)
      assert_one_ticket_each(d, [a])
      assert Dispatcher.snapshot(d).retries == %{}
      assert node_of(a).attempts == 1
    end

    test "a lost release reply: the held node is sent again with the same key, one ticket" do
      %{d: d, clock: c} = start_dispatcher(queue_capacity: 1)
      [a, b] = pending_nodes(1, 2)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{b, 0}])
      ready(d, :w1)

      # The assignment frees room; the release of b commits and its reply is lost.
      LostReplyLedger.lose_next(:dispatch_each, 1)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      assert %{status: :computing, dispatch_key: kb} = node_of(b)
      assert [%{calc_id: ^b}] = Dispatcher.snapshot(d).held_back

      advance(d, c, 1_000)
      assert [_, [[{^b, ^kb}]], [[{^b, ^kb}]]] = LostReplyLedger.calls(:dispatch_each)
      assert Dispatcher.snapshot(d).held_back == []
      assert_one_ticket_each(d, [a, b])
      assert node_of(b).attempts == 1
    end

    test "keys that cannot be drawn: enqueue is not accepted and writes nothing" do
      %{d: d} = start_dispatcher()
      [a] = pending_nodes(1, 1)

      LostReplyLedger.fail_keys_next(1)
      assert {:error, {:not_accepted, _}} = Dispatcher.enqueue(d, [{a, 0}])
      assert LostReplyLedger.calls(:dispatch_each) == []
      assert node_of(a).status == :pending
      assert tickets_of(d, a) == []

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert_one_ticket_each(d, [a])
    end
  end

  describe "crash writes" do
    test "a lost crash reply on a process exit: the retry is replayed, charged once, next key queued" do
      %{d: d, clock: c} = start_dispatcher()
      [a] = pending_nodes(1, 1)
      {_ta, k1} = running(d, a, :w1)

      LostReplyLedger.lose_next(:crash_bundle, 1)
      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)
      assert %{status: :computing, attempts: 2, dispatch_key: k2} = node_of(a)
      assert k2 != k1

      advance(d, c, 1_000)

      assert [[[{:computation, ^a, ^k1, ^k2}]], [[{:computation, ^a, ^k1, ^k2}]]] =
               LostReplyLedger.calls(:crash_bundle)

      assert LostReplyLedger.charges() == %{k1 => 1}
      assert node_of(a).attempts == 2
      assert [%{phase: :queued, key: ^k2}] = tickets_of(d, a)
      assert_one_ticket_each(d, [a])
      assert Dispatcher.snapshot(d).retries == %{}
    end

    test "a lost crash reply on a compute timeout: the retry is replayed, charged once" do
      %{d: d, clock: c, transport: t} = start_dispatcher()
      [a] = pending_nodes(1, 1)
      {_ta, k1} = running(d, a, :w1)

      LostReplyLedger.lose_next(:crash_bundle, 1)
      advance(d, c, 5_000)
      assert %{status: :computing, attempts: 2, dispatch_key: k2} = node_of(a)

      advance(d, c, 1_000)

      assert [[[{:computation, ^a, ^k1, ^k2}]], [[{:computation, ^a, ^k1, ^k2}]]] =
               LostReplyLedger.calls(:crash_bundle)

      assert LostReplyLedger.charges() == %{k1 => 1}
      assert [%{phase: :queued, key: ^k2}] = tickets_of(d, a)
      assert_one_ticket_each(d, [a])
      assert FakeTransport.stopped(t) == [{:w1, "timeout"}]
    end

    test "keys that cannot be drawn at a timeout: retried like a ledger failure, written once" do
      %{d: d, clock: c} = start_dispatcher()
      [a] = pending_nodes(1, 1)
      {_ta, k1} = running(d, a, :w1)

      LostReplyLedger.fail_keys_next(1)
      advance(d, c, 5_000)
      assert LostReplyLedger.calls(:crash_bundle) == []
      assert Dispatcher.snapshot(d).failures == %{{:compute_timeout, :w1} => 1}

      advance(d, c, 1_000)
      assert [[[{:computation, ^a, ^k1, _k2}]]] = LostReplyLedger.calls(:crash_bundle)
      assert LostReplyLedger.charges() == %{k1 => 1}
      assert_one_ticket_each(d, [a])
    end
  end

  describe "bundle commit" do
    test "a lost commit reply: the retry is replayed and settles once" do
      %{d: d, clock: c} = start_dispatcher()
      [a] = pending_nodes(1, 1)
      {ta, k1} = running(d, a, :w1)

      LostReplyLedger.lose_next(:commit_bundle, 1)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert node_of(a).status == :complete
      refute_received {:settled, _}

      advance(d, c, 1_000)
      r = result_for(a)

      assert [[[{:succeeded, ^a, ^r, ^k1}]], [[{:succeeded, ^a, ^r, ^k1}]]] =
               LostReplyLedger.calls(:commit_bundle)

      assert_received {:settled, {^a, :settled}}
      refute_received {:settled, _}
      snap = Dispatcher.snapshot(d)
      assert snap.core.tickets == %{} and snap.retries == %{}
      assert snap.core.workers.w1.lifecycle == :idle
    end

    test "a late success after a committed timeout crash whose reply was lost is discarded" do
      %{d: d, clock: c, transport: t} = start_dispatcher(retry_backoff_ms: 10_000)
      [a] = pending_nodes(1, 1)
      {ta, k1} = running(d, a, :w1)

      LostReplyLedger.lose_next(:crash_bundle, 1)
      advance(d, c, 5_000)
      assert %{status: :computing, attempts: 2, dispatch_key: k2} = node_of(a)

      # The old worker reports before the retry: its commit is stale.
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      snap = Dispatcher.snapshot(d)
      assert node_of(a).status == :computing and node_of(a).attempts == 2
      assert snap.core.workers.w1.lifecycle == :stopped
      assert FakeTransport.stopped(t) == [{:w1, "stale ticket"}]
      assert [%{phase: :queued, key: ^k2}] = tickets_of(d, a)
      assert_one_ticket_each(d, [a])
      refute_received {:settled, _}

      # The old retry was superseded by the report: no second crash write.
      advance(d, c, 10_000)
      assert length(LostReplyLedger.calls(:crash_bundle)) == 1
      assert LostReplyLedger.charges() == %{k1 => 1}

      # The requeued ticket completes on another worker.
      ready(d, :w2)
      assert {:ok, [tb]} = Dispatcher.assign(d, :w2)
      Dispatcher.report_started(d, :w2, tb)
      Dispatcher.report_success(d, :w2, tb, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert %{status: :complete, attempts: 2} = node_of(a)
      assert_received {:settled, {^a, :settled}}
      assert_one_ticket_each(d, [a])
    end
  end

  defp recipe, do: fn _calc, _purpose -> {:ok, %{spec: 1}, 0} end

  describe "recovery" do
    test "a recovered node is queued with its stored key" do
      %{d: d0} = start_dispatcher()
      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d0, [{a, 0}])
      k = dispatch_key(a)
      GenServer.stop(d0)

      %{d: d} = start_dispatcher(recover: true, recipe: recipe())
      assert [%{key: ^k}] = tickets_of(d, a)
      assert_one_ticket_each(d, [a])
    end

    test "a recovered node with no stored key is handled with unkeyed writes" do
      [a] = pending_nodes(1, 1)
      {:ok, _} = Ledger.dispatch(a)
      assert dispatch_key(a) == nil

      %{d: d} = start_dispatcher(recover: true, recipe: recipe())
      assert [%{key: nil}] = tickets_of(d, a)
      ready(d, :w1)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)
      _ = Dispatcher.snapshot(d)

      assert [[[{:computation, ^a}]]] = LostReplyLedger.calls(:crash_bundle)
      assert %{status: :computing, attempts: 2} = node_of(a)
      assert [%{key: nil, phase: :queued}] = tickets_of(d, a)
    end
  end
end
