defmodule Veridian.HostSupplySettleTest do
  @moduledoc """
  The settle step of the host supply replay adapter asks a process for its state to know it has
  handled what it was sent. A process that stops meanwhile has nothing left to handle; any other
  failure must still fail the replay.
  """
  use ExUnit.Case, async: true

  alias Veridian.Test.HostSupplyRejoin

  # A process that dies with `reason` when it receives a system message.
  defp dies_with(reason) do
    spawn(fn ->
      receive do
        {:system, _, _} -> exit(reason)
      end
    end)
  end

  test "a process that stops while being asked is settled" do
    for reason <- [:shutdown, :normal, {:shutdown, :done}] do
      assert HostSupplyRejoin.sync_state(dies_with(reason)) == :ok
    end

    gone = spawn(fn -> :ok end)
    ref = Process.monitor(gone)
    assert_receive {:DOWN, ^ref, _, _, _}
    assert HostSupplyRejoin.sync_state(gone) == :ok
  end

  test "a crash is not swallowed" do
    assert catch_exit(HostSupplyRejoin.sync_state(dies_with(:boom)))
  end
end
