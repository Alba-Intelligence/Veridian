defmodule Veridian.Worker.PortDispatcherTest do
  @moduledoc """
  The real Dispatcher (with the database), the real PortTransport and a fake worker
  process: the worker link end to end, without Julia.
  """
  use Veridian.DataCase, async: false

  alias Veridian.{Dispatcher, Id, CalcStore}
  alias Veridian.Store.CalcNode
  alias Veridian.Worker.{Port, PortTransport}

  @fake_worker Path.expand("../../support/fake_worker.exs", __DIR__)
  @build "veridian-worker-test"
  @as_of ~U[2026-11-20 00:00:00.000000Z]
  @result_hash "result/sha256_v1/" <> String.duplicate("b", 64)
  @registry Veridian.Worker.Registry

  defp calc(n), do: Id.new!(:calc, :sha256_v1, :crypto.hash(:sha256, "pd-#{n}"))

  # Creates pending calculation nodes `from..from+count-1`, each bound to its own calc id.
  defp pending_calc_nodes(from, count) do
    req = Ecto.UUID.generate()
    steps = for i <- from..(from + count - 1), do: {Ecto.UUID.generate(), i}
    {:ok, :ok} = CalcStore.submit(req, Map.new(steps, fn {s, _} -> {s, []} end))
    Enum.each(steps, fn {s, i} -> {:ok, :created} = CalcStore.bind(s, calc(i), @as_of) end)
    for i <- from..(from + count - 1), do: calc(i)
  end

  defp db_calc_node(calc_id),
    do: Enum.find(Ash.read!(CalcNode), &(&1.calc_digest == calc_id.digest))

  defp spec do
    %{
      model: Id.new!(:model_code, :sha256_v1, :crypto.hash(:sha256, "model")),
      as_of: @as_of,
      inputs: [],
      prerequisites: []
    }
  end

  defp ready do
    %{
      "v" => 1,
      "type" => "ready",
      "build" => @build,
      "julia" => "1.11.2",
      "threads" => 1,
      "models" => []
    }
  end

  defp start_dispatcher(handle) do
    test = self()

    {:ok, d} =
      Dispatcher.start_link(
        mode: :auto,
        bundle_size: 2,
        work_queue_capacity: 10,
        transport: {PortTransport, handle},
        validate_spec: &Veridian.Worker.Wire.validate_spec/1,
        on_settled: fn event -> send(test, {:settled, event}) end
      )

    d
  end

  defp start_worker(dispatcher, ref, steps) do
    {:ok, _pid} =
      Port.start_worker(
        worker_ref: ref,
        dispatcher: dispatcher,
        executable: System.find_executable("elixir"),
        args: ["-pa", Path.dirname(to_string(:code.which(Jason))), @fake_worker],
        env: [{"FAKE_WORKER_SCRIPT", Jason.encode!(steps)}],
        expected_build: @build,
        worker_start_timeout_ms: 30_000
      )
  end

  # Bounded: up to 30 s, polled every 20 ms (a worker boots an Elixir VM).
  defp wait_until(fun, tries \\ 1_500) do
    cond do
      fun.() ->
        true

      tries == 0 ->
        false

      true ->
        Process.sleep(20)
        wait_until(fun, tries - 1)
    end
  end

  test "a ready worker runs a bundle: started, succeeded, and the commit settles the calculation node" do
    [a] = pending_calc_nodes(1, 1)
    d = start_dispatcher(%{registry: @registry})
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0, spec()}])

    ref = {:integration, System.unique_integer([:positive])}

    start_worker(d, ref, [
      %{"send" => ready()},
      %{"expect" => "bundle"},
      %{"send" => %{"v" => 1, "type" => "started", "work_item" => 0}},
      %{
        "send" => %{
          "v" => 1,
          "type" => "succeeded",
          "work_item" => 0,
          "result_ref" => "file:///tmp/result-1",
          "result_hash" => @result_hash,
          "compute_us" => 5
        }
      },
      %{"expect" => "stop"},
      %{"exit" => 0}
    ])

    assert_receive {:settled, {^a, :settled}}, 30_000
    assert db_calc_node(a).status != :computing

    # A recycle: the worker is asked to stop and exits.
    assert :ok = PortTransport.stop_worker(%{registry: @registry}, ref, "recycled")
  end

  test "a bundle that cannot be sent in time is a send failure: the worker is stopped and the work items stay queued" do
    [a] = pending_calc_nodes(1, 1)
    d = start_dispatcher(%{registry: @registry, send_timeout_ms: 0})
    assert {:ok, [:ok]} = Dispatcher.enqueue(d, [{a, 0, spec()}])

    ref = {:integration, System.unique_integer([:positive])}
    start_worker(d, ref, [%{"send" => ready()}, %{"hang" => true}])

    assert wait_until(fn ->
             match?(%{lifecycle: :stopped}, Dispatcher.snapshot(d).core.workers[ref])
           end)

    assert Process.alive?(d)
    snap = Dispatcher.snapshot(d)
    assert map_size(snap.core.work_items) == 1
    assert Enum.all?(snap.core.work_items, fn {_, t} -> t.phase == :queued end)
    assert db_calc_node(a).status == :computing and db_calc_node(a).attempts == 1
  end
end
