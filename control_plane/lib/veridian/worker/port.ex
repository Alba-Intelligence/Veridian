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
  """

  use GenServer, restart: :temporary

  require Logger

  alias Veridian.{Dispatcher, Id}
  alias Veridian.Worker.Wire

  @registry Veridian.Worker.Registry
  @supervisor Veridian.Worker.Supervisor
  @project Path.expand("../../../../julia/VeridianWorker", __DIR__)
  @default_ready_timeout_ms 120_000
  @default_send_timeout_ms 5_000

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
    * `:expected_build`: the build `ready` must carry.
    * `:worker_start_timeout_ms`: how long `ready` may take.
  """
  def start_link(opts) do
    worker_ref = Keyword.fetch!(opts, :worker_ref)
    GenServer.start_link(__MODULE__, opts, name: {:via, Registry, {@registry, worker_ref}})
  end

  @doc """
  Sends a bundle of `Veridian.Dispatcher.Transport` jobs to the worker, waiting at
  most `timeout` ms. Answers `{:error, :closed}` when the worker's port is gone or
  the worker is already being killed, and `{:error, :timeout}` when the call does
  not answer in time.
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
    :exit, exit_reason -> if gone?(exit_reason), do: :ok, else: exit(exit_reason)
  end

  @doc "The OS process id of the worker."
  @spec os_pid(pid()) :: pos_integer() | nil
  def os_pid(pid), do: GenServer.call(pid, :os_pid)

  defp gone?({reason, _}) when reason in [:noproc, :normal, :shutdown], do: true
  defp gone?({{:shutdown, _}, _}), do: true
  defp gone?(_), do: false

  # Server ----------------------------------------------------------------------

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)

    worker_ref = Keyword.fetch!(opts, :worker_ref)
    dispatcher = Keyword.fetch!(opts, :dispatcher)
    {exe, args, env} = launch(opts)
    expected_build = Keyword.get_lazy(opts, :expected_build, &default_build/0)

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
      expected_build: expected_build,
      port: port,
      os_pid: os_pid_of(port),
      phase: :starting,
      terminal: nil
    }

    {:ok, state, {:continue, :register}}
  end

  @impl true
  def handle_continue(:register, s) do
    # A refused registration is logged by the Dispatcher.
    Dispatcher.register_worker(s.dispatcher, s.worker_ref, s.expected_build)
    {:noreply, s}
  end

  @impl true
  def handle_call({:send_bundle, _jobs}, _from, %{terminal: terminal} = s)
      when terminal != nil,
      do: {:reply, {:error, :closed}, s}

  def handle_call({:send_bundle, jobs}, _from, s) do
    case Wire.encode_bundle(jobs) do
      {:ok, body} -> {:reply, write(s, body), s}
      {:error, reason} -> {:reply, {:error, reason}, s}
    end
  end

  def handle_call({:stop, reason, grace_ms}, _from, s) do
    if s.terminal == nil do
      _ = write(s, Wire.encode_stop(reason))

      if grace_ms > 0,
        do: Process.send_after(self(), :kill_now, grace_ms),
        else: kill_os(s)
    end

    {:reply, :ok, s}
  end

  def handle_call(:os_pid, _from, s), do: {:reply, s.os_pid, s}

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
    if s.terminal == nil,
      do: Dispatcher.worker_exited(s.dispatcher, s.worker_ref, "exit #{status}")

    {:stop, :normal, s}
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

  defp on_message(%{type: :ready, build: build}, %{phase: :starting} = s) do
    if build == s.expected_build do
      Dispatcher.worker_ready(s.dispatcher, s.worker_ref)
      {:noreply, %{s | phase: :ready}}
    else
      fail(s, "build mismatch")
    end
  end

  defp on_message(_message, %{phase: :starting} = s), do: fail(s, "protocol error")
  defp on_message(%{type: :ready}, s), do: fail(s, "protocol error")

  defp on_message(%{type: :started, ticket: ticket}, s) do
    Dispatcher.report_started(s.dispatcher, s.worker_ref, ticket)
    {:noreply, s}
  end

  # The ledger takes the result hash as an `Id`, so the text is parsed here. The
  # codec has validated the text, so a parse failure is a protocol error.
  defp on_message(%{type: :succeeded} = m, s) do
    case Id.parse(m.result_hash) do
      {:ok, hash} ->
        Dispatcher.report_success(s.dispatcher, s.worker_ref, m.ticket, m.result_ref, hash)
        {:noreply, s}

      _ ->
        fail(s, "protocol error")
    end
  end

  defp on_message(%{type: :rejected} = m, s) do
    Dispatcher.report_rejection(s.dispatcher, s.worker_ref, m.ticket, m.reason)
    {:noreply, s}
  end

  # Terminal events -------------------------------------------------------------

  # Kills the OS process and reports the reason once. The GenServer stays until the
  # exit status arrives, so the process is reaped first.
  defp fail(s, reason) do
    kill_os(s)
    Dispatcher.worker_exited(s.dispatcher, s.worker_ref, reason)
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

  # Launch ----------------------------------------------------------------------

  defp launch(opts) do
    case Keyword.fetch(opts, :executable) do
      {:ok, exe} ->
        {to_charlist(exe), Enum.map(Keyword.get(opts, :args, []), &to_charlist/1),
         charlist_env(Keyword.get(opts, :env, []))}

      :error ->
        default_launch()
    end
  end

  # The Julia command: `julia --startup-file=no --history-file=no --color=no
  # --project=<package> bin/worker.jl`, with the environment the worker reads:
  # VERIDIAN_BUILD and VERIDIAN_RESULT_DIR (both required by configuration),
  # JULIA_NUM_THREADS, and VERIDIAN_TEST_MODELS when `test_models` is set.
  defp default_launch do
    cfg = worker_config()
    julia = Keyword.get(cfg, :julia, "julia")
    project = Keyword.get(cfg, :project, @project)
    threads = Keyword.get(cfg, :threads, 1)

    args = [
      "--startup-file=no",
      "--history-file=no",
      "--color=no",
      "--project=#{project}",
      Path.join(project, "bin/worker.jl")
    ]

    env = [
      {"VERIDIAN_BUILD", default_build()},
      {"VERIDIAN_RESULT_DIR", required!(cfg, :result_dir)},
      {"JULIA_NUM_THREADS", Integer.to_string(threads)}
    ]

    env =
      if Keyword.get(cfg, :test_models, false),
        do: [{"VERIDIAN_TEST_MODELS", "1"} | env],
        else: env

    {to_charlist(System.find_executable(julia) || julia), Enum.map(args, &to_charlist/1),
     charlist_env(env)}
  end

  defp charlist_env(env), do: Enum.map(env, fn {k, v} -> {to_charlist(k), to_charlist(v)} end)

  defp worker_config, do: Application.get_env(:veridian, :worker, [])

  defp default_build, do: required!(worker_config(), :build)

  defp default_ready_timeout,
    do: Keyword.get(worker_config(), :ready_timeout_ms, @default_ready_timeout_ms)

  # Build and result directory have no default outside the test configuration: a
  # launch without them is refused with the key named.
  defp required!(cfg, key) do
    case Keyword.get(cfg, key) do
      nil ->
        raise ArgumentError,
              "config :veridian, :worker must set #{inspect(key)} to launch a worker"

      value ->
        value
    end
  end
end
