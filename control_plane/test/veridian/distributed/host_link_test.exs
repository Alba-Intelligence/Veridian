defmodule Veridian.Distributed.HostLinkTest do
  @moduledoc """
  A host (its agent, supervisor, pool and worker Ports) runs on a `:peer` node on
  loopback, while the Dispatcher and the monitor stay on the test node (WP1 of
  increment 6). The worker link crosses nodes by pid, casts only on the host side.

  Tagged `:distributed`; run with `mix test --only distributed`.
  """
  use Veridian.DataCase, async: false

  @moduletag :distributed

  alias Veridian.{Dispatcher, Id, CalcStore}
  alias Veridian.Host.{Agent, Monitor}
  alias Veridian.Test.Peer
  alias Veridian.Worker.PortTransport

  @fake_worker Path.expand("../../support/fake_worker.exs", __DIR__)
  @build "host-link-build"
  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @result_hash "result/sha256_v1/" <> String.duplicate("c", 64)
  @start_timeout 60_000

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "host-link-#{n}"))

  defp pending_calc_node(n) do
    req = Ecto.UUID.generate()
    step = Ecto.UUID.generate()
    {:ok, :ok} = CalcStore.submit(req, %{step => []})
    {:ok, :created} = CalcStore.bind(step, calc(n), @as_of)
    calc(n)
  end

  defp spec do
    %{
      model: Id.new!(:model_code, :sha256_v1, :crypto.hash(:sha256, "model")),
      as_of: @as_of,
      inputs: [],
      prerequisites: []
    }
  end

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

  # The worker: ready, runs one bundle to a commit, then stops on request.
  defp run_script do
    [
      %{"send" => ready_frame()},
      %{"expect" => "bundle"},
      %{"send" => %{"v" => 1, "type" => "started", "work_item" => 0}},
      %{
        "send" => %{
          "v" => 1,
          "type" => "succeeded",
          "work_item" => 0,
          "result_ref" => "file:///tmp/host-link-result-1",
          "result_hash" => @result_hash,
          "compute_us" => 5
        }
      },
      %{"expect" => "stop"},
      %{"exit" => 0}
    ]
  end

  defp worker_opts(script) do
    [
      executable: System.find_executable("elixir"),
      args: ["-pa", Path.dirname(to_string(:code.which(Jason))), @fake_worker],
      env: [{"FAKE_WORKER_SCRIPT", Jason.encode!(script)}],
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

  setup %{info: info} do
    {peer, node} = Peer.start_peer!(info, :"host_link_#{System.unique_integer([:positive])}")
    on_exit(fn -> Peer.stop_peer(peer) end)
    %{peer: peer, node: node}
  end

  test "a host on a peer node joins, its worker runs a bundle, and the commit settles", ctx do
    test = self()
    table = :ets.new(:host_link_pids, [:set, :public, read_concurrency: true])
    a = pending_calc_node(1)

    {:ok, d} =
      Dispatcher.start_link(
        mode: :auto,
        bundle_size: 2,
        work_queue_capacity: 10,
        transport: {PortTransport, %{registry: Veridian.Worker.Registry, pids: table}},
        validate_spec: &Veridian.Worker.Wire.validate_spec/1,
        on_settled: fn event -> send(test, {:settled, event}) end
      )

    monitor =
      start_supervised!(
        {Monitor,
         dispatcher: d,
         on_fence: fn host -> send(test, {:fenced, host}) end,
         heartbeat_interval: 100,
         heartbeat_timeout: 5_000}
      )

    {:ok, agent} =
      Peer.start_agent!(ctx.node,
        monitor: monitor,
        max_workers: 1,
        heartbeat_interval: 100,
        port_opts: [dispatcher: d] ++ worker_opts(run_script())
      )

    host = Agent.host_id(agent)
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0, spec()}])

    assert_receive {:settled, {^a, :settled}}, 30_000

    # The worker's pid is on the peer, and the control plane reached it by pid.
    ref = "#{host}/0"
    assert [{^ref, pid}] = :ets.lookup(table, ref)
    assert node(pid) == ctx.node
    assert Map.has_key?(Monitor.snapshot(monitor), host)

    # The worker has left: its pid entry is pruned (the WP1 leftover).
    assert :ok = Veridian.Worker.Port.stop(pid, "recycled", 0)
    assert wait_until(fn -> :ets.lookup(table, ref) == [] end)

    # A worker whose node cannot be reached answers; it must not exit the caller,
    # which in production is the Dispatcher.
    :ok = Peer.stop_peer(ctx.peer)
    assert {:error, :closed} = Veridian.Worker.Port.send_bundle(pid, [])
  end

  test "a send to a worker on a frozen host does not hold the caller", ctx do
    test = self()
    table = :ets.new(:host_link_stall_pids, [:set, :public, read_concurrency: true])

    {:ok, _agent} =
      Peer.start_agent!(ctx.node,
        monitor: test,
        max_workers: 1,
        heartbeat_interval: 100,
        port_opts: [dispatcher: test] ++ worker_opts(run_script())
      )

    assert_receive {:"$gen_cast", {:worker_pid, ref, pid}}, @start_timeout
    # The Dispatcher would have noted the pid; the test notes it the same way.
    true = :ets.insert(table, {ref, pid})

    # A frozen worker: its node is up, but its Port does not answer a call.
    :ok = :peer.call(ctx.peer, :sys, :suspend, [pid], 60_000)
    handle = %{registry: Veridian.Worker.Registry, pids: table}

    {micros, result} = :timer.tc(fn -> PortTransport.send_bundle(handle, ref, []) end)
    :ok = :peer.call(ctx.peer, :sys, :resume, [pid], 60_000)

    # A remote send is a cast: it returns at once instead of waiting out the 5 s call.
    assert result == :ok
    assert micros < 1_000_000
  end

  test "stopping the peer makes its host lost once the heartbeat times out", ctx do
    test = self()

    monitor =
      start_supervised!(
        {Monitor,
         dispatcher: test,
         on_fence: fn host -> send(test, {:fenced, host}) end,
         heartbeat_interval: 100,
         heartbeat_timeout: 1_000}
      )

    {:ok, agent} =
      Peer.start_agent!(ctx.node,
        monitor: monitor,
        max_workers: 1,
        heartbeat_interval: 100,
        port_opts: [dispatcher: test] ++ worker_opts(run_script())
      )

    host = Agent.host_id(agent)
    assert wait_until(fn -> Map.has_key?(Monitor.snapshot(monitor), host) end)

    :ok = Peer.stop_peer(ctx.peer)

    assert_receive {:"$gen_cast", {:workers_lost, ^host, _refs, _reason}}, 10_000
  end

  # D-117: the control plane is not a host. Its own node never names a host, and
  # the monitor never tracks it: a host id names the node its agent runs on.
  test "the control plane's own node is never a host", ctx do
    test = self()
    own = Atom.to_string(node())
    assert ctx.node != node()

    monitor =
      start_supervised!(
        {Monitor,
         dispatcher: test,
         on_fence: fn host -> send(test, {:fenced, host}) end,
         heartbeat_interval: 100,
         heartbeat_timeout: 5_000}
      )

    {:ok, agent} =
      Peer.start_agent!(ctx.node,
        monitor: monitor,
        max_workers: 1,
        heartbeat_interval: 100,
        port_opts: [dispatcher: test] ++ worker_opts(run_script())
      )

    host = Agent.host_id(agent)
    assert String.starts_with?(host, Atom.to_string(ctx.node) <> "/")
    refute String.starts_with?(host, own <> "/")

    assert wait_until(fn -> Map.has_key?(Monitor.snapshot(monitor), host) end)
    hosts = Map.keys(Monitor.snapshot(monitor))
    refute Enum.any?(hosts, &String.starts_with?(&1, own <> "/"))
    refute own in hosts
  end
end
