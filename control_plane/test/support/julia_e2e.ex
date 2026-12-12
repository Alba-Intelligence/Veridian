defmodule Veridian.Test.JuliaE2E do
  @moduledoc """
  Helpers of the tests that run a real Julia worker (`julia_e2e_test.exs` and
  `julia_e2e_failures_test.exs`): identifiers, pending calculation nodes, job recipes, bounded
  polls, the worker's directories, and the Dispatcher, proxy and worker starts.

  A test that starts a worker stops its OS process in `on_exit`
  (`start_julia_worker/3`). Every wait is a bounded poll or a message.
  """

  import ExUnit.Assertions
  import ExUnit.Callbacks

  alias Veridian.{Dispatcher, Id, CalcStore}
  alias Veridian.Store.CalcNode
  alias Veridian.Worker.Port

  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @registry Veridian.Worker.Registry
  @long 60_000
  @ready 120_000

  @doc "The as-of date of every job recipe."
  def as_of, do: @as_of

  @doc "The bound of a wait for a job (ms)."
  def long, do: @long

  @doc "The bound of a wait for a worker's `ready` (ms)."
  def ready, do: @ready

  @doc "The transport handle of the default worker registry."
  def handle, do: %{registry: @registry}

  @doc "The default worker registry."
  def registry, do: @registry

  # Setup -----------------------------------------------------------------------

  @doc """
  Gives the test its own directory, result directory and worker log directory, set in
  the `:veridian, :worker` configuration for the test (the default launch reads it).
  Returns `[dir: dir, result_dir: result_dir]` for the test context.
  """
  def worker_dirs do
    dir = Path.join(System.tmp_dir!(), "veridian-e2e-#{System.unique_integer([:positive])}")
    result_dir = Path.join(dir, "results")
    File.mkdir_p!(result_dir)

    previous = Application.get_env(:veridian, :worker)

    Application.put_env(
      :veridian,
      :worker,
      Keyword.merge(previous, result_dir: result_dir, log_dir: Path.join(dir, "logs"))
    )

    on_exit(fn ->
      Application.put_env(:veridian, :worker, previous)
      File.rm_rf!(dir)
    end)

    [dir: dir, result_dir: result_dir]
  end

  # Identifiers, pending calculation nodes, job recipes -------------------------------------

  def calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "e2e-#{n}"))

  def model(name), do: Id.new!(:model_code, :sha256_v1, :crypto.hash(:sha256, name))

  # Creates pending calculation nodes `from..from+count-1`, each bound to its own calc id.
  def pending_calc_nodes(from, count) do
    req = Ecto.UUID.generate()
    steps = for i <- from..(from + count - 1), do: {Ecto.UUID.generate(), i}
    {:ok, :ok} = CalcStore.submit(req, Map.new(steps, fn {s, _} -> {s, []} end))
    Enum.each(steps, fn {s, i} -> {:ok, :created} = CalcStore.bind(s, calc(i), @as_of) end)
    for i <- from..(from + count - 1), do: calc(i)
  end

  def db_calc_node(calc_id),
    do: Enum.find(Ash.read!(CalcNode), &(&1.calc_digest == calc_id.digest))

  def spec(model_name, inputs \\ []) do
    %{model: model(model_name), as_of: @as_of, inputs: inputs, prerequisites: []}
  end

  # An input is a real file under the test's directory, with its content id.
  def input_file(dir, name, bytes) do
    path = Path.join(dir, name)
    File.write!(path, bytes)

    %{
      name: name,
      content_id: Id.new!(:content, :sha256_v1, :crypto.hash(:sha256, bytes)),
      ref: "file://" <> path
    }
  end

  def result_path(result_dir, calc_node) do
    hex = Base.encode16(calc_node.result_digest, case: :lower)
    Path.join([result_dir, "sha256_v1", hex <> ".arrow"])
  end

  # Polling (bounded) -----------------------------------------------------------

  @doc "Tries `fun` every 50 ms until it holds (true) or `timeout_ms` passes (false)."
  def poll(fun, timeout_ms \\ @long) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    poll_until(fun, deadline)
  end

  defp poll_until(fun, deadline) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        Process.sleep(50)
        poll_until(fun, deadline)
    end
  end

  # The Dispatcher's core, one worker in it, and the work items.
  def core(d), do: Dispatcher.snapshot(d).core

  def lifecycle(d, ref) do
    case core(d).workers[ref] do
      %{lifecycle: lifecycle} -> lifecycle
      nil -> nil
    end
  end

  def no_work_items?(d), do: map_size(core(d).work_items) == 0

  def queued_work_items(d),
    do: core(d).work_items |> Map.values() |> Enum.count(&(&1.phase == :queued))

  def os_alive?(os_pid), do: File.dir?("/proc/#{os_pid}")

  # Starts --------------------------------------------------------------------

  @doc """
  A Dispatcher with the real transport. Options are merged into the defaults, so a
  `:name` makes it reachable by name. The Ports report to a proxy process that
  forwards each cast as `{:wire, message}` to the test (see `start_proxy/3` for the
  order). Returns `{dispatcher, proxy}`.
  """
  def start_dispatcher(opts) do
    test = self()
    {order, opts} = Keyword.pop(opts, :proxy_order, :send_first)

    {:ok, d} =
      Dispatcher.start_link(
        Keyword.merge(
          [
            mode: :auto,
            bundle_size: 3,
            work_queue_capacity: 10,
            transport: {Veridian.Worker.PortTransport, handle()},
            validate_spec: &Veridian.Worker.Wire.validate_spec/1,
            on_settled: fn event -> send(test, {:settled, event}) end
          ],
          opts
        )
      )

    {d, start_proxy(d, test, order)}
  end

  @doc """
  A proxy that forwards the Ports' casts to `dispatcher`, reporting each to `test`.

  With `:send_first` (the default) the test gets `{:wire, message}` before the
  Dispatcher gets the cast, so a `{:settled, _}` event can never overtake its wire
  message. With `:cast_first` the cast is in the Dispatcher's mailbox before the test
  gets the message, so a `Dispatcher.snapshot/1` after the message sees its effect.
  """
  def start_proxy(dispatcher, test, order \\ :send_first) do
    spawn_link(fn -> proxy_loop(dispatcher, test, order) end)
  end

  defp proxy_loop(dispatcher, test, order) do
    receive do
      {:"$gen_cast", message} ->
        case order do
          :send_first ->
            send(test, {:wire, message})
            GenServer.cast(dispatcher, message)

          :cast_first ->
            GenServer.cast(dispatcher, message)
            send(test, {:wire, message})
        end

        proxy_loop(dispatcher, test, order)
    end
  end

  @doc """
  Starts a real Julia worker under the default registry, and stops its OS process
  when the test ends. Options are merged into the Port's options.
  """
  def start_julia_worker(proxy, ref, opts \\ []) do
    {:ok, pid} =
      Port.start_worker(
        Keyword.merge(
          [worker_ref: ref, dispatcher: proxy, worker_start_timeout_ms: @ready],
          opts
        )
      )

    on_exit(fn ->
      case Registry.lookup(@registry, ref) do
        [{pid, _}] -> Port.stop(pid, "test end", 0)
        [] -> :ok
      end
    end)

    pid
  end

  def new_ref(tag), do: {tag, System.unique_integer([:positive])}

  @doc "The result refs the Port reported for a worker, from the mailbox (no waiting)."
  def reported_results(ref) do
    receive do
      {:wire, {:report_success, ^ref, _work_item, result_ref, _hash}} ->
        [result_ref | reported_results(ref)]
    after
      0 -> []
    end
  end

  @doc """
  Starts a worker and waits for its `ready` to reach the Dispatcher (the proxy forwards
  the cast). The Dispatcher may hand it work at once, so the test does not wait for
  the idle state.
  """
  def ready_worker(proxy, ref) do
    pid = start_julia_worker(proxy, ref)
    assert_receive {:wire, {:worker_ready, ^ref, _handshake}}, @ready
    pid
  end
end
