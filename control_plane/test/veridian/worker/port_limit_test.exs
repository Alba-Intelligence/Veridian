defmodule Veridian.Worker.PortLimitTest do
  # The memory-limit kill (D-102) through the Port's own failure path, the log tail of a
  # stopped worker, and the Julia heap hint of the default launch. Only the fake worker
  # processes started here are killed.
  use ExUnit.Case, async: true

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

    %{pid: pid, ref: ref}
  end

  test "kill_for kills the OS process and reports the memory limit exactly once", %{
    tmp_dir: dir
  } do
    %{pid: pid, ref: ref} = start_fake([%{"send" => ready()}, %{"hang" => true}], dir)
    assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000
    os = Port.os_pid(pid)
    monitor = Process.monitor(pid)

    assert :ok = Port.kill_for(pid, "memory limit")

    assert_receive {:dispatcher, {:worker_exited, ^ref, "memory limit"}}, 10_000
    assert_receive {:DOWN, ^monitor, :process, ^pid, _}, 10_000
    refute File.exists?("/proc/#{os}")

    # The Port has stopped: a second order and the later exit report nothing.
    assert :ok = Port.kill_for(pid, "memory limit")
    refute_received {:dispatcher, {:worker_exited, _, _}}
  end

  test "log_tail of a stopped worker is nil, not an exit", %{tmp_dir: dir} do
    %{pid: pid, ref: ref} = start_fake([%{"send" => ready()}, %{"hang" => true}], dir)
    assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000
    monitor = Process.monitor(pid)

    assert :ok = Port.stop(pid, "timeout", 0)
    assert_receive {:dispatcher, {:worker_exited, ^ref, _}}, 10_000
    assert_receive {:DOWN, ^monitor, :process, ^pid, _}, 10_000

    assert Port.log_tail(pid) == nil
    assert Port.os_pid(pid) == nil
  end

  test "the default Julia launch carries a heap hint at 80% of the memory limit" do
    {_exe, args, _env} = Port.launch(julia_project: "/tmp/pkg", build: "b", result_dir: "/tmp")

    # The default limit is 16384 MB, so the hint is 80% of it.
    assert ~c"--heap-size-hint=13107M" in args
  end

  test "an explicit executable gets exactly its own arguments, with no heap hint" do
    {_exe, args, _env} = Port.launch(executable: "/bin/true", args: ["x"])

    assert args == [~c"x"]
  end
end
