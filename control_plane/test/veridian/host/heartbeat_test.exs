defmodule Veridian.Host.HeartbeatTest do
  # The heartbeat runs on a manual clock. The test process is the monitor: its
  # casts arrive as {:"$gen_cast", message}. Waiting for a message is not a sleep.
  use ExUnit.Case, async: false

  alias Veridian.Host.Heartbeat
  alias Veridian.Test.ManualClock

  @interval 1_000

  defmodule FakePool do
    @moduledoc false
    use GenServer

    @impl true
    def init(_), do: {:ok, nil}

    @impl true
    def handle_call(:status, _from, s), do: {:reply, %{refs: []}, s}
  end

  setup do
    {:ok, clock_pid} = ManualClock.start_link()
    %{clock: ManualClock.clock(clock_pid), pid: clock_pid}
  end

  defp start_heartbeat(ctx, pool) do
    start_supervised!(
      {Heartbeat,
       host_id: "H", monitor: self(), pool: pool, clock: ctx.clock, interval: @interval}
    )
  end

  test "a busy pool neither delays nor stops the heartbeat", ctx do
    {:ok, pool} = GenServer.start(FakePool, [])
    :sys.suspend(pool)
    hb = start_heartbeat(ctx, pool)

    :ok = ManualClock.advance(ctx.pid, @interval)
    assert_receive {:"$gen_cast", {:heartbeat, "H"}}, 1_000
    assert Process.alive?(hb)

    :ok = ManualClock.advance(ctx.pid, @interval)
    assert_receive {:"$gen_cast", {:heartbeat, "H"}}, 1_000
    assert Process.alive?(hb)

    :sys.resume(pool)
    Process.exit(pool, :kill)
  end

  test "the heartbeat stops normally when its pool goes down", ctx do
    {:ok, pool} = GenServer.start(FakePool, [])
    hb = start_heartbeat(ctx, pool)

    :ok = ManualClock.advance(ctx.pid, @interval)
    assert_receive {:"$gen_cast", {:heartbeat, "H"}}, 1_000

    ref = Process.monitor(hb)
    Process.exit(pool, :kill)
    assert_receive {:DOWN, ^ref, :process, ^hb, :normal}, 1_000
  end
end
