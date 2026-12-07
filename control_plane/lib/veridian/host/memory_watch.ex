defmodule Veridian.Host.MemoryWatch do
  @moduledoc """
  The memory watch of one host (specs 07d MemoryLimitExceeded; D-102, worker-wire.md
  sections 8 and 11). Every `interval_ms` it samples each live worker of this host:

    * resident memory (`Veridian.Worker.Rss`): a worker over `limit_mb` is killed,
      idle or busy, through `Veridian.Worker.Port.kill_for/2` with the reason
      "memory limit". That is a cast, so the exit is reported once by the Port's own
      failure path and the watch never waits for a Port;
    * stderr file: over `stderr_max_bytes` it is cut to its last `stderr_keep_bytes`
      (`Veridian.Worker.StderrLog.bound/3`).

  Only the OS pid lookup is a call to the Port, bounded to 200 ms and cached once it
  answers, so a stuck Port costs one bounded wait and never blocks the others.

  The watch stops normally when its pool stops (a fence, or the host going down), so
  the host supervisor does not restart it.

  Options:

    * `:pool` (optional): the pool, pid or name. Its workers are the default lister's,
      and the watch stops when the pool stops.
    * `:log_dir` (required): the workers' stderr directory.
    * `:clock`: a `Veridian.Clock` (default the system clock).
    * `:limit_mb`, `:interval_ms`, `:stderr_max_bytes`, `:stderr_keep_bytes`: default
      from `Veridian.Worker.Config`.
    * `:lister` (test): a function of no arguments returning `[%{ref:, pid:}]`.
    * `:os_pid` (test): a function of a Port pid returning its OS pid or `nil`.
    * `:reader` (test): a function of an OS pid returning its RSS in MB or `nil`.
  """

  use GenServer

  require Logger

  alias Veridian.Clock
  alias Veridian.Host.Pool
  alias Veridian.Worker.{Config, Port, Rss, StderrLog}

  @os_pid_timeout_ms 200

  @doc "Starts the watch. The options are described in the moduledoc."
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    pool = Keyword.get(opts, :pool)
    worker_env = Application.get_env(:veridian, :worker, [])

    s = %{
      clock: Keyword.get(opts, :clock, Clock.system()),
      pool_ref: if(pool, do: Process.monitor(pool)),
      lister: Keyword.get_lazy(opts, :lister, fn -> default_lister(pool) end),
      os_pid: Keyword.get(opts, :os_pid, &default_os_pid/1),
      reader: Keyword.get(opts, :reader, &Rss.read/1),
      log_dir: Keyword.fetch!(opts, :log_dir),
      limit_mb: Keyword.get_lazy(opts, :limit_mb, fn -> Config.memory_limit_mb(worker_env) end),
      interval_ms:
        Keyword.get_lazy(opts, :interval_ms, fn ->
          Config.memory_sample_interval_ms(worker_env)
        end),
      stderr_max:
        Keyword.get_lazy(opts, :stderr_max_bytes, fn -> Config.stderr_max_bytes(worker_env) end),
      stderr_keep:
        Keyword.get_lazy(opts, :stderr_keep_bytes, fn -> Config.stderr_keep_bytes(worker_env) end),
      os_pids: %{},
      killed: %{}
    }

    {:ok, arm(s)}
  end

  @impl true
  def handle_info(:sample, s) do
    workers = s.lister.()
    s = Enum.reduce(workers, s, &sample/2)
    {:noreply, s |> prune(workers) |> arm()}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{pool_ref: ref} = s),
    do: {:stop, :normal, s}

  def handle_info(_message, s), do: {:noreply, s}

  # Sampling --------------------------------------------------------------------

  defp sample(%{ref: ref, pid: pid}, s) do
    bound_stderr(ref, s)

    with {os_pid, s} when is_integer(os_pid) <- os_pid_of(pid, s),
         mb when is_integer(mb) <- s.reader.(os_pid) do
      check_limit(pid, ref, mb, s)
    else
      _ -> s
    end
  end

  defp check_limit(pid, ref, mb, s) do
    cond do
      mb <= s.limit_mb ->
        s

      Map.has_key?(s.killed, pid) ->
        s

      true ->
        Logger.warning(
          "worker #{inspect(ref)} is over the memory limit (#{mb} MB > #{s.limit_mb} MB): killed"
        )

        Port.kill_for(pid, "memory limit")
        %{s | killed: Map.put(s.killed, pid, true)}
    end
  end

  defp bound_stderr(ref, s) do
    StderrLog.bound(StderrLog.path(s.log_dir, ref), s.stderr_max, s.stderr_keep)
  end

  # The OS pid is looked up once and cached, so a worker costs the bounded call at
  # most once. A nil answer is not cached: the worker may not have started yet.
  defp os_pid_of(pid, s) do
    case Map.fetch(s.os_pids, pid) do
      {:ok, os_pid} ->
        {os_pid, s}

      :error ->
        case s.os_pid.(pid) do
          nil -> {nil, s}
          os_pid -> {os_pid, %{s | os_pids: Map.put(s.os_pids, pid, os_pid)}}
        end
    end
  end

  # Forgets the workers that are gone, so the caches stay the size of the live set.
  defp prune(s, workers) do
    live = Enum.map(workers, & &1.pid)

    %{s | os_pids: Map.take(s.os_pids, live), killed: Map.take(s.killed, live)}
  end

  # Timers ----------------------------------------------------------------------

  defp arm(s) do
    _ = Clock.send_after(s.clock, self(), :sample, s.interval_ms)
    s
  end

  # Defaults --------------------------------------------------------------------

  defp default_lister(nil), do: fn -> [] end

  defp default_lister(pool) do
    fn ->
      try do
        Pool.workers(pool)
      catch
        :exit, _ -> []
      end
    end
  end

  defp default_os_pid(pid), do: Port.os_pid(pid, @os_pid_timeout_ms)
end
