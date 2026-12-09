defmodule Veridian.Distributed.HostLivenessTest do
  @moduledoc """
  Host liveness across BEAM nodes (increment 6, WP5): a host runs on a `:peer` node
  on loopback, its control plane on the test node. A partition is a disconnect
  (`Node.disconnect/1`). The peer is queried over its standard_io channel
  (`:peer.call`), which a disconnect does not cut.

  The self-fence timeout is set far above the test's run, so only a disconnect
  can fence the host here. Tagged `:distributed`; run with `mix test --only distributed`.
  """
  use ExUnit.Case, async: false

  @moduletag :distributed

  alias Veridian.Host.{Agent, Monitor}
  alias Veridian.Test.Peer

  @wait 10_000
  @never_fences 60_000

  setup_all do
    info = Peer.start_distribution!()
    on_exit(fn -> Peer.stop_distribution(info) end)
    %{info: info}
  end

  setup %{info: info} do
    {peer, node} = Peer.start_peer!(info, :"liveness_#{System.unique_integer([:positive])}")
    on_exit(fn -> Peer.stop_peer(peer) end)
    %{peer: peer, node: node}
  end

  # A call on the peer over its own channel: it works while the peer is cut off.
  defp on_peer(ctx, m, f, a), do: :peer.call(ctx.peer, m, f, a, @wait)

  defp wait_until(fun, tries \\ 500) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(20) && wait_until(fun, tries - 1)
    end
  end

  defp presence(monitor, host) do
    case Map.get(Monitor.snapshot(monitor), host) do
      %{presence: presence} -> presence
      nil -> nil
    end
  end

  test "a control plane that disconnects makes the host fence itself and rejoin under a new id",
       ctx do
    {:ok, agent} =
      Peer.start_agent!(ctx.node,
        monitor: self(),
        max_workers: 0,
        heartbeat_interval: 100,
        self_fence_timeout: @never_fences,
        port_opts: [dispatcher: self()]
      )

    host = on_peer(ctx, Agent, :host_id, [agent])
    assert_receive {:"$gen_cast", {:host_joined, ^host}}, @wait
    assert_receive {:"$gen_cast", {:heartbeat, ^host, _, _}}, @wait
    old_pool = on_peer(ctx, Process, :whereis, [Veridian.Host.Pool])
    assert is_pid(old_pool)

    # Partition: the control plane's node is disconnected from the host.
    assert Node.disconnect(ctx.node) in [true, :ignored]

    # The host fences at once (its timer would not fire for a minute), kills its
    # pool and joins as a new host.
    assert wait_until(fn -> on_peer(ctx, Agent, :host_id, [agent]) != host end)
    new_host = on_peer(ctx, Agent, :host_id, [agent])
    assert String.starts_with?(new_host, "#{ctx.node}/")
    assert on_peer(ctx, Process, :alive?, [old_pool]) == false
    assert is_pid(on_peer(ctx, Process, :whereis, [Veridian.Host.Pool]))
  end

  test "a control plane that restarts fences the previous run's host, which rejoins under a new id",
       ctx do
    test = self()
    n = System.unique_integer([:positive])
    name = :"liveness_monitor_#{n}"
    gone = :ets.new(:host_liveness_gone, [:set, :public])

    # The monitor is registered by name, so a restarted one is reached at the same address.
    monitor_opts = [
      name: name,
      dispatcher: test,
      gone: gone,
      heartbeat_interval: 60_000,
      heartbeat_timeout: 60_000,
      on_fence: fn host -> send(test, {:fence_for, host}) end
    ]

    start_supervised!({Monitor, monitor_opts}, id: :run1)
    monitor = {name, node()}

    {:ok, agent} =
      Peer.start_agent!(ctx.node,
        monitor: monitor,
        max_workers: 0,
        heartbeat_interval: 100,
        self_fence_timeout: @never_fences,
        port_opts: [dispatcher: test]
      )

    host = on_peer(ctx, Agent, :host_id, [agent])
    assert wait_until(fn -> presence(monitor, host) == :serving end)

    # The control plane restarts: its monitor forgets the run's hosts.
    stop_supervised!(:run1)
    start_supervised!({Monitor, monitor_opts}, id: :run2)

    # The host's next heartbeat finds no entry: it is a previous run's host, and it
    # gets a fence order, which the host obeys by rejoining.
    assert_receive {:fence_for, ^host}, @wait
    assert :ok = Agent.fence_ordered(agent, host)
    assert wait_until(fn -> on_peer(ctx, Agent, :host_id, [agent]) != host end)

    new_host = on_peer(ctx, Agent, :host_id, [agent])
    assert wait_until(fn -> presence(monitor, new_host) == :serving end)
    assert presence(monitor, host) == :gone
  end
end
