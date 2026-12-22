defmodule Veridian.Worker.VmAmendmentTest do
  @moduledoc """
  Acceptance test 5 of the collateral plan (section 3): a CSA amendment with a future effective date.

  The `csa_terms` input is a bitemporal series (`Veridian.Inputs`). Version 1 (the demo terms, minimum transfer
  amount 500000.00) is effective from 2026-01-01 to 2027-01-15 and is known from before the first run. Version 2
  (minimum transfer amount 250000.00) is effective from 2027-01-15 and recorded after the first run: an amendment
  recorded today.

  The posted collateral is one USD cash holding P, chosen from the stored exposure E (post side, R = E since the
  thresholds are zero): P = |R| - 400000.00, in whole cents (P = 8330210.23). With no held collateral,
  B = -P and D = R - B = R + P = -400000.0025 (units of 10^-4: -4000000025). Then:
    * at 2026-12-15 with version 1 (MTA 500000.00): |D| < MTA, so the stored outcome is no_collateral_call;
    * at 2027-01-20 with version 2 (MTA 250000.00): |D| >= MTA, same sign as R, so a delivery by the bank of
      400000.0025 rounded up to the rounding unit 10000.00: 410000.00 (amount units 4100000000).

  Asserted, from the stored records (build_vm_statement.jl record mode):
    * resolved at as_of 2026-12-15 with the known_at of today, version 1 still resolves (same content id), so the
      graph bound again is all memo hits with the same collateral call calc_id and the same stored no_collateral_call record;
    * resolved at the old known_at (before version 2 was recorded), 2026-12-15 still gives version 1's content id,
      and the replay of that collateral call is the same no_collateral_call;
    * at 2027-01-20 version 2 resolves; the collateral call bound on it has a new calc_id, which differs from the
      calc_id of the same collateral call with version 1's bytes (so the terms alone change the collateral call); its stored outcome is
      the delivery above;
    * at the old known_at, 2027-01-20 is unresolvable (no terms were known for that date then).

  Version 1 is recorded with effective_to 2027-01-15 because `Veridian.Inputs.record_version` refuses an
  overlapping active version and there is no supersession yet (inputs.ex: not yet here).

  Helpers: `Veridian.Test.VmE2eCases`. Run with the julia tag:
  `mix test --only julia test/veridian/worker/vm_amendment_test.exs`.
  """
  use Veridian.DataCase, async: false

  @moduletag :julia
  @moduletag timeout: 900_000

  import Veridian.Test.JuliaE2E

  alias Veridian.Inputs
  alias Veridian.Test.VmE2eCases, as: C
  alias Veridian.Test.VmE2E

  @key "csa-terms-cp1-ns1"
  @as_of ~U[2026-12-15 00:00:00.000000Z]
  @amended_as_of ~U[2027-01-20 00:00:00.000000Z]
  @amendment_from ~U[2027-01-15 00:00:00Z]
  # 400000.00 in units of 10^-4 (the target |D|, before the rounding to the unit).
  @target_units 4_000_000_000
  # The demo rounding unit 10000.00 in units of 10^-4, and the delivery rounded up from |D|.
  @delivery_units 4_100_000_000

  setup do
    worker_dirs()
  end

  test "a CSA amendment effective 2027-01-15 leaves today's collateral call; the old known_at replays version 1; from 2027-01-15 the collateral call is new and a delivery",
       %{dir: dir, result_dir: result_dir} do
    # 2027-01-20 is a Wednesday; Martin Luther King Jr. Day is 2027-01-18, so it is a US_GOV business day.
    assert Date.day_of_week(~D[2027-01-20]) == 3

    v1 = C.demo("csa_terms.json")
    v2 = C.replace_once(v1, "\"500000.00\"", "\"250000.00\"")
    assert v2 != v1

    prices_2027 = C.replace_once(C.demo("prices.json"), "\"2026-12-15\"", "\"2027-01-20\"")
    fx_2027 = C.replace_once(C.demo("fx_rates.json"), "\"2026-12-15\"", "\"2027-01-20\"")

    bytes_of = %{C.content_of(v1) => v1, C.content_of(v2) => v2}

    assert {:ok, _} = Inputs.register_series(@key, "schema/csa_terms@1", :test)

    assert {:ok, _} =
             Inputs.record_version(
               @key,
               C.content_of(v1),
               ~U[2026-01-01 00:00:00Z],
               @amendment_from
             )

    known_old = DateTime.utc_now()
    assert {:ok, %{content: v1_content}} = Inputs.resolve(@key, @as_of, known_old)
    assert v1_content == C.content_of(v1)

    {d, proxy} =
      start_dispatcher(bundle_size: 1, work_queue_capacity: 100, compute_timeout_ms: 300_000)

    C.start_workers(proxy, 4, :vm_amendment)

    # The chunks and the exposure first: the posted cash is chosen from the stored exposure R.
    req = VmE2E.submit_side()
    o_base = C.override(C.defaults(), csa: bytes_of[v1_content])
    chunks = C.bind_chunks(dir, req, o_base)
    C.run(d, chunks)
    exposure = C.bind_exposure(dir, req, o_base, chunks, result_dir)
    C.run(d, [exposure])

    {_trades, e_units} = C.exposure_of(C.result_file(result_dir, exposure))

    # P = |R| - 400000.00, rounded down to whole cents (|R| is exact at 10^-4, so P is exact at the cent).
    p_units = -e_units - @target_units
    p_cents = div(p_units, 100)
    posted = C.posted_usd_cash(cents_text(p_cents))
    p_exact = p_cents * 100
    d_units = e_units + p_exact

    # The graph as it was known at known_old: no_collateral_call (|D| = 400000.0025 < 500000.00).
    o = C.override(o_base, posted: posted)
    vm = C.bind_vm(dir, req, o, exposure, result_dir)
    assert vm.kind == :created
    C.run(d, [vm])
    first = %{chunks: chunks, exposure: exposure, vm: vm}

    rows = C.rows(["record", C.result_file(result_dir, vm)])
    assert C.value(rows, "OUTCOME") == "no_collateral_call"
    assert C.value(rows, "CREDIT_SUPPORT_AMOUNT") == Integer.to_string(e_units)
    assert C.value(rows, "COLLATERAL_POSITION") == Integer.to_string(-p_exact)
    assert C.value(rows, "DIFFERENCE") == Integer.to_string(d_units)
    assert C.value(rows, "AMOUNT") == "none"
    assert C.value(rows, "PAYER") == "none"
    assert d_units == -4_000_000_025

    IO.puts(
      "[vm_amendment] 2026-12-15, MTA 500000.00: R #{e_units}, B #{-p_exact}, D #{d_units}, no_collateral_call"
    )

    # The amendment is recorded after that (effective 2027-01-15, open-ended).
    Process.sleep(2)
    assert {:ok, _} = Inputs.record_version(@key, C.content_of(v2), @amendment_from)
    known_now = DateTime.utc_now()

    # Today (valuation 2026-12-15, known_now): version 1 still resolves, so every node is a memo hit.
    assert {:ok, today} = Inputs.resolve(@key, @as_of, known_now)
    assert today.content == C.content_of(v1)

    rerun =
      C.post_graph(d, dir, result_dir, C.override(o, csa: bytes_of[today.content]))

    assert Enum.all?(rerun.chunks, &(&1.kind == :existing))
    assert rerun.exposure.kind == :existing
    assert rerun.exposure.calc == first.exposure.calc
    assert rerun.vm.kind == :existing
    assert rerun.vm.calc == first.vm.calc
    assert no_work_items?(d)

    # Replay: the old as_of with the old known_at still gives version 1's content id, and the same no_collateral_call.
    assert {:ok, replay} = Inputs.resolve(@key, @as_of, known_old)
    assert replay.content == C.content_of(v1)
    replay_rows = C.rows(["record", C.result_file(result_dir, rerun.vm)])
    assert C.value(replay_rows, "OUTCOME") == "no_collateral_call"
    assert C.value(replay_rows, "DIFFERENCE") == Integer.to_string(d_units)

    # From 2027-01-15: version 2 resolves for 2027-01-20 (known_now); the collateral call is a new calculation.
    assert {:ok, amended} = Inputs.resolve(@key, @amended_as_of, known_now)
    assert amended.content == C.content_of(v2)
    assert {:error, :unresolvable} = Inputs.resolve(@key, @amended_as_of, known_old)

    o27 =
      C.override(o,
        csa: bytes_of[amended.content],
        prices: prices_2027,
        fx: fx_2027,
        valuation: "2027-01-20",
        vm_as_of: @amended_as_of
      )

    amended_vm = C.bind_vm_alone(dir, o27, first.exposure, result_dir)
    assert amended_vm.kind == :created
    refute amended_vm.calc == first.vm.calc

    # The same collateral call with version 1's bytes: only the terms differ, so the calc_id differs.
    control_calc =
      C.calc_id(
        "collateral:vm_collateral_call",
        C.vm_inputs(dir, C.override(o27, csa: v1)),
        C.vm_prereqs(first.exposure, result_dir),
        @amended_as_of
      )

    refute amended_vm.calc == control_calc

    t0 = System.monotonic_time(:millisecond)
    C.run(d, [amended_vm])

    IO.puts(
      "[vm_amendment] 2027-01-20 collateral call: #{Float.round((System.monotonic_time(:millisecond) - t0) / 1000, 2)} s"
    )

    assert db_calc_node(amended_vm.calc).status == :complete
    assert no_work_items?(d)

    # The stored outcome under version 2 (MTA 250000.00): a delivery by the bank of 410000.00.
    amended_rows = C.rows(["record", C.result_file(result_dir, amended_vm)])
    assert C.value(amended_rows, "OUTCOME") == "delivery"
    assert C.value(amended_rows, "PAYER") == "bank"
    assert C.value(amended_rows, "AMOUNT") == Integer.to_string(@delivery_units)
    assert C.value(amended_rows, "DIFFERENCE") == Integer.to_string(d_units)
    assert C.value(amended_rows, "CREDIT_SUPPORT_AMOUNT") == Integer.to_string(e_units)
    assert C.value(amended_rows, "COLLATERAL_POSITION") == Integer.to_string(-p_exact)

    IO.puts(
      "[vm_amendment] 2027-01-20, MTA 250000.00: R #{e_units}, B #{-p_exact}, D #{d_units}, " <>
        "delivery by bank of #{@delivery_units} (units 10^-4)"
    )
  end

  # The decimal text of `cents` (whole cents) as a quantity: "8330210.23".
  defp cents_text(cents) do
    whole = div(cents, 100)
    frac = rem(cents, 100) |> Integer.to_string() |> String.pad_leading(2, "0")
    "#{whole}.#{frac}"
  end
end
