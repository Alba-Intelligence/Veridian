defmodule Veridian.Host.Heartbeat do
  @moduledoc """
  The host's heartbeat and its own view of the control plane (specs 07b
  HostHeartbeatReceived, HostReplyReceived, HostFencesWithoutReply,
  HostFencesOnControlPlaneLoss, HostResumesStopped; D-111 (4), D-112 (1), D-114).

  Every `:interval` (default 1000 ms) it casts
  `Veridian.Host.Monitor.heartbeat/4` with its send time (on the host's clock) and
  its own pid. The monitor answers with `{:heartbeat_ack, sent_at}`. The reply
  counts from the send time of the heartbeat it answers; an older reply never moves
  the clock back.

  Self-fence. The host fences itself when:

    * no reply has come for `:self_fence_timeout` (default 3000 ms), counted from
      the send time of the last answered heartbeat;
    * the control plane's node goes down (`:nodedown`), at once;
    * it is resumed after a pause and either of the above is due: the check runs
      before any other message (a resumed host stops before anything else).

  A fence casts `Veridian.Host.Agent.fence_ordered/2` to `:agent`: the agent kills
  the host's workers and rejoins under a new host id. A fenced heartbeat sends no
  more beats. It never calls its pool, so a busy pool neither delays nor stops it.
  It monitors the pool's process and stops normally when that process goes down.

  Options: `:host_id`, `:monitor` (a pid, a name, or `{name, node}`), `:pool` (the
  pool's name or pid), all required; `:agent` (the agent's pid or name; no fence
  is ordered without one); `:clock` and `:interval`; `:self_fence_timeout`;
  `:control_plane` (the control plane's node; default: the node of `:monitor`).
  """

  use GenServer

  require Logger

  alias Veridian.Clock
  alias Veridian.Host.{Agent, Monitor}

  @default_interval_ms 1_000
  @default_self_fence_timeout_ms 3_000

  @doc "Starts the heartbeat. The options are described in the moduledoc."
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    monitor = Keyword.fetch!(opts, :monitor)
    control_plane = Keyword.get_lazy(opts, :control_plane, fn -> monitor_node(monitor) end)

    s = %{
      host_id: Keyword.fetch!(opts, :host_id),
      monitor: monitor,
      pool: Keyword.fetch!(opts, :pool),
      pool_ref: nil,
      agent: Keyword.get(opts, :agent),
      clock: Keyword.get(opts, :clock, Clock.system()),
      interval: Keyword.get(opts, :interval, @default_interval_ms),
      self_fence_timeout: Keyword.get(opts, :self_fence_timeout, @default_self_fence_timeout_ms),
      control_plane: control_plane,
      # The clock starts now: a host with no reply yet is due at self_fence_timeout.
      last_reply: Clock.now_ms(Keyword.get(opts, :clock, Clock.system())),
      fenced: false
    }

    # Only a host on another node than the control plane's watches the connection.
    if control_plane != node() and Node.alive?(), do: :net_kernel.monitor_nodes(true)

    {:ok, arm(s)}
  end

  # Every message, a resume included, first checks whether the fence is due: a
  # resumed host that is due stops before any other step (HostResumesStopped).
  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{pool_ref: ref} = s),
    do: {:stop, :normal, s}

  def handle_info(message, s) do
    s = fence_if_due(s)
    if s.fenced, do: {:noreply, s}, else: handle(message, s)
  end

  defp handle(:beat, s) do
    case watch(s) do
      {:ok, s} ->
        # Armed before the cast: the beat's timer is pending before the monitor hears it.
        s = arm(s)
        Monitor.heartbeat(s.monitor, s.host_id, Clock.now_ms(s.clock), self())
        {:noreply, s}

      :gone ->
        {:stop, :normal, s}
    end
  end

  # The reply counts from the send time of the heartbeat it answers (D-112 (1)).
  defp handle({:heartbeat_ack, sent_at}, s),
    do: {:noreply, %{s | last_reply: max(s.last_reply, sent_at)}}

  defp handle({:nodedown, node}, %{control_plane: node} = s),
    do: {:noreply, fence(s, "control plane lost")}

  defp handle({:nodedown, _other}, s), do: {:noreply, s}
  defp handle(:resumed, s), do: {:noreply, s}
  defp handle(_message, s), do: {:noreply, s}

  # Fencing ---------------------------------------------------------------------

  defp fence_if_due(%{fenced: false} = s) do
    if Clock.now_ms(s.clock) - s.last_reply >= s.self_fence_timeout,
      do: fence(s, "no reply"),
      else: s
  end

  defp fence_if_due(s), do: s

  defp fence(s, reason) do
    Logger.warning("host #{s.host_id} fences itself: #{reason}")
    if s.agent, do: Agent.fence_ordered(s.agent, s.host_id)
    %{s | fenced: true}
  end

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

  defp monitor_node(pid) when is_pid(pid), do: node(pid)
  defp monitor_node({_name, node}), do: node
  defp monitor_node(_name), do: node()

  defp arm(s) do
    Clock.send_after(s.clock, self(), :beat, s.interval)
    s
  end
end
