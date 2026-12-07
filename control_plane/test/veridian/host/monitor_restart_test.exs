defmodule Veridian.Host.MonitorRestartTest do
  # Gone hosts outlive the monitor: the gone table is owned by an Agent, not by
  # the monitor. Manual clock, no sleeps; the test process is the dispatcher.
  use ExUnit.Case, async: false

  alias Veridian.Host.Monitor
  alias Veridian.Test.ManualClock

  @interval 1_000
  @timeout 5_000

  setup do
    {:ok, clock_pid} = ManualClock.start_link()
    {:ok, owner} = Agent.start_link(fn -> :ets.new(:gone_hosts_test, [:set, :public]) end)
    gone = Agent.get(owner, & &1)
    %{clock: clock_pid, gone: gone}
  end

  defp start_monitor(ctx, id, opts \\ []) do
    test = self()

    start_supervised!(
      {Monitor,
       Keyword.merge(
         [
           dispatcher: test,
           clock: ManualClock.clock(ctx.clock),
           on_fence: fn host -> send(test, {:fenced, host}) end,
           heartbeat_interval: @interval,
           heartbeat_timeout: @timeout,
           gone: ctx.gone
         ],
         opts
       )},
      id: id
    )
  end

  defp tick(ctx, monitor) do
    :ok = ManualClock.advance(ctx.clock, @interval)
    Monitor.snapshot(monitor)
  end

  test "a gone host stays gone and is fenced again after a monitor restart", ctx do
    m1 = start_monitor(ctx, :m1)
    Monitor.host_joined(m1, "A")
    Monitor.host_ready(m1, "A")
    _ = Monitor.snapshot(m1)
    for _ <- 1..5, do: tick(ctx, m1)
    assert_received {:fenced, "A"}

    stop_supervised!(:m1)
    m2 = start_monitor(ctx, :m2)

    assert %{"A" => %{presence: :gone}} = Monitor.snapshot(m2)
    Monitor.heartbeat(m2, "A")
    assert %{"A" => %{presence: :gone}} = Monitor.snapshot(m2)
    assert_received {:"$gen_cast", {:workers_lost, "A", [], "heartbeat lost"}}
    assert_received {:fenced, "A"}
  end

  test "a heartbeat from an unknown host is accepted as serving, with its clock restarted", ctx do
    m = start_monitor(ctx, :m)
    Monitor.heartbeat(m, "B")
    assert %{"B" => %{presence: :serving}} = Monitor.snapshot(m)

    # Heard at 0 ms: serving at 4000 ms, silent at 5000 ms.
    for _ <- 1..3, do: tick(ctx, m)
    assert %{"B" => %{presence: :serving}} = tick(ctx, m)
    assert %{"B" => %{presence: :gone}} = tick(ctx, m)
    assert_received {:"$gen_cast", {:workers_lost, "B", [], "heartbeat lost"}}
    assert_received {:fenced, "B"}
  end

  test "a gone host unseen for the retention time is forgotten, and its table entry too", ctx do
    m = start_monitor(ctx, :m, gone_retention_ms: 10_000)
    Monitor.host_joined(m, "A")
    Monitor.host_ready(m, "A")
    _ = Monitor.snapshot(m)

    # Lost at the fifth check, 5000 ms; forgotten at 15000 ms.
    for _ <- 1..5, do: tick(ctx, m)
    assert %{"A" => %{presence: :gone}} = Monitor.snapshot(m)
    assert [{"A", 5_000}] = :ets.tab2list(ctx.gone)

    for _ <- 1..9, do: tick(ctx, m)
    assert %{"A" => %{presence: :gone}} = Monitor.snapshot(m)

    refute Map.has_key?(tick(ctx, m), "A")
    assert [] = :ets.tab2list(ctx.gone)
  end
end
