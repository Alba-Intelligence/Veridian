defmodule Veridian.Worker.IrsReportTest do
  @moduledoc """
  The demo report built from a distributed run: the demo book of 1000 swaps in 20 chunks of 50,
  priced on 4 real Julia workers as `irs:price_chunk` nodes (the net GIRR delta) and as
  `irs:value_chunk` nodes (the fair values), with the `irs:charge` node over the price chunks.

  Every chunk result is read by Julia (`test/support/build_report.jl`), which builds the report
  with `build_report_from_chunks` and checks it against the single-process `build_report` of the
  same book: the script exits 1 when the two reports differ. The helpers are in
  `Veridian.Test.IrsE2E` and `Veridian.Test.JuliaE2E` (test/support).
  """
  use Veridian.DataCase, async: false

  @moduletag :julia
  @moduletag timeout: 900_000

  import Veridian.Test.JuliaE2E
  import Veridian.Test.IrsE2E

  alias Veridian.{CalcStore, Dispatcher}

  @workers 4
  @chunks 20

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

  test "the demo report from 20 price and 20 value chunks on 4 workers equals the single-process report",
       %{dir: dir, result_dir: result_dir} do
    request = submit_report_request(@chunks, @chunks)
    price = bind_chunks(dir, "report", %{chunks: request.price})

    value =
      bind_chunks(
        dir,
        "report",
        %{chunks: request.value},
        fn i -> i end,
        1000,
        value_chunk_model()
      )

    plans = price ++ value
    assert Enum.all?(plans, &(&1.kind == :created))

    {d, proxy} =
      start_dispatcher(bundle_size: 1, work_queue_capacity: 100, compute_timeout_ms: 300_000)

    start_workers(proxy, @workers, :irs_report)

    t0 = System.monotonic_time(:millisecond)
    calcs = enqueue_created(d, plans)
    assert :ok = await_settled(calcs)

    IO.puts(
      "[irs_report] 20 price + 20 value chunks, #{@workers} workers: #{Float.round(elapsed_s(t0), 1)} s"
    )

    for p <- plans, do: assert(db_calc_node(p.calc).status == :complete)
    assert {:ok, :ok} = CalcStore.step_done_bundle(Enum.map(plans, & &1.step))

    {charge_calc, charge_spec} = charge_plan(price, result_dir)
    assert {:ok, :created} = CalcStore.bind(request.charge, charge_calc, job_as_of())
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{charge_calc, 0, charge_spec}])
    assert_receive {:settled, {^charge_calc, :settled}}, long()

    charge_row = db_calc_node(charge_calc)
    assert charge_row.status == :complete
    charge_path = result_path(result_dir, charge_row)

    price_list = list_file(dir, "price_results.txt", price, result_dir)
    value_list = list_file(dir, "value_results.txt", value, result_dir)
    out = Path.join(dir, "report_distributed.md")
    script = Path.expand("../../support/build_report.jl", __DIR__)
    project = Path.expand("../../support/irs_report_env", __DIR__)
    julia = System.find_executable("julia") || flunk("julia is not on PATH")

    args = [
      "--project=#{project}",
      "--startup-file=no",
      "--history-file=no",
      "--color=no",
      script,
      out,
      price_list,
      value_list,
      charge_path
    ]

    t1 = System.monotonic_time(:millisecond)
    {output, code} = System.cmd(julia, args, stderr_to_stdout: true)
    IO.puts("[irs_report] build_report.jl: #{Float.round(elapsed_s(t1), 1)} s, exit #{code}")
    IO.puts(output)

    assert code == 0, "build_report.jl exited #{code}: #{output}"
    assert File.regular?(out), "the report file was not written"

    report = File.read!(out)
    assert report =~ ~r/^Charge, the largest of the three scenarios/m
    assert report =~ "INVENTED"

    IO.puts("[irs_report] first 12 lines of the report:")
    report |> String.split("\n") |> Enum.take(12) |> Enum.each(&IO.puts/1)
    assert Process.alive?(d)
  end

  # One path per line, in chunk order, for the Julia script.
  defp list_file(dir, name, plans, result_dir) do
    path = Path.join(dir, name)

    lines =
      for %{calc: calc} <- plans do
        result_path(result_dir, db_calc_node(calc))
      end

    File.write!(path, Enum.join(lines, "\n") <> "\n")
    path
  end
end
