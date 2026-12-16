defmodule Veridian.Obligations02bDispatcherTest do
  @moduledoc """
  Spec 02b rules that run in the dispatcher: the held-back wake (D-095), the reported state
  of a work item, and the compute timeout (temporal). Real calculation store and database,
  fake transport, manual clock.
  """
  use Veridian.DataCase, async: false

  import Veridian.DispatcherTest.Helpers

  alias Veridian.Dispatcher
  alias Veridian.Test.{FakeTransport, ManualClock}

  # Enqueues calc node `a`, gives it to worker w1 and reports it started. Answers the work item id.
  defp running(d, a) do
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
    assert :ok = Dispatcher.register_worker(d, :w1, :build)
    assert :ok = Dispatcher.worker_ready(d, :w1)
    _ = Dispatcher.snapshot(d)
    assert {:ok, [work_item]} = Dispatcher.assign(d, :w1)
    Dispatcher.report_started(d, :w1, work_item)
    _ = Dispatcher.snapshot(d)
    work_item
  end

  describe "held back wake (02b HeldBackCalculationNodeDispatched)" do
    # obligation: rule-failure.HeldBackCalculationNodeDispatched.1
    test "a room-available wake with nothing held back changes no calculation node" do
      %{d: d} = start_dispatcher(work_queue_capacity: 10)
      [a, idle] = pending_calc_nodes(1, 2)

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert Dispatcher.snapshot(d).held_back == []

      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [_]} = Dispatcher.assign(d, :w1)
      snap = Dispatcher.snapshot(d)

      # The wake found nothing held back: the calculation node that was never enqueued is untouched,
      # and the wake schedules no calculation store retry and records no failure.
      assert snap.held_back == []
      assert snap.retries == %{}
      assert snap.failures == %{}
      assert db_calc_node(idle).status == :pending
      assert db_calc_node(idle).attempts == 0
      assert db_calc_node(a).attempts == 1
    end

    # obligation: rule-failure.HeldBackCalculationNodeDispatched.2
    # Covers the held-back state while the queue is full: the wake's guard needs room, and
    # the held node stays pending with no attempt. (The wake path itself cannot be
    # reached while full through the public API; this is the observable state only.)
    test "while the work queue is full, a held back calculation node stays pending with no attempt" do
      %{d: d} = start_dispatcher(work_queue_capacity: 1, bundle_size: 1)
      [a, b] = pending_calc_nodes(1, 2)

      assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0}])
      assert {:ok, [:held_back]} = Dispatcher.enqueue(d, [{b, 0}])

      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)

      snap = Dispatcher.snapshot(d)
      assert [%{calc_id: ^b}] = snap.held_back
      assert db_calc_node(b).status == :pending
      assert db_calc_node(b).attempts == 0
      assert queued_calc_nodes(snap) == [a]
    end
  end

  describe "reported work item (02b ComputationRunReported)" do
    # obligation: rule-success.ComputationRunReported
    # A reported work item clears its start (dispatched_at nil) and arms no compute timer. The
    # bundle holds a second work item, still assigned, so the bundle is not committed: the
    # clear of the start is then the report's own, not the commit's.
    test "a reported work item leaves no start and no compute timer" do
      %{d: d} = start_dispatcher(bundle_size: 2)
      [a, b] = pending_calc_nodes(1, 2)
      assert {:ok, [:ok, :ok]} = Dispatcher.enqueue(d, [{a, 0}, {b, 0}])
      assert :ok = Dispatcher.register_worker(d, :w1, :build)
      assert :ok = Dispatcher.worker_ready(d, :w1)
      _ = Dispatcher.snapshot(d)
      assert {:ok, [wa, _wb]} = Dispatcher.assign(d, :w1)
      Dispatcher.report_started(d, :w1, wa)
      _ = Dispatcher.snapshot(d)
      assert %DateTime{} = db_calc_node(a).dispatched_at

      :ok = Dispatcher.report_success(d, :w1, wa, "ref-a", result_for(a))
      snap = Dispatcher.snapshot(d)

      assert db_calc_node(a).status == :computing
      assert db_calc_node(a).dispatched_at == nil
      refute match?(%{kind: :compute}, snap.armed[:w1])
    end
  end

  describe "compute timeout (temporal ComputationTimesOut)" do
    # obligation: temporal.ComputationTimesOut
    test "the compute timeout fires at 5000 ms after the start, once, not before" do
      %{d: d, clock: c, transport: t} =
        start_dispatcher(bundle_size: 1, compute_timeout_ms: 5_000)

      [a] = pending_calc_nodes(1, 1)
      _work_item = running(d, a)

      ManualClock.advance(c, 4_999)
      assert Dispatcher.snapshot(d).failures == %{}
      assert FakeTransport.stopped(t) == []

      ManualClock.advance(c, 1)
      _ = Dispatcher.snapshot(d)

      # The timed-out attempt is the first; the crash retry dispatches the second at once (retry_crash).
      assert FakeTransport.stopped(t) == [w1: "timeout"]
      assert db_calc_node(a).status == :computing
      assert db_calc_node(a).attempts == 2

      # No second fire on a later advance: the worker is stopped once and no attempt is counted again.
      ManualClock.advance(c, 10_000)
      _ = Dispatcher.snapshot(d)
      assert FakeTransport.stopped(t) == [w1: "timeout"]
      assert db_calc_node(a).attempts == 2
    end
  end
end
