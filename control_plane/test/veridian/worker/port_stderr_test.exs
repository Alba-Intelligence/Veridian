defmodule Veridian.Worker.PortStderrTest do
  # The worker's stderr goes to its log file (docs/design/worker-wire.md, section 8),
  # the tail is logged at a terminal event, and a clean recycle removes the file.
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Veridian.Worker.Port

  # A stand-in for Veridian.Dispatcher: forwards every call and cast to the test.
  defmodule Stub do
    @moduledoc false
    use GenServer

    def start_link(test), do: GenServer.start_link(__MODULE__, test)

    @impl true
    def init(test), do: {:ok, test}

    @impl true
    def handle_call(message, _from, test) do
      send(test, {:dispatcher, message})
      {:reply, :ok, test}
    end

    @impl true
    def handle_cast(message, test) do
      send(test, {:dispatcher, message})
      {:noreply, test}
    end
  end

  @moduletag :tmp_dir

  @fake_worker Path.expand("../../support/fake_worker.exs", __DIR__)
  @build "veridian-worker-test"

  defp jason_dir, do: Path.dirname(to_string(:code.which(Jason)))

  defp ready,
    do: %{
      "v" => 1,
      "type" => "ready",
      "build" => @build,
      "julia" => "1.11.2",
      "threads" => 1,
      "models" => []
    }

  # Starts a Port running the fake worker with `steps`, logging into `dir`.
  defp start_fake(steps, dir) do
    ref = {:fake_worker, System.unique_integer([:positive])}
    {:ok, dispatcher} = Stub.start_link(self())

    env = [{"FAKE_WORKER_SCRIPT", Jason.encode!(steps)}]

    {:ok, pid} =
      Port.start_worker(
        worker_ref: ref,
        dispatcher: dispatcher,
        executable: System.find_executable("elixir"),
        args: ["-pa", jason_dir(), @fake_worker],
        env: env,
        expected_build: @build,
        log_dir: dir,
        worker_start_timeout_ms: 30_000
      )

    %{pid: pid, ref: ref, log: Veridian.Worker.StderrLog.path(dir, ref)}
  end

  defp eventually(fun, tries \\ 250) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(20) && eventually(fun, tries - 1)
    end
  end

  test "stderr is kept in the worker's file, and log_tail returns it", %{tmp_dir: dir} do
    %{pid: pid, ref: ref, log: log} =
      start_fake([%{"stderr" => "boot line"}, %{"send" => ready()}, %{"hang" => true}], dir)

    assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000
    assert File.read!(log) =~ "boot line"
    assert Port.log_tail(pid) =~ "boot line"

    assert :ok = Port.stop(pid, "timeout", 0)
    assert_receive {:dispatcher, {:worker_exited, ^ref, _}}, 5_000
  end

  test "the worker's os_pid is the fake worker itself: the sh wrapper execs it", %{tmp_dir: dir} do
    %{pid: pid, ref: ref} = start_fake([%{"send" => ready()}, %{"hang" => true}], dir)
    assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000

    {:ok, cmdline} = File.read("/proc/#{Port.os_pid(pid)}/cmdline")
    assert cmdline =~ "fake_worker.exs"
    refute cmdline =~ "f=$1"

    assert :ok = Port.stop(pid, "timeout", 0)
    assert_receive {:dispatcher, {:worker_exited, ^ref, _}}, 5_000
  end

  test "a worker that exits with an error logs its tail with its ref, and keeps the file",
       %{tmp_dir: dir} do
    %{pid: pid, ref: ref, log: log} =
      start_fake(
        [%{"stderr" => "fatal: bad thing"}, %{"send" => ready()}, %{"exit" => 4}],
        dir
      )

    logged =
      capture_log(fn ->
        assert_receive {:dispatcher, {:worker_exited, ^ref, "exit 4"}}, 30_000
        ref_ = Process.monitor(pid)
        assert_receive {:DOWN, ^ref_, :process, ^pid, _}, 10_000
        Logger.flush()
      end)

    assert logged =~ "fatal: bad thing"
    assert logged =~ inspect(ref)
    assert File.exists?(log)
  end

  test "the tail and a rejection's excerpt are sent before the report each belongs to",
       %{tmp_dir: dir} do
    rejected = %{
      "v" => 1,
      "type" => "rejected",
      "work_item" => 7,
      "reason" => "bad input",
      "log_excerpt" => "job seven failed"
    }

    capture_log(fn ->
      %{ref: ref} =
        start_fake(
          [
            %{"stderr" => "going down"},
            %{"send" => ready()},
            %{"send" => rejected},
            %{"exit" => 4}
          ],
          dir
        )

      # Selective receives would hide the order: take the casts as they arrive,
      # after the registration.
      # The Port notes its pid before it registers (WP1); that cast comes first.
      assert_receive {:dispatcher, {:worker_pid, ^ref, _pid}}, 30_000
      assert_receive {:dispatcher, {:register_worker, ^ref, _, _}}, 30_000
      assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000
      assert_receive {:dispatcher, first}, 30_000
      assert {:worker_log, ^ref, 7, "job seven failed"} = first
      assert_receive {:dispatcher, second}, 30_000
      assert {:report_rejection, ^ref, 7, "bad input"} = second
      assert_receive {:dispatcher, third}, 30_000
      assert {:worker_log, ^ref, :exit, tail} = third
      assert tail =~ "going down"
      assert_receive {:dispatcher, fourth}, 30_000
      assert {:worker_exited, ^ref, "exit 4"} = fourth
      Logger.flush()
    end)
  end

  test "a clean recycle deletes the file and logs nothing", %{tmp_dir: dir} do
    %{pid: pid, ref: ref, log: log} =
      start_fake(
        [
          %{"stderr" => "boot for recycle"},
          %{"send" => ready()},
          %{"expect" => "stop"},
          %{"exit" => 0}
        ],
        dir
      )

    logged =
      capture_log(fn ->
        assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000
        assert File.read!(log) =~ "boot for recycle"

        assert :ok = Port.stop(pid, "recycled", 5_000)
        assert_receive {:dispatcher, {:worker_exited, ^ref, "exit 0"}}, 5_000
        assert eventually(fn -> not File.exists?(log) end)
        Logger.flush()
      end)

    refute logged =~ "boot for recycle"
  end

  test "a recycle that the worker does not finish is not clean: the file is kept",
       %{tmp_dir: dir} do
    %{pid: pid, ref: ref, log: log} =
      start_fake([%{"stderr" => "stuck here"}, %{"send" => ready()}, %{"hang" => true}], dir)

    capture_log(fn ->
      assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000
      assert :ok = Port.stop(pid, "recycled", 0)
      assert_receive {:dispatcher, {:worker_exited, ^ref, _}}, 5_000
      Logger.flush()
    end)

    assert File.read!(log) =~ "stuck here"
  end
end
