defmodule Veridian.Test.HostSupplyRejoin do
  @moduledoc """
  The rejoin side of the host_supply replay (test support, not production code).
  `reconcile/7` claims the new incarnation the agent started at a fence, when the
  model rejoins at that step, and returns the eager rejoins the model does not make.
  Used by `Veridian.Test.HostSupplyAdapter`.
  """

  alias Veridian.Host.Agent

  # Rejoins -----------------------------------------------------------------------

  # The agent restarts a fenced host under a new id at once (its own rule, no place
  # check: WP8). The model rejoins at the fence only when the array has room (the
  # step's post-state then holds a new host with a place); that new host is claimed
  # here, stamped by the code at the fence's clock. Any other new incarnation is an
  # eager rejoin the model does not make at this step: it is returned as an entry
  # (step, action, id) and left unclaimed; a later join may claim it.
  # receiveAck fences a due running host in the same step (the reply is consumed).
  # receiveHb fences a gone or previous-run host from its beat (the order fence) and
  # rejoins it in the same model step (D-119), like the self-fence steps.
  @fence_steps ~w(selfFenceNoReply selfFenceOnLoss thaw receiveAck receiveHb)

  # The fenced host: the step's h; for receiveAck the host of its reply (n.h); for
  # receiveHb the host of its beat (m.h).
  defp fenced_host("receiveAck", picks), do: picks[:n]["h"]
  defp fenced_host("receiveHb", picks), do: picks[:m]["h"]
  defp fenced_host(_action, picks), do: picks[:h]

  def reconcile(env, before, step, action, picks, prev, state) do
    new = MapSet.difference(unclaimed(env), before)
    host = fenced_host(action, picks)

    rejoined =
      if action in @fence_steps,
        do:
          Enum.find(
            Map.keys(state["hAlloc"]),
            &(prev["hAlloc"][&1] == -1 and state["hAlloc"][&1] != -1)
          )

    claimed =
      case {rejoined, Map.fetch(env.binds, host)} do
        {r, {:ok, %{agent: agent}}} when r != nil ->
          if MapSet.member?(env.frozen, host) do
            []
          else
            id = Agent.host_id(agent)
            if MapSet.member?(new, id), do: [{r, id, agent}], else: []
          end

        _ ->
          []
      end

    env =
      Enum.reduce(claimed, env, fn {r, id, agent}, acc ->
        binding = %{id: id, agent: agent, hb: heartbeat_of(agent)}

        %{
          acc
          | binds: Map.put(acc.binds, r, binding),
            link: Map.put(acc.link, r, true)
        }
      end)

    left =
      new
      |> MapSet.to_list()
      |> Enum.reject(fn id -> Enum.any?(claimed, &(elem(&1, 1) == id)) end)

    {env, Enum.map(left, &%{step: step, action: action, id: &1})}
  end

  # The ids of the code's agents that no model host holds (frozen agents are not asked).
  def unclaimed(env) do
    bound = MapSet.new(env.binds, fn {_, b} -> b.id end)

    for %{pid: pid} <- env.agents,
        not frozen_agent?(env, pid),
        id <- [Agent.host_id(pid)],
        not MapSet.member?(bound, id),
        into: MapSet.new(),
        do: id
  end

  # Returns once `pid` has handled what it was sent. A process that stops meanwhile has
  # nothing left to handle; a timeout or a crash still fails the replay.
  def sync_state(pid) do
    :sys.get_state(pid)
    :ok
  catch
    :exit, {reason, _} when reason in [:noproc, :normal, :shutdown] -> :ok
    :exit, {{:shutdown, _}, _} -> :ok
  end

  def heartbeat_of(agent) do
    %{sup: sup} = :sys.get_state(agent)

    Enum.find_value(Supervisor.which_children(sup), fn
      {:heartbeat, pid, _, _} when is_pid(pid) -> pid
      _ -> nil
    end)
  end

  def frozen_agent?(env, pid) do
    Enum.any?(env.frozen, fn h -> env.binds[h].agent == pid end)
  end
end
