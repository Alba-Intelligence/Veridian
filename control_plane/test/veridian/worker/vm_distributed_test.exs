defmodule Veridian.Worker.VmDistributedTest do
  @moduledoc """
  The collateral demo of 20 trades run end to end for both sides of one netting set, on real Julia workers,
  a real Port transport, a real Dispatcher and the database: per side 4 chunk nodes (`irs:pv_chunk`), the
  exposure node (`collateral:exposure`) and the collateral call node (`collateral:vm_collateral_call`).

  The statements are rendered by `test/support/build_vm_statement.jl` and must equal the single-process
  statements of `VeridianReport.vm_statement_single` byte for byte. The amounts come from the stored records
  (the exposure record and the collateral call record, whose two exposures must agree). The CSA terms, the
  other facts and the input digests do not: the records hold no terms and no digest of the inputs, so they are
  read from the agreement inputs (the demo fixtures of the side), and this test does not prove that the
  workers read the same terms. The helpers are in
  `Veridian.Test.VmE2E` and `Veridian.Test.JuliaE2E` (test/support). Timings are printed, not asserted.

  Run with the julia tag: `mix test --only julia test/veridian/worker/vm_distributed_test.exs`.
  """
  use Veridian.DataCase, async: false

  @moduletag :julia
  @moduletag timeout: 900_000

  import Veridian.Test.JuliaE2E
  import Veridian.Test.VmE2E
  import Veridian.Test.IrsE2E, only: [drain_wire: 0]

  alias Veridian.{CalcStore, Dispatcher}

  @workers 4
  @exposure_model "collateral:exposure"
  @vm_model "collateral:vm_collateral_call"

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

  defp fmt(nil), do: "memo hit (nothing dispatched)"
  defp fmt(s), do: "#{Float.round(s, 2)} s"

  # Runs one side: its chunks (created on the first side, memo hits on the second), its exposure and its
  # collateral call, each awaited and marked done before the next is bound. Returns the plans.
  defp run_side(d, dir, result_dir, side) do
    request = submit_side()
    chunks = bind_chunks(dir, request)
    created = for %{kind: :created} = p <- chunks, do: p.step

    t0 = System.monotonic_time(:millisecond)
    calcs = enqueue_created(d, chunks)
    {first_s, chunks_status} = await_settled_timed(calcs, t0)
    assert chunks_status == :ok, "chunks did not settle: #{inspect(chunks_status)}"

    all_s = if calcs == [], do: nil, else: elapsed_s(t0)

    IO.puts(
      "[vm_distributed] #{side}: first chunk job settled after #{fmt(first_s)}; " <>
        "#{length(calcs)} chunks dispatched, all settled after #{fmt(all_s)}"
    )

    for p <- chunks, do: assert(db_calc_node(p.calc).status == :complete)
    if created != [], do: assert({:ok, :ok} = CalcStore.step_done_bundle(created))

    prereqs = for p <- chunks, do: prereq(chunk_name(p.index), p.calc, result_dir)

    exposure = bind_node(request.exposure, @exposure_model, exposure_inputs(dir, side), prereqs)
    assert exposure.kind == :created
    t1 = System.monotonic_time(:millisecond)
    {:ok, [:ok]} = Dispatcher.enqueue(d, [{exposure.calc, 0, exposure.spec}])
    assert_receive {:settled, {calc, :settled}}, long()
    assert calc == exposure.calc
    IO.puts("[vm_distributed] #{side}: exposure job: #{fmt(elapsed_s(t1))}")
    assert db_calc_node(exposure.calc).status == :complete
    assert {:ok, :ok} = CalcStore.step_done_bundle([exposure.step])

    prereq_exposure = prereq("exposure", exposure.calc, result_dir)
    margin = bind_node(request.vm, @vm_model, vm_inputs(dir, side), [prereq_exposure])
    assert margin.kind == :created
    t2 = System.monotonic_time(:millisecond)
    {:ok, [:ok]} = Dispatcher.enqueue(d, [{margin.calc, 0, margin.spec}])
    assert_receive {:settled, {calc2, :settled}}, long()
    assert calc2 == margin.calc
    IO.puts("[vm_distributed] #{side}: vm_collateral_call job: #{fmt(elapsed_s(t2))}")
    assert db_calc_node(margin.calc).status == :complete
    assert {:ok, :ok} = CalcStore.step_done_bundle([margin.step])

    %{chunks: chunks, exposure: exposure, margin: margin}
  end

  # The statement of one side from the stored records (build_vm_statement.jl, mode stored), compared byte for
  # byte with the single-process statement (mode single). Returns the summary lines of the stored run.
  defp statement_check(dir, result_dir, side, run) do
    n = Integer.to_string(trade_count())
    stored_md = Path.join(dir, "statement_stored_#{side}.md")
    single_md = Path.join(dir, "statement_single_#{side}.md")
    exposure_file = result_path(result_dir, db_calc_node(run.exposure.calc))
    vm_file = result_path(result_dir, db_calc_node(run.margin.calc))
    s = Atom.to_string(side)

    stored_out = run_statement_script(["stored", s, n, stored_md, exposure_file, vm_file])
    run_statement_script(["single", s, n, single_md])

    {cmp_out, cmp_code} = System.cmd("cmp", [stored_md, single_md], stderr_to_stdout: true)
    assert cmp_code == 0, "#{side}: the statements differ: #{cmp_out}"

    IO.puts(
      "[vm_distributed] #{side}: statement from stored records == single-process, byte for byte"
    )

    summary(stored_out)
  end

  test "both sides: the stored records give the statements; the exposures are opposite; a rerun is all memo hits",
       %{dir: dir, result_dir: result_dir} do
    {d, proxy} =
      start_dispatcher(bundle_size: 1, work_queue_capacity: 100, compute_timeout_ms: 300_000)

    start_workers(proxy, @workers, :vm_worker)

    post = run_side(d, dir, result_dir, :post)
    receive_side = run_side(d, dir, result_dir, :receive)

    # The chunk nodes are shared by both sides: the receive side's chunk binds were memo hits.
    assert Enum.all?(receive_side.chunks, &(&1.kind == :existing))
    assert Enum.map(post.chunks, & &1.calc) == Enum.map(receive_side.chunks, & &1.calc)
    assert post.exposure.calc != receive_side.exposure.calc
    assert post.margin.calc != receive_side.margin.calc

    post_s = statement_check(dir, result_dir, :post, post)
    receive_s = statement_check(dir, result_dir, :receive, receive_side)
    IO.puts("[vm_distributed] post stored summary: #{inspect(post_s)}")
    IO.puts("[vm_distributed] receive stored summary: #{inspect(receive_s)}")

    # The exposure of the bank's posted book is the negation of the mirror book's (the same trades).
    post_units = String.to_integer(post_s["EXPOSURE"])
    receive_units = String.to_integer(receive_s["EXPOSURE"])
    assert post_units == -receive_units, "post #{post_units} vs receive #{receive_units}"

    assert post_s["OUTCOME"] == "delivery"
    assert post_s["PAYER"] == "bank"
    assert receive_s["OUTCOME"] == "delivery"
    assert receive_s["PAYER"] == "counterparty"

    # Rerun the same nodes: every bind is a memo hit, nothing is dispatched, no result file is rewritten.
    _ = drain_wire()

    nodes =
      post.chunks ++
        receive_side.chunks ++
        [post.exposure, post.margin, receive_side.exposure, receive_side.margin]

    rows = Enum.map(nodes, &db_calc_node(&1.calc))
    mtimes = for row <- rows, do: File.stat!(result_path(result_dir, row)).mtime

    rerun_post = submit_side()
    rerun_post_chunks = bind_chunks(dir, rerun_post)
    assert Enum.all?(rerun_post_chunks, &(&1.kind == :existing))
    assert Enum.map(rerun_post_chunks, & &1.calc) == Enum.map(post.chunks, & &1.calc)
    ex_prereqs = for p <- rerun_post_chunks, do: prereq(chunk_name(p.index), p.calc, result_dir)

    rerun_ex =
      bind_node(rerun_post.exposure, @exposure_model, exposure_inputs(dir, :post), ex_prereqs)

    assert rerun_ex.kind == :existing
    assert rerun_ex.calc == post.exposure.calc

    rerun_vm =
      bind_node(rerun_post.vm, @vm_model, vm_inputs(dir, :post), [
        prereq("exposure", rerun_ex.calc, result_dir)
      ])

    assert rerun_vm.kind == :existing
    assert rerun_vm.calc == post.margin.calc

    rerun_rx = submit_side()
    rerun_rx_chunks = bind_chunks(dir, rerun_rx)
    assert Enum.all?(rerun_rx_chunks, &(&1.kind == :existing))
    rx_prereqs = for p <- rerun_rx_chunks, do: prereq(chunk_name(p.index), p.calc, result_dir)

    rerun_rx_ex =
      bind_node(rerun_rx.exposure, @exposure_model, exposure_inputs(dir, :receive), rx_prereqs)

    assert rerun_rx_ex.kind == :existing
    assert rerun_rx_ex.calc == receive_side.exposure.calc

    rerun_rx_vm =
      bind_node(rerun_rx.vm, @vm_model, vm_inputs(dir, :receive), [
        prereq("exposure", rerun_rx_ex.calc, result_dir)
      ])

    assert rerun_rx_vm.kind == :existing
    assert rerun_rx_vm.calc == receive_side.margin.calc

    assert no_work_items?(d)
    assert drain_wire() == []
    assert Enum.map(rows, &File.stat!(result_path(result_dir, &1)).mtime) == mtimes
    assert Process.alive?(d)
  end
end
