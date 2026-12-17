defmodule Veridian.DispatcherAttemptsTest.CalcStore do
  @moduledoc """
  `Veridian.CalcStore` for the dispatcher that records the attempt and write calls,
  options included, and makes the failable ones answer `{:error, :calc_store_down}`
  on demand (`fail_next/2`). A failing call touches no database; the others pass
  through to the real calculation store.
  """

  alias Veridian.CalcStore

  def start_link, do: Agent.start_link(fn -> %{fail: %{}, calls: []} end, name: __MODULE__)

  def fail_next(op, n \\ 1),
    do: Agent.update(__MODULE__, fn s -> %{s | fail: Map.update(s.fail, op, n, &(&1 + n))} end)

  @doc "The argument lists of every call of `op`, in call order (failed calls included)."
  def calls(op),
    do: Agent.get(__MODULE__, fn s -> for {^op, args} <- Enum.reverse(s.calls), do: args end)

  defp call(op, args, fun) do
    fail? =
      Agent.get_and_update(__MODULE__, fn s ->
        n = Map.get(s.fail, op, 0)
        s = %{s | calls: [{op, args} | s.calls]}

        if n > 0,
          do: {true, %{s | fail: Map.put(s.fail, op, n - 1)}},
          else: {false, s}
      end)

    if fail?, do: {:error, :calc_store_down}, else: fun.()
  end

  def dispatch_each(items), do: CalcStore.dispatch_each(items)

  def commit_bundle(items, opts),
    do: call(:commit_bundle, [items, opts], fn -> CalcStore.commit_bundle(items, opts) end)

  def crash_bundle(items, opts),
    do: call(:crash_bundle, [items, opts], fn -> CalcStore.crash_bundle(items, opts) end)

  def open_attempts(assignments),
    do: call(:open_attempts, [assignments], fn -> CalcStore.open_attempts(assignments) end)

  def recovery_set, do: CalcStore.recovery_set()
  def new_keys(n), do: CalcStore.new_keys(n)
  def lookup(calc_id), do: CalcStore.lookup(calc_id)

  def start_work_item(calc_id, purpose, key, at),
    do: CalcStore.start_work_item(calc_id, purpose, key, at)

  def clear_start(calc_id, purpose, key), do: CalcStore.clear_start(calc_id, purpose, key)
  def clear_recovered_starts, do: CalcStore.clear_recovered_starts()
end

defmodule Veridian.DispatcherAttemptsTest do
  # The ComputationAttempt log wired into the Dispatcher (D-104; specs 02b, 02c,
  # 02d). A keyed assignment opens its attempt, a keyed commit or crash closes it
  # with its reason and log excerpt, and the log never changes a dispatch decision.
  # Real calculation store and database; the calculation store double records what the dispatcher sends.
  use Veridian.DataCase, async: false

  require Ash.Query

  alias Veridian.{Dispatcher, Id, CalcStore}
  alias Veridian.DispatcherAttemptsTest.CalcStore, as: Double
  alias Veridian.Store.{Attempt, CalcNode}
  alias Veridian.Test.{FakeTransport, ManualClock}

  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @build "build-1"
  @env %{julia: "1.11.2", threads: 4, reduction_order: "sequential-v1"}

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "attempt-disp-calc-#{n}"))

  defp result(n),
    do: Id.new!(:result, :sha256_v1, :crypto.hash(:sha256, "attempt-disp-result-#{n}"))

  defp row(c), do: Ash.get!(CalcNode, c.digest)

  defp attempts(c) do
    Attempt
    |> Ash.Query.filter(calc_node_digest == ^c.digest)
    |> Ash.Query.sort(sequence: :asc)
    |> Ash.read!()
  end

  defp start_dispatcher(opts \\ []) do
    {:ok, _} = Double.start_link()
    {:ok, clock} = ManualClock.start_link()
    {:ok, transport} = FakeTransport.start_link()
    test = self()

    defaults = [
      clock: ManualClock.clock(clock),
      transport: FakeTransport.transport(transport),
      calc_store: Double,
      mode: :manual,
      bundle_size: 1,
      work_queue_capacity: 10,
      start_timeout_ms: 60_000,
      compute_timeout_ms: 5_000,
      retry_backoff_ms: 1_000,
      retry_backoff_max_ms: 8_000,
      alert_after: 3,
      release: "2026.12",
      alert: fn event -> send(test, {:alert, event}) end,
      on_settled: fn event -> send(test, {:settled, event}) end
    ]

    {:ok, d} = Dispatcher.start_link(Keyword.merge(defaults, opts))
    {d, transport, clock}
  end

  # A pending calculation node, bound to its calc.
  defp pending(n) do
    req = Ecto.UUID.generate()
    step = Ecto.UUID.generate()
    {:ok, :ok} = CalcStore.submit(req, %{step => []})
    {:ok, :created} = CalcStore.bind(step, calc(n), @as_of)
    calc(n)
  end

  # Enqueues `a`, registers worker `w` with `env` as its handshake (nil: none),
  # assigns it a bundle and reports the work item started. Answers the work item id.
  defp running(d, a, w, env \\ @env) do
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
    assert :ok = Dispatcher.register_worker(d, w, @build)
    assert :ok = Dispatcher.worker_ready(d, w, env)
    assert {:ok, [work_item]} = Dispatcher.assign(d, w)
    assert :ok = Dispatcher.report_started(d, w, work_item)
    _ = Dispatcher.snapshot(d)
    work_item
  end

  defp key_of(d, work_item), do: Dispatcher.snapshot(d).core.work_items[work_item].key

  describe "opening at assignment" do
    test "the attempt is opened with the worker's environment" do
      {d, _t, _c} = start_dispatcher()
      a = pending(:a)
      work_item = running(d, a, "h1/1")
      key = key_of(d, work_item)

      assert [att] = attempts(a)
      assert att.sequence == 0
      assert att.purpose == :computation
      assert att.key == key
      assert att.worker == "h1/1"
      assert att.outcome == :running
      assert att.release == "2026.12"
      assert att.build_hash == @build
      assert att.julia_version == "1.11.2"
      assert att.threads == 4
      assert att.reduction_order == "sequential-v1"
    end

    test "a worker registered without an environment is recorded as unknown, threads 0" do
      {d, _t, _c} = start_dispatcher()
      a = pending(:a)
      _work_item = running(d, a, "h1/1", nil)

      assert [att] = attempts(a)
      assert att.julia_version == "unknown"
      assert att.threads == 0
      assert att.reduction_order == "unknown"
      assert att.release == "2026.12"
    end
  end

  describe "closing" do
    test "a success closes the attempt as succeeded with its result hash" do
      {d, _t, _c} = start_dispatcher()
      a = pending(:a)
      work_item = running(d, a, "h1/1")

      :ok = Dispatcher.report_success(d, "h1/1", work_item, "ref-a", result(:a))
      _ = Dispatcher.snapshot(d)

      assert [att] = attempts(a)
      assert att.outcome == :succeeded
      assert att.result_hash == Id.to_string(result(:a))
      assert %DateTime{} = att.ended_at
    end

    # obligation: rule-success.ComputationRejects
    test "a rejection closes the attempt as rejected, with its reason and the log tail" do
      {d, t, _c} = start_dispatcher()
      a = pending(:a)
      work_item = running(d, a, "h1/1")
      FakeTransport.set_log_tail(t, "h1/1", "stderr tail")

      :ok = Dispatcher.report_rejection(d, "h1/1", work_item, "bad input")
      _ = Dispatcher.snapshot(d)

      assert [att] = attempts(a)
      assert att.outcome == :rejected
      assert att.reason == "bad input"
      assert att.log_excerpt == "stderr tail"
    end

    test "a worker death closes the attempt as crashed, with the exit reason and log tail" do
      {d, t, _c} = start_dispatcher()
      a = pending(:a)
      _work_item = running(d, a, "h1/1")
      FakeTransport.set_log_tail(t, "h1/1", "out of memory")

      :ok = Dispatcher.worker_exited(d, "h1/1", "exit 70")
      _ = Dispatcher.snapshot(d)

      assert [att] = attempts(a)
      assert att.outcome == :crashed
      assert att.reason == "exit 70"
      assert att.log_excerpt == "out of memory"
    end

    # obligation: rule-success.ComputationTimesOut
    test "a compute timeout closes the attempt as crashed with reason timeout" do
      {d, t, clock} = start_dispatcher()
      a = pending(:a)
      _work_item = running(d, a, "h1/1")
      FakeTransport.set_log_tail(t, "h1/1", "still running")

      ManualClock.advance(clock, 5_000)
      _ = Dispatcher.snapshot(d)

      assert [att] = attempts(a)
      assert att.outcome == :crashed
      assert att.reason == "timeout"
      assert att.log_excerpt == "still running"
    end

    test "a retried commit sends the same details, captured once" do
      {d, t, clock} = start_dispatcher()
      a = pending(:a)
      work_item = running(d, a, "h1/1")
      key = key_of(d, work_item)
      FakeTransport.set_log_tail(t, "h1/1", "first tail")

      Double.fail_next(:commit_bundle)
      :ok = Dispatcher.report_rejection(d, "h1/1", work_item, "bad input")
      _ = Dispatcher.snapshot(d)

      # The tail changes before the retry: the retry must still send the first one.
      FakeTransport.set_log_tail(t, "h1/1", "second tail")
      ManualClock.advance(clock, 1_000)
      _ = Dispatcher.snapshot(d)

      details = %{a => %{reason: "bad input", log_excerpt: "first tail"}}

      assert [[[{:rejected, ^a, ^key}], first_opts], [[{:rejected, ^a, ^key}], retry_opts]] =
               Double.calls(:commit_bundle)

      assert Keyword.fetch!(first_opts, :details) == details
      assert Keyword.fetch!(retry_opts, :details) == details

      assert [att] = attempts(a)
      assert att.outcome == :rejected
      assert att.log_excerpt == "first tail"
    end

    test "a failing log tail alerts, and the attempt closes with no excerpt" do
      {d, t, _c} = start_dispatcher()
      a = pending(:a)
      work_item = running(d, a, "h1/1")
      FakeTransport.fail_next_log_tail(t)

      :ok = Dispatcher.report_rejection(d, "h1/1", work_item, "bad input")
      _ = Dispatcher.snapshot(d)

      assert_received {:alert, {:log_tail_failed, "h1/1", _}}
      assert [att] = attempts(a)
      assert att.outcome == :rejected
      assert att.reason == "bad input"
      assert att.log_excerpt == nil
      assert Process.alive?(d)
    end
  end

  # What a worker sends about its log: it is preferred to asking the transport,
  # which has nothing for a worker whose Port has already stopped.
  describe "log text sent by the worker" do
    test "the tail sent before an exit is the crashed attempt's excerpt" do
      {d, t, _c} = start_dispatcher()
      a = pending(:a)
      _work_item = running(d, a, "h1/1")
      FakeTransport.fail_next_log_tail(t)

      :ok = Dispatcher.worker_log(d, "h1/1", :exit, "last words")
      :ok = Dispatcher.worker_exited(d, "h1/1", "exit 70")
      _ = Dispatcher.snapshot(d)

      assert [%{outcome: :crashed, log_excerpt: "last words"}] = attempts(a)
      refute_received {:alert, {:log_tail_failed, _, _}}
      assert :sys.get_state(d).logs == %{}
    end

    test "a rejected job's own excerpt is preferred to the worker's tail" do
      {d, t, _c} = start_dispatcher()
      a = pending(:a)
      work_item = running(d, a, "h1/1")
      FakeTransport.set_log_tail(t, "h1/1", "whole worker tail")

      :ok = Dispatcher.worker_log(d, "h1/1", work_item, "this job's log")
      :ok = Dispatcher.report_rejection(d, "h1/1", work_item, "bad input")
      _ = Dispatcher.snapshot(d)

      assert [%{outcome: :rejected, log_excerpt: "this job's log"}] = attempts(a)
      assert :sys.get_state(d).logs == %{}
    end
  end

  describe "a failing open" do
    test "alerts, and leaves dispatch unchanged" do
      {d, t, _c} = start_dispatcher()
      a = pending(:a)
      Double.fail_next(:open_attempts)

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert :ok = Dispatcher.register_worker(d, "h1/1", @build)
      assert :ok = Dispatcher.worker_ready(d, "h1/1", @env)
      assert {:ok, [work_item]} = Dispatcher.assign(d, "h1/1")

      assert_received {:alert, {:attempts_open_failed, "h1/1", {:error, :calc_store_down}}}

      snap = Dispatcher.snapshot(d)
      assert %{phase: :assigned, started: false} = snap.core.work_items[work_item]
      assert %{kind: :start} = snap.armed["h1/1"]
      assert snap.failures == %{}
      assert [{"h1/1", [_job]}] = FakeTransport.sent(t)
      assert FakeTransport.stopped(t) == []
      assert Double.calls(:crash_bundle) == []
      assert attempts(a) == []
      assert %{status: :computing} = row(a)
    end
  end
end
