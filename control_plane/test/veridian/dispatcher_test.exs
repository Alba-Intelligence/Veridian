defmodule Veridian.DispatcherTest.FlakyLedger do
  @moduledoc """
  `Veridian.Ledger` with failures on demand. `fail_next/2` makes the next n calls
  of an operation answer `{:error, :ledger_down}` without touching the database.
  Every call is recorded with its arguments, so a test can see what was sent.
  """
  alias Veridian.Ledger

  def start_link, do: Agent.start_link(fn -> %{forced: %{}, calls: []} end, name: __MODULE__)

  @doc "The next n calls of `op` answer `{:error, :ledger_down}`."
  def fail_next(op, n), do: force(op, List.duplicate({:error, :ledger_down}, n))

  @doc "The next n calls of `op` answer `{:error, reason}`, a whole-bundle refusal."
  def refuse_next(op, n, reason), do: force(op, List.duplicate({:error, reason}, n))

  defp force(op, answers) do
    Agent.update(__MODULE__, fn s ->
      %{s | forced: Map.update(s.forced, op, answers, &(&1 ++ answers))}
    end)
  end

  def calls(op) do
    Agent.get(__MODULE__, fn s -> for {^op, args} <- Enum.reverse(s.calls), do: args end)
  end

  def dispatch_each(ids), do: call(:dispatch_each, [ids], fn -> Ledger.dispatch_each(ids) end)

  def recovery_set, do: call(:recovery_set, [], fn -> Ledger.recovery_set() end)

  # Fencing keys and the node read (D-104): passed through, recorded, never forced
  # unless a test asks.
  def new_keys(n), do: call(:new_keys, [n], fn -> Ledger.new_keys(n) end)

  def lookup(calc_id), do: call(:lookup, [calc_id], fn -> Ledger.lookup(calc_id) end)

  def start_ticket(calc_id, purpose, key, at),
    do: Ledger.start_ticket(calc_id, purpose, key, at)

  def clear_start(calc_id, purpose, key), do: Ledger.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: Ledger.clear_recovered_starts()

  def crash_bundle(items, opts),
    do: call(:crash_bundle, [items, opts], fn -> Ledger.crash_bundle(items, opts) end)

  def commit_bundle(items, opts),
    do: call(:commit_bundle, [items, opts], fn -> Ledger.commit_bundle(items, opts) end)

  # The attempt log (D-104): passed through, recorded.
  def open_attempts(assignments),
    do: call(:open_attempts, [assignments], fn -> Ledger.open_attempts(assignments) end)

  # A forced answer is taken first, in order; otherwise the real ledger answers.
  defp call(op, args, real) do
    forced =
      Agent.get_and_update(__MODULE__, fn s ->
        s = %{s | calls: [{op, args} | s.calls]}

        case Map.get(s.forced, op, []) do
          [answer | rest] -> {answer, %{s | forced: Map.put(s.forced, op, rest)}}
          [] -> {nil, s}
        end
      end)

    forced || real.()
  end
end

defmodule Veridian.DispatcherTest do
  use Veridian.DataCase, async: false

  alias Veridian.{Dispatcher, Id, Ledger}
  alias Veridian.DispatcherTest.FlakyLedger
  alias Veridian.Store.Node
  alias Veridian.Test.{FakeTransport, ManualClock}

  @as_of ~U[2026-11-20 00:00:00.000000Z]

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "dispatcher-#{n}"))

  # Creates pending nodes `from..from+count-1`, each bound to its own step.
  defp pending_nodes(from, count) do
    req = Ecto.UUID.generate()
    steps = for i <- from..(from + count - 1), do: {Ecto.UUID.generate(), i}
    {:ok, :ok} = Ledger.submit(req, Map.new(steps, fn {s, _} -> {s, []} end))
    Enum.each(steps, fn {s, i} -> {:ok, :created} = Ledger.bind(s, calc(i), @as_of) end)
    for i <- from..(from + count - 1), do: calc(i)
  end

  defp db_node(calc_id), do: Enum.find(Ash.read!(Node), &(&1.calc_digest == calc_id.digest))

  defp start_dispatcher(opts \\ []) do
    {:ok, clock} = ManualClock.start_link()
    {:ok, transport} = FakeTransport.start_link()
    test = self()

    defaults = [
      clock: ManualClock.clock(clock),
      transport: FakeTransport.transport(transport),
      mode: :manual,
      bundle_size: 2,
      queue_capacity: 10,
      start_timeout_ms: 1_000,
      retry_backoff_ms: 1_000,
      retry_backoff_max_ms: 8_000,
      alert_after: 3,
      alert: fn event -> send(test, {:alert, event}) end
    ]

    {:ok, d} = Dispatcher.start_link(Keyword.merge(defaults, opts))
    %{d: d, clock: clock, transport: transport}
  end

  defp queued_nodes(snap) do
    for {_id, t} <- snap.core.tickets, t.phase == :queued, do: t.node
  end

  describe "register, ready and auto assignment" do
    test "a ready worker takes queued tickets; an empty queue gives nothing" do
      %{d: d, transport: t} = start_dispatcher(mode: :auto, bundle_size: 2)
      [a, b, c] = pending_nodes(1, 3)

      assert {:ok, [:ok, :ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}, {c, 0}])
      assert FakeTransport.sent(t) == []

      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert [{:w1, jobs}] = FakeTransport.sent(t)
      assert Enum.map(jobs, & &1.calc_id) == [a, b]
      assert length(queued_nodes(Dispatcher.snapshot(d))) == 1

      assert :ok = Dispatcher.register_worker(d, :w2, :build)
      assert :ok = Dispatcher.worker_ready(d, :w2)
      _ = Dispatcher.snapshot(d)
      assert [{:w1, _}, {:w2, [%{calc_id: ^c}]}] = FakeTransport.sent(t)
      assert queued_nodes(Dispatcher.snapshot(d)) == []

      assert :ok = Dispatcher.register_worker(d, :w3, :build)
      assert :ok = Dispatcher.worker_ready(d, :w3)
      _ = Dispatcher.snapshot(d)
      assert length(FakeTransport.sent(t)) == 2
    end
  end

  describe "enqueue" do
    test "dispatches the nodes with room, queues their tickets, answers the rest" do
      {:ok, _} = FlakyLedger.start_link()
      %{d: d} = start_dispatcher(ledger: FlakyLedger, queue_capacity: 3)
      [a, b, c, e] = pending_nodes(1, 4)
      assert {:ok, _} = Ledger.dispatch(b)

      assert {:ok, [:ok, {:skipped, _}, :ok, :held_back]} =
               Dispatcher.enqueue(d, [{a, 0}, {b, 0}, {c, 0}, {e, 0}])

      # The ledger call carries only the items with room, each with its own key (D-104).
      assert [[[{^a, ka}, {^b, kb}, {^c, kc}]]] = FlakyLedger.calls(:dispatch_each)
      assert length(Enum.uniq([ka, kb, kc])) == 3

      assert db_node(a).status == :computing and db_node(a).attempts == 1
      assert db_node(c).status == :computing and db_node(c).attempts == 1
      assert db_node(e).status == :pending and db_node(e).attempts == 0

      snap = Dispatcher.snapshot(d)
      assert MapSet.new(queued_nodes(snap)) == MapSet.new([a, c])
      assert length(queued_nodes(snap)) == 2
      assert [%{calc_id: ^e}] = snap.held_back
    end

    test "a failing ledger answers :retrying per node, queues nothing, and retries the same write" do
      {:ok, _} = FlakyLedger.start_link()
      %{d: d, clock: c} = start_dispatcher(ledger: FlakyLedger)
      [a, b] = pending_nodes(1, 2)
      before = Dispatcher.snapshot(d)

      FlakyLedger.fail_next(:dispatch_each, 1)

      assert {:ok, [{:retrying, :ledger_down}, {:retrying, :ledger_down}]} =
               Dispatcher.enqueue(d, [{a, 0}, {b, 0}])

      # The write may have committed with its reply lost (D-104): nothing is queued,
      # and the dispatcher retries the same write with the same keys.
      snap = Dispatcher.snapshot(d)
      assert snap.core == before.core and snap.held_back == before.held_back
      assert [{:dispatch, _}] = Map.keys(snap.retries)
      assert db_node(a).status == :pending and db_node(a).attempts == 0
      assert db_node(b).status == :pending and db_node(b).attempts == 0

      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)
      assert [sent, sent] = FlakyLedger.calls(:dispatch_each)
      assert snap.retries == %{} and snap.failures == %{}
      assert MapSet.new(queued_nodes(snap)) == MapSet.new([a, b])
      assert db_node(a).attempts == 1 and db_node(b).attempts == 1
    end
  end

  describe "held back for capacity" do
    test "a failed write still answers and keeps each node by what became of it" do
      {:ok, _} = FlakyLedger.start_link()
      %{d: d} = start_dispatcher(ledger: FlakyLedger, queue_capacity: 1, bundle_size: 1)
      [a, b] = pending_nodes(1, 2)

      FlakyLedger.fail_next(:dispatch_each, 1)

      assert {:ok, [{:retrying, :ledger_down}, :held_back]} =
               Dispatcher.enqueue(d, [{a, 0}, {b, 0}])

      assert [%{calc_id: ^b}] = Dispatcher.snapshot(d).held_back
    end

    test "a refused first dispatch is kept, not lost: pending in the ledger, answered :held_back" do
      %{d: d} = start_dispatcher(queue_capacity: 1, bundle_size: 1)
      [a, b] = pending_nodes(1, 2)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{b, 3}])

      snap = Dispatcher.snapshot(d)
      assert [%{calc_id: ^b, priority: 3, spec: nil}] = snap.held_back
      assert queued_nodes(snap) == [a]
      assert db_node(b).status == :pending and db_node(b).attempts == 0
      refute Enum.any?(snap.core.tickets, fn {_, t} -> t.node == b end)
    end

    test "held items take the room an assignment frees, highest priority first, then oldest" do
      %{d: d, transport: t} = start_dispatcher(queue_capacity: 1, bundle_size: 1)
      [a, b, c, e] = pending_nodes(1, 4)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])

      assert {:ok, [:held_back, :held_back, :held_back]} =
               Dispatcher.enqueue(d, [{b, 0}, {c, 5}, {e, 5}])

      for w <- [:w1, :w2, :w3] do
        assert :ok = Dispatcher.register_worker(d, w, :build)
        assert :ok = Dispatcher.worker_ready(d, w)
      end

      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)

      # The assignment of a freed the room: c (priority 5, arrived first) is dispatched.
      snap = Dispatcher.snapshot(d)
      assert db_node(c).status == :computing and db_node(c).attempts == 1
      assert db_node(e).status == :pending and db_node(e).attempts == 0
      assert db_node(b).status == :pending and db_node(b).attempts == 0
      assert queued_nodes(snap) == [c]
      assert Enum.map(snap.held_back, & &1.calc_id) == [b, e]

      assert {:ok, [_]} = Dispatcher.assign(d, :w2)
      assert db_node(e).status == :computing
      assert db_node(b).status == :pending

      assert {:ok, [_]} = Dispatcher.assign(d, :w3)
      assert db_node(b).status == :computing and db_node(b).attempts == 1
      assert Dispatcher.snapshot(d).held_back == []

      assert [{:w1, [%{calc_id: ^a}]}, {:w2, [%{calc_id: ^c}]}, {:w3, [%{calc_id: ^e}]}] =
               FakeTransport.sent(t)
    end

    test "a fresh offer does not take room while an older held item waits for a failed release" do
      {:ok, _} = FlakyLedger.start_link()
      # The start timeout is long: it must not fire with the release retry at 1000 ms.
      %{d: d, clock: c} =
        start_dispatcher(
          ledger: FlakyLedger,
          queue_capacity: 1,
          bundle_size: 1,
          start_timeout_ms: 60_000
        )

      [a, b, x] = pending_nodes(1, 3)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)

      # The assignment frees room, but the ledger refuses the dispatch of b.
      FlakyLedger.fail_next(:dispatch_each, 1)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      assert Enum.map(Dispatcher.snapshot(d).held_back, & &1.calc_id) == [b]
      assert db_node(b).status == :pending

      # x has room, but b is older: x is held back too and makes no ledger call.
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{x, 0}])
      assert db_node(x).status == :pending and db_node(x).attempts == 0
      assert length(FlakyLedger.calls(:dispatch_each)) == 2

      # The retry of the failed dispatch takes b; x keeps waiting behind it.
      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)
      assert snap.failures == %{}
      assert db_node(b).status == :computing and db_node(b).attempts == 1

      assert Enum.map(snap.held_back, & &1.calc_id) == [x]
      assert db_node(x).status == :pending
    end

    test "a retry is requeued past the capacity and is never held back" do
      %{d: d} = start_dispatcher(queue_capacity: 1, bundle_size: 1)
      [a, b] = pending_nodes(1, 2)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)

      # The assignment takes a and dispatches b into the room it frees.
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      assert Dispatcher.snapshot(d).held_back == []

      # The worker dies holding a: a is requeued with its second attempt, past the capacity.
      Dispatcher.worker_exited(d, :w1, "killed")
      snap = Dispatcher.snapshot(d)
      assert snap.held_back == []
      assert db_node(a).status == :computing and db_node(a).attempts == 2
      assert Enum.sort(queued_nodes(snap)) == Enum.sort([a, b])
    end
  end

  describe "enqueue with a spec" do
    test "a 3-tuple item keeps its spec as the ticket payload, sent and requeued with it" do
      %{d: d, transport: t, clock: c} = start_dispatcher(bundle_size: 2, queue_capacity: 10)
      [a, b] = pending_nodes(1, 2)
      spec = %{model: :model_a, as_of: @as_of, inputs: [], prerequisites: []}

      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0, spec}, {b, 0, spec}])
      snap = Dispatcher.snapshot(d)
      assert Enum.all?(snap.core.tickets, fn {_, tk} -> tk.payload == spec end)

      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_, _]} = Dispatcher.assign(d, :w1)
      assert [{:w1, jobs}] = FakeTransport.sent(t)
      assert Enum.all?(jobs, &(&1.payload == spec))

      # The start timeout charges the culprit and requeues the rest: the requeued
      # tickets keep the spec.
      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)
      queued = for {_, tk} <- snap.core.tickets, tk.phase == :queued, do: tk
      assert queued != []
      assert Enum.all?(queued, &(&1.payload == spec))
    end

    test "a 2-tuple item has no payload" do
      %{d: d} = start_dispatcher()
      [a] = pending_nodes(1, 1)

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert [%{payload: nil}] = Map.values(Dispatcher.snapshot(d).core.tickets)
    end
  end

  defp valid_spec do
    %{
      model: Id.new!(:model_code, :sha256_v1, :crypto.hash(:sha256, "model")),
      as_of: @as_of,
      inputs: [],
      prerequisites: []
    }
  end

  describe "spec validation" do
    test "a refused spec is answered before the ledger is called; its node is untouched" do
      {:ok, _} = FlakyLedger.start_link()

      %{d: d} =
        start_dispatcher(
          ledger: FlakyLedger,
          validate_spec: &Veridian.Worker.Wire.validate_spec/1
        )

      [a, b] = pending_nodes(1, 2)

      assert {:ok, [{:invalid_spec, _}, :ok]} =
               Dispatcher.enqueue(d, [{a, 0, nil}, {b, 0, valid_spec()}])

      # Only the accepted item reaches the ledger.
      assert [[[{^b, _key}]]] = FlakyLedger.calls(:dispatch_each)
      assert db_node(a).status == :pending and db_node(a).attempts == 0
      assert queued_nodes(Dispatcher.snapshot(d)) == [b]
    end

    test "a valid spec is accepted by the production validator" do
      %{d: d} = start_dispatcher(validate_spec: &Veridian.Worker.Wire.validate_spec/1)
      [a] = pending_nodes(1, 1)

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0, valid_spec()}])
    end

    test "the default validator accepts a nil spec" do
      %{d: d} = start_dispatcher()
      [a] = pending_nodes(1, 1)

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0, nil}])
    end
  end

  describe "assign in manual mode" do
    test "one send with the jobs in bundle order, and the start timer armed at its deadline" do
      %{d: d, transport: t, clock: c} = start_dispatcher(bundle_size: 2)
      [a, b, x] = pending_nodes(1, 3)
      assert {:ok, [_, _, _]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}, {x, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert FakeTransport.sent(t) == []

      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)
      assert [{:w1, jobs}] = FakeTransport.sent(t)
      assert Enum.map(jobs, & &1.ticket_id) == [ta, tb]
      assert Enum.map(jobs, & &1.calc_id) == [a, b]
      assert Enum.all?(jobs, &(&1.purpose == :computation and is_nil(&1.payload)))

      %{armed: %{w1: %{kind: :start, token: tok}}} = Dispatcher.snapshot(d)
      assert [{1_000, _, {:dispatch_timer, :start, :w1, ^tok}}] = ManualClock.pending(c)
    end

    test "a send failure stops the worker without charging anything; tickets stay queued" do
      %{d: d, transport: t, clock: c} = start_dispatcher()
      [a, b] = pending_nodes(1, 2)
      assert {:ok, [_, _]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)

      FakeTransport.fail_next_send(t)
      assert {:error, :unreachable} = Dispatcher.assign(d, :w1)

      assert FakeTransport.sent(t) == []
      assert FakeTransport.stopped(t) == [{:w1, "send failed"}]
      assert ManualClock.pending(c) == []

      snap = Dispatcher.snapshot(d)
      assert snap.core.workers.w1.lifecycle == :stopped
      assert snap.armed == %{}
      assert MapSet.new(queued_nodes(snap)) == MapSet.new([a, b])
      assert Enum.all?(snap.core.tickets, fn {_, tk} -> tk.phase == :queued end)

      assert db_node(a).status == :computing and db_node(a).attempts == 1
      assert db_node(b).status == :computing and db_node(b).attempts == 1
    end
  end

  describe "auto mode offers" do
    test "enqueue offers the queued tickets to idle workers in worker-ref order" do
      %{d: d, transport: t} = start_dispatcher(mode: :auto, bundle_size: 2)
      assert :ok = Dispatcher.register_worker(d, :w2, :build)
      assert :ok = Dispatcher.worker_ready(d, :w2)
      _ = Dispatcher.snapshot(d)
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)

      nodes = pending_nodes(1, 3)
      assert {:ok, [:ok, :ok, :ok]} = Dispatcher.enqueue(d, Enum.map(nodes, &{&1, 0}))

      assert [{:w1, j1}, {:w2, j2}] = FakeTransport.sent(t)
      assert length(j1) == 2
      assert length(j2) == 1
      assert Enum.map(j1 ++ j2, & &1.calc_id) == nodes
    end
  end

  describe "start timeout" do
    test "charges only the culprit, requeues the rest, and stops the worker at capacity" do
      %{d: d, transport: t, clock: c} = start_dispatcher(bundle_size: 2, queue_capacity: 2)
      [a, b, x, y] = pending_nodes(1, 4)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)
      # The queue is back at capacity.
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{x, 0}, {y, 0}])

      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)

      # Culprit a: charged, computing again on its second attempt.
      assert db_node(a).status == :computing and db_node(a).attempts == 2
      # Bystander b: not charged, still computing on attempt 1.
      assert db_node(b).status == :computing and db_node(b).attempts == 1

      assert FakeTransport.stopped(t) == [{:w1, "start timeout"}]
      assert snap.core.workers.w1.lifecycle == :stopped
      assert snap.armed == %{}

      refute Map.has_key?(snap.core.tickets, ta)
      assert snap.core.tickets[tb].phase == :queued and snap.core.tickets[tb].node == b

      # x, y, b and a new ticket for a: the retry ignores the capacity of 2.
      queued = for {id, tk} <- snap.core.tickets, tk.phase == :queued, do: {id, tk.node}
      assert length(queued) == 4
      assert Enum.count(queued, fn {_, n} -> n == a end) == 1
      assert Enum.count(queued, fn {_, n} -> n == b end) == 1
      assert MapSet.new(Enum.map(queued, &elem(&1, 1))) == MapSet.new([a, b, x, y])
    end

    test "at the last attempt the culprit node fails and gets no new ticket" do
      %{d: d, transport: t, clock: c} = start_dispatcher(bundle_size: 1)
      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)

      ManualClock.advance(c, 1_000)
      # snapshot/1 returns only after the dispatcher has handled the timer.
      assert [retry_id] = queued_ids(Dispatcher.snapshot(d))
      assert db_node(a).status == :computing and db_node(a).attempts == 2

      assert :ok = Dispatcher.register_worker(d, :w2, :build)
      assert :ok = Dispatcher.worker_ready(d, :w2)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [^retry_id]} = Dispatcher.assign(d, :w2)

      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)
      assert db_node(a).status == :failed and db_node(a).attempts == 2
      assert FakeTransport.stopped(t) == [{:w1, "start timeout"}, {:w2, "start timeout"}]

      assert snap.core.tickets == %{}
      assert queued_ids(snap) == []
    end
  end

  describe "timer tokens" do
    test "a stale or foreign timer message does nothing; arming again leaves one timer" do
      %{d: d, transport: t, clock: c} = start_dispatcher(bundle_size: 1)
      [a, b] = pending_nodes(1, 2)
      assert {:ok, [_, _]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)

      %{armed: %{w1: %{token: tok1}}} = before = Dispatcher.snapshot(d)
      send(d, {:dispatch_timer, :start, :w1, tok1 - 1})
      send(d, {:dispatch_timer, :start, :w2, tok1})
      assert Dispatcher.snapshot(d) == before
      assert FakeTransport.stopped(t) == []

      # Test-only state change: no public call returns a worker to idle in this slice.
      :sys.replace_state(d, fn s ->
        %{
          s
          | core: %{s.core | workers: Map.update!(s.core.workers, :w1, &%{&1 | lifecycle: :idle})}
        }
      end)

      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      %{armed: %{w1: %{token: tok2}}} = Dispatcher.snapshot(d)
      assert tok2 != tok1

      # One pending start timer: the first was cancelled when the second was armed.
      assert [{1_000, _, {:dispatch_timer, :start, :w1, ^tok2}}] = ManualClock.pending(c)

      # The superseded token no longer acts.
      before_stale = Dispatcher.snapshot(d)
      send(d, {:dispatch_timer, :start, :w1, tok1})
      assert Dispatcher.snapshot(d) == before_stale
      assert FakeTransport.stopped(t) == []
    end
  end

  describe "a failing ledger on the start timeout" do
    test "changes nothing, retries with doubling backoff, alerts, completes after recovery" do
      {:ok, _} = FlakyLedger.start_link()

      %{d: d, transport: t, clock: c} =
        start_dispatcher(ledger: FlakyLedger, bundle_size: 1, alert_after: 2)

      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      before = Dispatcher.snapshot(d)

      # First timeout: the ledger fails, nothing changes, a retry is due after 1000 ms.
      FlakyLedger.fail_next(:crash_bundle, 2)
      ManualClock.advance(c, 1_000)
      snap1 = Dispatcher.snapshot(d)
      assert snap1.core == before.core
      assert snap1.armed == %{}
      assert snap1.failures == %{{:start_timeout, :w1} => 1}
      assert FakeTransport.stopped(t) == []
      refute_received {:alert, _}
      assert [{2_000, _, {:retry, {:start_timeout, :w1}, _}}] = ManualClock.pending(c)

      # One ms short of the retry: nothing runs.
      ManualClock.advance(c, 999)
      assert Dispatcher.snapshot(d).failures == %{{:start_timeout, :w1} => 1}

      # Second failure at the retry: the alert fires at the alert_after-th failure, the next backoff doubles.
      ManualClock.advance(c, 1)
      snap2 = Dispatcher.snapshot(d)
      assert snap2.failures == %{{:start_timeout, :w1} => 2}
      assert_received {:alert, {:ledger_failing, {:start_timeout, :w1}, 2}}
      assert [{4_000, _, {:retry, {:start_timeout, :w1}, _}}] = ManualClock.pending(c)

      # The ledger has recovered: the retry completes the timeout.
      ManualClock.advance(c, 2_000)
      snap3 = Dispatcher.snapshot(d)
      assert snap3.failures == %{}
      assert FakeTransport.stopped(t) == [{:w1, "start timeout"}]
      assert snap3.core.workers.w1.lifecycle == :stopped
      assert db_node(a).status == :computing and db_node(a).attempts == 2
      assert [_] = queued_ids(snap3)
    end

    test "a retry is dropped when the worker has stopped meanwhile" do
      {:ok, _} = FlakyLedger.start_link()
      %{d: d, clock: c} = start_dispatcher(ledger: FlakyLedger, bundle_size: 1)
      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)

      FlakyLedger.fail_next(:crash_bundle, 1)
      ManualClock.advance(c, 1_000)
      assert Dispatcher.snapshot(d).failures == %{{:start_timeout, :w1} => 1}

      # Test-only state change: the worker is stopped while the retry waits.
      :sys.replace_state(d, fn s ->
        {:ok, core, _charged} = Veridian.Dispatch.worker_gone(s.core, :w1, "test", :lost)
        %{s | core: core}
      end)

      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)
      assert snap.failures == %{}
      assert length(FlakyLedger.calls(:crash_bundle)) == 1
      refute_received {:alert, _}
    end
  end

  describe "worker reports" do
    test "started replaces the start timer by a compute timer with its deadline" do
      %{d: d, clock: c} = start_dispatcher(bundle_size: 1, compute_timeout_ms: 5_000)
      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      assert [{1_000, _, {:dispatch_timer, :start, :w1, _}}] = ManualClock.pending(c)

      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      %{armed: %{w1: %{kind: :compute, token: tok}}} = Dispatcher.snapshot(d)
      assert [{5_000, _, {:dispatch_timer, :compute, :w1, ^tok, ^ta}}] = ManualClock.pending(c)
    end

    test "happy path: each success, then one commit completes the nodes and auto offers new work" do
      %{d: d, transport: t} = start_dispatcher(mode: :auto, bundle_size: 2)
      [a, b, x] = pending_nodes(1, 3)
      assert {:ok, [:ok, :ok, :ok]} = Dispatcher.enqueue(d, Enum.map([a, b, x], &{&1, 0}))
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert [{:w1, [ja, jb]}] = FakeTransport.sent(t)

      for {job, node} <- [{ja, a}, {jb, b}] do
        Dispatcher.report_started(d, :w1, job.ticket_id)
        _ = Dispatcher.snapshot(d)
        Dispatcher.report_success(d, :w1, job.ticket_id, :ref, result_for(node))
        _ = Dispatcher.snapshot(d)
      end

      assert db_node(a).status == :complete
      assert db_node(b).status == :complete

      snap = Dispatcher.snapshot(d)
      assert [{tx, %{node: ^x, phase: :assigned}}] = Map.to_list(snap.core.tickets)
      assert snap.core.workers.w1.lifecycle == :busy
      assert db_node(x).status == :computing
      assert [{:w1, _}, {:w1, [%{calc_id: ^x, ticket_id: ^tx}]}] = FakeTransport.sent(t)
    end

    test "rejection commits the node as failed and the worker is idle again" do
      %{d: d} = start_dispatcher(bundle_size: 1)
      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)

      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_rejection(d, :w1, ta, "bad input")
      _ = Dispatcher.snapshot(d)

      assert db_node(a).status == :failed
      snap = Dispatcher.snapshot(d)
      assert snap.core.tickets == %{}
      assert snap.core.workers.w1.lifecycle == :idle
      assert snap.armed == %{}
    end

    test "a bundle of three: the start timer is armed again after each report, commit after the last" do
      %{d: d, clock: c} = start_dispatcher(bundle_size: 3, compute_timeout_ms: 5_000)
      [a, b, x] = pending_nodes(1, 3)
      assert {:ok, [:ok, :ok, :ok]} = Dispatcher.enqueue(d, Enum.map([a, b, x], &{&1, 0}))
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [t1, t2, t3]} = Dispatcher.assign(d, :w1)

      Dispatcher.report_started(d, :w1, t1)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_success(d, :w1, t1, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert %{armed: %{w1: %{kind: :start}}} = Dispatcher.snapshot(d)
      assert [{1_000, _, {:dispatch_timer, :start, :w1, _}}] = ManualClock.pending(c)
      assert db_node(a).status == :computing

      Dispatcher.report_started(d, :w1, t2)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_success(d, :w1, t2, :ref, result_for(b))
      _ = Dispatcher.snapshot(d)
      assert %{armed: %{w1: %{kind: :start}}} = Dispatcher.snapshot(d)
      assert db_node(a).status == :computing
      assert db_node(b).status == :computing

      Dispatcher.report_started(d, :w1, t3)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_success(d, :w1, t3, :ref, result_for(x))
      _ = Dispatcher.snapshot(d)
      assert db_node(a).status == :complete
      assert db_node(b).status == :complete
      assert db_node(x).status == :complete
      snap = Dispatcher.snapshot(d)
      assert snap.core.tickets == %{}
      assert snap.armed == %{}
    end
  end

  describe "compute timeout" do
    test "the culprit is charged and requeued, bystanders are requeued uncharged, the worker stops" do
      %{d: d, transport: t, clock: c} =
        start_dispatcher(bundle_size: 2, queue_capacity: 2, compute_timeout_ms: 5_000)

      [a, b, x, y] = pending_nodes(1, 4)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{x, 0}, {y, 0}])

      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)
      ManualClock.advance(c, 5_000)
      snap = Dispatcher.snapshot(d)

      assert db_node(a).status == :computing and db_node(a).attempts == 2
      assert db_node(b).status == :computing and db_node(b).attempts == 1
      assert FakeTransport.stopped(t) == [{:w1, "timeout"}]
      assert snap.core.workers.w1.lifecycle == :stopped
      assert snap.armed == %{}

      refute Map.has_key?(snap.core.tickets, ta)
      assert snap.core.tickets[tb].phase == :queued and snap.core.tickets[tb].node == b

      # x, y, b and a new ticket for a: the retry ignores the capacity of 2.
      queued = for {_id, tk} <- snap.core.tickets, tk.phase == :queued, do: tk.node
      assert length(queued) == 4
      assert Enum.count(queued, &(&1 == a)) == 1
      assert Enum.count(queued, &(&1 == b)) == 1
    end

    test "at the last attempt the culprit node fails and gets no new ticket" do
      %{d: d, transport: t, clock: c} =
        start_dispatcher(bundle_size: 1, compute_timeout_ms: 5_000)

      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      ManualClock.advance(c, 5_000)
      assert [retry_id] = queued_ids(Dispatcher.snapshot(d))
      assert db_node(a).status == :computing and db_node(a).attempts == 2

      assert :ok = Dispatcher.register_worker(d, :w2, :build)
      assert :ok = Dispatcher.worker_ready(d, :w2)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [^retry_id]} = Dispatcher.assign(d, :w2)
      Dispatcher.report_started(d, :w2, retry_id)
      _ = Dispatcher.snapshot(d)

      ManualClock.advance(c, 5_000)
      snap = Dispatcher.snapshot(d)
      assert db_node(a).status == :failed and db_node(a).attempts == 2
      assert FakeTransport.stopped(t) == [{:w1, "timeout"}, {:w2, "timeout"}]
      assert snap.core.tickets == %{}
      assert queued_ids(snap) == []
    end

    test "a stale timer token or a wrong ticket id does nothing" do
      %{d: d, transport: t, clock: c} =
        start_dispatcher(bundle_size: 2, compute_timeout_ms: 5_000)

      [a, b] = pending_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      %{armed: %{w1: %{kind: :compute, token: tok}}} = before = Dispatcher.snapshot(d)
      send(d, {:dispatch_timer, :compute, :w1, tok - 1, ta})
      # tb is assigned but never started: it is not the running ticket.
      send(d, {:dispatch_timer, :compute, :w1, tok, tb})
      assert Dispatcher.snapshot(d) == before
      assert FakeTransport.stopped(t) == []
      assert [{5_000, _, {:dispatch_timer, :compute, :w1, ^tok, ^ta}}] = ManualClock.pending(c)
    end

    test "a report for a ticket that is not running keeps the failed timeout retry" do
      {:ok, _} = FlakyLedger.start_link()

      %{d: d, transport: t, clock: c} =
        start_dispatcher(
          ledger: FlakyLedger,
          bundle_size: 2,
          compute_timeout_ms: 5_000,
          retry_backoff_ms: 1_000
        )

      [a, b] = pending_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      # The compute timeout fires and its crash write fails: a retry is pending.
      FlakyLedger.fail_next(:crash_bundle, 1)
      ManualClock.advance(c, 5_000)
      assert Map.has_key?(Dispatcher.snapshot(d).retries, {:compute_timeout, :w1})

      # tb is assigned and not started: its report is progress, but not on the running ticket.
      Dispatcher.report_success(d, :w1, tb, :ref, result_for(b))
      snap = Dispatcher.snapshot(d)

      assert Map.has_key?(snap.retries, {:compute_timeout, :w1}),
             "the report for tb dropped the pending compute timeout retry"

      # The retry runs: ta is charged and the worker stops; tb is requeued uncharged.
      ManualClock.advance(c, 1_000)
      snap = Dispatcher.snapshot(d)
      assert FakeTransport.stopped(t) == [{:w1, "timeout"}]
      assert snap.core.workers.w1.lifecycle == :stopped
      assert snap.retries == %{}
      assert snap.armed == %{}
      refute Map.has_key?(snap.core.tickets, ta)
      assert db_node(a).attempts == 2
      assert db_node(b).attempts == 1
      # tb is back in the queue with its node; a gets a new ticket, as in the test above.
      queued = for id <- queued_ids(snap), do: snap.core.tickets[id].node
      assert Enum.count(queued, &(&1 == b)) == 1
      assert Enum.count(queued, &(&1 == a)) == 1
      assert length(queued) == 2
    end
  end

  describe "worker exit" do
    test "worker_exited charges only the next ticket due when nothing runs; the reported one is requeued uncharged" do
      %{d: d, transport: t} = start_dispatcher(bundle_size: 2)
      [a, b] = pending_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      # ta is reported (a bystander, uncharged), tb is only assigned and nothing is
      # running: tb is the ticket due next, so it is the one charged.
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)

      snap = Dispatcher.snapshot(d)
      assert db_node(a).status == :computing and db_node(a).attempts == 1
      assert db_node(b).status == :computing and db_node(b).attempts == 2
      # The bystander keeps its ticket and is queued; the charged ticket is replaced.
      assert %{phase: :queued, node: ^a} = Map.fetch!(snap.core.tickets, ta)
      refute Map.has_key?(snap.core.tickets, tb)
      queued = for {_id, tk} <- snap.core.tickets, tk.phase == :queued, do: tk.node
      assert Enum.sort(queued) == Enum.sort([a, b])
      assert FakeTransport.stopped(t) == [{:w1, "killed"}]
      assert snap.core.workers.w1.lifecycle == :stopped
      assert snap.armed == %{}
    end

    test "a process exit charges the running ticket only and requeues the others uncharged" do
      %{d: d, transport: t} = start_dispatcher(bundle_size: 2)
      [a, b] = pending_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)
      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)

      snap = Dispatcher.snapshot(d)
      assert db_node(a).status == :computing and db_node(a).attempts == 2
      assert db_node(b).status == :computing and db_node(b).attempts == 1
      refute Map.has_key?(snap.core.tickets, ta)
      assert %{phase: :queued, node: ^b} = Map.fetch!(snap.core.tickets, tb)
      assert FakeTransport.stopped(t) == [{:w1, "killed"}]
    end

    test "a process exit with nothing started charges the ticket due next and no other" do
      %{d: d, transport: t} = start_dispatcher(bundle_size: 2)
      [a, b] = pending_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)

      snap = Dispatcher.snapshot(d)
      assert db_node(a).attempts == 2
      assert db_node(b).attempts == 1
      refute Map.has_key?(snap.core.tickets, ta)
      assert %{phase: :queued, node: ^b} = Map.fetch!(snap.core.tickets, tb)
      assert FakeTransport.stopped(t) == [{:w1, "killed"}]
    end

    test "a node at its last attempt fails with no ticket when its worker exits" do
      %{d: d, transport: t} = start_dispatcher(bundle_size: 1)
      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)

      assert [retry_id] = queued_ids(Dispatcher.snapshot(d))
      assert :ok = Dispatcher.register_worker(d, :w2, :build)
      assert :ok = Dispatcher.worker_ready(d, :w2)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [^retry_id]} = Dispatcher.assign(d, :w2)

      Dispatcher.worker_exited(d, :w2, "killed")
      _ = Dispatcher.snapshot(d)
      snap = Dispatcher.snapshot(d)
      assert db_node(a).status == :failed and db_node(a).attempts == 2
      assert snap.core.tickets == %{}
      assert FakeTransport.stopped(t) == [{:w1, "killed"}, {:w2, "killed"}]
    end

    test "a host loss with nothing started charges nobody and makes no ledger call" do
      {:ok, _} = FlakyLedger.start_link()
      %{d: d, transport: t} = start_dispatcher(ledger: FlakyLedger, bundle_size: 2)
      [a, b] = pending_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      Dispatcher.worker_lost(d, :w1)
      _ = Dispatcher.snapshot(d)

      snap = Dispatcher.snapshot(d)
      assert db_node(a).attempts == 1 and db_node(b).attempts == 1
      assert Enum.sort(queued_ids(snap)) == Enum.sort([ta, tb])
      assert FlakyLedger.calls(:crash_bundle) == []
      assert FakeTransport.stopped(t) == [{:w1, "lost"}]
      assert snap.core.workers.w1.lifecycle == :stopped
    end

    test "a host loss with a running ticket charges that ticket only" do
      %{d: d, transport: t} = start_dispatcher(bundle_size: 2)
      [a, b] = pending_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)
      Dispatcher.worker_lost(d, :w1)
      _ = Dispatcher.snapshot(d)

      snap = Dispatcher.snapshot(d)
      assert db_node(a).attempts == 2
      assert db_node(b).attempts == 1
      assert %{phase: :queued, node: ^b} = Map.fetch!(snap.core.tickets, tb)
      refute Map.has_key?(snap.core.tickets, ta)
      assert FakeTransport.stopped(t) == [{:w1, "lost"}]
    end

    test "an unknown or already gone worker is ignored" do
      %{d: d, transport: t} = start_dispatcher(bundle_size: 1)
      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      before = Dispatcher.snapshot(d)

      Dispatcher.worker_exited(d, :ghost, "x")
      _ = Dispatcher.snapshot(d)
      assert Dispatcher.snapshot(d) == before

      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)
      after_first = Dispatcher.snapshot(d)
      Dispatcher.worker_exited(d, :w1, "killed")
      _ = Dispatcher.snapshot(d)
      assert Dispatcher.snapshot(d) == after_first
      assert FakeTransport.stopped(t) == [{:w1, "killed"}]
    end
  end

  describe "a failing ledger on commit" do
    test "state keeps the report, backoff doubles, alerts, commits after recovery" do
      {:ok, _} = FlakyLedger.start_link()
      %{d: d, clock: c} = start_dispatcher(ledger: FlakyLedger, bundle_size: 1, alert_after: 2)
      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      FlakyLedger.fail_next(:commit_bundle, 2)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)

      snap1 = Dispatcher.snapshot(d)
      assert snap1.core.tickets[ta].phase == :reported
      assert snap1.core.workers.w1.lifecycle == :busy
      assert db_node(a).status == :computing
      assert snap1.failures == %{{:commit, :w1} => 1}
      assert [{1_000, _, {:retry, {:commit, :w1}, _}}] = ManualClock.pending(c)
      refute_received {:alert, _}

      ManualClock.advance(c, 999)
      assert Dispatcher.snapshot(d).failures == %{{:commit, :w1} => 1}

      ManualClock.advance(c, 1)
      assert Dispatcher.snapshot(d).failures == %{{:commit, :w1} => 2}
      assert_received {:alert, {:ledger_failing, {:commit, :w1}, 2}}
      assert [{3_000, _, {:retry, {:commit, :w1}, _}}] = ManualClock.pending(c)

      ManualClock.advance(c, 2_000)
      snap3 = Dispatcher.snapshot(d)
      assert snap3.failures == %{}
      assert db_node(a).status == :complete
      assert snap3.core.tickets == %{}
      assert snap3.core.workers.w1.lifecycle == :idle
      assert length(FlakyLedger.calls(:commit_bundle)) == 3
    end

    test "a whole-bundle refusal is retried at the maximum backoff and alerted at the third failure" do
      {:ok, _} = FlakyLedger.start_link()

      %{d: d, clock: c} =
        start_dispatcher(
          ledger: FlakyLedger,
          bundle_size: 1,
          retry_backoff_ms: 1_000,
          retry_backoff_max_ms: 2_000,
          alert_after: 3
        )

      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      FlakyLedger.refuse_next(:commit_bundle, 3, :unknown_node)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert [{1_000, _, {:retry, {:commit, :w1}, _}}] = ManualClock.pending(c)

      # Second failure at 1000: backoff doubles to 2000.
      ManualClock.advance(c, 1_000)
      _ = Dispatcher.snapshot(d)
      assert [{3_000, _, {:retry, {:commit, :w1}, _}}] = ManualClock.pending(c)
      refute_received {:alert, _}

      # Third failure at 3000: the alert fires, the backoff is capped at 2000.
      ManualClock.advance(c, 2_000)
      _ = Dispatcher.snapshot(d)
      assert_received {:alert, {:ledger_failing, {:commit, :w1}, 3}}
      assert [{5_000, _, {:retry, {:commit, :w1}, _}}] = ManualClock.pending(c)
      assert db_node(a).status == :computing

      ManualClock.advance(c, 2_000)
      _ = Dispatcher.snapshot(d)
      assert db_node(a).status == :complete
      assert Dispatcher.snapshot(d).core.tickets == %{}
      assert length(FlakyLedger.calls(:commit_bundle)) == 4
    end
  end

  describe "skipped answers and on_settled" do
    # D-104: a node already complete under the ticket's own key is a replay of a
    # committed write, so it settles like one (it was alerted as skipped before).
    test "a node already settled under the ticket's key: adopted, settled, not requeued" do
      me = self()

      %{d: d} =
        start_dispatcher(bundle_size: 1, on_settled: fn event -> send(me, {:settled, event}) end)

      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      # The test settles the node in the ledger before the worker reports.
      assert db_node(a).status == :computing
      Ledger.succeed(a, result_for(a))
      assert db_node(a).status == :complete

      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)

      assert_received {:settled, {^a, :settled}}
      refute_received {:alert, _}
      snap = Dispatcher.snapshot(d)
      assert snap.core.tickets == %{}
      assert snap.core.workers.w1.lifecycle == :idle
      assert queued_ids(snap) == []
    end

    test "on_settled is called with each settled answer after the commit" do
      me = self()

      %{d: d} =
        start_dispatcher(bundle_size: 2, on_settled: fn event -> send(me, {:settled, event}) end)

      [a, b] = pending_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      refute_received {:settled, _}
      Dispatcher.report_success(d, :w1, tb, :ref, result_for(b))
      _ = Dispatcher.snapshot(d)

      assert_received {:settled, {^a, :settled}}
      assert_received {:settled, {^b, :settled}}
      refute_received {:settled, _}
    end
  end

  describe "stale retries and timers (review of package 5)" do
    test "a start timeout retry left by a failed write charges nothing once the worker has moved on" do
      {:ok, _} = FlakyLedger.start_link()

      %{d: d, clock: c, transport: t} =
        start_dispatcher(
          ledger: FlakyLedger,
          bundle_size: 2,
          start_timeout_ms: 1_000,
          retry_backoff_ms: 1_000,
          retry_backoff_max_ms: 8_000
        )

      [a, b] = pending_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      FlakyLedger.fail_next(:crash_bundle, 1)
      ManualClock.advance(c, 1_000)
      assert Dispatcher.snapshot(d).failures == %{{:start_timeout, :w1} => 1}

      # The worker moves on: ta is started and reported, tb is waiting again.
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert Dispatcher.snapshot(d).failures == %{}

      # The old retry is still on the clock. Running it now must do nothing.
      assert :ok = ManualClock.fire(c, &match?({:retry, {:start_timeout, :w1}, _}, &1))
      snap = Dispatcher.snapshot(d)

      assert length(FlakyLedger.calls(:crash_bundle)) == 1
      assert snap.core.tickets[tb].phase == :assigned
      assert snap.core.tickets[tb].started == false
      assert snap.core.workers.w1.lifecycle == :busy
      assert snap.failures == %{}
      assert FakeTransport.stopped(t) == []
      assert db_node(b).status == :computing and db_node(b).attempts == 1
    end

    test "a compute timeout retry left by a failed write is dropped when the worker reports success" do
      {:ok, _} = FlakyLedger.start_link()

      %{d: d, clock: c, transport: t} =
        start_dispatcher(
          ledger: FlakyLedger,
          bundle_size: 1,
          compute_timeout_ms: 5_000,
          retry_backoff_ms: 1_000
        )

      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      FlakyLedger.fail_next(:crash_bundle, 1)
      ManualClock.advance(c, 5_000)
      assert Dispatcher.snapshot(d).failures == %{{:compute_timeout, :w1} => 1}

      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      _ = Dispatcher.snapshot(d)
      assert Dispatcher.snapshot(d).failures == %{}
      assert db_node(a).status == :complete

      assert :ok = ManualClock.fire(c, &match?({:retry, {:compute_timeout, :w1}, _}, &1))
      _ = Dispatcher.snapshot(d)

      assert length(FlakyLedger.calls(:crash_bundle)) == 1
      assert db_node(a).status == :complete
      assert FakeTransport.stopped(t) == []
    end

    test "a report for B while A is running keeps the compute timer of A" do
      %{d: d, clock: c} = start_dispatcher(bundle_size: 2, compute_timeout_ms: 5_000)
      [a, b] = pending_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)

      Dispatcher.report_started(d, :w1, ta)
      %{armed: %{w1: %{kind: :compute, token: tok}}} = Dispatcher.snapshot(d)

      # The worker reports B while A is still running (the order the worker sent is not checked here).
      Dispatcher.report_success(d, :w1, tb, :ref, result_for(b))
      snap = Dispatcher.snapshot(d)

      assert %{w1: %{kind: :compute, token: ^tok}} = snap.armed
      assert [{5_000, _, {:dispatch_timer, :compute, :w1, ^tok, ^ta}}] = ManualClock.pending(c)
      assert snap.core.tickets[ta].phase == :assigned and snap.core.tickets[ta].started
    end

    test "a failed stop_worker is alerted: ledger changes are kept, the requeue is made, no crash" do
      %{d: d, clock: c, transport: t} =
        start_dispatcher(bundle_size: 1, compute_timeout_ms: 5_000)

      [a] = pending_nodes(1, 1)
      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, ta)
      _ = Dispatcher.snapshot(d)

      FakeTransport.fail_next_stop(t)
      ManualClock.advance(c, 5_000)
      snap = Dispatcher.snapshot(d)

      assert_received {:alert, {:stop_worker_failed, :w1, {:error, :unreachable}}}
      assert db_node(a).status == :computing and db_node(a).attempts == 2
      assert snap.core.workers.w1.lifecycle == :stopped
      assert [_] = queued_ids(snap)
      assert FakeTransport.stopped(t) == [{:w1, "timeout"}]
    end

    test "a recomputation rejected in the ledger is requeued with its payload, then its cycle ends" do
      %{d: d, calc: a} = remat_setup(bundle_size: 1)

      assert {:ok, [tr]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, tr)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_rejection(d, :w1, tr, "bad")
      snap = Dispatcher.snapshot(d)

      assert [%{node: ^a, purpose: :recomputation, payload: %{rebuild: 1}}] = queued_tickets(snap)

      assert {:ok, [tr2]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, tr2)
      _ = Dispatcher.snapshot(d)
      Dispatcher.report_rejection(d, :w1, tr2, "bad again")
      assert Dispatcher.snapshot(d).core.tickets == %{}
    end

    test "a recomputation whose compute times out is requeued with its payload" do
      %{d: d, clock: c, calc: a} = remat_setup(bundle_size: 1, compute_timeout_ms: 5_000)

      assert {:ok, [tr]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, tr)
      _ = Dispatcher.snapshot(d)
      ManualClock.advance(c, 5_000)
      snap = Dispatcher.snapshot(d)

      assert [%{node: ^a, purpose: :recomputation, payload: %{rebuild: 1}}] = queued_tickets(snap)
      assert snap.core.workers.w1.lifecycle == :stopped
    end

    test "a worker exit while a commit retry is pending requeues the reported tickets uncharged and drops the retry" do
      {:ok, _} = FlakyLedger.start_link()

      %{d: d, clock: c, transport: t} =
        start_dispatcher(
          ledger: FlakyLedger,
          bundle_size: 2,
          compute_timeout_ms: 5_000,
          retry_backoff_ms: 10_000
        )

      [a, b, x, y] = pending_nodes(1, 4)
      assert {:ok, [:ok, :ok, :ok, :ok]} = Dispatcher.enqueue(d, Enum.map([a, b, x, y], &{&1, 0}))
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [ta, tb]} = Dispatcher.assign(d, :w1)
      assert :ok = Dispatcher.register_worker(d, :w2, :build)
      assert :ok = Dispatcher.worker_ready(d, :w2)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [tx, ty]} = Dispatcher.assign(d, :w2)

      # w1 reports both of its tickets; the commit fails and waits for a retry.
      FlakyLedger.fail_next(:commit_bundle, 1)
      Dispatcher.report_started(d, :w1, ta)
      Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
      Dispatcher.report_started(d, :w1, tb)
      Dispatcher.report_success(d, :w1, tb, :ref, result_for(b))
      _ = Dispatcher.snapshot(d)
      assert Dispatcher.snapshot(d).failures == %{{:commit, :w1} => 1}

      # w2 times out on x: x is charged, y is a bystander, requeued with no ledger call.
      Dispatcher.report_started(d, :w2, tx)
      _ = Dispatcher.snapshot(d)
      ManualClock.advance(c, 5_000)
      _ = Dispatcher.snapshot(d)
      assert db_node(y).attempts == 1 and db_node(y).status == :computing

      # w1 exits while its commit retry is pending.
      Dispatcher.worker_exited(d, :w1, "killed")
      snap = Dispatcher.snapshot(d)

      # Nothing of w1 is running or assigned, so the exit charges nobody: a and b
      # are reported bystanders, requeued uncharged.
      assert snap.failures == %{}
      assert db_node(a).status == :computing and db_node(a).attempts == 1
      assert db_node(b).status == :computing and db_node(b).attempts == 1
      assert db_node(x).status == :computing and db_node(x).attempts == 2
      assert db_node(y).status == :computing and db_node(y).attempts == 1
      assert Enum.sort(Enum.map(queued_tickets(snap), & &1.node)) == Enum.sort([a, b, x, y])

      # The old commit retry is still on the clock; it must find nothing to commit.
      assert :ok = ManualClock.fire(c, &match?({:retry, {:commit, :w1}, _}, &1))
      _ = Dispatcher.snapshot(d)
      assert length(FlakyLedger.calls(:commit_bundle)) == 1
      assert FakeTransport.stopped(t) == [{:w2, "timeout"}, {:w1, "killed"}]
    end
  end

  # Test-only: the public enqueue/2 queues computations only. A recomputation is put into
  # the dispatch core directly, as the ledger's rematerialisation would hand it over.
  # The ticket carries the recomputation's key, as the ledger keeps it (D-104).
  defp inject_recomputation(d, calc, payload) do
    key = Map.get(Ledger.lookup(calc), :remat_key)

    :sys.replace_state(d, fn s ->
      id = s.next_id + 1

      {:ok, core} =
        Veridian.Dispatch.enqueue(s.core, id, calc, :recomputation, 0, payload, key: key)

      %{s | core: core, next_id: id}
    end)
  end

  # Completes one node through the dispatcher, purges it, and starts its recomputation
  # in the ledger. Worker w1 is idle afterwards.
  defp remat_setup(opts) do
    %{d: d, transport: t, clock: c} = start_dispatcher(opts)
    a = calc(200)
    req = Ecto.UUID.generate()
    step = Ecto.UUID.generate()
    {:ok, :ok} = Ledger.submit(req, %{step => []})
    {:ok, :created} = Ledger.bind(step, a, @as_of)
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
    assert :ok = Dispatcher.register_worker(d, :w1, :build)
    assert :ok = Dispatcher.worker_ready(d, :w1)
    _ = Dispatcher.snapshot(d)
    assert {:ok, [ta]} = Dispatcher.assign(d, :w1)
    Dispatcher.report_started(d, :w1, ta)
    Dispatcher.report_success(d, :w1, ta, :ref, result_for(a))
    _ = Dispatcher.snapshot(d)
    assert db_node(a).status == :complete

    # The first request's step must be done before the payload can be purged.
    {:ok, _} = Ledger.step_done(step)
    {:ok, _} = Ledger.cool(a)
    {:ok, _} = Ledger.purge(a)
    req2 = Ecto.UUID.generate()
    step2 = Ecto.UUID.generate()
    {:ok, :ok} = Ledger.submit(req2, %{step2 => []})
    assert {:ok, :existing} = Ledger.bind(step2, a, @as_of)

    inject_recomputation(d, a, %{rebuild: 1})
    %{d: d, transport: t, clock: c, calc: a}
  end

  defp queued_tickets(snap) do
    for {_id, t} <- snap.core.tickets, t.phase == :queued, do: t
  end

  defp result_for(calc_id),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "result:" <> calc_id.digest))

  defp queued_ids(snap) do
    for {id, t} <- snap.core.tickets, t.phase == :queued, do: id
  end

  # Nodes `from..` bound and dispatched: computing, one attempt each.
  defp computing_nodes(from, count) do
    calcs = pending_nodes(from, count)
    Enum.each(calcs, fn c -> {:ok, _} = Ledger.dispatch(c) end)
    calcs
  end

  # A complete node whose payload is purged and recomputed: one recomputation in flight.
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

  defp recipe, do: fn _calc, _purpose -> {:ok, valid_spec(), 0} end

  describe "recovery after a restart (open question b)" do
    test "a restart requeues the computing nodes uncharged, with no ledger write; a worker takes them" do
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
