defmodule Veridian.Test.HostSupplyAdapter do
  @moduledoc """
  Replays the traces of `models/compute/host_supply.qnt` through the real
  `Veridian.Host.Monitor`, `Heartbeat`, `Agent` and `Supervisor` (policy section
  7, D-059). Test support, not production code. Needs no database.

  Set-up: a `ManualClock` (time moves only when a step says so), `HostSupplyWire`
  for the beats and replies, and the test process as dispatcher and fence sink.
  Agents run with `max_workers: 0`: no worker process, no Julia.

  Mapping of the model's actions (each is one step; `tick` moves time 1000 ms):

    * `join(h, a)`: model host `h` claims an unclaimed incarnation of allocation
      `a` (the agent restarts after a fence) or else a new agent starts.
    * `ready(h)`: no step in code (join and ready are one event).
    * `heartbeat(h)`: the heartbeat's beat timer fires; the beat is held by the wire.
    * `receiveHb(m)`: the wire delivers the held beat; the monitor answers (or
      orders a fence, which reaches the agent only while the link is up).
    * `receiveAck(n)`: the wire delivers the held reply to the heartbeat.
    * `selfFenceNoReply(h)`: a probe makes the heartbeat check its reply timer.
    * `selfFenceOnLoss(h)`: the control plane's node goes down, as seen by the heartbeat.
    * `partition(h)` / `heal(h)`: the link flag; a partition loses the held messages.
    * `freeze(h)` / `thaw(h)`: the agent and the heartbeat are suspended (a pause
      of the node); thaw resumes them and the heartbeat checks its fence first.
    * `cpRestart`: a new monitor (same gone table, the places of the previous run
      are the hosts present before the restart); every link is down; messages lost.
    * `graceEnds`: the monitor's grace timer fires.

  Compared after every step: `Veridian.Test.HostSupplyViews` (presence, loss
  class, process, last heartbeat and reply, time, unclaimed losses).

  Not compared, and not replayed: work items, counts, accepts and executions
  (the dispatcher, WP8), allocations and places (WP8). The actions that perform
  only those are `not_replayable/0`; a replay skips them, counted, and stops
  (cut) at the first one that changes what is compared.

  A divergence is a finding: `replay/1` returns it with the step, the action,
  both views and the message; nothing here adjusts the model or the code to
  make it go away.
  """

  alias Veridian.Host.{Agent, Monitor}

  alias Veridian.Test.{
    HostSupplyRejoin,
    HostSupplyViews,
    HostSupplyWire,
    Itf,
    ManualClock,
    Replay,
    Traces
  }

  @replayable ~w(join ready heartbeat receiveHb receiveAck selfFenceNoReply
                 selfFenceOnLoss partition heal freeze thaw tick cpRestart graceEnds)
  @not_replayable ~w(assignWorkItem cpSeesDisconnect grant hostDown jobEnds leave
                     readyStale refuse releaseRetired report retire submit)
  @params %{
    "join" => [:h, :a],
    "receiveHb" => [:m],
    "receiveAck" => [:n],
    "assignWorkItem" => [:t, :h],
    "tick" => [],
    "cpRestart" => [],
    "graceEnds" => []
  }

  @doc "The actions the replay performs."
  def replayable, do: @replayable

  @doc "The model actions the replay does not perform (work items, allocations, per-host node loss)."
  def not_replayable, do: @not_replayable

  @doc """
  Replays a trace. Random traces (ITF with `actionTaken`) and scenario traces
  (pass `scenario: name`: the actions come from the `.then` chain of that run in
  `models/compute/host_supply_scenarios.qnt`, one per state after `init`).

  Returns `{:ok, report}` with `replayed` (the action names performed),
  `skipped` (name => count of not-replayable steps that changed nothing compared)
  and `cut` (nil, or `%{step, action}` of the first not-replayable step that
  changed what is compared; the rest of the trace is not replayed); or
  `{:diverged, info}`.
  """
  def replay(path, opts \\ []) do
    states = Itf.load!(path)
    steps = steps_for(states, opts)
    run(states, steps)
  end

  @doc "One line describing a divergence."
  def describe(%{step: step, action: action, message: message, model: m, code: c} = info) do
    "after step #{step} (#{action}): #{message}\n  model: #{inspect(m)}\n  code:  #{inspect(c)}\n  losses: #{inspect(info[:losses])}"
  end

  def describe(%{message: message}), do: message

  # Steps --------------------------------------------------------------------

  defp steps_for([_init | rest], opts) do
    case Keyword.fetch(opts, :scenario) do
      {:ok, name} ->
        actions = Traces.scenario_actions(name)

        if length(actions) != length(rest),
          do: raise("scenario #{name}: #{length(actions)} actions for #{length(rest)} states")

        for {action, args} <- actions, do: {action, scenario_picks(action, args)}

      :error ->
        for state <- rest, do: {Map.fetch!(state, "actionTaken"), Replay.picks(state)}
    end
  end

  defp scenario_picks(action, args) do
    names = Map.get(@params, action, [:h])
    names |> Enum.zip(args) |> Map.new()
  end

  # Replay loop ----------------------------------------------------------------

  defp run([init | _] = states, steps) do
    env = setup()

    try do
      if HostSupplyViews.model_view(init) != HostSupplyViews.project(env) do
        {:diverged, info(0, "init", init, env, "initial state differs")}
      else
        states
        |> tl()
        |> Enum.zip(steps)
        |> Enum.with_index(1)
        |> loop(init, env, %{replayed: [], skipped: %{}, cut: nil, eager: []})
      end
    after
      cleanup(env)
    end
  end

  defp loop([], _prev, _env, acc), do: {:ok, finish(acc)}

  defp loop([{{state, {action, picks}}, i} | rest], prev, env, acc) do
    if action in @not_replayable do
      if HostSupplyViews.model_view(state) != HostSupplyViews.model_view(prev) do
        {:ok, finish(%{acc | cut: %{step: i, action: action}})}
      else
        loop(rest, state, env, %{acc | skipped: Map.update(acc.skipped, action, 1, &(&1 + 1))})
      end
    else
      before = HostSupplyRejoin.unclaimed(env)

      case apply_step(env, action, picks) do
        {:error, message} ->
          {:diverged,
           Map.put(info(i, action, state, env, message), :eager, acc.eager)
           |> Map.put(:replayed, acc.replayed)}

        {:ok, env} ->
          {env, entries} = HostSupplyRejoin.reconcile(env, before, i, action, picks, prev, state)

          if HostSupplyViews.model_view(state) == HostSupplyViews.project(env) do
            loop(rest, state, env, %{
              acc
              | replayed: [action | acc.replayed],
                eager: acc.eager ++ entries
            })
          else
            {:diverged,
             Map.put(
               info(i, action, state, env, "the code's view differs from the model"),
               :eager,
               acc.eager
             )
             |> Map.put(:replayed, acc.replayed)}
          end
      end
    end
  end

  defp finish(acc),
    do: %{replayed: Enum.uniq(acc.replayed), skipped: acc.skipped, cut: acc.cut, eager: acc.eager}

  defp info(step, action, state, env, message) do
    %{
      step: step,
      action: action,
      message: message,
      model: HostSupplyViews.model_view(state),
      code: HostSupplyViews.project(env),
      losses: env.losses
    }
  end

  # Steps against the code -----------------------------------------------------

  defp apply_step(env, "join", %{h: h, a: a}) do
    if Map.has_key?(env.binds, h) do
      {:error, "join of host #{h}, already joined"}
    else
      {:ok, env |> claim(h, a) |> settle()}
    end
  end

  defp apply_step(env, "ready", _picks), do: {:ok, env}

  defp apply_step(env, "heartbeat", %{h: h}) do
    with {:ok, b} <- bound(env, h),
         :ok <- fire(env, b.hb, &(&1 == :beat), "no beat timer for host #{h}") do
      {:ok, settle(env)}
    end
  end

  defp apply_step(env, "receiveHb", %{m: %{"h" => h, "sent" => sent}}) do
    with {:ok, b} <- bound(env, h) do
      # A gone host's beat is answered with nothing: delivered, no reply (acked? false).
      case HostSupplyWire.deliver(env.wire, b.id, sent * 1000) do
        {:ok, _acked?} -> {:ok, settle(env)}
        :none -> {:error, "no beat of host #{h} sent at #{sent} is in flight"}
      end
    end
  end

  defp apply_step(env, "receiveAck", %{n: %{"h" => h, "sent" => sent}}) do
    with {:ok, b} <- bound(env, h) do
      if HostSupplyWire.ack(env.wire, b.id, sent * 1000),
        do: {:ok, settle(env)},
        else: {:error, "no reply to host #{h} for the beat sent at #{sent} is in flight"}
    end
  end

  defp apply_step(env, "selfFenceNoReply", %{h: h}) do
    with {:ok, b} <- bound(env, h) do
      send(b.hb, :probe)
      {:ok, settle(env)}
    end
  end

  defp apply_step(env, "selfFenceOnLoss", %{h: h}) do
    with {:ok, b} <- bound(env, h) do
      send(b.hb, {:nodedown, node()})
      {:ok, settle(env)}
    end
  end

  # The model's link is per host slot, joined or not (the link of a host that has
  # not joined is set, and read by the first join, which sets it up).
  defp apply_step(env, "partition", %{h: h}) do
    case Map.fetch(env.binds, h) do
      {:ok, b} -> HostSupplyWire.drop(env.wire, b.id)
      :error -> :ok
    end

    {:ok, %{env | link: Map.put(env.link, h, false)}}
  end

  defp apply_step(env, "heal", %{h: h}), do: {:ok, %{env | link: Map.put(env.link, h, true)}}

  defp apply_step(env, "freeze", %{h: h}) do
    with {:ok, b} <- bound(env, h) do
      :sys.suspend(b.agent)
      :sys.suspend(b.hb)
      {:ok, %{env | frozen: MapSet.put(env.frozen, h)}}
    end
  end

  defp apply_step(env, "thaw", %{h: h}) do
    with {:ok, b} <- bound(env, h) do
      :sys.resume(b.agent)
      :sys.resume(b.hb)
      send(b.hb, :resumed)
      {:ok, settle(%{env | frozen: MapSet.delete(env.frozen, h)})}
    end
  end

  defp apply_step(env, "tick", _picks) do
    ManualClock.move(env.clock_pid, 1000)
    _ = ManualClock.fire_to(env.clock_pid, env.monitor, &match?({:check, _}, &1))
    {:ok, settle(env)}
  end

  defp apply_step(env, "cpRestart", _picks) do
    present =
      for {id, %{presence: p}} <- Monitor.snapshot(env.monitor), p in [:joining, :serving], do: id

    GenServer.stop(env.monitor, :normal)
    monitor = start_monitor(env, present)
    :ok = HostSupplyWire.restart(env.wire, monitor)
    {:ok, settle(%{env | monitor: monitor, link: %{}})}
  end

  defp apply_step(env, "graceEnds", _picks) do
    case ManualClock.fire_to(env.clock_pid, env.monitor, &(&1 == :grace_end)) do
      :ok -> {:ok, settle(env)}
      {:error, :no_timer} -> {:error, "no grace timer to end"}
    end
  end

  defp apply_step(_env, action, _picks), do: {:error, "unexpected action #{action}"}

  defp bound(env, h) do
    case Map.fetch(env.binds, h) do
      {:ok, b} -> {:ok, b}
      :error -> {:error, "host #{h} is not joined"}
    end
  end

  defp fire(env, target, pred, message) do
    case ManualClock.fire_to(env.clock_pid, target, pred) do
      :ok -> :ok
      {:error, :no_timer} -> {:error, message}
    end
  end

  # Claiming an incarnation ----------------------------------------------------

  defp claim(env, h, a) do
    frozen_agents = for x <- env.frozen, do: env.binds[x].agent
    bound_ids = MapSet.new(env.binds, fn {_, b} -> b.id end)

    spare =
      Enum.find(env.agents, fn %{pid: pid, alloc: alloc} ->
        alloc == a and pid not in frozen_agents and
          not MapSet.member?(bound_ids, Agent.host_id(pid))
      end)

    agent = if spare, do: spare.pid, else: start_agent(env, a)
    id = Agent.host_id(agent)

    binding = %{id: id, agent: agent, hb: HostSupplyRejoin.heartbeat_of(agent)}
    agents = if spare, do: env.agents, else: env.agents ++ [%{pid: agent, alloc: a}]

    %{
      env
      | agents: agents,
        binds: Map.put(env.binds, h, binding),
        link: Map.put(env.link, h, true)
    }
  end

  defp start_agent(env, alloc) do
    n = System.unique_integer([:positive])

    {:ok, agent} =
      Agent.start_link(
        monitor: env.wire,
        max_workers: 0,
        pool_name: :"host_supply_pool_#{n}",
        port_opts: port_opts(),
        clock: env.clock,
        heartbeat_interval: 1_000,
        self_fence_timeout: 3_000
      )

    _ = alloc
    agent
  end

  defp port_opts do
    [
      dispatcher: self(),
      build: "host-supply-replay",
      worker_start_timeout_ms: 1_000,
      executable: "/bin/false",
      args: [],
      env: [],
      log_dir: Path.join(System.tmp_dir!(), "host_supply_replay_logs")
    ]
  end

  # Set-up and tear-down ---------------------------------------------------------

  defp setup do
    {:ok, clock_pid} = ManualClock.start_link()
    clock = ManualClock.clock(clock_pid)
    gone = :ets.new(:host_supply_gone, [:set, :public])
    test = self()
    {:ok, wire} = HostSupplyWire.start_link(nil)

    env = %{
      clock: clock,
      clock_pid: clock_pid,
      gone: gone,
      wire: wire,
      test: test,
      monitor: nil,
      agents: [],
      binds: %{},
      link: %{},
      frozen: MapSet.new(),
      losses: []
    }

    monitor = start_monitor(env, [])
    :ok = HostSupplyWire.restart(wire, monitor)
    %{env | monitor: monitor}
  end

  defp start_monitor(env, places) do
    {:ok, monitor} =
      Monitor.start_link(
        dispatcher: env.test,
        clock: env.clock,
        heartbeat_interval: 1_000,
        heartbeat_timeout: 5_000,
        gone: env.gone,
        previous_run_grace_ms: 3_000,
        previous_run_places: fn -> places end,
        on_fence: fn id -> send(env.test, {:fence_order, id}) end
      )

    monitor
  end

  defp cleanup(env) do
    for f <- env.frozen, b <- [env.binds[f]] do
      :sys.resume(b.agent)
      :sys.resume(b.hb)
    end

    for %{pid: pid} <- env.agents, do: safe_stop(pid)
    safe_stop(env.monitor)
    safe_stop(env.wire)
    safe_stop(env.clock_pid)
    :ets.delete(env.gone)
    flush()
  end

  defp safe_stop(pid) do
    GenServer.stop(pid, :normal)
  catch
    :exit, _ -> :ok
  end

  defp flush do
    receive do
      {:fence_order, _} -> flush()
      {:"$gen_cast", {:workers_lost, _, _, _}} -> flush()
    after
      0 -> :ok
    end
  end

  # Settling: every process of this run has handled what it was sent ------------

  defp settle(env, rounds \\ 6) do
    sync(env)
    {env, ordered?} = drain(env)

    if ordered? and rounds > 0, do: settle(env, rounds - 1), else: env
  end

  defp sync(env) do
    for %{pid: pid} <- env.agents, not HostSupplyRejoin.frozen_agent?(env, pid) do
      Agent.host_id(pid)
      hb = HostSupplyRejoin.heartbeat_of(pid)
      if hb && Process.alive?(hb), do: :sys.get_state(hb)
    end

    HostSupplyWire.sync(env.wire)
    _ = Monitor.snapshot(env.monitor)
    :ok
  end

  # Routes the monitor's fence orders and records its losses. A fence order reaches
  # the agent only while the host's link is up (a partition drops it).
  defp drain(env, ordered? \\ false) do
    receive do
      {:fence_order, id} ->
        env =
          case Enum.find(env.binds, fn {_, b} -> b.id == id end) do
            {h, b} ->
              if Map.get(env.link, h, false),
                do:
                  (
                    Agent.fence_ordered(b.agent, id)
                    env
                  ),
                else: env

            nil ->
              env
          end

        drain(env, true)

      {:"$gen_cast", {:workers_lost, id, _refs, reason}} ->
        drain(%{env | losses: env.losses ++ [{id, reason}]}, ordered?)
    after
      0 -> {env, ordered?}
    end
  end
end
