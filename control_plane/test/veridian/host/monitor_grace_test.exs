defmodule Veridian.Host.MonitorGraceTest do
  # D-116: the grace period after a control-plane start. The places of the previous
  # run that no host of this run has spoken for are freed when it ends (declared
  # gone, reason previous run, with no attempt counted, no fence: the host cannot be
  # reached). A host of this run is not touched. Manual clock, no sleeps, as
  # Veridian.Host.MonitorTest.
  use ExUnit.Case, async: false

  alias Veridian.Host.Monitor
  alias Veridian.Test.ManualClock

  @interval 1_000
  @timeout 5_000
  @grace 30_000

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
         heartbeat_timeout: @timeout,
         previous_run_grace_ms: @grace,
         previous_run_places: fn -> ["old/A", "old/B"] end}
      )

    %{clock: clock_pid, monitor: monitor}
  end

  defp tick(ctx) do
    :ok = ManualClock.advance(ctx.clock, @interval)
    Monitor.snapshot(ctx.monitor)
  end

  test "places nobody spoke for are freed when the grace ends, with no attempt counted", ctx do
    hosts = Enum.reduce(1..29, nil, fn _, _ -> tick(ctx) end)
    refute Map.has_key?(hosts, "old/A")

    hosts = tick(ctx)
    assert %{"old/A" => %{presence: :gone}, "old/B" => %{presence: :gone}} = hosts
    refute_received {:"$gen_cast", {:workers_lost, _, _, _}}
    refute_received {:fenced, _}
  end

  # D-116 (reason recorded): a freed place keeps its reason in the monitor's state,
  # as the model's leftBecause does (the reason is what 07d PreviousRunGraceEnds
  # records). The first reason is kept: a later message does not replace it.
  test "a place freed by the grace records the reason previous run", ctx do
    hosts = Enum.reduce(1..30, nil, fn _, _ -> tick(ctx) end)
    assert %{"old/A" => %{presence: :gone, left: "previous run"}} = hosts
    assert %{"old/B" => %{presence: :gone, left: "previous run"}} = hosts

    Monitor.heartbeat(ctx.monitor, "old/A")
    assert %{"old/A" => %{presence: :gone, left: "previous run"}} = Monitor.snapshot(ctx.monitor)
  end

  test "a host of this run is not touched when the grace ends", ctx do
    Monitor.host_joined(ctx.monitor, "new/C")
    Monitor.host_ready(ctx.monitor, "new/C")

    hosts =
      Enum.reduce(1..30, nil, fn _, _ ->
        Monitor.heartbeat(ctx.monitor, "new/C")
        tick(ctx)
      end)

    assert %{"new/C" => %{presence: :serving}, "old/A" => %{presence: :gone}} = hosts
    refute_received {:fenced, "new/C"}
  end
end
