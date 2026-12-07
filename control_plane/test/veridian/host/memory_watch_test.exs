defmodule Veridian.Host.MemoryWatchTest do
  # The host's memory watch (D-102): each sample reads every worker's resident memory,
  # kills an over-limit worker through its Port, and bounds its stderr file.
  #
  # Nothing here starts an OS process. The workers are stub GenServers that record
  # the kill orders sent to them, the RSS reader and the OS pid lookup are fakes, and
  # time moves only through the ManualClock. A barrier is `:sys.get_state/1` on the
  # watch: it returns after the watch has handled every message sent before it.
  use ExUnit.Case, async: true

  alias Veridian.Host.MemoryWatch
  alias Veridian.Test.ManualClock
  alias Veridian.Worker.StderrLog

  @moduletag :tmp_dir

  # Stands in for a Veridian.Worker.Port: a kill order is sent to the test process.
  defmodule StubPort do
    @moduledoc false
    use GenServer

    def start_link(test), do: GenServer.start_link(__MODULE__, test)

    @impl true
    def init(test), do: {:ok, test}

    @impl true
    def handle_cast({:kill_for, reason}, test) do
      send(test, {:kill_for, self(), reason})
      {:noreply, test}
    end
  end

  setup %{tmp_dir: dir} do
    {:ok, clock_pid} = ManualClock.start_link()
    %{clock_pid: clock_pid, clock: ManualClock.clock(clock_pid), log_dir: dir}
  end

  # A watch over `workers` (a list of {ref, stub_pid, os_pid}) with the RSS in MB
  # given per os pid. Limit 100 MB unless the test says otherwise.
  defp start_watch(ctx, workers, rss_mb, extra \\ []) do
    os_pids = Map.new(workers, fn {ref, pid, os} -> {pid, {ref, os}} end)

    opts =
      [
        clock: ctx.clock,
        log_dir: ctx.log_dir,
        limit_mb: 100,
        lister: fn -> Enum.map(workers, fn {ref, pid, _os} -> %{ref: ref, pid: pid} end) end,
        os_pid: fn pid -> os_pids |> Map.fetch!(pid) |> elem(1) end,
        reader: fn os -> Map.get(rss_mb, os) end
      ]
      |> Keyword.merge(extra)

    {:ok, watch} = MemoryWatch.start_link(opts)
    watch
  end

  defp barrier(watch), do: :sys.get_state(watch)

  defp tick(ctx, watch, ms \\ 1_000) do
    ManualClock.advance(ctx.clock_pid, ms)
    barrier(watch)
  end

  defp stub(test), do: start_supervised!({StubPort, test}, id: make_ref())

  test "a worker over the limit is killed once, with the memory limit reason", ctx do
    worker = stub(self())
    watch = start_watch(ctx, [{"h/1", worker, 101}], %{101 => 101})

    tick(ctx, watch)
    assert_receive {:kill_for, ^worker, "memory limit"}
  end

  test "a worker sampled again while its exit is pending is not killed twice", ctx do
    worker = stub(self())
    watch = start_watch(ctx, [{"h/1", worker, 101}], %{101 => 200})

    tick(ctx, watch)
    tick(ctx, watch)
    tick(ctx, watch)

    assert_receive {:kill_for, ^worker, "memory limit"}
    refute_received {:kill_for, _, _}
  end

  test "a worker at the limit is not over it", ctx do
    worker = stub(self())
    watch = start_watch(ctx, [{"h/1", worker, 101}], %{101 => 100})

    tick(ctx, watch)
    refute_received {:kill_for, _, _}
  end

  test "only the over-limit worker is killed; the others are sampled and left alone", ctx do
    small = stub(self())
    big = stub(self())
    other = stub(self())

    watch =
      start_watch(
        ctx,
        [{"h/1", small, 1}, {"h/2", big, 2}, {"h/3", other, 3}],
        %{1 => 50, 2 => 500, 3 => 99}
      )

    tick(ctx, watch)
    assert_receive {:kill_for, ^big, "memory limit"}
    refute_received {:kill_for, _, _}
  end

  test "a worker whose RSS is unreadable (gone) is skipped without a kill", ctx do
    worker = stub(self())
    watch = start_watch(ctx, [{"h/1", worker, 101}], %{})

    tick(ctx, watch)
    refute_received {:kill_for, _, _}
    assert Process.alive?(watch)
  end

  test "a worker with no OS pid yet is skipped", ctx do
    worker = stub(self())
    watch = start_watch(ctx, [{"h/1", worker, 101}], %{101 => 500}, os_pid: fn _ -> nil end)

    tick(ctx, watch)
    refute_received {:kill_for, _, _}
  end

  test "a stuck Port does not stop the watch from killing the others", ctx do
    stuck = stub(self())
    other = stub(self())
    :sys.suspend(stuck)

    watch =
      start_watch(ctx, [{"h/1", stuck, 1}, {"h/2", other, 2}], %{1 => 500, 2 => 500})

    tick(ctx, watch)
    assert_receive {:kill_for, ^other, "memory limit"}

    :sys.resume(stuck)
  end

  test "the sample is paced by the clock: the default interval is 1 s", ctx do
    worker = stub(self())
    watch = start_watch(ctx, [{"h/1", worker, 101}], %{101 => 500})

    ManualClock.advance(ctx.clock_pid, 999)
    barrier(watch)
    barrier(worker)
    refute_received {:kill_for, _, _}

    ManualClock.advance(ctx.clock_pid, 1)
    barrier(watch)
    # The kill is a cast to the worker; the worker reports it to this process when it
    # handles the cast, so the message can come after the watch's barrier.
    assert_receive {:kill_for, ^worker, "memory limit"}
  end

  test "an over-size stderr file is cut to its kept tail, and appends land after it", ctx do
    worker = stub(self())
    ref = "h/1"
    path = StderrLog.path(ctx.log_dir, ref)
    File.write!(path, Enum.map_join(1..50, "", &"line #{&1}\n"))
    size = File.stat!(path).size
    expected_tail = binary_part(File.read!(path), size - 20, 20)

    watch =
      start_watch(ctx, [{ref, worker, 1}], %{1 => 1},
        stderr_max_bytes: 100,
        stderr_keep_bytes: 20
      )

    tick(ctx, watch)
    assert File.read!(path) == expected_tail

    # The worker's shell holds the file open for appending, as `2>>` does.
    {:ok, io} = File.open(path, [:append, :binary])
    IO.binwrite(io, "after the cut\n")
    File.close(io)

    assert File.read!(path) == expected_tail <> "after the cut\n"
    refute_received {:kill_for, _, _}
  end

  test "a stderr file under the bound is left alone", ctx do
    worker = stub(self())
    ref = "h/2"
    path = StderrLog.path(ctx.log_dir, ref)
    File.write!(path, "short\n")

    watch =
      start_watch(ctx, [{ref, worker, 1}], %{1 => 1},
        stderr_max_bytes: 100,
        stderr_keep_bytes: 20
      )

    tick(ctx, watch)
    assert File.read!(path) == "short\n"
  end

  test "the watch stops normally when its pool stops", ctx do
    pool = stub(self())
    worker = stub(self())
    watch = start_watch(ctx, [{"h/1", worker, 101}], %{101 => 1}, pool: pool)
    ref = Process.monitor(watch)

    GenServer.stop(pool, :normal)
    assert_receive {:DOWN, ^ref, :process, _, :normal}
  end
end
