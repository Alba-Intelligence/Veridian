defmodule Veridian.Application do
  @moduledoc """
  The application's children.

  With `config :veridian, :control_plane, start_group: true` and a configured Repo,
  the control plane starts, in order: the Repo, the worker group (the Dispatcher
  `Veridian.Dispatcher`, then the worker registry and DynamicSupervisor), the host
  monitor, and the local host agent (`Veridian.Host.Agent`). Otherwise only the Repo
  (when configured) and the worker registry and DynamicSupervisor start, as before.

  The control plane settings, all optional:

    * `:start_group` (default false).
    * `:max_workers` (default 4): workers on the local host.
    * `:heartbeat_interval` (default 1000 ms) and `:heartbeat_timeout` (default
      5000 ms): the host's heartbeat and the monitor's silence test.
    * `:worker_command`: extra Port options (keyword), for example a launch command
      for tests. Default none: the Port launches Julia from `:veridian, :worker`.

  The memory limit, the stderr log directory and the worker settings are read from
  `:veridian, :worker` as before.

  A host node (no control plane group) joins the control plane by libcluster when
  `:veridian, :cluster` is set (`Veridian.Cluster`). The control plane's monitor
  watches node connections, so a host whose connection drops is lost at once.
  """
  use Application

  alias Veridian.Dispatcher
  alias Veridian.Host.{Agent, Monitor}
  alias Veridian.Worker.{Group, PortTransport}

  @impl true
  def start(_type, _args) do
    # Only the test environment has a database configured so far; starting the
    # Repo without one would crash `iex -S mix` in dev.
    repo = if Application.get_env(:veridian, Veridian.Repo), do: [Veridian.Repo], else: []
    control = Application.get_env(:veridian, :control_plane, [])

    children =
      if Keyword.get(control, :start_group, false) and repo != [] do
        repo ++ control_plane_children(control)
      else
        # The Dispatcher is not started here. The worker processes (Veridian.Worker.Port)
        # are registered in the Registry and run under the DynamicSupervisor.
        repo ++ worker_children() ++ Veridian.Cluster.children()
      end

    Supervisor.start_link(children, strategy: :one_for_one, name: Veridian.Supervisor)
  end

  defp worker_children do
    [
      {Registry, keys: :unique, name: Veridian.Worker.Registry},
      {DynamicSupervisor, strategy: :one_for_one, name: Veridian.Worker.Supervisor}
    ]
  end

  defp control_plane_children(control) do
    interval = Keyword.get(control, :heartbeat_interval, 1_000)
    worker_command = Keyword.get(control, :worker_command, [])
    # Lost host ids must outlive the monitor: the application's start process owns
    # the table, so a restarted monitor still fences them.
    gone = :ets.new(:veridian_host_gone, [:set, :public])
    # The pids of workers on host nodes, noted by their Ports (WP1).
    pids = :ets.new(:veridian_worker_pids, [:set, :public, read_concurrency: true])

    [
      {Group,
       dispatcher: [
         name: Dispatcher,
         recover: true,
         transport: {PortTransport, %{registry: Veridian.Worker.Registry, pids: pids}}
       ]},
      {Monitor,
       name: Monitor,
       dispatcher: Dispatcher,
       gone: gone,
       watch_nodes: true,
       heartbeat_interval: interval,
       heartbeat_timeout: Keyword.get(control, :heartbeat_timeout, 5_000),
       on_fence: fn host_id -> Agent.fence_ordered(Agent, host_id) end},
      {Agent,
       name: Agent,
       monitor: Monitor,
       max_workers: Keyword.get(control, :max_workers, 4),
       heartbeat_interval: interval,
       port_opts: [dispatcher: Dispatcher] ++ worker_command}
    ]
  end
end
