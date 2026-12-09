defmodule Veridian.Host.MonitorTest do
  # The monitor runs on a manual clock, with no sleeps. The test process is the
  # dispatcher: its casts arrive as {:"$gen_cast", message}. Each clock step is
  # followed by a call to the monitor, which runs after the check it sent, so
  # the messages of that check are in the mailbox when the call returns.
  use ExUnit.Case, async: false

  alias Veridian.Host.Monitor
  alias Veridian.Test.ManualClock

  @interval 1_000
  @timeout 5_000

  setup do
    {:ok, clock_pid} = ManualClock.start_link()
    test = self()

    monitor =
      start_supervised!(
        {Monitor,
         dispatcher: test,
         clock: ManualClock.clock(clock_pid),
         on_fence: fn host -> send(test, {:fenced, host}) end,
         heartbeat_interval: @interval,
         heartbeat_timeout: @timeout}
      )

    %{clock: clock_pid, monitor: monitor}
  end

  # One clock step, then a synchronising call. Returns the monitor's hosts.
  defp tick(ctx), do: step(ctx, @interval)

  defp step(ctx, ms) do
    :ok = ManualClock.advance(ctx.clock, ms)
    Monitor.snapshot(ctx.monitor)
  end

  defp spawned(ctx, host, ref) do
    GenServer.cast(ctx.monitor, {:worker_spawned, host, ref})
    Monitor.snapshot(ctx.monitor)
  end

  defp heartbeat(ctx, host) do
    Monitor.heartbeat(ctx.monitor, host)
    Monitor.snapshot(ctx.monitor)
  end

  defp join_ready(ctx, host) do
    Monitor.host_joined(ctx.monitor, host)
    Monitor.host_ready(ctx.monitor, host)
    Monitor.snapshot(ctx.monitor)
  end

  test "silence past the timeout declares the host lost exactly once", ctx do
    join_ready(ctx, "A")
    spawned(ctx, "A", "A/1")
    spawned(ctx, "A", "A/2")

    hosts = Enum.reduce(1..4, nil, fn _, _ -> tick(ctx) end)
    assert %{"A" => %{presence: :serving}} = hosts
    refute_received {:"$gen_cast", {:workers_lost, _, _, _}}
    refute_received {:fenced, _}

    assert %{"A" => %{presence: :gone}} = tick(ctx)
    assert_received {:"$gen_cast", {:workers_lost, "A", [], "heartbeat lost"}}
    assert_received {:fenced, "A"}

    for _ <- 1..3, do: tick(ctx)
    refute_received {:"$gen_cast", {:workers_lost, _, _, _}}
    refute_received {:fenced, _}
  end

  test "a heartbeat inside the timeout keeps the host serving", ctx do
    join_ready(ctx, "A")
    spawned(ctx, "A", "A/1")
    for _ <- 1..4, do: tick(ctx)

    heartbeat(ctx, "A")
    assert %{"A" => %{presence: :serving}} = tick(ctx)
    assert %{"A" => %{presence: :serving}} = tick(ctx)
    refute_received {:"$gen_cast", {:workers_lost, _, _, _}}
  end

  test "a silent joining host is lost too, with no workers to report", ctx do
    Monitor.host_joined(ctx.monitor, "J")
    Monitor.snapshot(ctx.monitor)

    hosts = Enum.reduce(1..4, nil, fn _, _ -> tick(ctx) end)
    assert %{"J" => %{presence: :joining}} = hosts
    refute_received {:fenced, _}

    assert %{"J" => %{presence: :gone}} = tick(ctx)
    assert_received {:fenced, "J"}
    assert_received {:"$gen_cast", {:workers_lost, "J", [], "heartbeat lost"}}
  end

  test "a late heartbeat from a lost host fences it again and never revives it", ctx do
    join_ready(ctx, "A")
    spawned(ctx, "A", "A/1")
    for _ <- 1..5, do: tick(ctx)
    assert_received {:"$gen_cast", {:workers_lost, "A", [], "heartbeat lost"}}
    assert_received {:fenced, "A"}

    hosts = heartbeat(ctx, "A")
    assert %{"A" => %{presence: :gone}} = hosts
    assert_received {:"$gen_cast", {:workers_lost, "A", [], "heartbeat lost"}}
    assert_received {:fenced, "A"}

    for _ <- 1..6, do: tick(ctx)
    assert %{"A" => %{presence: :gone}} = Monitor.snapshot(ctx.monitor)
    refute_received {:"$gen_cast", {:workers_lost, _, _, _}}
    refute_received {:fenced, _}
  end

  test "a worker spawned after the loss fences the host again", ctx do
    join_ready(ctx, "A")
    for _ <- 1..5, do: tick(ctx)
    assert_received {:fenced, "A"}

    spawned(ctx, "A", "A/3")
    assert %{"A" => %{presence: :gone}} = Monitor.snapshot(ctx.monitor)
    assert_received {:"$gen_cast", {:workers_lost, "A", [], "heartbeat lost"}}
    assert_received {:fenced, "A"}
  end

  test "a lost host id that joins again is fenced, not revived", ctx do
    join_ready(ctx, "A")
    for _ <- 1..5, do: tick(ctx)
    assert_received {:fenced, "A"}

    Monitor.host_joined(ctx.monitor, "A")
    assert %{"A" => %{presence: :gone}} = Monitor.snapshot(ctx.monitor)
    assert_received {:fenced, "A"}
  end

  test "a host that rejoins has a new id; the lost id stays lost", ctx do
    join_ready(ctx, "A")
    spawned(ctx, "A", "A/1")
    for _ <- 1..5, do: tick(ctx)
    assert_received {:"$gen_cast", {:workers_lost, "A", [], "heartbeat lost"}}

    join_ready(ctx, "A2")
    hosts = tick(ctx)
    assert %{"A" => %{presence: :gone}, "A2" => %{presence: :serving}} = hosts
    refute_received {:"$gen_cast", {:workers_lost, _, _, _}}
    refute_received {:fenced, "A2"}

    heartbeat(ctx, "A")
    assert %{"A" => %{presence: :gone}} = Monitor.snapshot(ctx.monitor)
    assert_received {:fenced, "A"}
  end

  test "a check that runs late declares no loss; queued heartbeats count", ctx do
    join_ready(ctx, "A")

    # The check due at 1000 ms runs at 6000 ms, with A's heartbeat queued behind it.
    :sys.suspend(ctx.monitor)
    :ok = ManualClock.advance(ctx.clock, 6_000)
    Monitor.heartbeat(ctx.monitor, "A")
    :sys.resume(ctx.monitor)

    assert %{"A" => %{presence: :serving}} = Monitor.snapshot(ctx.monitor)
    refute_received {:"$gen_cast", {:workers_lost, _, _, _}}
    refute_received {:fenced, _}

    # Checks on time still declare a host that really goes silent.
    # Last heard at 6000 ms: silent at 11000 ms, not at 10000 ms.
    for _ <- 1..3, do: tick(ctx)
    assert %{"A" => %{presence: :serving}} = tick(ctx)
    assert %{"A" => %{presence: :gone}} = tick(ctx)
    assert_received {:fenced, "A"}
  end

  test "a live host's heartbeat is acknowledged to its sender with the send time", ctx do
    join_ready(ctx, "A")
    Monitor.heartbeat(ctx.monitor, "A", 1_234, self())
    Monitor.snapshot(ctx.monitor)

    assert_received {:heartbeat_ack, 1_234}
    refute_received {:"$gen_cast", {:fence, _}}
  end

  test "a lost host's heartbeat gets a fence order and no acknowledgement", ctx do
    join_ready(ctx, "A")
    for _ <- 1..5, do: tick(ctx)
    assert_received {:fenced, "A"}

    Monitor.heartbeat(ctx.monitor, "A", 99, self())
    assert %{"A" => %{presence: :gone}} = Monitor.snapshot(ctx.monitor)
    refute_received {:heartbeat_ack, 99}
    assert_received {:fenced, "A"}
  end

  test "a lost host's ready announcement is refused: it is fenced and never serves", ctx do
    join_ready(ctx, "A")
    for _ <- 1..5, do: tick(ctx)
    assert_received {:fenced, "A"}

    Monitor.host_ready(ctx.monitor, "A")
    assert %{"A" => %{presence: :gone}} = Monitor.snapshot(ctx.monitor)
    assert_received {:fenced, "A"}
  end
end
