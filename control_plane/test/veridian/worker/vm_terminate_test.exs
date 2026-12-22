defmodule Veridian.Worker.VmTerminateTest do
  @moduledoc """
  Acceptance test 4 of the collateral plan (section 3): one trade changes. The post side of the demo netting
  set of 20 trades (4 chunks of 5) is run on real Julia workers. Then trade T0007 is terminated: the
  `terminated_trades` input of chunk 1 (the chunk that holds it, (7 - 1) div 5) names it, and the netting set
  membership and trade references are stated without it. Bound again, exactly one chunk is created and the
  other three are memo hits; the exposure and the collateral call are new calculations.

  Negative control: a terminated id that is not in the chunk it is given to fails that chunk with a rejection
  naming the id; the exposure is not bound and nothing downstream is computed.

  Helpers: `Veridian.Test.VmE2eCases`. Run with the julia tag:
  `mix test --only julia test/veridian/worker/vm_terminate_test.exs`. Timings are printed, not asserted.
  """
  use Veridian.DataCase, async: false

  @moduletag :julia
  @moduletag timeout: 900_000

  import Veridian.Test.JuliaE2E
  import Veridian.Test.IrsE2E, only: [drain_wire: 0]

  alias Veridian.CalcStore
  alias Veridian.Test.VmE2eCases, as: C
  alias Veridian.Test.VmE2E

  @terminated "T0007"
  @chunk_index div(7 - 1, 5)

  setup do
    worker_dirs()
  end

  test "terminating T0007 recomputes its chunk, the exposure and the collateral call; the exposure drops its present value",
       %{dir: dir, result_dir: result_dir} do
    assert @chunk_index == 1
    assert @terminated in C.trade_ids()

    {d, proxy} =
      start_dispatcher(bundle_size: 1, work_queue_capacity: 100, compute_timeout_ms: 300_000)

    C.start_workers(proxy, 4, :vm_terminate)

    base = C.post_graph(d, dir, result_dir, C.defaults())
    assert Enum.all?(base.chunks, &(&1.kind == :created))

    o =
      C.override(C.defaults(),
        terminated: %{@chunk_index => ~s(["#{@terminated}"])},
        membership: C.membership_without([@terminated]),
        refs: C.refs_without([@terminated])
      )

    t0 = System.monotonic_time(:millisecond)
    second = C.post_graph(d, dir, result_dir, o)

    IO.puts(
      "[vm_terminate] rerun after the termination: #{Float.round((System.monotonic_time(:millisecond) - t0) / 1000, 2)} s"
    )

    # Exactly the changed chunk is created; the others are memo hits with the same calc_ids.
    assert [%{index: @chunk_index, kind: :created}] =
             for(p <- second.chunks, p.kind == :created, do: p)

    for {b, s} <- Enum.zip(base.chunks, second.chunks), b.index != @chunk_index do
      assert s.kind == :existing and s.calc == b.calc
    end

    assert second.exposure.kind == :created
    assert second.vm.kind == :created
    refute second.exposure.calc == base.exposure.calc
    refute second.vm.calc == base.vm.calc

    # The stored exposure is the previous one less T0007's present value, exactly (units of 10^-4).
    base_chunk = Enum.find(base.chunks, &(&1.index == @chunk_index))
    pvs = C.chunk_units(C.result_file(result_dir, base_chunk))
    assert Map.has_key?(pvs, @terminated)

    {base_trades, base_exposure} = C.exposure_of(C.result_file(result_dir, base.exposure))
    {trades, exposure} = C.exposure_of(C.result_file(result_dir, second.exposure))
    assert {base_trades, trades} == {20, 19}
    assert exposure == base_exposure - pvs[@terminated]

    IO.puts(
      "[vm_terminate] exposure #{base_exposure} - PV #{pvs[@terminated]} (units 10^-4) = #{exposure}"
    )

    # The statement from the stored records counts 19 trades and lists none excluded.
    statement =
      C.statement_text(
        dir,
        20,
        C.result_file(result_dir, second.exposure),
        C.result_file(result_dir, second.vm)
      )

    assert statement =~ "Trades counted: 19."
    assert statement =~ "Trades excluded: none."

    rows = C.rows(["record", C.result_file(result_dir, second.vm)])
    assert C.value(rows, "TRADES") == "19"
    assert C.value(rows, "OUTCOME") == "delivery"
    assert C.fields(rows, "EXCLUDED") == []
    assert no_work_items?(d)
  end

  test "a terminated id that is not in its chunk fails that chunk, names the id, and nothing downstream is computed",
       %{dir: dir, result_dir: result_dir} do
    {d, proxy} = start_dispatcher(bundle_size: 1, work_queue_capacity: 100)
    C.start_workers(proxy, 4, :vm_terminate_bad)

    req = VmE2E.submit_side()
    o = C.override(C.defaults(), terminated: %{@chunk_index => ~s(["T0001"])})
    chunks = C.bind_chunks(dir, req, o)
    assert Enum.all?(chunks, &(&1.kind == :created))

    {_first, status} = C.dispatch(d, chunks)
    assert status == :ok

    reasons = C.rejection_reasons(for(m <- drain_wire(), do: m))
    assert [reason] = reasons, "rejections: #{inspect(reasons)}"
    assert reason =~ "T0001", "rejection reason: #{reason}"

    bad = Enum.find(chunks, &(&1.index == @chunk_index))
    assert db_calc_node(bad.calc).status == :failed

    good = Enum.reject(chunks, &(&1.index == @chunk_index))
    for p <- good, do: assert(db_calc_node(p.calc).status == :complete)
    assert {:ok, :ok} = CalcStore.step_done_bundle(Enum.map(good, & &1.step))
    assert {:ok, :ok} = CalcStore.step_abandon(bad.step)

    # The exposure cannot be bound (its chunk step is abandoned) and no exposure node exists for it.
    prereqs = for p <- good, do: VmE2E.prereq(VmE2E.chunk_name(p.index), p.calc, result_dir)
    calc = C.calc_id("collateral:exposure", C.exposure_inputs(dir, o), prereqs, C.as_of())
    assert {:error, :not_ready} = CalcStore.bind(req.exposure, calc, C.as_of())
    assert db_calc_node(calc) == nil
    assert no_work_items?(d)
    assert Process.alive?(d)
  end
end
