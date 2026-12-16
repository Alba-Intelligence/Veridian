defmodule Veridian.Worker.IrsScalingTest do
  @moduledoc """
  Where the time goes when the demo book is priced in chunks: the same `irs:price_chunk`
  jobs, many of them, on 1 and on 4 real Julia workers. Printed, not asserted:
  the arrival time of the first result (warm-up of a worker) and the total.

  Excluded from routine runs (tag `:scaling`); run with `--only scaling`.
  """
  use Veridian.DataCase, async: false

  @moduletag :scaling
  @moduletag timeout: 1_800_000

  import Veridian.Test.JuliaE2E
  import Veridian.Test.IrsE2E

  alias Veridian.Dispatcher

  @chunks 100

  # The measurement is of warmed-up workers, as in production.
  setup do
    System.put_env("VERIDIAN_WARM_UP", "1")
    on_exit(fn -> System.put_env("VERIDIAN_WARM_UP", "0") end)
    worker_dirs()
  end

  defp run(dir, workers, tag) do
    request = submit_request(@chunks)
    positions = @chunks * chunk_size()
    plans = bind_chunks(dir, "scale-#{tag}", request, fn i -> i end, positions)

    {d, proxy} =
      start_dispatcher(bundle_size: 1, work_queue_capacity: 200, compute_timeout_ms: 600_000)

    for _ <- 1..workers, do: ready_worker(proxy, new_ref(tag))

    t0 = System.monotonic_time(:millisecond)
    items = for %{kind: :created} = p <- plans, do: {p.calc, 0, chunk_spec(p.inputs)}
    {:ok, answers} = Dispatcher.enqueue(d, items)
    assert Enum.all?(answers, &(&1 == :ok))
    times = collect(MapSet.new(Enum.map(items, &elem(&1, 0))), t0, [])
    total = List.last(times)
    first = List.first(times)
    median = Enum.at(times, div(length(times), 2))

    IO.puts(
      "[irs_scaling] #{@chunks} chunks of #{chunk_size()}, #{workers} worker(s): " <>
        "first result #{first} s, median #{median} s, total #{total} s"
    )

    total
  end

  defp collect(pending, t0, acc) do
    if MapSet.size(pending) == 0 do
      Enum.reverse(acc)
    else
      receive do
        {:settled, {calc, :settled}} ->
          t = Float.round((System.monotonic_time(:millisecond) - t0) / 1000, 1)
          collect(MapSet.delete(pending, calc), t0, [t | acc])
      after
        600_000 -> flunk("timeout, pending #{MapSet.size(pending)}")
      end
    end
  end

  test "1 worker, then 4 workers (wall clock printed)", %{dir: dir} do
    one = run(dir, 1, :one)
    four = run(dir, 4, :four)
    IO.puts("[irs_scaling] speed-up 1 to 4 workers: #{Float.round(one / four, 2)}x")
  end
end
