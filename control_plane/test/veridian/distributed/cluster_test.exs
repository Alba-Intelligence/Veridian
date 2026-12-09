defmodule Veridian.Distributed.ClusterTest do
  @moduledoc """
  Hosts join the control plane by libcluster (increment 6, WP4): a host connects
  out to the control plane, and to no other host. A host whose connection is lost
  is host down at once (spec 07b HostDisconnected, model host_supply.cpSeesDisconnect,
  D-111 (4)), not after the heartbeat timeout.

  Loopback only: the peers are started by `Veridian.Test.Peer`. Tagged
  `:distributed`; run with `mix test --only distributed`.
  """
  use Veridian.DataCase, async: false

  @moduletag :distributed

  alias Veridian.Host.{Agent, Monitor}
  alias Veridian.Test.Peer

  @fake_worker Path.expand("../../support/fake_worker.exs", __DIR__)
  @build "cluster-build"
  @start_timeout 60_000
  # Far longer than any wait below: a host lost within the test was lost by its
  # connection, not by its heartbeat.
  @heartbeat_timeout 60_000
  # How often a host retries the control plane when it is not connected.
  @cluster_timeout 200

  defp cluster_opts, do: [control_plane: node(), timeout: @cluster_timeout]

  defp ready_frame do
    %{
      "v" => 1,
      "type" => "ready",
      "build" => @build,
      "julia" => "fake",
      "threads" => 1,
      "models" => []
    }
  end

  defp worker_opts do
    [
      executable: System.find_executable("elixir"),
      args: ["-pa", Path.dirname(to_string(:code.which(Jason))), @fake_worker],
      env: [{"FAKE_WORKER_SCRIPT", Jason.encode!([%{"send" => ready_frame()}, %{"exit" => 0}])}],
      expected_build: @build,
      worker_start_timeout_ms: @start_timeout
    ]
  end

  # Bounded polling for a condition on another node (no sleeps in the assertions).
  defp wait_until(fun, tries \\ 500) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(20) && wait_until(fun, tries - 1)
    end
  end

  setup_all do
    info = Peer.start_distribution!()
    on_exit(fn -> Peer.stop_distribution(info) end)
    %{info: info}
  end

  defp start_host(info, name) do
    {peer, node} = Peer.start_peer!(info, name, cluster: cluster_opts())
    on_exit(fn -> Peer.stop_peer(peer) end)
    {peer, node}
  end

  test "a host peer joins the control plane by libcluster", %{info: info} do
    {_peer, node} = start_host(info, :"cluster_join_#{System.unique_integer([:positive])}")

    assert wait_until(fn -> node in Node.list() end)
  end

  test "a host reconnects to the control plane after a disconnect", %{info: info} do
    {_peer, node} = start_host(info, :"cluster_redial_#{System.unique_integer([:positive])}")
    assert wait_until(fn -> node in Node.list() end)

    true = Node.disconnect(node)
    assert wait_until(fn -> node in Node.list() end)
  end

  test "a host cannot see another host", %{info: info} do
    {_peer, n1} = start_host(info, :"cluster_pair_a_#{System.unique_integer([:positive])}")
    {_peer, n2} = start_host(info, :"cluster_pair_b_#{System.unique_integer([:positive])}")
    assert wait_until(fn -> n1 in Node.list() and n2 in Node.list() end)

    # Negative check: a host-to-host connection would form within moments of both
    # hosts joining, so one second without it is the evidence.
    Process.sleep(1_000)

    assert :erpc.call(n1, Node, :list, [], 10_000) == [node()]
    assert :erpc.call(n2, Node, :list, [], 10_000) == [node()]
  end

  test "a host whose peer is killed is lost at once, not after the heartbeat timeout", %{
    info: info
  } do
    test = self()

    monitor =
      start_supervised!(
        {Monitor,
         dispatcher: test,
         watch_nodes: true,
         on_fence: fn host -> send(test, {:fenced, host}) end,
         heartbeat_interval: 100,
         heartbeat_timeout: @heartbeat_timeout}
      )

    {peer, node} =
      Peer.start_peer!(info, :"cluster_kill_#{System.unique_integer([:positive])}",
        cluster: cluster_opts()
      )

    {:ok, agent} =
      Peer.start_agent!(node,
        monitor: monitor,
        max_workers: 1,
        heartbeat_interval: 100,
        port_opts: [dispatcher: test] ++ worker_opts()
      )

    host = Agent.host_id(agent)
    assert wait_until(fn -> Map.has_key?(Monitor.snapshot(monitor), host) end)

    :ok = Peer.stop_peer(peer)

    assert_receive {:"$gen_cast", {:workers_lost, ^host, _refs, "host disconnected"}}, 5_000
    assert_receive {:fenced, ^host}, 5_000
  end
end
