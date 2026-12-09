defmodule Veridian.Host.SupervisorTest do
  # One host incarnation with no workers (max_workers 0), a manual clock, and the
  # test process as the monitor. No sleeps: each step waits for a message or a DOWN.
  use ExUnit.Case, async: false

  alias Veridian.Host.Pool
  alias Veridian.Host.Supervisor, as: HostSupervisor
  alias Veridian.Test.ManualClock

  @interval 1_000

  setup do
    {:ok, clock_pid} = ManualClock.start_link()
    %{clock_pid: clock_pid, clock: ManualClock.clock(clock_pid)}
  end

  defp start_host(ctx, host_id) do
    pool = :"host_sup_pool_#{System.unique_integer([:positive])}"

    {:ok, sup} =
      HostSupervisor.start_link(
        host_id: host_id,
        max_workers: 0,
        monitor: self(),
        pool_name: pool,
        port_opts: [],
        clock: ctx.clock,
        heartbeat_interval: @interval
      )

    %{sup: sup, pool: pool}
  end

  defp child_pid(sup, id) do
    {^id, pid, _type, _modules} =
      sup |> Supervisor.which_children() |> List.keyfind(id, 0)

    pid
  end

  test "join and ready reach the monitor before the first heartbeat", ctx do
    start_host(ctx, "A")

    assert_received {:"$gen_cast", {:host_joined, "A"}}
    assert_received {:"$gen_cast", {:host_ready, "A"}}
    refute_received {:"$gen_cast", {:heartbeat, _, _, _}}

    ManualClock.advance(ctx.clock_pid, @interval)
    assert_receive {:"$gen_cast", {:heartbeat, "A", _sent_at, _from}}
  end

  test "a fence stops the pool and the heartbeat, and nothing restarts under the same id", ctx do
    %{sup: sup, pool: pool} = start_host(ctx, "A")
    assert_received {:"$gen_cast", {:host_joined, "A"}}

    heartbeat = child_pid(sup, :heartbeat)
    pool_pid = child_pid(sup, :pool)
    heartbeat_ref = Process.monitor(heartbeat)
    pool_ref = Process.monitor(pool_pid)

    assert :ok = Pool.fence(pool)
    assert_receive {:DOWN, ^pool_ref, :process, _, :normal}

    # The heartbeat notices its pool is gone at its next tick, and stops normally.
    ManualClock.advance(ctx.clock_pid, @interval)
    assert_receive {:DOWN, ^heartbeat_ref, :process, _, :normal}

    # The supervisor may not have handled the heartbeat's exit yet, so its entry can
    # still show the old pid or :undefined. A restart would show a new pid.
    live_pids =
      for {_id, pid, _type, _mods} <- Supervisor.which_children(sup),
          is_pid(pid),
          pid != heartbeat,
          do: pid

    assert live_pids == []
    refute_received {:"$gen_cast", {:heartbeat, "A", _}}
    refute_received {:"$gen_cast", {:host_joined, "A"}}
  end

  test "the memory watch is a child of the host, and stops with its pool", ctx do
    %{sup: sup, pool: pool} = start_host(ctx, "A")

    assert is_pid(child_pid(sup, :memory_watch))

    watch = child_pid(sup, :memory_watch)
    watch_ref = Process.monitor(watch)
    assert :ok = Pool.fence(pool)
    assert_receive {:DOWN, ^watch_ref, :process, _, :normal}
  end

  test "a fenced host rejoins under a new host id, and the old id is not joined again", ctx do
    %{sup: sup, pool: pool} = start_host(ctx, "A")
    assert_received {:"$gen_cast", {:host_joined, "A"}}

    pool_pid = child_pid(sup, :pool)
    pool_ref = Process.monitor(pool_pid)
    assert :ok = Pool.fence(pool)
    assert_receive {:DOWN, ^pool_ref, :process, _, :normal}

    start_host(ctx, "A-2")
    assert_received {:"$gen_cast", {:host_joined, "A-2"}}
    assert_received {:"$gen_cast", {:host_ready, "A-2"}}
    refute_received {:"$gen_cast", {:host_joined, "A"}}
  end
end
