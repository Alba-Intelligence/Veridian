defmodule Veridian.Host.Supervisor do
  @moduledoc """
  The supervisor of one host incarnation: join, heartbeat and worker pool, under
  `:rest_for_one` (specs 07b, D-045, D-102).

  Start order. The join announces the host (joining, then ready) before the
  heartbeat and the pool start, so the host is serving before its first spawn.
  The heartbeat starts before the pool, so the monitor hears the host from the
  start.

  Restarts. The host id is fixed for the life of this supervisor, and nothing
  here restarts a host under a new id:

    * the join is `:temporary` and runs once;
    * the pool is `:temporary`, so its workers are never replaced under the same
      host id by this supervisor (refs are never reused);
    * the heartbeat is `:transient`. When it stops normally (its pool is gone) it
      is not restarted. A crash of the heartbeat takes down the pool after it, as
      `:rest_for_one` says.

  A fence stops the pool normally; the heartbeat then stops, and the supervisor
  has no children left. A fenced host rejoins by starting a new supervisor with a
  new host id.

  Options: `:host_id`, `:monitor`, `:pool_name`, `:port_opts` (the pool's Port
  options) and `:max_workers`, all required; `:clock` and `:heartbeat_interval`.
  """

  use Supervisor

  alias Veridian.Clock
  alias Veridian.Host.{Heartbeat, MemoryWatch, Monitor, Pool}
  alias Veridian.Worker.{Config, LogDir}

  @doc """
  Starts the host supervisor. The options are described in the moduledoc. At start the
  worker stderr directory is prepared and swept (`Veridian.Worker.LogDir`); when it is
  refused, the error is logged and `{:error, reason}` is returned, so the host does
  not start.
  """
  def start_link(opts) do
    port_opts = Keyword.fetch!(opts, :port_opts)

    log_dir =
      Config.fetch!(Keyword.take(port_opts, [:julia_project, :build, :result_dir, :log_dir])).log_dir

    case LogDir.prepare(log_dir) do
      {:ok, _} -> Supervisor.start_link(__MODULE__, Keyword.put(opts, :log_dir, log_dir))
      {:error, reason} -> {:error, reason}
    end
  end

  @impl true
  def init(opts) do
    host_id = Keyword.fetch!(opts, :host_id)
    monitor = Keyword.fetch!(opts, :monitor)
    pool_name = Keyword.fetch!(opts, :pool_name)
    log_dir = Keyword.fetch!(opts, :log_dir)
    clock = Keyword.get(opts, :clock, Clock.system())

    heartbeat_opts = [
      host_id: host_id,
      monitor: monitor,
      pool: pool_name,
      clock: clock,
      interval: Keyword.get(opts, :heartbeat_interval, 1_000),
      agent: Keyword.get(opts, :agent),
      self_fence_timeout: Keyword.get(opts, :self_fence_timeout, 3_000)
    ]

    pool_opts = [
      name: pool_name,
      host_id: host_id,
      max_workers: Keyword.fetch!(opts, :max_workers),
      port_opts: Keyword.fetch!(opts, :port_opts),
      registry: Keyword.get(opts, :registry, Veridian.Worker.Registry),
      supervisor: Keyword.get(opts, :supervisor, Veridian.Worker.Supervisor),
      monitor: monitor,
      clock: clock
    ]

    children = [
      %{id: :join, start: {__MODULE__, :join, [monitor, host_id]}, restart: :temporary},
      Supervisor.child_spec({Heartbeat, heartbeat_opts}, id: :heartbeat, restart: :transient),
      Supervisor.child_spec({Pool, pool_opts}, id: :pool, restart: :temporary),
      # After the pool: it stops with the pool (normally), so it is not restarted.
      Supervisor.child_spec(
        {MemoryWatch, [pool: pool_name, log_dir: log_dir, clock: clock]},
        id: :memory_watch,
        restart: :transient
      )
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  @doc false
  # Announces the host to the monitor. Returns :ignore, so the join is no process.
  # The casts come from this supervisor's process, before the heartbeat and the
  # pool start, so they reach the monitor before any spawn of this host.
  def join(monitor, host_id) do
    Monitor.host_joined(monitor, host_id)
    Monitor.host_ready(monitor, host_id)
    :ignore
  end
end
