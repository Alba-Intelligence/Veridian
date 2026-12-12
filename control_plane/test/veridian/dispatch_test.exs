defmodule Veridian.DispatchTest do
  @moduledoc """
  Unit and property tests of `Veridian.Dispatch` (spec 07d, 07; model
  `models/compute/bundled_dispatch.qnt`). The replay of the model's traces is in
  `Veridian.DispatchReplayTest`.
  """
  use ExUnit.Case, async: true
  use ExUnitProperties

  import Veridian.DispatchTest.Helpers

  alias Veridian.Dispatch

  describe "worker lifecycle" do
    test "a new worker is starting, and becomes idle when ready" do
      {:ok, d} = Dispatch.worker_started(Dispatch.new(), "w1", :b1)
      assert d.workers["w1"].lifecycle == :starting
      assert d.workers["w1"].jobs_done == 0
      {:ok, d} = Dispatch.worker_ready(d, "w1")
      assert d.workers["w1"].lifecycle == :idle
    end

    test "a worker_ref can be started only once" do
      d = started()
      assert {:error, :worker_exists} = Dispatch.worker_started(d, "w1", :b1)
    end

    test "ready is refused for an unknown or a non-starting worker" do
      d = started()
      assert {:error, :unknown_worker} = Dispatch.worker_ready(d, "nobody")
      assert {:error, :not_starting} = Dispatch.worker_ready(d, "w1")
    end
  end

  describe "take_bundle" do
    test "takes at most bundle_size work items; the rest stay queued" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2) |> enqueue!(3, 3)
      assert {:ok, d2, [1, 2]} = Dispatch.take_bundle(d, "w1")
      assert d2.workers["w1"].lifecycle == :busy
      assert d2.work_items[1].phase == :assigned
      assert d2.work_items[1].worker == "w1"
      assert d2.work_items[3].phase == :queued
    end

    test "highest priority first, then oldest" do
      d = started() |> enqueue!(:a, 1, 0) |> enqueue!(:b, 2, 5) |> enqueue!(:c, 3, 5)
      assert {:ok, _d, [:b, :c, :a]} = Dispatch.take_bundle(d, "w1")
    end

    test "can_run? keeps out the work items the worker cannot run" do
      d = started() |> enqueue!(1, 1) |> enqueue!(2, 2)
      assert {:ok, d2, [2]} = Dispatch.take_bundle(d, "w1", fn t -> t.calc_node != 1 end)
      assert d2.work_items[1].phase == :queued
    end

    test "an empty work queue assigns nothing" do
      assert {:error, :nothing_to_assign} = Dispatch.take_bundle(started(), "w1")
    end

    test "a worker that is busy takes nothing" do
      d = started(bundle_size: 1) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1]} = Dispatch.take_bundle(d, "w1")
      assert {:error, :not_idle} = Dispatch.take_bundle(d, "w1")
    end

    test "a starting worker takes nothing" do
      {:ok, d} = Dispatch.worker_started(Dispatch.new(), "w1", :b1)
      d = enqueue!(d, 1, 1)
      assert {:error, :not_idle} = Dispatch.take_bundle(d, "w1")
    end

    test "an unknown worker takes nothing" do
      assert {:error, :unknown_worker} = Dispatch.take_bundle(started(), "nobody")
    end
  end

  describe "reports" do
    test "a late report from a stopped worker is ignored" do
      d = started() |> enqueue!(1, 1)
      {:ok, d, [1]} = Dispatch.take_bundle(d, "w1")
      {:ok, d, _counted} = Dispatch.worker_gone(d, "w1", "lost", :lost)
      assert {:ignored, ^d} = Dispatch.report_success(d, "w1", 1, "r", "h")
    end

    test "a duplicate report is ignored" do
      d = started() |> enqueue!(1, 1)
      {:ok, d, [1]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r", "h")
      assert {:ignored, ^d} = Dispatch.report_success(d, "w1", 1, "r2", "h2")
      assert {:ignored, ^d} = Dispatch.report_rejection(d, "w1", 1, :boom)
    end

    test "a report for another worker's work item, or an unknown work item, is ignored" do
      d = started(bundle_size: 1) |> add_worker!("w2") |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1]} = Dispatch.take_bundle(d, "w1")
      {:ok, d, [2]} = Dispatch.take_bundle(d, "w2")
      assert {:ignored, ^d} = Dispatch.report_success(d, "w2", 1, "r", "h")
      assert {:ignored, ^d} = Dispatch.report_rejection(d, "w1", 99, :boom)
    end

    test "jobs_done counts reports, not commits" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r1", "h1")
      assert d.workers["w1"].jobs_done == 1
      {:ok, d} = Dispatch.report_rejection(d, "w1", 2, :bad)
      assert d.workers["w1"].jobs_done == 2
      {:ok, d, committed} = Dispatch.commit_bundle(d, "w1")
      assert Enum.map(committed, & &1.id) == [1, 2]
      assert d.workers["w1"].jobs_done == 2
      assert d.workers["w1"].lifecycle == :idle
    end
  end

  describe "commit_bundle" do
    test "refused while a work item of the bundle is outstanding" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r", "h")
      assert {:error, :work_items_outstanding} = Dispatch.commit_bundle(d, "w1")
      refute Dispatch.ready_to_commit?(d, "w1")
    end

    test "ready once every work item of the bundle is reported" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r", "h")
      {:ok, d} = Dispatch.report_success(d, "w1", 2, "r", "h")
      assert Dispatch.ready_to_commit?(d, "w1")
    end

    test "refused for a worker that is not busy" do
      assert {:error, :not_busy} = Dispatch.commit_bundle(started(), "w1")
      assert {:error, :unknown_worker} = Dispatch.commit_bundle(started(), "nobody")
    end

    test "recycles the worker once it reaches its quota" do
      d = started(max_jobs_per_worker: 1, bundle_size: 1) |> enqueue!(1, 1)
      {:ok, d, [1]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r", "h")
      {:ok, d, [_]} = Dispatch.commit_bundle(d, "w1")
      assert d.workers["w1"].lifecycle == :stopped
      assert d.workers["w1"].stop_reason == "recycled"
    end
  end

  describe "worker_gone" do
    test "an idle worker stops and counts no attempt" do
      assert {:ok, d, []} = Dispatch.worker_gone(started(), "w1", "lost", :lost)

      assert Map.take(d.workers["w1"], [:lifecycle, :stop_reason]) ==
               %{lifecycle: :stopped, stop_reason: "lost"}
    end

    test "a starting worker stops and counts no attempt" do
      {:ok, d} = Dispatch.worker_started(Dispatch.new(), "w1", :b1)
      assert {:ok, d, []} = Dispatch.worker_gone(d, "w1", "start timeout", :exit)
      assert d.workers["w1"].lifecycle == :stopped
    end

    test "a host loss with nothing started counts no attempt and requeues every work item in place" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      assert {:ok, d, []} = Dispatch.worker_gone(d, "w1", "lost", :lost)
      assert Map.take(d.work_items[1], [:phase, :worker]) == %{phase: :queued, worker: nil}
      assert Map.take(d.work_items[2], [:phase, :worker]) == %{phase: :queued, worker: nil}
    end

    test "a host loss counts an attempt against the running work item only" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_started(d, "w1", 1)
      assert {:ok, d, [counted]} = Dispatch.worker_gone(d, "w1", "lost", :lost)
      assert counted.id == 1
      refute Map.has_key?(d.work_items, 1)
      assert d.work_items[2].phase == :queued
    end

    test "a process exit with nothing started counts an attempt against the lowest assigned work item only" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      assert {:ok, d, [counted]} = Dispatch.worker_gone(d, "w1", "killed", :exit)
      assert counted.id == 1
      refute Map.has_key?(d.work_items, 1)
      assert d.work_items[2].phase == :queued
    end

    test "a process exit counts an attempt against the running work item, not a reported unattributed" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r", "h")
      {:ok, d} = Dispatch.report_started(d, "w1", 2)
      assert {:ok, d, [counted]} = Dispatch.worker_gone(d, "w1", "killed", :exit)
      assert counted.id == 2 and counted.phase == :assigned
      assert d.work_items[1].phase == :queued
      assert map_size(d.work_items) == 1
    end

    test "a process exit with a reported work item and nothing started counts an attempt against the assigned one" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r", "h")
      assert {:ok, d, [counted]} = Dispatch.worker_gone(d, "w1", "killed", :exit)
      assert counted.id == 2
      assert d.work_items[1].phase == :queued
    end

    test "a stopped worker cannot be lost again" do
      d = started()
      {:ok, d, []} = Dispatch.worker_gone(d, "w1", "lost", :lost)
      assert {:error, :already_stopped} = Dispatch.worker_gone(d, "w1", "again", :lost)
    end
  end
end
