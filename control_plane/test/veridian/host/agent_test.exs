defmodule Veridian.Host.AgentTest do
  # The local host agent: a fence for the current host id replaces the host with a
  # new incarnation; a stale fence does nothing. Real Dispatcher (manual mode), a
  # private registry and worker supervisor, and fake worker processes. The test
  # process is the monitor, so host casts arrive as messages. The test kills nothing:
  # the fence stops the workers the agent started.
  use ExUnit.Case, async: false

  alias Veridian.Dispatcher
  alias Veridian.Host.Agent
  alias Veridian.Worker.PortTransport

  @build "agent-test-build"
  @start_timeout 60_000
  # Bound on waiting for a message from a real OS process; not a sleep.
  @wait 10_000
  @fake_worker Path.expand("../../support/fake_worker.exs", __DIR__)

  @ready_script [
    %{
      "send" => %{
        "v" => 1,
        "type" => "ready",
        "build" => @build,
        "julia" => "fake",
        "threads" => 1,
        "models" => []
      }
    },
    %{"hang" => true}
  ]

  setup do
    n = System.unique_integer([:positive])

    ctx = %{
      n: n,
      registry: :"agent_test_registry_#{n}",
      supervisor: :"agent_test_supervisor_#{n}",
      dispatcher: :"agent_test_dispatcher_#{n}",
      pool_name: :"agent_test_pool_#{n}"
    }

    start_supervised!({Registry, keys: :unique, name: ctx.registry})
    start_supervised!({DynamicSupervisor, strategy: :one_for_one, name: ctx.supervisor})

    start_supervised!(
      {Dispatcher,
       name: ctx.dispatcher,
       mode: :manual,
       recover: false,
       transport: {PortTransport, %{registry: ctx.registry}}}
    )

    ctx
  end

  defp start_agent(ctx, max_workers, extra \\ []) do
    agent =
      start_supervised!(
        {Agent,
         Keyword.merge(
           [
             monitor: self(),
             max_workers: max_workers,
             pool_name: ctx.pool_name,
             registry: ctx.registry,
             supervisor: ctx.supervisor,
             heartbeat_interval: 1_000_000,
             port_opts: port_opts(ctx)
           ],
           extra
         )},
        id: {:agent, make_ref()}
      )

    assert_receive {:"$gen_cast", {:host_joined, host_id}}, @wait
    assert host_id == Agent.host_id(agent)
    agent
  end

  defp port_opts(ctx) do
    [
      dispatcher: ctx.dispatcher,
      build: @build,
      worker_start_timeout_ms: @start_timeout,
      executable: System.find_executable("elixir"),
      args: ["-pa", Path.dirname(List.to_string(:code.which(Jason))), @fake_worker],
      env: [{"FAKE_WORKER_SCRIPT", Jason.encode!(@ready_script)}]
    ]
  end

  # The live workers of the host: [{ref, port_pid}], read from the Registry.
  defp workers_of(ctx, host_id) do
    for n <- 0..1,
        [{pid, _}] <- [Registry.lookup(ctx.registry, "#{host_id}/#{n}")],
        do: {"#{host_id}/#{n}", pid}
  end

  # Waits until each worker of the host has been seen by the Dispatcher. The Port
  # registers in a continue, so a sync call to it first makes that registration sent.
  defp registered_refs(ctx, host_id) do
    for {_ref, pid} <- workers_of(ctx, host_id), do: :sys.get_state(pid)

    ctx.dispatcher
    |> Dispatcher.snapshot()
    |> Map.fetch!(:core)
    |> Map.fetch!(:workers)
    |> Enum.filter(fn {ref, wk} ->
      String.starts_with?(ref, host_id <> "/") and wk.lifecycle != :stopped
    end)
    |> Enum.map(fn {ref, _wk} -> ref end)
    |> Enum.sort()
  end

  test "a fence for the current host id stops the old workers and serves a new host id", ctx do
    agent = start_agent(ctx, 2)
    old_id = Agent.host_id(agent)

    assert_receive {:"$gen_cast", {:worker_spawned, ^old_id, _}}, @wait
    assert_receive {:"$gen_cast", {:worker_spawned, ^old_id, _}}, @wait

    old_workers = workers_of(ctx, old_id)
    assert length(old_workers) == 2
    assert registered_refs(ctx, old_id) == ["#{old_id}/0", "#{old_id}/1"]

    old_pool = Process.whereis(ctx.pool_name)
    pool_ref = Process.monitor(old_pool)
    worker_refs = for {_, pid} <- old_workers, do: Process.monitor(pid)

    Agent.fence_ordered(agent, old_id)

    # The old pool and its workers are gone before the new host is joined.
    assert_receive {:DOWN, ^pool_ref, :process, _, :normal}, @wait
    for ref <- worker_refs, do: assert_receive({:DOWN, ^ref, :process, _, _}, @wait)

    # Sync with the agent: its id is read after the fence was handled.
    new_id = Agent.host_id(agent)
    assert new_id != old_id
    assert_received {:"$gen_cast", {:host_joined, ^new_id}}
    assert_received {:"$gen_cast", {:host_ready, ^new_id}}

    new_pool = Process.whereis(ctx.pool_name)
    assert is_pid(new_pool) and new_pool != old_pool
    assert %{live: 2, refs: refs} = Veridian.Host.Pool.status(new_pool)
    assert refs == ["#{new_id}/0", "#{new_id}/1"]
    assert registered_refs(ctx, new_id) == refs
    assert registered_refs(ctx, old_id) == []
  end

  test "a stale fence and a repeated fence do nothing", ctx do
    agent = start_agent(ctx, 1)
    old_id = Agent.host_id(agent)
    assert_receive {:"$gen_cast", {:worker_spawned, ^old_id, _}}, @wait

    pool = Process.whereis(ctx.pool_name)
    pool_ref = Process.monitor(pool)

    # An id that is not this agent's host: nothing happens.
    Agent.fence_ordered(agent, "some-other-host")
    assert Agent.host_id(agent) == old_id
    assert Process.alive?(pool)
    refute_received {:DOWN, ^pool_ref, _, _, _}

    # The current id, twice: the first fence replaces the host, the second is stale.
    Agent.fence_ordered(agent, old_id)
    Agent.fence_ordered(agent, old_id)
    assert_receive {:DOWN, ^pool_ref, :process, _, :normal}, @wait

    new_id = Agent.host_id(agent)
    assert new_id != old_id
    assert Process.whereis(ctx.pool_name) != pool

    # Exactly one join for the new id, none for the old one again.
    assert_received {:"$gen_cast", {:host_joined, ^new_id}}
    refute_received {:"$gen_cast", {:host_joined, ^old_id}}
  end

  test "no reply to its heartbeats for 3 s: the host kills its workers and rejoins under a new id",
       ctx do
    {:ok, clock} = Veridian.Test.ManualClock.start_link()
    clock_t = Veridian.Test.ManualClock.clock(clock)
    agent = start_agent(ctx, 2, clock: clock_t, heartbeat_interval: 1_000)
    old_id = Agent.host_id(agent)

    assert_receive {:"$gen_cast", {:worker_spawned, ^old_id, _}}, @wait
    assert_receive {:"$gen_cast", {:worker_spawned, ^old_id, _}}, @wait
    old_pool = Process.whereis(ctx.pool_name)
    pool_ref = Process.monitor(old_pool)
    worker_refs = for {_, pid} <- workers_of(ctx, old_id), do: Process.monitor(pid)
    assert length(worker_refs) == 2

    # The beats at 1 s and 2 s go unanswered; the beat at 3 s finds the fence due.
    for _ <- 1..2 do
      :ok = Veridian.Test.ManualClock.advance(clock, 1_000)
      assert_receive {:"$gen_cast", {:heartbeat, ^old_id, _, _}}, @wait
    end

    :ok = Veridian.Test.ManualClock.advance(clock, 1_000)
    assert_receive {:DOWN, ^pool_ref, :process, _, :normal}, @wait
    for ref <- worker_refs, do: assert_receive({:DOWN, ^ref, :process, _, _}, @wait)

    # The agent is replaced: a new host id joins, the old one never beats again.
    new_id = Agent.host_id(agent)
    assert new_id != old_id
    assert_received {:"$gen_cast", {:host_joined, ^new_id}}
    refute_received {:"$gen_cast", {:heartbeat, ^old_id, _, _}}
    assert is_pid(Process.whereis(ctx.pool_name))
  end
end
