defmodule Veridian.Worker.PortTransportTest.StubDispatcher do
  @moduledoc "Forwards the calls and casts of a dispatcher stand-in to the test process."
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

defmodule Veridian.Worker.PortTransportTest do
  use ExUnit.Case, async: true

  alias Veridian.Id
  alias Veridian.Worker.{Port, PortTransport}
  alias Veridian.Worker.PortTransportTest.StubDispatcher

  @fake_worker Path.expand("../../support/fake_worker.exs", __DIR__)
  @build "veridian-worker-test"
  @registry Veridian.Worker.Registry

  defp jason_dir, do: Path.dirname(to_string(:code.which(Jason)))

  defp handle(extra \\ %{}), do: Map.merge(%{registry: @registry}, extra)

  defp start_fake(steps) do
    ref = {:transport_worker, System.unique_integer([:positive])}
    {:ok, dispatcher} = StubDispatcher.start_link(self())

    {:ok, pid} =
      Port.start_worker(
        worker_ref: ref,
        dispatcher: dispatcher,
        executable: System.find_executable("elixir"),
        args: ["-pa", jason_dir(), @fake_worker],
        env: [{"FAKE_WORKER_SCRIPT", Jason.encode!(steps)}],
        expected_build: @build,
        worker_start_timeout_ms: 30_000
      )

    %{pid: pid, ref: ref}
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

  test "a bundle for an unknown worker answers {:error, :unknown_worker}" do
    assert {:error, :unknown_worker} =
             PortTransport.send_bundle(handle(), {:nobody, 1}, [job(1)])
  end

  test "stopping an unknown worker answers :ok" do
    assert :ok = PortTransport.stop_worker(handle(), {:nobody, 2}, "recycled")
  end

  test "a recycled worker has a grace of 5000 ms; any other reason has a grace of 0" do
    assert PortTransport.grace_for("recycled") == 5_000
    assert PortTransport.grace_for("start timeout") == 0
    assert PortTransport.grace_for("timeout") == 0
    assert PortTransport.grace_for("send failed") == 0
    assert PortTransport.grace_for("exit 3") == 0
  end

  test "a bundle is delivered to the worker registered under the handle's registry" do
    %{ref: ref} =
      start_fake([
        %{
          "send" => %{
            "v" => 1,
            "type" => "ready",
            "build" => @build,
            "julia" => "1.11.2",
            "threads" => 1,
            "models" => []
          }
        },
        %{"expect" => "bundle"},
        %{"send" => %{"v" => 1, "type" => "started", "work_item" => 1}},
        %{"hang" => true}
      ])

    assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000
    assert :ok = PortTransport.send_bundle(handle(), ref, [job(1)])
    assert_receive {:dispatcher, {:report_started, ^ref, 1}}, 5_000

    assert :ok = PortTransport.stop_worker(handle(%{grace_ms: fn _ -> 0 end}), ref, "recycled")
    assert_receive {:dispatcher, {:worker_exited, ^ref, _}}, 5_000
  end

  test "a send that outlasts the handle's send_timeout_ms answers {:error, :timeout}" do
    %{ref: ref} =
      start_fake([
        %{
          "send" => %{
            "v" => 1,
            "type" => "ready",
            "build" => @build,
            "julia" => "1.11.2",
            "threads" => 1,
            "models" => []
          }
        },
        %{"hang" => true}
      ])

    assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000

    assert {:error, :timeout} =
             PortTransport.send_bundle(handle(%{send_timeout_ms: 0}), ref, [job(1)])
  end

  test "stop_worker asks the handle's grace function for the grace of the reason" do
    %{ref: ref} =
      start_fake([
        %{
          "send" => %{
            "v" => 1,
            "type" => "ready",
            "build" => @build,
            "julia" => "1.11.2",
            "threads" => 1,
            "models" => []
          }
        },
        %{"hang" => true}
      ])

    assert_receive {:dispatcher, {:worker_ready, ^ref, _handshake}}, 30_000
    test_pid = self()

    grace = fn reason ->
      send(test_pid, {:grace_asked, reason})
      0
    end

    assert :ok = PortTransport.stop_worker(handle(%{grace_ms: grace}), ref, "recycled")
    assert_receive {:grace_asked, "recycled"}
    assert_receive {:dispatcher, {:worker_exited, ^ref, _}}, 5_000
  end
end
