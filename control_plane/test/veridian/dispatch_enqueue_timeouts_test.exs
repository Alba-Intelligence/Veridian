defmodule Veridian.DispatchEnqueueTimeoutsTest do
  use ExUnit.Case, async: true

  import Veridian.DispatchTest.Helpers

  alias Veridian.Dispatch

  describe "enqueue" do
    test "a full work queue refuses computation but accepts recomputation" do
      d = Dispatch.new(work_queue_capacity: 1) |> enqueue!(1, 1)
      assert {:error, :work_queue_full} = Dispatch.enqueue(d, 2, 2, :computation, 0, nil)
      assert {:ok, d} = Dispatch.enqueue(d, 3, 3, :recomputation, 0, "payload")
      assert map_size(d.work_items) == 2
    end

    test "only queued work items count against the capacity" do
      d = Dispatch.new(work_queue_capacity: 1, bundle_size: 1) |> enqueue!(1, 1)
      {:ok, d} = Dispatch.worker_started(d, "w1", :b1)
      {:ok, d} = Dispatch.worker_ready(d, "w1")
      {:ok, d, [1]} = Dispatch.take_bundle(d, "w1")
      assert {:ok, _d} = Dispatch.enqueue(d, 2, 2, :computation, 0, nil)
    end

    test "a recomputation needs its payload" do
      assert {:error, :payload_required} =
               Dispatch.enqueue(Dispatch.new(), 1, 1, :recomputation, 0, nil)
    end

    test "a work item id can be enqueued once" do
      d = enqueue!(Dispatch.new(), 1, 1)
      assert {:error, :work_item_exists} = Dispatch.enqueue(d, 1, 2, :computation, 0, nil)
    end

    test "retry is accepted past work queue capacity while a plain enqueue is still refused" do
      d = Dispatch.new(work_queue_capacity: 1) |> enqueue!(1, 1)
      assert {:error, :work_queue_full} = Dispatch.enqueue(d, 2, 2, :computation, 0, nil)
      assert {:ok, d} = Dispatch.enqueue(d, 2, 2, :computation, 0, nil, retry: true)
      assert map_size(d.work_items) == 2
    end

    test "retry still refuses a duplicate work item id" do
      d = Dispatch.new(work_queue_capacity: 1) |> enqueue!(1, 1)

      assert {:error, :work_item_exists} =
               Dispatch.enqueue(d, 1, 1, :computation, 0, nil, retry: true)
    end
  end

  describe "report_started" do
    test "is accepted for the assigned work item of a busy worker" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      assert {:ok, d} = Dispatch.report_started(d, "w1", 1)
      assert d.work_items[1].started
      refute d.work_items[2].started
    end

    test "a second start while a work item is started is ignored" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_started(d, "w1", 1)
      assert {:ignored, ^d} = Dispatch.report_started(d, "w1", 2)
    end

    test "a work item of another worker, a queued work item, or an unknown or nil id is ignored" do
      d =
        started(bundle_size: 1)
        |> add_worker!("w2")
        |> enqueue!(1, 1)
        |> enqueue!(2, 2)
        |> enqueue!(3, 3)

      {:ok, d, [1]} = Dispatch.take_bundle(d, "w1")
      {:ok, d, [2]} = Dispatch.take_bundle(d, "w2")
      assert {:ignored, ^d} = Dispatch.report_started(d, "w2", 1)
      assert {:ignored, ^d} = Dispatch.report_started(d, "w1", 3)
      assert {:ignored, ^d} = Dispatch.report_started(d, "w1", 99)
      assert {:ignored, ^d} = Dispatch.report_started(d, "w1", nil)
    end

    test "a worker that is not busy starts nothing" do
      d = started() |> enqueue!(1, 1)
      assert {:ignored, ^d} = Dispatch.report_started(d, "w1", 1)
    end

    test "a report clears the started flag" do
      d = started() |> enqueue!(1, 1)
      {:ok, d, [1]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_started(d, "w1", 1)
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r", "h")
      refute d.work_items[1].started
    end
  end

  describe "next_to_start" do
    test "is the first assigned work item in take_bundle order" do
      d = started() |> enqueue!(1, 1, 0) |> enqueue!(2, 2, 5) |> enqueue!(3, 3, 5)
      {:ok, d, [2, 3, 1]} = Dispatch.take_bundle(d, "w1")
      assert Dispatch.next_to_start(d, "w1") == 2
      {:ok, d} = Dispatch.report_success(d, "w1", 2, "r", "h")
      assert Dispatch.next_to_start(d, "w1") == 3
    end

    test "is nil without an assigned work item" do
      assert Dispatch.next_to_start(started(), "w1") == nil
    end
  end

  describe "compute_timeout" do
    test "stops the worker with reason timeout, removes the attributed work item and requeues the others" do
      d = timed_out_setup()

      assert {:ok, d2, attributed, requeued} = Dispatch.compute_timeout(d, "w1", 1)

      assert attributed.id == 1 and attributed.phase == :assigned and attributed.started
      assert requeued == [2, 3]
      refute Map.has_key?(d2.work_items, 1)

      for id <- [2, 3] do
        t = d2.work_items[id]
        before = d.work_items[id]

        assert {t.phase, t.worker, t.started, t.outcome, t.result_ref, t.result_hash,
                t.rejection_reason} == {:queued, nil, false, nil, nil, nil, nil}

        assert {t.seq, t.priority, t.calc_node} == {before.seq, before.priority, before.calc_node}
      end

      assert d2.workers["w1"].lifecycle == :stopped
      assert d2.workers["w1"].stop_reason == "timeout"
    end

    test "the requeued work items can be taken by another worker" do
      {:ok, d2, _attributed, _} = Dispatch.compute_timeout(timed_out_setup(), "w1", 1)
      d2 = add_worker!(d2, "w2")
      assert {:ok, _d3, [2, 3]} = Dispatch.take_bundle(d2, "w2")
    end

    test "a late report or start from the stopped worker is ignored" do
      {:ok, d2, _attributed, _} = Dispatch.compute_timeout(timed_out_setup(), "w1", 1)
      assert {:ignored, ^d2} = Dispatch.report_success(d2, "w1", 2, "r", "h")
      assert {:ignored, ^d2} = Dispatch.report_started(d2, "w1", 2)
      assert {:ignored, ^d2} = Dispatch.report_rejection(d2, "w1", 3, :late)
    end

    test "an unstarted, reported, unknown or nil work item is refused and the state is unchanged" do
      d = timed_out_setup()
      # Work item 3 is assigned but not started; work item 2 is reported.
      assert {:error, :not_running} = Dispatch.compute_timeout(d, "w1", 3)
      assert {:error, :not_running} = Dispatch.compute_timeout(d, "w1", 2)
      assert {:error, :not_running} = Dispatch.compute_timeout(d, "w1", 99)
      assert {:error, :not_running} = Dispatch.compute_timeout(d, "w1", nil)
      # The refused calls left d alone, so the started work item still works from it.
      assert {:ok, _d2, %{id: 1}, [2, 3]} = Dispatch.compute_timeout(d, "w1", 1)
    end

    test "a stale compute timer for a work item that already reported is refused" do
      d = timed_out_setup()
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r1", "h1")
      assert {:error, :not_running} = Dispatch.compute_timeout(d, "w1", 1)
    end

    test "an unknown worker and a stopped worker are refused" do
      assert {:error, :unknown_worker} = Dispatch.compute_timeout(timed_out_setup(), "nobody", 1)
      {:ok, d, []} = Dispatch.worker_gone(started(), "w1", "lost", :lost)
      assert {:error, :already_stopped} = Dispatch.compute_timeout(d, "w1", 1)
    end
  end

  describe "start_timeout" do
    test "stops a busy worker whose work items have not started; the attributed work item is the next to start" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")

      assert {:ok, d2, %{id: 1}, [2]} = Dispatch.start_timeout(d, "w1")
      assert d2.workers["w1"].lifecycle == :stopped
      assert d2.workers["w1"].stop_reason == "start timeout"
      refute Map.has_key?(d2.work_items, 1)
      assert d2.work_items[2].phase == :queued
    end

    test "refused once a work item is started, so a stale start timer does nothing" do
      assert {:error, :not_waiting} = Dispatch.start_timeout(timed_out_setup(), "w1")
    end

    test "refused for an idle worker, and for a busy worker with nothing assigned" do
      assert {:error, :not_waiting} = Dispatch.start_timeout(started(), "w1")
      d = started(bundle_size: 1) |> enqueue!(1, 1)
      {:ok, d, [1]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r", "h")
      assert {:error, :not_waiting} = Dispatch.start_timeout(d, "w1")
    end

    test "an unknown worker and a stopped worker are refused" do
      assert {:error, :unknown_worker} = Dispatch.start_timeout(started(), "nobody")
      {:ok, d, []} = Dispatch.worker_gone(started(), "w1", "lost", :lost)
      assert {:error, :already_stopped} = Dispatch.start_timeout(d, "w1")
    end
  end
end
