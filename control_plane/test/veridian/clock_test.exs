defmodule Veridian.ClockTest do
  use ExUnit.Case, async: true

  alias Veridian.Clock
  alias Veridian.Test.ManualClock

  # Messages that reached this test process, in arrival order.
  defp drain(acc \\ []) do
    receive do
      msg -> drain([msg | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  setup do
    {:ok, pid} = ManualClock.start_link(start: ~U[2026-01-01 00:00:00Z])
    %{pid: pid, clock: ManualClock.clock(pid)}
  end

  test "timers fire in deadline order when time advances past them", %{pid: pid, clock: c} do
    Clock.send_after(c, self(), :late, 20)
    Clock.send_after(c, self(), :early, 10)
    ManualClock.advance(pid, 30)
    assert drain() == [:early, :late]
  end

  test "timers with the same deadline fire in arming order", %{pid: pid, clock: c} do
    Clock.send_after(c, self(), :first, 10)
    Clock.send_after(c, self(), :second, 10)
    ManualClock.advance(pid, 10)
    assert drain() == [:first, :second]
  end

  test "a timer not yet due stays pending", %{pid: pid, clock: c} do
    Clock.send_after(c, self(), :later, 50)
    ManualClock.advance(pid, 10)
    assert drain() == []
    assert [{50, _, :later}] = ManualClock.pending(pid)
  end

  test "a cancelled timer never arrives", %{pid: pid, clock: c} do
    ref = Clock.send_after(c, self(), :gone, 10)
    assert :ok = Clock.cancel(c, ref)
    assert ManualClock.pending(pid) == []
    ManualClock.advance(pid, 10)
    assert drain() == []
  end

  test "fire sends the first matching timer without moving time", %{pid: pid, clock: c} do
    Clock.send_after(c, self(), :a, 10)
    Clock.send_after(c, self(), :b, 20)
    Clock.send_after(c, self(), :b, 30)
    assert :ok = ManualClock.fire(pid, &(&1 == :b))
    assert drain() == [:b]
    assert [{10, _, :a}, {30, _, :b}] = ManualClock.pending(pid)
    assert Clock.now_ms(c) == 0
  end

  test "fire without a matching timer is refused", %{pid: pid, clock: c} do
    Clock.send_after(c, self(), :a, 10)
    assert {:error, :no_timer} = ManualClock.fire(pid, &(&1 == :nothing))
    assert [{10, _, :a}] = ManualClock.pending(pid)
  end

  test "utc_now moves with advance", %{pid: pid, clock: c} do
    assert DateTime.diff(Clock.utc_now(c), ~U[2026-01-01 00:00:00Z], :millisecond) == 0
    ManualClock.advance(pid, 1_500)
    assert DateTime.diff(Clock.utc_now(c), ~U[2026-01-01 00:00:00Z], :millisecond) == 1_500
    assert Clock.now_ms(c) == 1_500
  end

  test "the system clock delivers a zero-delay timer and not a cancelled one" do
    clock = Clock.system()
    Clock.send_after(clock, self(), :now, 0)
    assert_receive :now, 1_000
    ref = Clock.send_after(clock, self(), :never, 50)
    assert :ok = Clock.cancel(clock, ref)
    refute_receive :never, 200
  end
end
