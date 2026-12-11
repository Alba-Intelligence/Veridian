defmodule Veridian.Host.Pool do
  @moduledoc """
  The worker pool of one host: up to `max_workers` worker Ports
  (`Veridian.Worker.Port`), each replaced when it goes down.

  Options:

    * `:host_id` (required): the node name plus a fresh incarnation id. Worker
      refs are `"<host_id>/<n>"`, with `n` counting from 0 (the first worker is
      `"<host_id>/0"`) and never reused.
    * `:max_workers` (required).
    * `:port_opts` (required): the options of `Veridian.Worker.Port.start_link/1`
      without `:worker_ref`, `:registry` and `:host_id`, which the pool sets.
      Includes `:dispatcher`.
    * `:registry`, `:supervisor`: the worker registry and DynamicSupervisor
      (defaults `Veridian.Worker.Registry` and `Veridian.Worker.Supervisor`).
    * `:monitor` (optional): a pid or name. Before each spawn the pool casts
      `{:worker_spawned, host_id, ref}` to it.
    * `:clock`: a `Veridian.Clock` (default the system clock).
    * `:alert`: a function of one argument, called with
      `{:start_failures, host_id, 5}` when the fifth consecutive failed start
      happens. The default logs an error.

  ## Slots

  A slot is taken at the spawn and freed only at the Port's `:DOWN`. A Port stops
  only after its OS process has exited, so the pool never has more than
  `max_workers` live Ports, even while a killed worker is still dying.

  ## Crash loop

  A worker that goes down within the start timeout of its spawn, or that the start
  timeout kills (its Port stops with `{:shutdown, :start_timeout}`), is a failed start,
  and so is a spawn that returns an error. The next spawn waits 1 s after the first
  failure, doubling with each further failure up to 60 s. A worker that survives
  the start timeout resets the backoff. The start timeout is
  `:worker_start_timeout_ms` of `:port_opts`, or the Port's default.

  ## Fence

  `fence/1` stops every Port with zero grace (its OS process is killed at once),
  spawns nothing more, and exits normally. The pool is `restart: :temporary`, so a
  supervisor does not restart it.
  """

  use GenServer, restart: :temporary

  require Logger

  alias Veridian.Clock
  alias Veridian.Worker.Port, as: WorkerPort

  @base_backoff_ms 1_000
  @max_backoff_ms 60_000
  @alert_after 5
  @default_start_timeout_ms 120_000

  # API -------------------------------------------------------------------------

  @doc "Starts the pool. The options are described in the moduledoc."
  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name)
    GenServer.start_link(__MODULE__, opts, if(name, do: [name: name], else: []))
  end

  @doc "The pool's live count, worker refs and failure state."
  def status(pool), do: GenServer.call(pool, :status)

  @doc """
  The live workers, as `[%{ref: worker_ref, pid: port_pid}]`. The pool answers from its
  own state, so the call never reaches a Port.
  """
  @spec workers(pid() | atom()) :: [%{ref: String.t(), pid: pid()}]
  def workers(pool), do: GenServer.call(pool, :workers)

  @doc """
  Stops every worker with zero grace, spawns nothing more and exits normally.
  Answers `:ok` before the pool exits.
  """
  @spec fence(pid() | atom()) :: :ok
  def fence(pool), do: GenServer.call(pool, :fence)

  # Server ----------------------------------------------------------------------

  @impl true
  def init(opts) do
    # Trapping exits makes a supervisor's shutdown run terminate/2, which stops the workers.
    Process.flag(:trap_exit, true)
    port_opts = Keyword.fetch!(opts, :port_opts)
    clock = Keyword.get(opts, :clock, Clock.system())

    state = %{
      host_id: Keyword.fetch!(opts, :host_id),
      max_workers: Keyword.fetch!(opts, :max_workers),
      port_opts: port_opts,
      registry: Keyword.get(opts, :registry, Veridian.Worker.Registry),
      supervisor: Keyword.get(opts, :supervisor, Veridian.Worker.Supervisor),
      monitor: Keyword.get(opts, :monitor),
      clock: clock,
      alert: Keyword.get(opts, :alert, &default_alert/1),
      start_timeout_ms: start_timeout_ms(port_opts),
      workers: %{},
      seq: 0,
      failures: 0,
      # Monotonic time can be negative, so the first spawn is due now, not at 0.
      not_before: Clock.now_ms(clock),
      timer: nil
    }

    {:ok, fill(state)}
  end

  @impl true
  def handle_call(:status, _from, s) do
    reply = %{
      host_id: s.host_id,
      max_workers: s.max_workers,
      live: map_size(s.workers),
      refs: s.workers |> Map.values() |> Enum.map(& &1.ref) |> Enum.sort(),
      failures: s.failures,
      not_before: s.not_before
    }

    {:reply, reply, s}
  end

  def handle_call(:workers, _from, s) do
    workers = for %{ref: ref, pid: pid} <- Map.values(s.workers), do: %{ref: ref, pid: pid}
    {:reply, workers, s}
  end

  def handle_call(:fence, _from, s) do
    s = cancel_timer(s)
    stop_workers(s)
    {:stop, :normal, :ok, %{s | workers: %{}, timer: nil}}
  end

  @impl true
  def handle_info({:DOWN, mref, :process, _pid, reason}, s) do
    case Map.pop(s.workers, mref) do
      {nil, _} ->
        {:noreply, s}

      {worker, workers} ->
        now = Clock.now_ms(s.clock)
        s = record_exit(%{s | workers: workers}, worker, now, reason)
        {:noreply, fill(s)}
    end
  end

  def handle_info(:fill, s), do: {:noreply, fill(%{s | timer: nil})}

  def handle_info(_message, s), do: {:noreply, s}

  @impl true
  def terminate(_reason, s), do: stop_workers(s)

  # Spawning --------------------------------------------------------------------

  # Spawns while there is a free slot and the backoff allows it. When the backoff
  # does not allow it yet, a timer brings the pool back here at the deadline.
  defp fill(s) do
    now = Clock.now_ms(s.clock)

    cond do
      now < s.not_before -> arm_timer(s, s.not_before - now)
      map_size(s.workers) >= s.max_workers -> s
      true -> s |> cancel_timer() |> spawn_one(now) |> fill()
    end
  end

  defp spawn_one(s, now) do
    # `seq` is the number of the next worker to start: the first worker is "host/0".
    n = s.seq
    ref = "#{s.host_id}/#{n}"
    s = %{s | seq: n + 1}

    if s.monitor, do: GenServer.cast(s.monitor, {:worker_spawned, s.host_id, ref})

    opts = Keyword.merge(s.port_opts, worker_ref: ref, registry: s.registry, host_id: s.host_id)

    case DynamicSupervisor.start_child(s.supervisor, WorkerPort.child_spec(opts)) do
      {:ok, pid} ->
        mref = Process.monitor(pid)
        worker = %{ref: ref, pid: pid, spawned_at: now}
        %{s | workers: Map.put(s.workers, mref, worker)}

      {:error, reason} ->
        Logger.error("pool #{s.host_id}: spawn of #{ref} failed: #{inspect(reason)}")
        failed_start(s, now)
    end
  end

  # Crash loop ------------------------------------------------------------------

  # A worker killed at its start timeout is a failed start, even though the kill comes
  # at that time: the Port stops with {:shutdown, :start_timeout} (see its stop reason).
  defp record_exit(s, worker, now, reason) do
    if reason != {:shutdown, :start_timeout} and now - worker.spawned_at >= s.start_timeout_ms do
      %{s | failures: 0, not_before: now}
    else
      Logger.warning("pool #{s.host_id}: #{worker.ref} died in its start (#{inspect(reason)})")
      failed_start(s, now)
    end
  end

  defp failed_start(s, now) do
    failures = s.failures + 1
    if failures == @alert_after, do: s.alert.({:start_failures, s.host_id, failures})
    %{s | failures: failures, not_before: now + backoff_ms(failures)}
  end

  defp backoff_ms(failures),
    do: min(@base_backoff_ms * Integer.pow(2, failures - 1), @max_backoff_ms)

  # Timers ----------------------------------------------------------------------

  defp arm_timer(%{timer: nil} = s, ms),
    do: %{s | timer: Clock.send_after(s.clock, self(), :fill, ms)}

  defp arm_timer(s, _ms), do: s

  defp cancel_timer(%{timer: nil} = s), do: s

  defp cancel_timer(%{timer: ref} = s) do
    :ok = Clock.cancel(s.clock, ref)
    %{s | timer: nil}
  end

  # Fence and exit --------------------------------------------------------------

  defp stop_workers(s) do
    Enum.each(s.workers, fn {_mref, %{pid: pid}} -> WorkerPort.stop(pid, "pool stopped", 0) end)
  end

  defp start_timeout_ms(port_opts) do
    Keyword.get_lazy(port_opts, :worker_start_timeout_ms, fn ->
      :veridian
      |> Application.get_env(:worker, [])
      |> Keyword.get(:ready_timeout_ms, @default_start_timeout_ms)
    end)
  end

  defp default_alert(event), do: Logger.error("pool alert: #{inspect(event)}")
end
