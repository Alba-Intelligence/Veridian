defmodule Veridian.Host.HeartbeatTest do
  # The heartbeat runs on a manual clock. The test process is the monitor: its
  # casts arrive as {:"$gen_cast", message}, and it answers heartbeats by hand
  # (send(hb, {:heartbeat_ack, sent_at})). The test process is also the agent, so a
  # self-fence order arrives as {:"$gen_cast", {:fence, host_id}}. No sleeps.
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

  defp start_heartbeat(ctx, pool, opts \\ []) do
    start_supervised!(
      {Heartbeat,
       Keyword.merge(
         [
           host_id: "H",
           monitor: self(),
           agent: self(),
           pool: pool,
           clock: ctx.clock,
           interval: @interval
         ],
         opts
       )}
    )
  end

  # Waits for the next heartbeat cast and returns its send time.
  defp next_beat(hb) do
    assert_receive {:"$gen_cast", {:heartbeat, "H", sent_at, ^hb}}, 1_000
    sent_at
  end

  test "a busy pool neither delays nor stops the heartbeat", ctx do
    {:ok, pool} = GenServer.start(FakePool, [])
    :sys.suspend(pool)
    hb = start_heartbeat(ctx, pool)

    :ok = ManualClock.advance(ctx.pid, @interval)
    _ = next_beat(hb)
    assert Process.alive?(hb)

    :ok = ManualClock.advance(ctx.pid, @interval)
    _ = next_beat(hb)
    assert Process.alive?(hb)

    :sys.resume(pool)
    Process.exit(pool, :kill)
  end

  test "the heartbeat stops normally when its pool goes down", ctx do
    {:ok, pool} = GenServer.start(FakePool, [])
    hb = start_heartbeat(ctx, pool)

    :ok = ManualClock.advance(ctx.pid, @interval)
    _ = next_beat(hb)

    ref = Process.monitor(hb)
    Process.exit(pool, :kill)
    assert_receive {:DOWN, ^ref, :process, ^hb, :normal}, 1_000
  end

  test "answered heartbeats keep the host from fencing itself", ctx do
    {:ok, pool} = GenServer.start(FakePool, [])
    hb = start_heartbeat(ctx, pool)

    for _ <- 1..5 do
      :ok = ManualClock.advance(ctx.pid, @interval)
      sent_at = next_beat(hb)
      send(hb, {:heartbeat_ack, sent_at})
    end

    _ = :sys.get_state(hb)
    refute_received {:"$gen_cast", {:fence, _}}
    assert Process.alive?(hb)
  end

  test "no reply for 3 s fences the host once, and it sends no heartbeat after that", ctx do
    {:ok, pool} = GenServer.start(FakePool, [])
    hb = start_heartbeat(ctx, pool)

    # Beats at 1 s and 2 s are not answered; the beat at 3 s finds the fence due.
    for _ <- 1..2 do
      :ok = ManualClock.advance(ctx.pid, @interval)
      _ = next_beat(hb)
    end

    :ok = ManualClock.advance(ctx.pid, @interval)
    assert_receive {:"$gen_cast", {:fence, "H"}}, 1_000
    _ = :sys.get_state(hb)
    refute_received {:"$gen_cast", {:heartbeat, _, _, _}}

    :ok = ManualClock.advance(ctx.pid, @interval)
    _ = :sys.get_state(hb)
    refute_received {:"$gen_cast", {:heartbeat, _, _, _}}
    refute_received {:"$gen_cast", {:fence, _}}
  end

  test "a resumed host that is due to fence fences before any other step", ctx do
    {:ok, pool} = GenServer.start(FakePool, [])
    hb = start_heartbeat(ctx, pool)

    # Paused: the clock passes the fence while the beat and the resume wait in the mailbox.
    :sys.suspend(hb)
    :ok = ManualClock.advance(ctx.pid, 3 * @interval)
    send(hb, :resumed)
    :sys.resume(hb)

    assert_receive {:"$gen_cast", {:fence, "H"}}, 1_000
    _ = :sys.get_state(hb)
    refute_received {:"$gen_cast", {:heartbeat, _, _, _}}
  end

  test "losing the control plane's node fences at once; other nodes do not", ctx do
    {:ok, pool} = GenServer.start(FakePool, [])
    hb = start_heartbeat(ctx, pool, control_plane: :"cp@nowhere.test")

    send(hb, {:nodedown, :"other@nowhere.test"})
    _ = :sys.get_state(hb)
    refute_received {:"$gen_cast", {:fence, _}}

    send(hb, {:nodedown, :"cp@nowhere.test"})
    assert_receive {:"$gen_cast", {:fence, "H"}}, 1_000
  end

  test "the self-fence timeout is configurable", ctx do
    {:ok, pool} = GenServer.start(FakePool, [])
    hb = start_heartbeat(ctx, pool, self_fence_timeout: 2 * @interval)

    :ok = ManualClock.advance(ctx.pid, @interval)
    _ = next_beat(hb)
    :ok = ManualClock.advance(ctx.pid, @interval)
    assert_receive {:"$gen_cast", {:fence, "H"}}, 1_000
  end
end
