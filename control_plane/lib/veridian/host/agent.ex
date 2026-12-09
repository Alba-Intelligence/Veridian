defmodule Veridian.Host.Agent do
  @moduledoc """
  The local host: owns one `Veridian.Host.Supervisor` and replaces it when it is
  fenced or lost (specs 07b LostHostFenced, HostLost; D-102 (c)).

  A fence arrives as `fence_ordered/2`, cast by the monitor's `:on_fence`, so the
  monitor never waits on the agent. The fence carries a host id and is acted on
  only when it is the current incarnation's id; a fence for any other id, or a
  second fence for the same id, does nothing. On a current fence the agent:

    1. fences the pool (its workers are stopped with zero grace),
    2. waits for the old pool's `:DOWN`, so the old and new pools never run at
       once and `max_workers` is never exceeded,
    3. stops the old supervisor,
    4. starts a new `Veridian.Host.Supervisor` with a fresh incarnation id, which
       joins the monitor as a new host.

  A pool that stops for any other reason leaves its supervisor with no children
  (the heartbeat and memory watch stop with the pool). That is logged as an alert,
  and the host is replaced the same way. A supervisor that exits is replaced too.

  Options:

    * `:monitor` (required): the monitor, as a pid or name.
    * `:max_workers` (required) and `:port_opts` (required): as for the pool.
      `:port_opts` includes the `:dispatcher`.
    * `:pool_name`: the registered name of the pool (default `Veridian.Host.Pool`).
    * `:registry`, `:supervisor`: the worker registry and DynamicSupervisor.
    * `:clock` and `:heartbeat_interval`: as for the host supervisor.
    * `:self_fence_timeout` (default 3000 ms): a host with no heartbeat reply for
      this long fences itself (the heartbeat orders the fence to this agent).
    * `:name`: a registered name for the agent.
  """

  use GenServer

  require Logger

  alias Veridian.Clock
  alias Veridian.Host.Pool
  alias Veridian.Host.Supervisor, as: HostSupervisor

  # Bound on the wait for the old pool's :DOWN after a fence. Past it the pool is
  # killed (it is this agent's own process), so the wait always ends.
  @pool_down_wait_ms 10_000

  # API -------------------------------------------------------------------------

  @doc "Starts the agent. The options are described in the moduledoc."
  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name)
    GenServer.start_link(__MODULE__, opts, if(name, do: [name: name], else: []))
  end

  @doc """
  The monitor orders a fence of `host_id`. Cast, so the caller never waits. Acted
  on only when `host_id` is the current host id.
  """
  def fence_ordered(agent \\ __MODULE__, host_id), do: GenServer.cast(agent, {:fence, host_id})

  @doc "The current host id."
  def host_id(agent \\ __MODULE__), do: GenServer.call(agent, :host_id)

  # Server ----------------------------------------------------------------------

  @impl true
  def init(opts) do
    # Trapping exits: the supervisor's EXIT is a message, not a crash of the agent.
    Process.flag(:trap_exit, true)

    s = %{
      monitor: Keyword.fetch!(opts, :monitor),
      max_workers: Keyword.fetch!(opts, :max_workers),
      port_opts: Keyword.fetch!(opts, :port_opts),
      pool_name: Keyword.get(opts, :pool_name, Veridian.Host.Pool),
      registry: Keyword.get(opts, :registry, Veridian.Worker.Registry),
      supervisor: Keyword.get(opts, :supervisor, Veridian.Worker.Supervisor),
      clock: Keyword.get(opts, :clock, Clock.system()),
      heartbeat_interval: Keyword.get(opts, :heartbeat_interval, 1_000),
      self_fence_timeout: Keyword.get(opts, :self_fence_timeout, 3_000),
      host_id: nil,
      sup: nil,
      pool_pid: nil,
      pool_ref: nil
    }

    case start_host(s) do
      {:ok, s} -> {:ok, s}
      {:error, reason} -> {:stop, {:host_start_failed, reason}}
    end
  end

  @impl true
  def handle_call(:host_id, _from, s), do: {:reply, s.host_id, s}

  @impl true
  def handle_cast({:fence, host_id}, %{host_id: host_id} = s) do
    Logger.warning("host #{host_id} fenced: fencing its pool and joining as a new host")
    s = fence_pool(s)
    {:noreply, replace(s)}
  end

  def handle_cast({:fence, host_id}, s) do
    Logger.info("fence for host #{host_id} ignored: current host is #{s.host_id}")
    {:noreply, s}
  end

  @impl true
  # The pool stopped without a fence: the supervisor has no children left.
  def handle_info({:DOWN, ref, :process, _pid, reason}, %{pool_ref: ref} = s) do
    Logger.error(
      "host #{s.host_id} alert: pool stopped (#{inspect(reason)}) without a fence, " <>
        "so the host has no children; replacing the host"
    )

    {:noreply, replace(%{s | pool_ref: nil})}
  end

  # The supervisor exited on its own: the host is replaced as well.
  def handle_info({:EXIT, sup, reason}, %{sup: sup} = s) do
    Logger.error(
      "host #{s.host_id} alert: supervisor exited (#{inspect(reason)}); replacing the host"
    )

    s = await_pool_down(s)
    {:noreply, replace(s)}
  end

  def handle_info(_message, s), do: {:noreply, s}

  # Replacing ------------------------------------------------------------------

  # Fences the pool and waits for its :DOWN. A pool already gone (the call exits)
  # is fine; the wait then returns at once.
  defp fence_pool(s) do
    try do
      Pool.fence(s.pool_name)
    catch
      :exit, _ -> :ok
    end

    await_pool_down(s)
  end

  defp await_pool_down(%{pool_ref: nil} = s), do: s

  defp await_pool_down(%{pool_ref: ref, pool_pid: pid} = s) do
    receive do
      {:DOWN, ^ref, :process, _, _} -> %{s | pool_ref: nil}
    after
      @pool_down_wait_ms ->
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^ref, :process, _, _} -> %{s | pool_ref: nil}
        end
    end
  end

  # Stops the old supervisor (its heartbeat and memory watch go with it) and starts
  # a new incarnation. Its :EXIT, arriving later, does not match the new supervisor.
  defp replace(s) do
    stop_sup(s.sup)

    case start_host(s) do
      {:ok, new} ->
        Logger.warning("host #{s.host_id} replaced by host #{new.host_id}")
        new

      {:error, reason} ->
        Logger.error("host replacement failed: #{inspect(reason)}; the agent stops")
        exit({:host_start_failed, reason})
    end
  end

  defp stop_sup(sup) do
    try do
      Supervisor.stop(sup, :normal)
    catch
      :exit, _ -> :ok
    end
  end

  defp start_host(s) do
    host_id = new_host_id()

    opts = [
      host_id: host_id,
      monitor: s.monitor,
      pool_name: s.pool_name,
      max_workers: s.max_workers,
      port_opts: s.port_opts,
      registry: s.registry,
      supervisor: s.supervisor,
      clock: s.clock,
      heartbeat_interval: s.heartbeat_interval,
      # The heartbeat orders a self-fence to this agent (D-112 (3)).
      agent: self(),
      self_fence_timeout: s.self_fence_timeout
    ]

    case HostSupervisor.start_link(opts) do
      {:ok, sup} ->
        pool_pid = Process.whereis(s.pool_name)

        {:ok,
         %{
           s
           | host_id: host_id,
             sup: sup,
             pool_pid: pool_pid,
             pool_ref: Process.monitor(pool_pid)
         }}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # The node name plus an incarnation id that is unique per start, so a new host
  # never reuses an id the monitor may still remember as gone.
  defp new_host_id do
    "#{node()}/#{System.system_time(:nanosecond)}-#{System.unique_integer([:positive])}"
  end
end
