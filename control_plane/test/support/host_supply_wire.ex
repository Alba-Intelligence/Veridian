defmodule Veridian.Test.HostSupplyWire do
  @moduledoc """
  The network of the host_supply replay (test support, not production code).

  A host's heartbeats go to the monitor named by its agent's `:monitor` option,
  so the replay gives the hosts this process instead of the monitor. It holds
  each beat until the adapter delivers it (`deliver/3`, one model `receiveHb`
  step), it holds each monitor reply until the adapter delivers it (`ack/3`, one
  `receiveAck` step), and it forwards every other cast (joins, readies) to the
  monitor at once. `drop/2` loses the beats and replies of a partitioned host;
  `restart/2` loses all in-flight messages and points the forwarding at a new
  monitor (a control-plane restart).
  """
  use GenServer

  alias Veridian.Host.Monitor

  def start_link(monitor), do: GenServer.start_link(__MODULE__, monitor)

  @doc "Points the forwarding at `monitor` and loses every message in flight."
  def restart(wire, monitor), do: GenServer.call(wire, {:restart, monitor})

  @doc """
  Delivers the first held beat of host `id` sent at `sent` (milliseconds). Returns
  `{:ok, acked?}` (the monitor replied, or it did not: a gone host gets no reply)
  or `:none` when no such beat is held.
  """
  def deliver(wire, id, sent), do: GenServer.call(wire, {:deliver, id, sent})

  @doc "Delivers the held reply of host `id` for the beat sent at `sent`; false when none is held."
  def ack(wire, id, sent), do: GenServer.call(wire, {:ack, id, sent})

  @doc "Loses the held beats and replies of host `id`."
  def drop(wire, id), do: GenServer.call(wire, {:drop, id})

  @doc "Returns once every earlier cast has been forwarded."
  def sync(wire), do: GenServer.call(wire, :sync)

  @impl true
  def init(monitor), do: {:ok, %{monitor: monitor, beats: [], acks: []}}

  @impl true
  def handle_cast({:heartbeat, id, sent, hb}, s),
    do: {:noreply, %{s | beats: s.beats ++ [{id, sent, hb}]}}

  def handle_cast(message, s) do
    GenServer.cast(s.monitor, message)
    {:noreply, s}
  end

  @impl true
  def handle_call({:restart, monitor}, _from, s),
    do: {:reply, :ok, %{s | monitor: monitor, beats: [], acks: []}}

  def handle_call({:deliver, id, sent}, _from, s) do
    case Enum.find_index(s.beats, &match?({^id, ^sent, _}, &1)) do
      nil ->
        {:reply, :none, s}

      i ->
        {_, _, hb} = Enum.at(s.beats, i)
        beats = List.delete_at(s.beats, i)
        # The monitor's reply is sent before its answer to this snapshot call, so
        # it is already in this mailbox when the call returns.
        Monitor.heartbeat(s.monitor, id, sent, self())
        _ = Monitor.snapshot(s.monitor)

        acked =
          receive do
            {:heartbeat_ack, ^sent} -> true
          after
            0 -> false
          end

        acks = if acked, do: s.acks ++ [{id, sent, hb}], else: s.acks
        {:reply, {:ok, acked}, %{s | beats: beats, acks: acks}}
    end
  end

  def handle_call({:ack, id, sent}, _from, s) do
    case Enum.find_index(s.acks, &match?({^id, ^sent, _}, &1)) do
      nil ->
        {:reply, false, s}

      i ->
        {_, _, hb} = Enum.at(s.acks, i)
        send(hb, {:heartbeat_ack, sent})
        {:reply, true, %{s | acks: List.delete_at(s.acks, i)}}
    end
  end

  def handle_call({:drop, id}, _from, s) do
    keep = fn {x, _, _} -> x != id end
    {:reply, :ok, %{s | beats: Enum.filter(s.beats, keep), acks: Enum.filter(s.acks, keep)}}
  end

  def handle_call(:sync, _from, s), do: {:reply, :ok, s}
end
