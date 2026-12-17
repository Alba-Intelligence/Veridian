defmodule Veridian.Worker.PortTest.StubDispatcher do
  @moduledoc """
  A stand-in for `Veridian.Dispatcher` with its real call and cast shapes. It
  forwards every call and cast it gets to the test process as
  `{:dispatcher, message}`, in arrival order.
  """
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

defmodule Veridian.Worker.PortTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Veridian.Id
  alias Veridian.Worker.Port
  alias Veridian.Worker.PortTest.StubDispatcher

  @fake_worker Path.expand("../../support/fake_worker.exs", __DIR__)
  @build "veridian-worker-test"
  @hex64 String.duplicate("a", 64)
  @result_hash "result/sha256_v1/" <> @hex64
  # Bound for a worker report (a register, a ready or an exit) that a test waits for.
  # The worker VM boots inside these waits (`elixir -pa jason fake_worker.exs`), and
  # the machine is often loaded (load average 5 to 20 on 8 cores). Under load a 5 s
  # bound failed intermittently, so the bound is 30 s; a report that does not
  # arrive in 30 s is a failure, not a slow start.
  @report_timeout 30_000

  defp jason_dir, do: Path.dirname(to_string(:code.which(Jason)))

  defp ready(build \\ @build),
    do: %{
      "v" => 1,
      "type" => "ready",
      "build" => build,
      "julia" => "1.11.2",
      "threads" => 1,
      "models" => []
    }

  defp started(work_item), do: %{"v" => 1, "type" => "started", "work_item" => work_item}

  defp succeeded(work_item),
    do: %{
      "v" => 1,
      "type" => "succeeded",
      "work_item" => work_item,
      "result_ref" => "file:///tmp/result",
      "result_hash" => @result_hash,
      "compute_us" => 5
    }

  defp rejected(work_item),
    do: %{
      "v" => 1,
      "type" => "rejected",
      "work_item" => work_item,
      "reason" => "boom",
      "log_excerpt" => ""
    }

  defp exit_with(code), do: %{"exit" => code}

  # Starts a Port process running the fake worker with `steps`.
  defp start_fake(steps, opts \\ []) do
    ref = {:fake_worker, System.unique_integer([:positive])}
    {:ok, dispatcher} = StubDispatcher.start_link(self())
    # Unique across runs (unique_integer restarts with each VM), and never appended to
    # a file left by an earlier run.
    log =
      Path.join(
        System.tmp_dir!(),
        "fake_worker_#{System.os_time()}_#{System.unique_integer([:positive])}.log"
      )

    File.rm(log)

    env = [
      {"FAKE_WORKER_SCRIPT", Jason.encode!(steps)},
      {"FAKE_WORKER_LOG", log} | Keyword.get(opts, :env, [])
    ]

    {:ok, pid} =
      Port.start_worker(
        worker_ref: ref,
        dispatcher: dispatcher,
        executable: System.find_executable("elixir"),
        args: ["-pa", jason_dir(), @fake_worker],
        env: env,
        expected_build: @build,
        worker_start_timeout_ms: Keyword.get(opts, :start_timeout_ms, 30_000),
        host_id: Keyword.get(opts, :host_id)
      )

    %{pid: pid, ref: ref, log: log}
  end

  defp os_pid_dead?(os_pid) do
    {_out, status} = System.cmd("kill", ["-0", Integer.to_string(os_pid)], stderr_to_stdout: true)
    status != 0
  end

  defp await_down(pid) do
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}, 10_000
  end

  defp job(work_item) do
    model = Id.new!(:model_code, :sha256_v1, :crypto.hash(:sha256, "model-#{work_item}"))
    calc = Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "calc-#{work_item}"))

    %{
      work_item_id: work_item,
      calc_id: calc,
      purpose: :computation,
      payload: %{
        model: model,
        as_of: ~U[2026-11-20 00:00:00.000000Z],
        inputs: [],
        prerequisites: []
      }
    }
  end

  describe "registration" do
    test "the registration names the host the worker was spawned on" do
      %{ref: ref} = start_fake([%{"send" => ready()}, exit_with(0)], host_id: "H1")

      assert_receive {:dispatcher, {:register_worker, ^ref, @build, "H1"}}, 5_000
      assert_receive {:dispatcher, {:worker_exited, ^ref, "exit 0"}}, 30_000
    end
  end

  describe "reports" do
    test "ready, then started, succeeded and rejected, arrive as casts in order" do
      %{ref: ref} =
        start_fake([
          %{"send" => ready()},
          %{"send" => started(1)},
          %{"send" => succeeded(1)},
          %{"send" => rejected(2)},
          exit_with(0)
        ])

      assert_receive {:dispatcher, {:register_worker, ^ref, @build, nil}}, 5_000
      assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000
      assert_receive {:dispatcher, {:report_started, ^ref, 1}}, 5_000

      # The result hash is reported as an Id, which is what the calculation store takes.
      assert_receive {:dispatcher, {:report_success, ^ref, 1, "file:///tmp/result", hash}},
                     5_000

      assert Veridian.Id.to_string(hash) == @result_hash

      assert_receive {:dispatcher, {:report_rejection, ^ref, 2, "boom"}}, 5_000
      assert_receive {:dispatcher, {:worker_exited, ^ref, "exit 0"}}, 5_000
      refute_receive {:dispatcher, {:worker_exited, _, _}}, 200
    end

    test "an unknown message type after ready is logged and dropped; later frames still arrive" do
      %{ref: ref} =
        start_fake([
          %{"send" => ready()},
          %{"send_raw" => ~s({"v":1,"type":"telemetry"})},
          %{"send" => started(7)},
          exit_with(0)
        ])

      log =
        capture_log(fn ->
          assert_receive {:dispatcher, {:report_started, ^ref, 7}}, 5_000
          assert_receive {:dispatcher, {:worker_exited, ^ref, "exit 0"}}, 5_000
          # Logger hands messages over asynchronously: flush inside the capture.
          Logger.flush()
        end)

      assert log =~ "telemetry"
    end
  end

  describe "terminal events" do
    test "a ready with the wrong build is killed and reported once as a build mismatch" do
      %{pid: pid, ref: ref} =
        start_fake([%{"send" => ready("some-other-build")}, %{"hang" => true}])

      assert_receive {:dispatcher, {:register_worker, ^ref, @build, nil}}, @report_timeout
      assert_receive {:dispatcher, {:worker_exited, ^ref, "build mismatch"}}, @report_timeout
      refute_receive {:dispatcher, {:worker_ready, _, _}}, 100
      refute_receive {:dispatcher, {:worker_exited, _, _}}, 300
      await_down(pid)
    end

    test "a first frame that is not ready is a protocol error" do
      %{pid: pid, ref: ref} = start_fake([%{"send" => started(1)}, %{"hang" => true}])

      assert_receive {:dispatcher, {:worker_exited, ^ref, "protocol error"}}, @report_timeout
      refute_receive {:dispatcher, {:worker_ready, _, _}}, 100
      await_down(pid)
    end

    test "a malformed frame after ready kills the worker and is a protocol error" do
      %{pid: pid, ref: ref} =
        start_fake([%{"send" => ready()}, %{"send_raw" => "not json"}, %{"hang" => true}])

      assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000
      assert_receive {:dispatcher, {:worker_exited, ^ref, "protocol error"}}, @report_timeout
      await_down(pid)
    end

    test "an exit with status 3 is reported once as exit 3" do
      %{pid: pid, ref: ref} = start_fake([%{"send" => ready()}, exit_with(3)])

      assert_receive {:dispatcher, {:worker_exited, ^ref, "exit 3"}}, 5_000
      refute_receive {:dispatcher, {:worker_exited, _, _}}, 300
      await_down(pid)
    end

    test "a protocol error followed by an exit status is still reported once" do
      %{pid: pid, ref: ref} =
        start_fake([%{"send" => ready()}, %{"send_raw" => "junk"}, exit_with(0)])

      assert_receive {:dispatcher, {:worker_exited, ^ref, "protocol error"}}, @report_timeout
      refute_receive {:dispatcher, {:worker_exited, _, _}}, 300
      await_down(pid)
    end

    test "no ready within the start timeout is a start timeout, and the OS process is dead" do
      %{pid: pid, ref: ref} =
        start_fake([%{"hang" => true}], start_timeout_ms: 300)

      os_pid = Port.os_pid(pid)

      assert_receive {:dispatcher, {:worker_exited, ^ref, "start timeout"}}, @report_timeout
      await_down(pid)
      assert eventually_dead?(os_pid)
      refute_receive {:dispatcher, {:worker_ready, _, _}}, 100
    end
  end

  # The fake worker's log lines are written by another process: poll, bounded, until
  # the expected number of lines is there.
  defp await_log_lines(path, count, tries \\ 250) do
    lines =
      if File.exists?(path),
        do: path |> File.read!() |> String.split("\n", trim: true),
        else: []

    cond do
      length(lines) == count ->
        lines

      tries == 0 ->
        flunk("log #{path} has #{length(lines)} lines, expected #{count}")

      true ->
        Process.sleep(20)
        await_log_lines(path, count, tries - 1)
    end
  end

  # Polls `fun` until it answers true: a bounded wait for an asynchronous effect.
  defp eventually(fun, tries \\ 250) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(20) && eventually(fun, tries - 1)
    end
  end

  # The OS process is reaped a moment after the kill, so poll for it.
  defp eventually_dead?(os_pid, tries \\ 100) do
    cond do
      os_pid_dead?(os_pid) -> true
      tries == 0 -> false
      true -> Process.sleep(20) && eventually_dead?(os_pid, tries - 1)
    end
  end

  describe "more terminal events" do
    test "a second ready is a protocol error" do
      %{pid: pid, ref: ref} =
        start_fake([%{"send" => ready()}, %{"send" => ready()}, %{"hang" => true}])

      assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000
      assert_receive {:dispatcher, {:worker_exited, ^ref, "protocol error"}}, 5_000
      refute_receive {:dispatcher, {:worker_exited, _, _}}, 300
      await_down(pid)
    end

    test "a frame with v other than 1 on any frame is a protocol version error" do
      %{pid: pid, ref: ref} =
        start_fake([
          %{"send" => ready()},
          %{"send_raw" => ~s({"v":2,"type":"started","work_item":1})},
          %{"hang" => true}
        ])

      assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000
      assert_receive {:dispatcher, {:worker_exited, ^ref, "protocol version"}}, @report_timeout
      refute_receive {:dispatcher, {:report_started, _, _}}, 100
      await_down(pid)
    end

    test "SIGKILL from outside is reported as exit 137, exactly once" do
      %{pid: pid, ref: ref} = start_fake([%{"send" => ready()}, %{"hang" => true}])
      assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000

      os_pid = Port.os_pid(pid)
      {_, 0} = System.cmd("kill", ["-KILL", Integer.to_string(os_pid)])

      assert_receive {:dispatcher, {:worker_exited, ^ref, "exit 137"}}, @report_timeout
      refute_receive {:dispatcher, {:worker_exited, _, _}}, 300
      await_down(pid)
    end

    test "a send that times out answers {:error, :timeout}" do
      %{pid: pid, ref: ref} = start_fake([%{"send" => ready()}, %{"hang" => true}])
      assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000

      assert {:error, :timeout} = Port.send_bundle(pid, [job(1)], 0)
    end

    test "a Port shut down by its supervisor kills its OS process and leaves no registry entry" do
      %{pid: pid, ref: ref} = start_fake([%{"send" => ready()}, %{"hang" => true}])
      assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000

      os_pid = Port.os_pid(pid)
      assert :ok = DynamicSupervisor.terminate_child(Veridian.Worker.Supervisor, pid)

      assert eventually_dead?(os_pid)
      # The Registry drops a dead process's entry on its own, a moment later.
      assert eventually(fn -> Registry.lookup(Veridian.Worker.Registry, ref) == [] end)
    end
  end

  describe "bundles and stop" do
    test "send_bundle reaches the worker in order" do
      %{pid: pid, ref: ref, log: log} =
        start_fake([
          %{"send" => ready()},
          %{"expect" => "bundle"},
          %{"send" => started(0)},
          %{"expect" => "bundle"},
          %{"send" => started(1)},
          %{"expect" => "stop"},
          exit_with(0)
        ])

      assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000

      # Work item ids are 0-based: the first work item is 0.
      assert :ok = Port.send_bundle(pid, [job(0)])
      assert_receive {:dispatcher, {:report_started, ^ref, 0}}, 5_000

      assert :ok = Port.send_bundle(pid, [job(1)])
      assert_receive {:dispatcher, {:report_started, ^ref, 1}}, 5_000

      assert :ok = Port.stop(pid, "recycled", 5_000)
      assert_receive {:dispatcher, {:worker_exited, ^ref, "exit 0"}}, 5_000

      # The log holds every frame the worker read: two bundles, then the stop. The
      # worker's file writes are not ordered with the Port's messages, so wait for
      # the lines rather than read the file once.
      [first, second, stop] = await_log_lines(log, 3)
      assert %{"type" => "bundle", "jobs" => [%{"work_item" => 0}]} = Jason.decode!(first)
      assert %{"type" => "bundle", "jobs" => [%{"work_item" => 1}]} = Jason.decode!(second)
      assert %{"type" => "stop", "reason" => "recycled"} = Jason.decode!(stop)
    end

    test "stop with grace 0 kills a hung worker" do
      %{pid: pid, ref: ref} = start_fake([%{"send" => ready()}, %{"hang" => true}])
      assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000

      os_pid = Port.os_pid(pid)
      assert :ok = Port.stop(pid, "timeout", 0)

      assert_receive {:dispatcher, {:worker_exited, ^ref, _}}, 5_000
      await_down(pid)
      assert eventually_dead?(os_pid)
    end

    test "stop with a grace waits for the worker, then kills it" do
      %{pid: pid, ref: ref} =
        start_fake([%{"send" => ready()}, %{"expect" => "stop"}, %{"hang" => true}])

      assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000
      os_pid = Port.os_pid(pid)

      assert :ok = Port.stop(pid, "recycled", 1_000)
      refute os_pid_dead?(os_pid)

      assert_receive {:dispatcher, {:worker_exited, ^ref, _}}, 10_000
      await_down(pid)
      assert eventually_dead?(os_pid)
    end

    test "send_bundle on a dead port answers {:error, :closed}" do
      %{pid: pid, ref: ref} = start_fake([%{"send" => ready()}, exit_with(0)])

      assert_receive {:dispatcher, {:worker_exited, ^ref, "exit 0"}}, @report_timeout
      await_down(pid)
      assert {:error, :closed} = Port.send_bundle(pid, [job(1)])
    end
  end
end
