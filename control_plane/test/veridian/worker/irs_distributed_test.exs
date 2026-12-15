defmodule Veridian.Worker.IrsDistributedTest do
  @moduledoc """
  The demo book of 1000 swaps priced end to end: 20 chunk calculation nodes
  (`irs:price_chunk`, 50 positions each) fanned into one charge node (`irs:charge`), on
  real Julia workers, a real Port transport, a real Dispatcher and the database.

  The helpers are in `Veridian.Test.IrsE2E` and `Veridian.Test.JuliaE2E` (test/support).
  Run through the single-file julia command (see the report of the session); every wait
  is a bounded poll or a bounded receive. Timings are printed, not asserted.
  """
  use Veridian.DataCase, async: false

  @moduletag :julia
  @moduletag timeout: 900_000

  import Veridian.Test.JuliaE2E
  import Veridian.Test.IrsE2E

  alias Veridian.{CalcStore, Dispatcher}

  @workers 4

  setup do
    worker_dirs()
  end

  defp start_workers(proxy, n, tag) do
    for _ <- 1..n do
      ref = new_ref(tag)
      ready_worker(proxy, ref)
      ref
    end
  end

  defp elapsed_s(t0), do: (System.monotonic_time(:millisecond) - t0) / 1000

  test "20 chunks on 4 workers price the demo book; the charge matches; a rerun is all memo hits",
       %{dir: dir, result_dir: result_dir} do
    request = submit_request(chunk_count())
    plans = bind_chunks(dir, "main", request)
    assert Enum.all?(plans, &(&1.kind == :created))

    {d, proxy} =
      start_dispatcher(bundle_size: 1, work_queue_capacity: 100, compute_timeout_ms: 300_000)

    start_workers(proxy, @workers, :irs_worker)

    t0 = System.monotonic_time(:millisecond)
    calcs = enqueue_created(d, plans)
    assert :ok = await_settled(calcs)
    secs = elapsed_s(t0)
    IO.puts("[irs_distributed] 20 chunks, #{@workers} workers: #{Float.round(secs, 1)} s")

    for p <- plans, do: assert(db_calc_node(p.calc).status == :complete)
    assert {:ok, :ok} = CalcStore.step_done_bundle(Enum.map(plans, & &1.step))

    {charge_calc, charge_spec} = charge_plan(plans, result_dir)
    assert {:ok, :created} = CalcStore.bind(request.charge, charge_calc, job_as_of())
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{charge_calc, 0, charge_spec}])
    assert_receive {:settled, {^charge_calc, :settled}}, long()

    charge_row = db_calc_node(charge_calc)
    assert charge_row.status == :complete
    charge_path = result_path(result_dir, charge_row)
    rows = read_charge(charge_path)

    assert_rtol(rows["medium"], 2.6577631577174443e8)
    assert_rtol(rows["high"], 2.695054521380746e8)
    assert_rtol(rows["low"], 2.6199410550288334e8)
    # The charge is the largest of the three scenarios (here high).
    assert_rtol(rows["charge"], 2.695054521380746e8)

    # Rerun the same request: every node is a memo hit, nothing is dispatched or computed.
    _ = drain_wire()
    mtimes = for p <- plans, do: File.stat!(result_path(result_dir, db_calc_node(p.calc))).mtime
    charge_mtime = File.stat!(charge_path).mtime

    rerun = submit_request(chunk_count())
    rerun_plans = bind_chunks(dir, "main", rerun)
    assert Enum.all?(rerun_plans, &(&1.kind == :existing))
    assert Enum.map(rerun_plans, & &1.calc) == Enum.map(plans, & &1.calc)

    {rerun_charge, _} = charge_plan(rerun_plans, result_dir)
    assert rerun_charge == charge_calc
    assert {:ok, :existing} = CalcStore.bind(rerun.charge, rerun_charge, job_as_of())

    assert no_work_items?(d)
    assert drain_wire() == []

    assert Enum.map(plans, &File.stat!(result_path(result_dir, db_calc_node(&1.calc))).mtime) ==
             mtimes

    assert File.stat!(charge_path).mtime == charge_mtime
    assert Process.alive?(d)
  end

  test "one chunk with an out-of-range chunk_index is rejected; the others complete; the charge is not bound",
       %{dir: dir, result_dir: result_dir} do
    bad = 7
    request = submit_request(chunk_count())
    plans = bind_chunks(dir, "reject", request, fn i -> if i == bad, do: 20, else: i end)
    assert Enum.all?(plans, &(&1.kind == :created))

    {d, proxy} = start_dispatcher(bundle_size: 1, work_queue_capacity: 100)
    start_workers(proxy, @workers, :irs_reject)

    calcs = enqueue_created(d, plans)
    assert :ok = await_settled(calcs)

    # The rejection names the chunk's bad index (the worker's own reason).
    rejections = for message <- drain_wire(), elem(message, 0) == :report_rejection, do: message

    assert [rejection] = rejections, "rejections: #{inspect(rejections)}"
    reason = rejection |> elem(tuple_size(rejection) - 1) |> inspect()
    assert reason =~ "chunk_index 20", "rejection reason: #{reason}"

    bad_plan = Enum.find(plans, &(&1.index == bad))
    assert db_calc_node(bad_plan.calc).status == :failed

    good = Enum.reject(plans, &(&1.index == bad))
    for p <- good, do: assert(db_calc_node(p.calc).status == :complete)

    # Settle the good chunks, abandon the failed one (its step fails with its calculation node).
    assert {:ok, :ok} = CalcStore.step_done_bundle(Enum.map(good, & &1.step))
    assert {:ok, :ok} = CalcStore.step_abandon(bad_plan.step)

    # The charge cannot be bound: its prerequisite step is not done. No calculation node is
    # created for it and nothing is dispatched.
    {charge_calc, _} = charge_plan(good, result_dir)
    assert {:error, :not_ready} = CalcStore.bind(request.charge, charge_calc, job_as_of())
    assert db_calc_node(charge_calc) == nil
    assert no_work_items?(d)
    assert Process.alive?(d)
  end

  test "timing: 20 chunks on 1 worker (wall clock printed, not asserted)",
       %{dir: dir} do
    request = submit_request(chunk_count())
    plans = bind_chunks(dir, "timing-1", request)

    {d, proxy} =
      start_dispatcher(bundle_size: 1, work_queue_capacity: 100, compute_timeout_ms: 300_000)

    start_workers(proxy, 1, :irs_single)

    t0 = System.monotonic_time(:millisecond)
    calcs = enqueue_created(d, plans)
    assert :ok = await_settled(calcs)
    secs = elapsed_s(t0)
    IO.puts("[irs_distributed] 20 chunks, 1 worker: #{Float.round(secs, 1)} s")

    for p <- plans, do: assert(db_calc_node(p.calc).status == :complete)
    assert Process.alive?(d)
  end
end
