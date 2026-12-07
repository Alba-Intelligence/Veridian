defmodule Veridian.Host.Heartbeat do
  @moduledoc """
  The host's heartbeat (spec 07b HostHeartbeatReceived; D-045). Every `:interval`
  (default 1000 ms) it casts `Veridian.Host.Monitor.heartbeat/2` for its host.

  It never calls its pool, so a busy pool neither delays nor stops it. It monitors
  the pool's process and stops normally when that process goes down (fenced, or
  dead), so a stopped host sends no more heartbeats. A pool not yet started at the
  first beat is found at a later beat; a pool that is not running at a beat, when
  none was seen, stops the heartbeat.

  Options: `:host_id`, `:monitor` and `:pool` (the pool's name or pid), all
  required; `:clock` and `:interval`.
  """

  use GenServer

  alias Veridian.Clock
  alias Veridian.Host.Monitor

  @default_interval_ms 1_000

  @doc "Starts the heartbeat. The options are described in the moduledoc."
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    s = %{
      host_id: Keyword.fetch!(opts, :host_id),
      monitor: Keyword.fetch!(opts, :monitor),
      pool: Keyword.fetch!(opts, :pool),
      pool_ref: nil,
      clock: Keyword.get(opts, :clock, Clock.system()),
      interval: Keyword.get(opts, :interval, @default_interval_ms)
    }

    {:ok, arm(s)}
  end

  @impl true
  def handle_info(:beat, s) do
    case watch(s) do
      {:ok, s} ->
        Monitor.heartbeat(s.monitor, s.host_id)
        {:noreply, arm(s)}

      :gone ->
        {:stop, :normal, s}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{pool_ref: ref} = s),
    do: {:stop, :normal, s}

  def handle_info(_message, s), do: {:noreply, s}

  # Monitors the pool's process on first sight. Never calls the pool.
  defp watch(%{pool_ref: nil} = s) do
    case pool_pid(s.pool) do
      nil -> :gone
      pid -> {:ok, %{s | pool_ref: Process.monitor(pid)}}
    end
  end

  defp watch(s), do: {:ok, s}

  defp pool_pid(pid) when is_pid(pid), do: if(Process.alive?(pid), do: pid)
  defp pool_pid(name), do: Process.whereis(name)

  defp arm(s) do
    Clock.send_after(s.clock, self(), :beat, s.interval)
    s
  end
end
