defmodule Veridian.Worker.Port do
  @moduledoc """
  One worker process, owned by one GenServer (docs/design/worker-wire.md, D-096).

  The GenServer opens the worker's Port with `{:packet, 4}` framing, decodes each
  frame with `Veridian.Worker.Wire` and forwards it to the Dispatcher. It is the
  only process that reads the worker's frames, so the reports of one worker reach
  the Dispatcher in the order the worker wrote them.

  ## Dispatcher and Port

  This process never calls the Dispatcher. `register_worker/3`, `worker_ready/2`
  and the reports are casts. The Dispatcher calls this process: `send_bundle/3`
  (5 s by default; a timeout is a send failure, answered `{:error, :timeout}`) and
  `stop/3`.

  ## Terminal events

  The first terminal event is reported as one `worker_exited/3`, and later events
  are ignored. The terminal events are a protocol error (including a second
  `ready`, or a frame with `v` other than 1), a build mismatch, a start timeout,
  and the exit status of the OS process. For the first four the OS process is
  killed (`kill -KILL`), and the GenServer stops once the exit status has arrived,
  so the OS process is reaped before this process stops. A worker that exits on its
  own is reported as `"exit n"`. A SIGKILL from outside is an exit status too.

  ## Stop, kill and orphans

  `stop/3` writes a `stop` frame. With a grace of 0 the OS process is killed at
  once; with a grace the kill is scheduled for when the grace runs out, and the
  worker is not killed earlier if it exits first. The process traps exits: when its
  supervisor shuts it down, `terminate/2` kills the OS process if its port is still
  open. A kill is sent only while the port is open, so a pid that the system has
  reused is never killed.

  ## Stderr

  The worker's stderr is appended to its file (`Veridian.Worker.StderrLog`). A
  shell execs the worker with the file as stderr, so the worker keeps the pid of
  the launch. At a terminal event the tail of the file is logged with the worker's
  reference. After a clean recycle (a `stop` with reason "recycled", then exit 0)
  the file is removed; otherwise it is kept. `log_tail/1` returns the tail.
  """

  use GenServer, restart: :temporary

  require Logger

  alias Veridian.{Dispatcher, Id}
  alias Veridian.Worker.{Config, StderrLog, Wire}

  @registry Veridian.Worker.Registry
  @supervisor Veridian.Worker.Supervisor
  @default_ready_timeout_ms 120_000
  @default_send_timeout_ms 5_000
  # Appends stderr to the file $1, then execs the worker with the other arguments.
  @stderr_wrapper ~S(f=$1; shift; exec "$@" 2>>"$f")

  # API -------------------------------------------------------------------------

  @doc """
  Starts a worker process under the worker supervisor. The options are those of
  `start_link/1`.
  """
  def start_worker(opts), do: DynamicSupervisor.start_child(@supervisor, {__MODULE__, opts})

  @doc """
  Starts a worker process, registered under its `worker_ref`. Options:

    * `:worker_ref` (required), `:dispatcher` (required): a pid or a name.
    * `:executable`, `:args`, `:env`: the launch. By default the Julia command of
      the `:veridian, :worker` configuration.
    * `:julia_project`, `:build`, `:result_dir`, `:log_dir`: the default launch's
      package, build, result directory and stderr directory
      (`Veridian.Worker.Config`; explicit values win over the application
      environment).
    * `:expected_build`: the build `ready` must carry.
    * `:worker_start_timeout_ms`: how long `ready` may take.
    * `:registry`: the registry the worker is registered in (default
      `Veridian.Worker.Registry`; a `Veridian.Worker.Group` has its own).
  """
  def start_link(opts) do
    worker_ref = Keyword.fetch!(opts, :worker_ref)
    registry = Keyword.get(opts, :registry, @registry)
    GenServer.start_link(__MODULE__, opts, name: {:via, Registry, {registry, worker_ref}})
  end

  @doc """
  Sends a bundle of `Veridian.Dispatcher.Transport` jobs to the worker, waiting at
  most `timeout` ms. Answers `{:error, :closed}` when the worker's port is gone,
  the worker is already being killed or its node cannot be reached, and
  `{:error, :timeout}` when the call does not answer in time.
  """
  @spec send_bundle(pid(), [map()], timeout()) :: :ok | {:error, term()}
  def send_bundle(pid, jobs, timeout \\ @default_send_timeout_ms) do
    GenServer.call(pid, {:send_bundle, jobs}, timeout)
  catch
    :exit, {:timeout, _} -> {:error, :timeout}
    :exit, reason -> if gone?(reason), do: {:error, :closed}, else: exit(reason)
  end

  @doc """
  Asks the worker to stop with `reason`, and kills the OS process after
  `grace_ms` milliseconds (at once when `grace_ms` is 0). Answers `:ok`. A process
  that is already gone also answers `:ok`.
  """
  @spec stop(pid(), String.t(), non_neg_integer()) :: :ok
  def stop(pid, reason, grace_ms) do
    GenServer.call(pid, {:stop, reason, grace_ms})
  catch
    # A worker on an unreachable or stalled node is left to host loss: the
    # Dispatcher must not die with it.
    :exit, {:timeout, _} when node(pid) != node() -> :ok
    :exit, exit_reason -> if gone?(exit_reason), do: :ok, else: exit(exit_reason)
  end

  @doc """
  `send_bundle/3` for a worker on another node: a cast, so no caller waits on a cut
  link (WP1 leftover). A bundle lost with its link is a host loss, or a start timeout.
  """
  @spec send_bundle_async(pid(), [map()]) :: :ok
  def send_bundle_async(pid, jobs), do: GenServer.cast(pid, {:send_bundle, jobs})

  @doc "`stop/3` for a worker on another node: a cast."
  @spec stop_async(pid(), String.t(), non_neg_integer()) :: :ok
  def stop_async(pid, reason, grace_ms), do: GenServer.cast(pid, {:stop, reason, grace_ms})

  @doc """
  The tail of the worker's stderr: its last 8 KiB as valid UTF-8, or `nil` when the
  file is missing or empty (`Veridian.Worker.StderrLog.tail/2`).
  """
  @spec log_tail(pid()) :: String.t() | nil
  def log_tail(pid) do
    GenServer.call(pid, :log_tail)
  catch
    :exit, _ -> nil
  end

  @doc """
  The OS process id of the worker, or `nil` when the worker has stopped or does not
  answer within `timeout` ms. The call is bounded: a stuck Port costs at most
  `timeout`, never more.
  """
  @spec os_pid(pid(), timeout()) :: pos_integer() | nil
  def os_pid(pid, timeout \\ 5_000) do
    GenServer.call(pid, :os_pid, timeout)
  catch
    :exit, _ -> nil
  end

  @doc """
  Kills the worker's OS process for `reason` (for example "memory limit", D-102)
  through the Port's own failure path: the exit is reported once, as
  `worker_exited` with `reason`. It is a cast, so the caller never waits for the
  Port; an order to a stopped worker does nothing.
  """
  @spec kill_for(pid(), String.t()) :: :ok
  def kill_for(pid, reason) do
    GenServer.cast(pid, {:kill_for, reason})
  end

  defp gone?({reason, _}) when reason in [:noproc, :normal, :shutdown], do: true
  defp gone?({{:shutdown, _}, _}), do: true
  defp gone?({{:nodedown, _}, _}), do: true
  defp gone?(_), do: false

  # Server ----------------------------------------------------------------------

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)

    worker_ref = Keyword.fetch!(opts, :worker_ref)
    dispatcher = Keyword.fetch!(opts, :dispatcher)
    log_dir = config_for(opts).log_dir
    File.mkdir_p!(log_dir)
    log_path = StderrLog.path(log_dir, worker_ref)
    {exe, args, env} = opts |> launch() |> with_stderr(log_path)
    expected_build = Keyword.get_lazy(opts, :expected_build, fn -> config_for(opts).build end)

    port =
      :erlang.open_port(
        {:spawn_executable, exe},
        [:binary, {:packet, 4}, :exit_status, :use_stdio, {:args, args}, {:env, env}]
      )

    timeout = Keyword.get(opts, :worker_start_timeout_ms, default_ready_timeout())
    Process.send_after(self(), :start_timeout, timeout)

    state = %{
      worker_ref: worker_ref,
      dispatcher: dispatcher,
      host_id: Keyword.get(opts, :host_id),
      expected_build: expected_build,
      port: port,
      os_pid: os_pid_of(port),
      phase: :starting,
      terminal: nil,
      log_path: log_path,
      stop_reason: nil
    }

    {:ok, state, {:continue, :register}}
  end

  @impl true
  def handle_continue(:register, s) do
    # The pid first, so a transport that reaches workers by pid knows it before the
    # worker is offered work (both casts come from this process, in order).
    Dispatcher.note_worker_pid(s.dispatcher, s.worker_ref, self())
    # A refused registration is logged by the Dispatcher.
    Dispatcher.register_worker(s.dispatcher, s.worker_ref, s.expected_build, s.host_id)
    {:noreply, s}
  end

  @impl true
  def handle_call({:send_bundle, jobs}, _from, s), do: {:reply, send_now(s, jobs), s}

  def handle_call({:stop, reason, grace_ms}, _from, s),
    do: {:reply, :ok, stop_now(s, reason, grace_ms)}

  def handle_call(:os_pid, _from, s), do: {:reply, s.os_pid, s}
  def handle_call(:log_tail, _from, s), do: {:reply, StderrLog.tail(s.log_path), s}

  # The casts of a worker on another node (send_bundle_async/2, stop_async/3).
  @impl true
  def handle_cast({:send_bundle, jobs}, s), do: {:noreply, tap(s, &send_now(&1, jobs))}
  def handle_cast({:stop, reason, grace_ms}, s), do: {:noreply, stop_now(s, reason, grace_ms)}

  def handle_cast({:kill_for, reason}, %{terminal: nil} = s), do: fail(s, reason)
  def handle_cast({:kill_for, _reason}, s), do: {:noreply, s}

  @impl true
  def handle_info({port, {:data, body}}, %{port: port, terminal: nil} = s) do
    case Wire.decode(body) do
      {:ok, message} ->
        on_message(message, s)

      {:error, {:unknown_type, type}} ->
        if s.phase == :ready do
          Logger.error(
            "worker #{inspect(s.worker_ref)}: unknown message type #{inspect(type)}, dropped"
          )

          {:noreply, s}
        else
          fail(s, "protocol error")
        end

      {:error, {:version, _}} ->
        fail(s, "protocol version")

      {:error, reason} ->
        Logger.error("worker #{inspect(s.worker_ref)}: protocol error: #{inspect(reason)}")
        fail(s, "protocol error")
    end
  end

  def handle_info({port, {:data, _body}}, %{port: port} = s) do
    # A terminal event has been reported: what the worker writes now is ignored.
    {:noreply, s}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = s) do
    if s.terminal == nil do
      send_log(s, :exit, StderrLog.tail(s.log_path))
      Dispatcher.worker_exited(s.dispatcher, s.worker_ref, "exit #{status}")
      end_stderr(s, status)
    end

    {:stop, exit_reason(s), s}
  end

  def handle_info(:start_timeout, %{phase: :starting, terminal: nil} = s),
    do: fail(s, "start timeout")

  def handle_info(:start_timeout, s), do: {:noreply, s}

  def handle_info(:kill_now, s) do
    if s.terminal == nil, do: kill_os(s)
    {:noreply, s}
  end

  def handle_info(_message, s), do: {:noreply, s}

  @impl true
  def terminate(_reason, s) do
    kill_os(s)
    :ok
  end

  # Frames ----------------------------------------------------------------------

  defp on_message(%{type: :ready, build: build} = m, %{phase: :starting} = s) do
    if build == s.expected_build do
      # The handshake is the worker's RunEnvironment for its attempts (D-104).
      handshake = %{
        julia: m.julia,
        threads: m.threads,
        reduction_order: Map.get(m, :reduction_order)
      }

      Dispatcher.worker_ready(s.dispatcher, s.worker_ref, handshake)
      {:noreply, %{s | phase: :ready}}
    else
      fail(s, "build mismatch")
    end
  end

  defp on_message(_message, %{phase: :starting} = s), do: fail(s, "protocol error")
  defp on_message(%{type: :ready}, s), do: fail(s, "protocol error")

  defp on_message(%{type: :started, work_item: work_item}, s) do
    Dispatcher.report_started(s.dispatcher, s.worker_ref, work_item)
    {:noreply, s}
  end

  # The calculation store takes the result hash as an `Id`, so the text is parsed here. The
  # codec has validated the text, so a parse failure is a protocol error.
  defp on_message(%{type: :succeeded} = m, s) do
    case Id.parse(m.result_hash) do
      {:ok, hash} ->
        Dispatcher.report_success(s.dispatcher, s.worker_ref, m.work_item, m.result_ref, hash)
        {:noreply, s}

      _ ->
        fail(s, "protocol error")
    end
  end

  defp on_message(%{type: :rejected} = m, s) do
    send_log(s, m.work_item, m.log_excerpt)
    Dispatcher.report_rejection(s.dispatcher, s.worker_ref, m.work_item, m.reason)
    {:noreply, s}
  end

  # Sent before the report it belongs to; casts from one process arrive in order.
  defp send_log(s, scope, text) when is_binary(text) and text != "",
    do: Dispatcher.worker_log(s.dispatcher, s.worker_ref, scope, text)

  defp send_log(_s, _scope, _text), do: :ok

  # Terminal events -------------------------------------------------------------

  # The stop reason tells the pool that the worker was killed at its start timeout:
  # {:shutdown, :start_timeout} is a failed start, whatever the time (Veridian.Host.Pool).
  defp exit_reason(%{terminal: "start timeout"}), do: {:shutdown, :start_timeout}
  defp exit_reason(_s), do: :normal

  # Kills the OS process and reports the reason once. The GenServer stays until the
  # exit status arrives, so the process is reaped first.
  defp fail(s, reason) do
    kill_os(s)
    send_log(s, :exit, StderrLog.tail(s.log_path))
    Dispatcher.worker_exited(s.dispatcher, s.worker_ref, reason)
    log_stderr(s, reason)
    {:noreply, %{s | terminal: reason}}
  end

  # Kills the OS process, but only while the port is open: once the port is closed
  # the child has been reaped, and its pid may belong to another process.
  defp kill_os(%{port: port, os_pid: os_pid}) when is_integer(os_pid) do
    if :erlang.port_info(port) != :undefined do
      {_output, _status} =
        System.cmd("kill", ["-KILL", Integer.to_string(os_pid)], stderr_to_stdout: true)
    end

    :ok
  end

  defp kill_os(_s), do: :ok

  defp write(s, body) do
    :erlang.port_command(s.port, body)
    :ok
  rescue
    ArgumentError -> {:error, :closed}
  end

  defp os_pid_of(port) do
    case :erlang.port_info(port, :os_pid) do
      {:os_pid, os_pid} -> os_pid
      _ -> nil
    end
  end

  # Sends the bundle: {:error, :closed} once the worker is gone or being killed.
  defp send_now(%{terminal: terminal}, _jobs) when terminal != nil, do: {:error, :closed}

  defp send_now(s, jobs) do
    case Wire.encode_bundle(jobs) do
      {:ok, body} -> write(s, body)
      {:error, reason} -> {:error, reason}
    end
  end

  defp stop_now(%{terminal: nil} = s, reason, grace_ms) do
    _ = write(s, Wire.encode_stop(reason))

    if grace_ms > 0,
      do: Process.send_after(self(), :kill_now, grace_ms),
      else: kill_os(s)

    %{s | stop_reason: reason}
  end

  defp stop_now(s, _reason, _grace_ms), do: s

  # Stderr ---------------------------------------------------------------------

  # The worker's stderr is appended to its log file by the shell that execs it: the
  # worker keeps the shell's pid, and its stderr never reaches the wire (stdout).
  defp with_stderr({exe, args, env}, log_path) do
    sh = System.find_executable("sh") || "/bin/sh"
    {to_charlist(sh), [~c"-c", @stderr_wrapper, ~c"sh", to_charlist(log_path), exe | args], env}
  end

  # The end of a clean recycle (a stop for "recycled", then exit 0) removes the file.
  # Every other end logs the tail; a terminal event already logged it (see fail/2).
  defp end_stderr(s, status) do
    if s.stop_reason == "recycled" and status == 0,
      do: StderrLog.remove(s.log_path),
      else: log_stderr(s, "exit #{status}")
  end

  defp log_stderr(s, reason) do
    case StderrLog.tail(s.log_path) do
      nil -> :ok
      text -> Logger.error("worker #{inspect(s.worker_ref)} (#{reason}), stderr tail:\n#{text}")
    end
  end

  # Launch ----------------------------------------------------------------------

  # The Julia command: `julia --startup-file=no --history-file=no --color=no
  # --heap-size-hint=<80% of the memory limit>M --project=<package> bin/worker.jl`,
  # with the environment the worker reads: VERIDIAN_BUILD and VERIDIAN_RESULT_DIR
  # (from Veridian.Worker.Config), JULIA_NUM_THREADS, and VERIDIAN_TEST_MODELS when
  # `test_models` is set. The heap hint is for the default launch only.
  @doc false
  def launch(opts) do
    case Keyword.fetch(opts, :executable) do
      {:ok, exe} ->
        {to_charlist(exe), Enum.map(Keyword.get(opts, :args, []), &to_charlist/1),
         charlist_env(Keyword.get(opts, :env, []))}

      :error ->
        default_launch(opts)
    end
  end

  defp default_launch(opts) do
    cfg = config_for(opts)
    worker = worker_config()
    julia = Keyword.get(worker, :julia, "julia")
    project = cfg.julia_project
    threads = Keyword.get(worker, :threads, 1)
    heap_mb = div(Config.memory_limit_mb(worker) * 80, 100)

    args = [
      "--startup-file=no",
      "--history-file=no",
      "--color=no",
      "--heap-size-hint=#{heap_mb}M",
      "--project=#{project}",
      Path.join(project, "bin/worker.jl")
    ]

    env = [
      {"VERIDIAN_BUILD", cfg.build},
      {"VERIDIAN_RESULT_DIR", cfg.result_dir},
      {"JULIA_NUM_THREADS", Integer.to_string(threads)}
    ]

    env =
      if Keyword.get(worker, :test_models, false),
        do: [{"VERIDIAN_TEST_MODELS", "1"} | env],
        else: env

    {to_charlist(System.find_executable(julia) || julia), Enum.map(args, &to_charlist/1),
     charlist_env(env)}
  end

  defp charlist_env(env), do: Enum.map(env, fn {k, v} -> {to_charlist(k), to_charlist(v)} end)

  defp worker_config, do: Application.get_env(:veridian, :worker, [])

  # The package, build and result directory: explicit options, then the application
  # environment, then (test only) the test defaults. See Veridian.Worker.Config.
  defp config_for(opts),
    do: Config.fetch!(Keyword.take(opts, [:julia_project, :build, :result_dir, :log_dir]))

  defp default_ready_timeout,
    do: Keyword.get(worker_config(), :ready_timeout_ms, @default_ready_timeout_ms)
end
