defmodule Veridian.Host.Monitor do
  @moduledoc """
  The control plane's view of the compute hosts: presence and heartbeats (specs
  07b HostHeartbeatReceived, HostSilent, HostLost, LostHostFenced; D-045, D-102).

  Hosts report by cast: `host_joined/2`, `host_ready/2`, `heartbeat/2`, and the
  pool's `{:worker_spawned, host_id, ref}`. Every `:heartbeat_interval` the
  monitor checks the hosts. A host silent for `:heartbeat_timeout` is lost: it
  becomes `gone`, the dispatcher is told the host is lost by its id
  (`Dispatcher.workers_lost/4`; the dispatcher finds the host's own workers), and
  it is fenced. The monitor keeps no worker refs.

  A message from a host that is already gone never brings it back: it is fenced
  again. A host that rejoins does so under a new host id.

  Gone hosts survive a restart of the monitor. They are kept in the ETS table
  `:gone` (`{host_id, last_seen_ms}`, `:set`, `:public`). A caller that restarts
  the monitor passes a table owned by a process that outlives it. A gone host
  unseen for `:gone_retention_ms` is forgotten. A fenced host stops its heartbeat,
  so nothing is heard from it after the fence has taken effect.

  A check that runs late (its heartbeats were queued behind it) declares nothing:
  silence is judged only at a check that ran on time.

  Grace after a start (D-116, spec 07d PreviousRunGraceEnds): the monitor arms a
  timer at start. When it ends, each place of the previous run that no host of this
  run has been heard from is declared gone, reason "previous run", counting
  nothing, and no fence is ordered (the host cannot be reached). The places come
  from `:previous_run_places`; the durable allocation records that would supply
  them are not built yet (WP8), so until then the default supplies none.

  The monitor only casts to the dispatcher (spec WorkerLinkNeverBlocks).

  Options:

    * `:dispatcher` (required): the dispatcher server.
    * `:on_fence`: a function of the host id, called to order the fence. It runs
      inside the monitor, so it must not call the monitor or block. The default logs.
    * `:clock`: a `Veridian.Clock` (default the system clock).
    * `:heartbeat_interval` (default 1000 ms) and `:heartbeat_timeout` (default
      5000 ms).
    * `:gone`: the ETS table of gone hosts (default: a table this monitor owns).
    * `:gone_retention_ms` (default 3600000 ms).
    * `:previous_run_grace_ms` (default 30000 ms): the grace after the start (D-116).
    * `:previous_run_places`: a function returning the host ids that hold places of
      the previous run (default: none).
    * `:watch_nodes` (default false): subscribe to node connections
      (`:net_kernel.monitor_nodes/1`). A host whose node disconnects is lost at once,
      with the reason "host disconnected" (WP4). Needs a distributed node.
    * `:name`: a registered name for the monitor.
  """

  use GenServer

  require Logger

  alias Veridian.Clock
  alias Veridian.Dispatcher

  @default_interval_ms 1_000
  @default_timeout_ms 5_000
  @default_gone_retention_ms 3_600_000
  @default_previous_run_grace_ms 30_000

  # API -------------------------------------------------------------------------

  @doc "Starts the monitor. The options are described in the moduledoc."
  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name)
    GenServer.start_link(__MODULE__, opts, if(name, do: [name: name], else: []))
  end

  @doc "Host `host_id` has joined: it is joining until it is ready."
  def host_joined(monitor, host_id), do: GenServer.cast(monitor, {:host_joined, host_id})

  @doc "Host `host_id` is ready: it is serving."
  def host_ready(monitor, host_id), do: GenServer.cast(monitor, {:host_ready, host_id})

  @doc "Host `host_id` is alive (no reply is sent)."
  def heartbeat(monitor, host_id), do: GenServer.cast(monitor, {:heartbeat, host_id})

  @doc """
  Host `host_id` is alive; its heartbeat was sent at `sent_at` on its clock. A
  live host is answered with `{:heartbeat_ack, sent_at}` sent to `from` (a pid,
  possibly on another node). A gone host, or one this run never joined, is sent a
  fence order instead and no reply.
  """
  def heartbeat(monitor, host_id, sent_at, from),
    do: GenServer.cast(monitor, {:heartbeat, host_id, sent_at, from})

  @doc "The hosts, as `%{host_id => %{presence, last_heartbeat}}`."
  def snapshot(monitor), do: GenServer.call(monitor, :snapshot)

  # Server ----------------------------------------------------------------------

  @impl true
  def init(opts) do
    gone =
      Keyword.get_lazy(opts, :gone, fn ->
        :ets.new(:veridian_host_monitor_gone, [:set, :public])
      end)

    hosts =
      for {id, seen} <- :ets.tab2list(gone),
          into: %{},
          do: {id, %{presence: :gone, last_heartbeat: seen}}

    s = %{
      dispatcher: Keyword.fetch!(opts, :dispatcher),
      clock: Keyword.get(opts, :clock, Clock.system()),
      on_fence: Keyword.get(opts, :on_fence, &default_fence/1),
      interval: Keyword.get(opts, :heartbeat_interval, @default_interval_ms),
      timeout: Keyword.get(opts, :heartbeat_timeout, @default_timeout_ms),
      gone_retention_ms: Keyword.get(opts, :gone_retention_ms, @default_gone_retention_ms),
      gone: gone,
      hosts: hosts,
      grace_ms: Keyword.get(opts, :previous_run_grace_ms, @default_previous_run_grace_ms),
      previous_run_places: Keyword.get(opts, :previous_run_places, fn -> [] end)
    }

    # A host's connection to the control plane dropping is host down at once
    # (spec HostDisconnected, D-111 (4)). Only the control plane watches nodes.
    if Keyword.get(opts, :watch_nodes, false), do: :net_kernel.monitor_nodes(true)

    {:ok, s |> arm_check() |> arm_grace()}
  end

  @impl true
  def handle_call(:snapshot, _from, s), do: {:reply, s.hosts, s}

  @impl true
  def handle_cast({:host_joined, id}, s) do
    case s.hosts do
      %{^id => %{presence: :gone}} -> {:noreply, fence(s, id)}
      %{^id => _} -> {:noreply, s}
      _ -> {:noreply, put(s, id, %{presence: :joining, last_heartbeat: now(s)})}
    end
  end

  def handle_cast({:host_ready, id}, s) do
    case s.hosts do
      %{^id => %{presence: :joining} = h} ->
        {:noreply, put(s, id, %{h | presence: :serving, last_heartbeat: now(s)})}

      %{^id => %{presence: :gone}} ->
        {:noreply, fence(s, id)}

      _ ->
        {:noreply, s}
    end
  end

  def handle_cast({:heartbeat, id}, s), do: {:noreply, beat(s, id, nil, nil)}

  def handle_cast({:heartbeat, id, sent_at, from}, s), do: {:noreply, beat(s, id, sent_at, from)}

  def handle_cast({:worker_spawned, id, _ref}, s) do
    case s.hosts do
      %{^id => %{presence: :gone}} -> {:noreply, fence(s, id)}
      _ -> {:noreply, s}
    end
  end

  @impl true
  def handle_info({:check, due}, s) do
    now = now(s)
    s = prune(s, now)

    # A check that ran late had its heartbeats queued behind it: it judges nothing.
    s = if now - due > div(s.interval, 2), do: s, else: judge(s, now)
    {:noreply, arm_check(s)}
  end

  def handle_info(:grace_end, s), do: {:noreply, end_grace(s)}

  # The connection to a host's node dropped: every host on that node is lost now.
  # Host ids start with their node name (Veridian.Host.Agent).
  def handle_info({:nodedown, node}, s) do
    prefix = "#{node}/"

    dropped =
      for {id, %{presence: presence}} <- s.hosts,
          presence != :gone,
          String.starts_with?(id, prefix),
          do: id

    {:noreply, Enum.reduce(Enum.sort(dropped), s, &lose(&1, "host disconnected", &2))}
  end

  def handle_info(_message, s), do: {:noreply, s}

  # Losing and fencing ----------------------------------------------------------

  # A live host is answered; a gone host is fenced again. A host this run never
  # joined is a host of a previous control-plane run (PreviousRunHostsGone): it is
  # gone at once, with no attempt counted, and no clock is started for it.
  defp beat(s, id, sent_at, from) do
    case s.hosts do
      %{^id => %{presence: :gone}} ->
        fence(s, id)

      %{^id => h} ->
        if from, do: send(from, {:heartbeat_ack, sent_at})
        put(s, id, %{h | last_heartbeat: now(s)})

      _ ->
        fence(s, id, "previous run")
    end
  end

  defp judge(s, now) do
    silent =
      for {id, h} <- s.hosts,
          h.presence != :gone,
          h.last_heartbeat + s.timeout <= now,
          do: id

    Enum.reduce(Enum.sort(silent), s, &lose(&1, "heartbeat lost", &2))
  end

  defp lose(id, reason, s) do
    Logger.warning("host #{id} lost: #{reason}")
    fence(s, id, reason)
  end

  # Records `id` as gone, tells the dispatcher its host is lost, and orders the
  # fence. Called again for every later message from a gone host (as a heartbeat loss).
  defp fence(s, id, reason \\ "heartbeat lost") do
    now = now(s)
    :ets.insert(s.gone, {id, now})
    # The first reason is kept: a later message from a gone host does not change it.
    left = get_in(s.hosts, [id, :left]) || reason
    s = put(s, id, %{presence: :gone, last_heartbeat: now, left: left})
    Dispatcher.workers_lost(s.dispatcher, id, [], reason)
    s.on_fence.(id)
    s
  end

  # D-116: the grace has ended. Each place of the previous run that no host of this
  # run has been heard from is declared gone: no count, no work item touched, and no
  # fence (the host cannot be reached; its lost connection fences it, 07b). A place
  # already on record (gone, or joined in this run) is left alone.
  defp end_grace(s) do
    now = now(s)

    places =
      s.previous_run_places.()
      |> Enum.uniq()
      |> Enum.reject(&Map.has_key?(s.hosts, &1))

    Enum.reduce(places, s, fn id, acc ->
      Logger.warning("host #{id} gone: previous run")
      :ets.insert(acc.gone, {id, now})
      put(acc, id, %{presence: :gone, last_heartbeat: now, left: "previous run"})
    end)
  end

  # Forgets gone hosts unseen for the retention time.
  defp prune(s, now) do
    expired =
      for {id, %{presence: :gone, last_heartbeat: seen}} <- s.hosts,
          now - seen >= s.gone_retention_ms,
          do: id

    Enum.each(expired, &:ets.delete(s.gone, &1))
    %{s | hosts: Map.drop(s.hosts, expired)}
  end

  # Helpers ---------------------------------------------------------------------

  defp put(s, id, host), do: %{s | hosts: Map.put(s.hosts, id, host)}

  defp now(s), do: Clock.now_ms(s.clock)

  defp arm_check(s) do
    now = now(s)
    Clock.send_after(s.clock, self(), {:check, now + s.interval}, s.interval)
    s
  end

  defp arm_grace(s) do
    Clock.send_after(s.clock, self(), :grace_end, s.grace_ms)
    s
  end

  defp default_fence(id), do: Logger.warning("host #{id} fenced")
end
