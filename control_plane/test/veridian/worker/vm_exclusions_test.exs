defmodule Veridian.Worker.VmExclusionsTest do
  @moduledoc """
  Acceptance test 6 of the collateral plan (section 3): exclusions and rejections are listed, never defaulted.

    (a) A trade without a netting set: T0003's trade reference states no netting_set_ref (the field is optional
        in the parser). The exposure node excludes it (reason no_netting_set); the collateral call record lists it
        under excluded trades with that reason; 19 trades are counted; the statement says so.
    (b) A CSA without minimum_transfer_amount: the collateral call node SUCCEEDS with a stored result whose outcome
        is rejected, with the rejection missing_term naming minimum_transfer_amount. The record holds no amounts.
    (c) A JSON number in an amount ("minimum_transfer_amount": 500000): the collateral call node FAILS (a worker
        rejection) and the reason names the field path csa_terms.minimum_transfer_amount.

  The records are read by `build_vm_statement.jl` (modes `record` and `exposure`). Helpers:
  `Veridian.Test.VmE2eCases`. Run with the julia tag:
  `mix test --only julia test/veridian/worker/vm_exclusions_test.exs`.
  """
  use Veridian.DataCase, async: false

  @moduletag :julia
  @moduletag timeout: 900_000

  import Veridian.Test.JuliaE2E
  import Veridian.Test.IrsE2E, only: [drain_wire: 0]

  alias Veridian.Test.VmE2eCases, as: C

  setup do
    worker_dirs()
  end

  test "(a) a trade without a netting set is excluded from the exposure and listed with its reason, never defaulted",
       %{dir: dir, result_dir: result_dir} do
    {d, proxy} =
      start_dispatcher(bundle_size: 1, work_queue_capacity: 100, compute_timeout_ms: 300_000)

    C.start_workers(proxy, 4, :vm_exclusions_a)

    base = C.post_graph(d, dir, result_dir, C.defaults())
    {base_trades, base_exposure} = C.exposure_of(C.result_file(result_dir, base.exposure))
    assert base_trades == 20

    o = C.override(C.defaults(), refs: C.refs_without_netting_set("T0003"))
    t0 = System.monotonic_time(:millisecond)
    a = C.post_graph(d, dir, result_dir, o)

    IO.puts(
      "[vm_exclusions] (a) rerun with the trade without a netting set: #{Float.round((System.monotonic_time(:millisecond) - t0) / 1000, 2)} s"
    )

    # The chunks are memo hits; the exposure and the collateral call are new.
    assert Enum.all?(a.chunks, &(&1.kind == :existing))
    assert a.exposure.kind == :created
    assert a.vm.kind == :created

    # The exposure excludes T0003: the previous exposure less its present value, exactly.
    base_chunk = Enum.find(base.chunks, &(&1.index == 0))
    pvs = C.chunk_units(C.result_file(result_dir, base_chunk))
    assert Map.has_key?(pvs, "T0003")
    {trades, exposure} = C.exposure_of(C.result_file(result_dir, a.exposure))
    assert trades == 19
    assert exposure == base_exposure - pvs["T0003"]

    # The record lists T0003 under excluded trades with its reason; 19 trades are counted; no rejection.
    rows = C.rows(["record", C.result_file(result_dir, a.vm)])
    assert C.value(rows, "OUTCOME") == "delivery"
    assert C.value(rows, "TRADES") == "19"
    assert C.fields(rows, "EXCLUDED") == [["T0003", "no_netting_set"]]
    assert C.fields(rows, "REJECTION") == []

    statement =
      C.statement_text(
        dir,
        20,
        C.result_file(result_dir, a.exposure),
        C.result_file(result_dir, a.vm)
      )

    assert statement =~ "Trades counted: 19."
    assert statement =~ "Trades excluded: 1."
    assert no_work_items?(d)
  end

  test "(b) a CSA without minimum_transfer_amount is a rejected result, (c) a JSON number amount fails the node naming its field",
       %{dir: dir, result_dir: result_dir} do
    {d, proxy} =
      start_dispatcher(bundle_size: 1, work_queue_capacity: 100, compute_timeout_ms: 300_000)

    C.start_workers(proxy, 4, :vm_exclusions_bc)

    base = C.post_graph(d, dir, result_dir, C.defaults())

    # (b): the node succeeds; its outcome is the named rejection. The record holds no decision
    # amount, but keeps the exposure it computed (spec 32d RejectIncompleteInputs; audit L-5):
    # the n = 20 book from the bank's side, -8,730,210.2325 (stored scaled by 10^4).
    vm_b =
      C.bind_vm_alone(
        dir,
        C.override(C.defaults(), csa: C.csa_with_mta(:absent)),
        base.exposure,
        result_dir
      )

    assert vm_b.kind == :created
    C.run(d, [vm_b])
    assert db_calc_node(vm_b.calc).status == :complete

    rows_b = C.rows(["record", C.result_file(result_dir, vm_b)])
    assert C.value(rows_b, "OUTCOME") == "rejected"
    assert C.fields(rows_b, "REJECTION") == [["missing_term", "minimum_transfer_amount", "none"]]
    assert C.value(rows_b, "NETTING_SET_EXPOSURE") == "-87302102325"
    assert C.value(rows_b, "AMOUNT") == "none"
    assert C.value(rows_b, "PAYER") == "none"
    assert C.value(rows_b, "TRADES") == "none"
    assert C.fields(rows_b, "EXCLUDED") == []
    IO.puts("[vm_exclusions] (b) rejected result stored: missing_term minimum_transfer_amount")

    # Drop the messages of (b) before (c), so that its rejection reason is the only one read.
    _ = drain_wire()

    # (c): the JSON number is refused at the storage boundary of the parser; the node fails.
    vm_c =
      C.bind_vm_alone(
        dir,
        C.override(C.defaults(), csa: C.csa_with_mta(500_000)),
        base.exposure,
        result_dir
      )

    assert vm_c.kind == :created
    {_first, status} = C.dispatch(d, [vm_c])
    assert status == :ok

    reasons = C.rejection_reasons(for(m <- drain_wire(), do: m))
    assert [reason] = reasons, "rejections: #{inspect(reasons)}"
    assert reason =~ "csa_terms.minimum_transfer_amount", "rejection reason: #{reason}"
    assert db_calc_node(vm_c.calc).status == :failed
    IO.puts("[vm_exclusions] (c) node failed: #{reason}")

    assert Process.alive?(d)
  end
end
