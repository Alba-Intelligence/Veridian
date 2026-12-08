defmodule Veridian.DispatcherRefusalTest do
  # Refused and lost writes in the dispatcher (increment 3b, D-104, D-105).
  #   1. A dispatch write the ledger refuses for a reason no retry can fix
  #      (:duplicate_node, :unknown_node, :malformed_item) is answered for the
  #      whole call, and a retry of it sends the nodes one at a time.
  #   2. A lost host frees the log text kept for its workers, and a rejected
  #      ticket with no key frees its own.
  #   3. A start or compute timeout whose crash write may have committed, then a
  #      lost worker: the ticket is requeued with the key the ledger keeps (its
  #      crash write is re-sent with the same keys), never with a replaced key.
  use Veridian.DataCase, async: false

  alias Veridian.{Dispatcher, Id, Ledger}
  alias Veridian.Test.LostReplyLedger
  alias Veridian.Test.{FakeTransport, ManualClock}

  @as_of ~U[2026-11-20 00:00:00.000000Z]

  # A ledger that refuses chosen nodes and fails writes without committing them.
  # Everything else is the real ledger.
  defmodule RefusingLedger do
    @moduledoc false
    alias Veridian.Ledger

    def start_link,
      do: Agent.start_link(fn -> %{refuse: %{}, transient: 0} end, name: __MODULE__)

    @doc "Every dispatch write that holds `calc` is refused with `reason`; nothing commits."
    def refuse(calc, reason),
      do: Agent.update(__MODULE__, fn s -> %{s | refuse: Map.put(s.refuse, calc, reason)} end)

    @doc "The next `n` dispatch or crash writes fail with a timeout; nothing commits."
    def transient(n), do: Agent.update(__MODULE__, &%{&1 | transient: n})

    def new_keys(n), do: Ledger.new_keys(n)
    def lookup(calc_id), do: Ledger.lookup(calc_id)
    def recovery_set, do: Ledger.recovery_set()
    def commit_bundle(items, opts), do: Ledger.commit_bundle(items, opts)
    def open_attempts(assignments), do: Ledger.open_attempts(assignments)

    def dispatch_each(items) do
      cond do
        transient?() -> {:error, :timeout}
        refused = refusal(items) -> {:error, refused}
        true -> Ledger.dispatch_each(items)
      end
    end

    def crash_bundle(items, opts) do
      if transient?(), do: {:error, :timeout}, else: Ledger.crash_bundle(items, opts)
    end

    defp transient? do
      Agent.get_and_update(__MODULE__, fn
        %{transient: 0} = s -> {false, s}
        s -> {true, %{s | transient: s.transient - 1}}
      end)
    end

    defp refusal(items) do
      refuse = Agent.get(__MODULE__, & &1.refuse)
      Enum.find_value(items, fn {calc, _key} -> Map.get(refuse, calc) end)
    end
  end

  setup do
    {:ok, _} = RefusingLedger.start_link()
    {:ok, _} = LostReplyLedger.start_link()
    :ok
  end

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "refusal-#{n}"))

  defp result_for(calc_id),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "result:" <> calc_id.digest))

  defp pending_nodes(from, count) do
    req = Ecto.UUID.generate()
    steps = for i <- from..(from + count - 1), do: {Ecto.UUID.generate(), i}
    {:ok, :ok} = Ledger.submit(req, Map.new(steps, fn {s, _} -> {s, []} end))
    Enum.each(steps, fn {s, i} -> {:ok, :created} = Ledger.bind(s, calc(i), @as_of) end)
    for i <- from..(from + count - 1), do: calc(i)
  end

  defp start_dispatcher(ledger, opts \\ []) do
    {:ok, clock} = ManualClock.start_link()
    {:ok, transport} = FakeTransport.start_link()
    test = self()

    defaults = [
      clock: ManualClock.clock(clock),
      transport: FakeTransport.transport(transport),
      ledger: ledger,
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

  # Each computing node has exactly one ticket, with the node's current key.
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

  defp advance(d, c, ms) do
    ManualClock.advance(c, ms)
    _ = Dispatcher.snapshot(d)
  end

  defp running(d, a, w) do
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
    ready(d, w)
    assert {:ok, [ta]} = Dispatcher.assign(d, w)
    Dispatcher.report_started(d, w, ta)
    _ = Dispatcher.snapshot(d)
    {ta, dispatch_key(a)}
  end

  defp recipe, do: fn _calc, _purpose -> {:ok, %{spec: 1}, 0} end

  describe "a refused enqueue write (D-105)" do
    test "a duplicate node refuses the whole call: nothing kept, nothing retried" do
      %{d: d} = start_dispatcher(RefusingLedger)
      [a, b] = pending_nodes(1, 2)

      assert {:error, {:not_accepted, :duplicate_node}} =
               Dispatcher.enqueue(d, [{a, 0}, {b, 0}, {a, 0}])

      snap = Dispatcher.snapshot(d)
      assert snap.retries == %{} and snap.failures == %{}
      assert node_of(a).status == :pending and node_of(b).status == :pending
      assert tickets_of(d, a) == [] and tickets_of(d, b) == []

      # The valid nodes are accepted by a later call, with fresh keys.
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert_one_ticket_each(d, [a, b])
    end

    test "an unknown node refuses the whole call" do
      %{d: d} = start_dispatcher(RefusingLedger)
      [a] = pending_nodes(1, 1)

      assert {:error, {:not_accepted, :unknown_node}} =
               Dispatcher.enqueue(d, [{a, 0}, {calc(900), 0}])

      assert node_of(a).status == :pending
      assert tickets_of(d, a) == []
      assert Dispatcher.snapshot(d).retries == %{}
    end

    test "a malformed item refuses the whole call" do
      %{d: d} = start_dispatcher(RefusingLedger)
      [a, b] = pending_nodes(1, 2)
      RefusingLedger.refuse(b, :malformed_item)

      assert {:error, {:not_accepted, :malformed_item}} =
               Dispatcher.enqueue(d, [{a, 0}, {b, 0}])

      assert node_of(a).status == :pending and tickets_of(d, a) == []
      assert Dispatcher.snapshot(d).retries == %{}
    end

    test "a retry of a failed write does not loop: refused nodes are dropped with an alert, the others dispatched" do
      %{d: d, clock: c} = start_dispatcher(RefusingLedger)
      [a, b] = pending_nodes(1, 2)

      RefusingLedger.transient(1)

      assert {:ok, [{:retrying, :timeout}, {:retrying, :timeout}]} =
               Dispatcher.enqueue(d, [{a, 0}, {b, 0}])

      RefusingLedger.refuse(b, :unknown_node)
      advance(d, c, 1_000)

      assert_one_ticket_each(d, [a])
      assert node_of(b).status == :pending
      assert tickets_of(d, b) == []
      assert_received {:alert, {:ledger_refused, ^b, :unknown_node}}
      snap = Dispatcher.snapshot(d)
      assert snap.retries == %{} and snap.failures == %{}
    end
  end

  describe "a refused release of held-back items (D-105)" do
    test "a refused held item does not block the queue behind it" do
      %{d: d} = start_dispatcher(RefusingLedger, queue_capacity: 1)
      [a, b, c_] = pending_nodes(1, 3)

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{b, 5}])
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{c_, 0}])
      RefusingLedger.refuse(b, :malformed_item)

      ready(d, :w1)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)

      assert node_of(c_).status == :computing
      assert_one_ticket_each(d, [a, c_])
      assert node_of(b).status == :pending
      assert Dispatcher.snapshot(d).held_back == []
      assert_received {:alert, {:ledger_refused, ^b, :malformed_item}}
    end

    test "a node held twice is sent once in one release" do
      %{d: d} = start_dispatcher(RefusingLedger, queue_capacity: 1)
      [a, b] = pending_nodes(1, 2)

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{b, 0}])
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{b, 0}])
      assert length(Dispatcher.snapshot(d).held_back) == 2

      ready(d, :w1)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)

      snap = Dispatcher.snapshot(d)
      assert snap.held_back == [] and snap.retries == %{}
      assert node_of(b).attempts == 1
      assert_one_ticket_each(d, [b])
    end
  end

  describe "lost workers and rejected tickets free their log text (D-104)" do
    test "a lost host frees the log text kept for its workers" do
      %{d: d} = start_dispatcher(LostReplyLedger)
      [a] = pending_nodes(1, 1)
      {_ta, _k} = running(d, a, :w1)

      Dispatcher.worker_log(d, :w1, :exit, "exit tail")
      %{logs: logs} = :sys.get_state(d)
      assert Map.has_key?(logs, {:w1, :exit})

      Dispatcher.workers_lost(d, "host-1", [:w1], "host lost")
      _ = Dispatcher.snapshot(d)

      %{logs: logs} = :sys.get_state(d)
      refute Enum.any?(Map.keys(logs), fn {w, _} -> w == :w1 end)
    end

    test "a rejected ticket with no key frees its kept log text" do
      [a] = pending_nodes(1, 1)
      {:ok, _} = Ledger.dispatch(a)
      assert dispatch_key(a) == nil

      # Recovery queues the node with no key; the rejection is reported.
      %{d: d} = start_dispatcher(RefusingLedger, recover: true, recipe: recipe())
      assert [%{key: nil}] = tickets_of(d, a)
      ready(d, :w1)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      Dispatcher.worker_log(d, :w1, ta, "rejection log")
      _ = Dispatcher.snapshot(d)
      assert Enum.any?(Map.keys(:sys.get_state(d).logs), fn {w, _} -> w == :w1 end)

      Dispatcher.report_rejection(d, :w1, ta, "bad input")
      _ = Dispatcher.snapshot(d)

      %{logs: logs} = :sys.get_state(d)
      refute Enum.any?(Map.keys(logs), fn {w, _} -> w == :w1 end)
    end
  end

  describe "a lost worker with a timeout crash write still pending (D-104)" do
    test "start timeout, lost reply, then the host is lost: the ticket keeps the ledger's key" do
      %{d: d, clock: c} = start_dispatcher(LostReplyLedger)
      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      k1 = dispatch_key(a)
      ready(d, :w1)
      assert {:ok, [_ta]} = Dispatcher.assign(d, :w1)

      # The crash write commits (K1 -> K2); its reply is lost.
      LostReplyLedger.lose_next(:crash_bundle, 1)
      advance(d, c, 60_000)
      k2 = dispatch_key(a)
      assert k2 != k1
      assert %{status: :computing, attempts: 2} = node_of(a)
      assert Map.has_key?(Dispatcher.snapshot(d).retries, {:start_timeout, :w1})

      Dispatcher.workers_lost(d, "host-1", [:w1], "host lost")
      _ = Dispatcher.snapshot(d)

      assert [%{phase: :queued, key: ^k2}] = tickets_of(d, a)
      assert_one_ticket_each(d, [a])
      assert LostReplyLedger.charges() == %{k1 => 1}
      assert node_of(a).attempts == 2
      assert Dispatcher.snapshot(d).retries == %{}

      # The requeued ticket is the one assigned, and it commits with K2.
      ready(d, :w2)
      assert {:ok, [tb]} = Dispatcher.assign(d, :w2)
      Dispatcher.report_started(d, :w2, tb)
      Dispatcher.report_success(d, :w2, tb, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert %{status: :complete, attempts: 2} = node_of(a)
      assert_received {:settled, {^a, :settled}}
    end

    test "start timeout whose crash write did not commit, then the host is lost: charged once, with its keys" do
      %{d: d, clock: c} = start_dispatcher(RefusingLedger)
      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      k1 = dispatch_key(a)
      ready(d, :w1)
      assert {:ok, [_ta]} = Dispatcher.assign(d, :w1)

      RefusingLedger.transient(1)
      advance(d, c, 60_000)
      assert %{status: :computing, attempts: 1} = node_of(a)
      assert dispatch_key(a) == k1

      Dispatcher.workers_lost(d, "host-1", [:w1], "host lost")
      _ = Dispatcher.snapshot(d)

      assert %{status: :computing, attempts: 2} = node_of(a)
      k2 = dispatch_key(a)
      assert k2 != k1
      assert [%{phase: :queued, key: ^k2}] = tickets_of(d, a)
      assert_one_ticket_each(d, [a])
    end

    test "compute timeout, lost reply, then the host is lost: one ticket with the ledger's key" do
      %{d: d, clock: c} = start_dispatcher(LostReplyLedger)
      [a] = pending_nodes(1, 1)
      {_ta, k1} = running(d, a, :w1)

      LostReplyLedger.lose_next(:crash_bundle, 1)
      advance(d, c, 5_000)
      k2 = dispatch_key(a)
      assert %{status: :computing, attempts: 2} = node_of(a)
      assert Map.has_key?(Dispatcher.snapshot(d).retries, {:compute_timeout, :w1})

      Dispatcher.workers_lost(d, "host-1", [:w1], "host lost")
      _ = Dispatcher.snapshot(d)

      assert [%{phase: :queued, key: ^k2}] = tickets_of(d, a)
      assert_one_ticket_each(d, [a])
      assert LostReplyLedger.charges() == %{k1 => 1}
      assert node_of(a).attempts == 2
      assert Dispatcher.snapshot(d).retries == %{}
    end
  end
end
