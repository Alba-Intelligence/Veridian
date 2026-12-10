defmodule Veridian.Test.HostSupplyViews do
  @moduledoc """
  The views the host_supply replay compares (test support, not production code).
  `model_view/1` projects a decoded model state; `project/1` projects the running
  code. Their keys and values are described in `Veridian.Test.HostSupplyAdapter`.
  """

  alias Veridian.Host.{Agent, Monitor}
  alias Veridian.Test.ManualClock

  @slots 0..4

  @doc "The model's variables, as the replay compares them."
  def model_view(state) do
    now = state["now"]
    restarts = state["restarts"]

    hosts =
      for h <- @slots, into: %{} do
        known = Map.get(state["joinRun"], h) == restarts

        presence =
          case Map.get(state["cpPres"], h) do
            :p_none -> :absent
            :p_gone -> :gone
            _ -> if known, do: :present, else: :absent
          end

        proc = model_proc(Map.get(state["proc"], h))

        {h,
         %{
           presence: presence,
           left: model_left(Map.get(state["leftBecause"], h)),
           proc: proc,
           last_hb: if(presence == :present, do: Map.get(state["lastHb"], h)),
           last_reply: if(proc == :running, do: Map.get(state["lastReply"], h))
         }}
      end

    %{now: now, unclaimed_losses: [], hosts: hosts}
  end

  defp model_proc(:h_off), do: :off
  defp model_proc(:h_running), do: :running
  defp model_proc(:h_fenced), do: :fenced
  defp model_proc(:h_frozen), do: :frozen

  defp model_left(""), do: nil
  defp model_left("lost"), do: :lost
  defp model_left("previous_run"), do: :previous_run
  defp model_left("retired"), do: :retired

  defp code_left("heartbeat lost"), do: :lost
  defp code_left("host disconnected"), do: :lost
  defp code_left("previous run"), do: :previous_run
  defp code_left(other), do: {:other, other}

  @doc "The same variables, projected from the running code. `env` is the adapter's state."
  def project(env) do
    snap = Monitor.snapshot(env.monitor)
    first = Enum.reduce(env.losses, %{}, fn {id, r}, acc -> Map.put_new(acc, id, r) end)
    bound = MapSet.new(env.binds, fn {_, b} -> b.id end)

    hosts =
      for h <- @slots, into: %{} do
        {h, host_view(env, h, snap, first)}
      end

    unclaimed =
      env.losses
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq()
      |> Enum.reject(&MapSet.member?(bound, &1))

    %{
      now: div(ManualClock.now_ms(env.clock_pid), 1000),
      unclaimed_losses: unclaimed,
      hosts: hosts
    }
  end

  defp host_view(env, h, snap, first) do
    case Map.fetch(env.binds, h) do
      :error ->
        %{presence: :absent, left: nil, proc: :off, last_hb: nil, last_reply: nil}

      {:ok, b} ->
        s = Map.get(snap, b.id)

        presence =
          case s do
            nil -> :absent
            %{presence: :gone} -> :gone
            _ -> :present
          end

        # The monitor keeps the first reason of a loss in its state (D-116 grace
        # releases have no dispatcher message); a loss seen only as a message counts too.
        left =
          case s do
            %{left: r} -> code_left(r)
            _ -> if(r = first[b.id], do: code_left(r), else: nil)
          end

        hb = if Process.alive?(b.hb), do: :sys.get_state(b.hb)

        proc =
          cond do
            MapSet.member?(env.frozen, h) -> :frozen
            Agent.host_id(b.agent) != b.id -> :fenced
            hb == nil -> :fenced
            hb.fenced -> :fenced
            true -> :running
          end

        %{
          presence: presence,
          left: left,
          proc: proc,
          last_hb: if(presence == :present, do: div(s.last_heartbeat, 1000)),
          last_reply: if(proc == :running, do: div(hb.last_reply, 1000))
        }
    end
  end
end
