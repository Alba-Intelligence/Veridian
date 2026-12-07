defmodule Veridian.DispatchTest do
  @moduledoc """
  Unit and property tests of `Veridian.Dispatch` (spec 07d, 07; model
  `models/bundled_dispatch.qnt`). The replay of the model's traces is in
  `Veridian.DispatchReplayTest`.
  """
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Veridian.Dispatch

  defp started(opts \\ []) do
    {:ok, d} = Dispatch.worker_started(Dispatch.new(opts), "w1", :b1)
    {:ok, d} = Dispatch.worker_ready(d, "w1")
    d
  end

  defp add_worker!(d, w) do
    {:ok, d} = Dispatch.worker_started(d, w, :b1)
    {:ok, d} = Dispatch.worker_ready(d, w)
    d
  end

  defp enqueue!(d, id, node, priority \\ 0, purpose \\ :computation, payload \\ nil) do
    {:ok, d} = Dispatch.enqueue(d, id, node, purpose, priority, payload)
    d
  end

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
    test "takes at most bundle_size tickets; the rest stay queued" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2) |> enqueue!(3, 3)
      assert {:ok, d2, [1, 2]} = Dispatch.take_bundle(d, "w1")
      assert d2.workers["w1"].lifecycle == :busy
      assert d2.tickets[1].phase == :assigned
      assert d2.tickets[1].worker == "w1"
      assert d2.tickets[3].phase == :queued
    end

    test "highest priority first, then oldest" do
      d = started() |> enqueue!(:a, 1, 0) |> enqueue!(:b, 2, 5) |> enqueue!(:c, 3, 5)
      assert {:ok, _d, [:b, :c, :a]} = Dispatch.take_bundle(d, "w1")
    end

    test "can_run? keeps out the tickets the worker cannot run" do
      d = started() |> enqueue!(1, 1) |> enqueue!(2, 2)
      assert {:ok, d2, [2]} = Dispatch.take_bundle(d, "w1", fn t -> t.node != 1 end)
      assert d2.tickets[1].phase == :queued
    end

    test "an empty queue assigns nothing" do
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
      {:ok, d, _charged} = Dispatch.worker_gone(d, "w1", "lost", :lost)
      assert {:ignored, ^d} = Dispatch.report_success(d, "w1", 1, "r", "h")
    end

    test "a duplicate report is ignored" do
      d = started() |> enqueue!(1, 1)
      {:ok, d, [1]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r", "h")
      assert {:ignored, ^d} = Dispatch.report_success(d, "w1", 1, "r2", "h2")
      assert {:ignored, ^d} = Dispatch.report_rejection(d, "w1", 1, :boom)
    end

    test "a report for another worker's ticket, or an unknown ticket, is ignored" do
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
    test "refused while a ticket of the bundle is outstanding" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r", "h")
      assert {:error, :tickets_outstanding} = Dispatch.commit_bundle(d, "w1")
      refute Dispatch.ready_to_commit?(d, "w1")
    end

    test "ready once every ticket of the bundle is reported" do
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
    test "an idle worker stops and charges nothing" do
      assert {:ok, d, []} = Dispatch.worker_gone(started(), "w1", "lost", :lost)

      assert Map.take(d.workers["w1"], [:lifecycle, :stop_reason]) ==
               %{lifecycle: :stopped, stop_reason: "lost"}
    end

    test "a starting worker stops and charges nothing" do
      {:ok, d} = Dispatch.worker_started(Dispatch.new(), "w1", :b1)
      assert {:ok, d, []} = Dispatch.worker_gone(d, "w1", "start timeout", :exit)
      assert d.workers["w1"].lifecycle == :stopped
    end

    test "a host loss with nothing started charges nobody and requeues every ticket in place" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      assert {:ok, d, []} = Dispatch.worker_gone(d, "w1", "lost", :lost)
      assert Map.take(d.tickets[1], [:phase, :worker]) == %{phase: :queued, worker: nil}
      assert Map.take(d.tickets[2], [:phase, :worker]) == %{phase: :queued, worker: nil}
    end

    test "a host loss charges the running ticket only" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_started(d, "w1", 1)
      assert {:ok, d, [charged]} = Dispatch.worker_gone(d, "w1", "lost", :lost)
      assert charged.id == 1
      refute Map.has_key?(d.tickets, 1)
      assert d.tickets[2].phase == :queued
    end

    test "a process exit with nothing started charges the lowest assigned ticket only" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      assert {:ok, d, [charged]} = Dispatch.worker_gone(d, "w1", "killed", :exit)
      assert charged.id == 1
      refute Map.has_key?(d.tickets, 1)
      assert d.tickets[2].phase == :queued
    end

    test "a process exit charges the running ticket, not a reported bystander" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r", "h")
      {:ok, d} = Dispatch.report_started(d, "w1", 2)
      assert {:ok, d, [charged]} = Dispatch.worker_gone(d, "w1", "killed", :exit)
      assert charged.id == 2 and charged.phase == :assigned
      assert d.tickets[1].phase == :queued
      assert map_size(d.tickets) == 1
    end

    test "a process exit with a reported ticket and nothing started charges the assigned one" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_success(d, "w1", 1, "r", "h")
      assert {:ok, d, [charged]} = Dispatch.worker_gone(d, "w1", "killed", :exit)
      assert charged.id == 2
      assert d.tickets[1].phase == :queued
    end

    test "a stopped worker cannot be lost again" do
      d = started()
      {:ok, d, []} = Dispatch.worker_gone(d, "w1", "lost", :lost)
      assert {:error, :already_stopped} = Dispatch.worker_gone(d, "w1", "again", :lost)
    end
  end

  describe "enqueue" do
    test "a full queue refuses computation but accepts recomputation" do
      d = Dispatch.new(queue_capacity: 1) |> enqueue!(1, 1)
      assert {:error, :queue_full} = Dispatch.enqueue(d, 2, 2, :computation, 0, nil)
      assert {:ok, d} = Dispatch.enqueue(d, 3, 3, :recomputation, 0, "payload")
      assert map_size(d.tickets) == 2
    end

    test "only queued tickets count against the capacity" do
      d = Dispatch.new(queue_capacity: 1, bundle_size: 1) |> enqueue!(1, 1)
      {:ok, d} = Dispatch.worker_started(d, "w1", :b1)
      {:ok, d} = Dispatch.worker_ready(d, "w1")
      {:ok, d, [1]} = Dispatch.take_bundle(d, "w1")
      assert {:ok, _d} = Dispatch.enqueue(d, 2, 2, :computation, 0, nil)
    end

    test "a recomputation needs its payload" do
      assert {:error, :payload_required} =
               Dispatch.enqueue(Dispatch.new(), 1, 1, :recomputation, 0, nil)
    end

    test "a ticket id can be enqueued once" do
      d = enqueue!(Dispatch.new(), 1, 1)
      assert {:error, :ticket_exists} = Dispatch.enqueue(d, 1, 2, :computation, 0, nil)
    end

    test "retry is accepted past queue capacity while a plain enqueue is still refused" do
      d = Dispatch.new(queue_capacity: 1) |> enqueue!(1, 1)
      assert {:error, :queue_full} = Dispatch.enqueue(d, 2, 2, :computation, 0, nil)
      assert {:ok, d} = Dispatch.enqueue(d, 2, 2, :computation, 0, nil, retry: true)
      assert map_size(d.tickets) == 2
    end

    test "retry still refuses a duplicate ticket id" do
      d = Dispatch.new(queue_capacity: 1) |> enqueue!(1, 1)

      assert {:error, :ticket_exists} =
               Dispatch.enqueue(d, 1, 1, :computation, 0, nil, retry: true)
    end
  end

  # Worker w1 holds tickets 1, 2, 3 (one priority, so seq order). Ticket 1 is
  # started, ticket 2 is reported, ticket 3 is assigned.
  defp timed_out_setup do
    d = started(bundle_size: 3) |> enqueue!(1, 1) |> enqueue!(2, 2) |> enqueue!(3, 3)
    {:ok, d, [1, 2, 3]} = Dispatch.take_bundle(d, "w1")
    {:ok, d} = Dispatch.report_started(d, "w1", 1)
    {:ok, d} = Dispatch.report_success(d, "w1", 2, "r2", "h2")
    d
  end

  describe "report_started" do
    test "is accepted for the assigned ticket of a busy worker" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      assert {:ok, d} = Dispatch.report_started(d, "w1", 1)
      assert d.tickets[1].started
      refute d.tickets[2].started
    end

    test "a second start while a ticket is started is ignored" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")
      {:ok, d} = Dispatch.report_started(d, "w1", 1)
      assert {:ignored, ^d} = Dispatch.report_started(d, "w1", 2)
    end

    test "a ticket of another worker, a queued ticket, or an unknown or nil id is ignored" do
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
      refute d.tickets[1].started
    end
  end

  describe "next_to_start" do
    test "is the first assigned ticket in take_bundle order" do
      d = started() |> enqueue!(1, 1, 0) |> enqueue!(2, 2, 5) |> enqueue!(3, 3, 5)
      {:ok, d, [2, 3, 1]} = Dispatch.take_bundle(d, "w1")
      assert Dispatch.next_to_start(d, "w1") == 2
      {:ok, d} = Dispatch.report_success(d, "w1", 2, "r", "h")
      assert Dispatch.next_to_start(d, "w1") == 3
    end

    test "is nil without an assigned ticket" do
      assert Dispatch.next_to_start(started(), "w1") == nil
    end
  end

  describe "compute_timeout" do
    test "stops the worker with reason timeout, removes the culprit and requeues the others" do
      d = timed_out_setup()

      assert {:ok, d2, culprit, requeued} = Dispatch.compute_timeout(d, "w1", 1)

      assert culprit.id == 1 and culprit.phase == :assigned and culprit.started
      assert requeued == [2, 3]
      refute Map.has_key?(d2.tickets, 1)

      for id <- [2, 3] do
        t = d2.tickets[id]
        before = d.tickets[id]

        assert {t.phase, t.worker, t.started, t.outcome, t.result_ref, t.result_hash,
                t.rejection_reason} == {:queued, nil, false, nil, nil, nil, nil}

        assert {t.seq, t.priority, t.node} == {before.seq, before.priority, before.node}
      end

      assert d2.workers["w1"].lifecycle == :stopped
      assert d2.workers["w1"].stop_reason == "timeout"
    end

    test "the requeued tickets can be taken by another worker" do
      {:ok, d2, _culprit, _} = Dispatch.compute_timeout(timed_out_setup(), "w1", 1)
      d2 = add_worker!(d2, "w2")
      assert {:ok, _d3, [2, 3]} = Dispatch.take_bundle(d2, "w2")
    end

    test "a late report or start from the stopped worker is ignored" do
      {:ok, d2, _culprit, _} = Dispatch.compute_timeout(timed_out_setup(), "w1", 1)
      assert {:ignored, ^d2} = Dispatch.report_success(d2, "w1", 2, "r", "h")
      assert {:ignored, ^d2} = Dispatch.report_started(d2, "w1", 2)
      assert {:ignored, ^d2} = Dispatch.report_rejection(d2, "w1", 3, :late)
    end

    test "an unstarted, reported, unknown or nil ticket is refused and the state is unchanged" do
      d = timed_out_setup()
      # Ticket 3 is assigned but not started; ticket 2 is reported.
      assert {:error, :not_running} = Dispatch.compute_timeout(d, "w1", 3)
      assert {:error, :not_running} = Dispatch.compute_timeout(d, "w1", 2)
      assert {:error, :not_running} = Dispatch.compute_timeout(d, "w1", 99)
      assert {:error, :not_running} = Dispatch.compute_timeout(d, "w1", nil)
      # The refused calls left d alone, so the started ticket still works from it.
      assert {:ok, _d2, %{id: 1}, [2, 3]} = Dispatch.compute_timeout(d, "w1", 1)
    end

    test "a stale compute timer for a ticket that already reported is refused" do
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
    test "stops a busy worker whose tickets have not started; the culprit is the next to start" do
      d = started(bundle_size: 2) |> enqueue!(1, 1) |> enqueue!(2, 2)
      {:ok, d, [1, 2]} = Dispatch.take_bundle(d, "w1")

      assert {:ok, d2, %{id: 1}, [2]} = Dispatch.start_timeout(d, "w1")
      assert d2.workers["w1"].lifecycle == :stopped
      assert d2.workers["w1"].stop_reason == "start timeout"
      refute Map.has_key?(d2.tickets, 1)
      assert d2.tickets[2].phase == :queued
    end

    test "refused once a ticket is started, so a stale start timer does nothing" do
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

  # ------------------------------------------------------------------
  # Property: random operation sequences keep the invariants.
  # ------------------------------------------------------------------

  @workers ["w1", "w2", "w3"]

  defp op_gen do
    worker = StreamData.member_of(@workers)

    StreamData.one_of([
      StreamData.tuple({StreamData.constant(:start), worker}),
      StreamData.tuple({StreamData.constant(:ready), worker}),
      StreamData.tuple({
        StreamData.constant(:enqueue),
        StreamData.integer(0..11),
        StreamData.integer(0..4),
        StreamData.member_of([:computation, :recomputation]),
        StreamData.integer(-2..2)
      }),
      StreamData.tuple({StreamData.constant(:take), worker}),
      StreamData.tuple({StreamData.constant(:succeed), worker, StreamData.integer(0..11)}),
      StreamData.tuple({StreamData.constant(:reject), worker, StreamData.integer(0..11)}),
      StreamData.tuple({StreamData.constant(:started), worker, StreamData.integer(0..11)}),
      StreamData.tuple({StreamData.constant(:timeout), worker}),
      StreamData.tuple({StreamData.constant(:commit), worker}),
      StreamData.tuple({StreamData.constant(:gone), worker})
    ])
  end

  # Applies one operation; returns the new state and the ticket ids the call handed back.
  defp apply_op(d, {:start, w}), do: keep(d, Dispatch.worker_started(d, w, :build))
  defp apply_op(d, {:ready, w}), do: keep(d, Dispatch.worker_ready(d, w))

  defp apply_op(d, {:enqueue, id, node, purpose, prio}) do
    payload = if purpose == :recomputation, do: "p#{id}"
    keep(d, Dispatch.enqueue(d, id, node, purpose, prio, payload))
  end

  defp apply_op(d, {:take, w}) do
    case Dispatch.take_bundle(d, w) do
      {:ok, d2, _ids} -> {d2, []}
      {:error, _} -> {d, []}
    end
  end

  defp apply_op(d, {:succeed, w, id}),
    do: keep(d, Dispatch.report_success(d, w, id, "r#{id}", "h#{id}"))

  defp apply_op(d, {:reject, w, id}), do: keep(d, Dispatch.report_rejection(d, w, id, :bad))

  defp apply_op(d, {:started, w, id}), do: keep(d, Dispatch.report_started(d, w, id))

  # A timeout removes exactly one ticket: the culprit. The others are requeued
  # in place, so they stay in the state. A started ticket is a compute timeout;
  # otherwise the worker is waiting to start its first ticket.
  defp apply_op(d, {:timeout, w}) do
    result =
      case started_of(d, w) do
        nil -> Dispatch.start_timeout(d, w)
        id -> Dispatch.compute_timeout(d, w, id)
      end

    case result do
      {:ok, d2, culprit, _requeued} ->
        assert map_size(d2.tickets) == map_size(d.tickets) - 1
        {d2, [culprit.id]}

      {:error, _} ->
        {d, []}
    end
  end

  defp apply_op(d, {:commit, w}) do
    case Dispatch.commit_bundle(d, w) do
      {:ok, d2, tickets} -> {d2, Enum.map(tickets, & &1.id)}
      {:error, _} -> {d, []}
    end
  end

  defp apply_op(d, {:gone, w}) do
    case Dispatch.worker_gone(d, w, "lost", :lost) do
      {:ok, d2, tickets} -> {d2, Enum.map(tickets, & &1.id)}
      {:error, _} -> {d, []}
    end
  end

  # The started ticket of w, or nil: the ticket a compute timeout names.
  defp started_of(d, w) do
    case Enum.find(
           Map.values(d.tickets),
           &(&1.worker == w and &1.phase == :assigned and &1.started)
         ) do
      nil -> nil
      t -> t.id
    end
  end

  defp keep(_d, {:ok, d2}), do: {d2, []}
  defp keep(d, {:ignored, _}), do: {d, []}
  defp keep(d, {:error, _}), do: {d, []}

  defp assert_invariants(d) do
    for w <- Map.keys(d.workers) do
      assigned = Enum.count(d.tickets, fn {_, t} -> t.phase == :assigned and t.worker == w end)
      assert assigned <= d.bundle_size, "#{w} holds #{assigned} assigned tickets"
    end

    for {_, t} <- d.tickets, t.phase in [:assigned, :reported] do
      assert match?(%{lifecycle: :busy}, Map.get(d.workers, t.worker)),
             "ticket #{inspect(t.id)} is #{t.phase} but its worker is not busy"
    end
  end

  property "random operation sequences keep the dispatch invariants" do
    check all(ops <- StreamData.list_of(op_gen(), max_length: 80)) do
      initial = Dispatch.new(bundle_size: 2, queue_capacity: 4, max_jobs_per_worker: 3)

      Enum.reduce(ops, {initial, MapSet.new()}, fn op, {d, returned} ->
        {d2, ids} = apply_op(d, op)

        Enum.each(ids, fn id ->
          refute MapSet.member?(returned, id),
                 "ticket #{inspect(id)} returned twice without being re-enqueued"

          refute Map.has_key?(d2.tickets, id)
        end)

        re_enqueued = for {id, _} <- d2.tickets, not Map.has_key?(d.tickets, id), do: id

        returned =
          returned
          |> MapSet.union(MapSet.new(ids))
          |> MapSet.difference(MapSet.new(re_enqueued))

        assert_invariants(d2)
        {d2, returned}
      end)
    end
  end
end
