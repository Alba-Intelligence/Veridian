defmodule Veridian.Worker.GroupTest do
  @moduledoc """
  `Veridian.Worker.Group`: a restart of the Dispatcher stops every worker Port
  started after it, before the new Dispatcher registers (rest_for_one).
  """
  use ExUnit.Case, async: false

  alias Veridian.Dispatcher
  alias Veridian.Worker.{Group, Port, PortTransport}

  @fake_worker Path.expand("../../support/fake_worker.exs", __DIR__)

  test "killing the Dispatcher stops the Ports under the group and restarts the Dispatcher" do
    n = System.unique_integer([:positive])
    name = :"group_dispatcher_#{n}"
    registry = :"group_registry_#{n}"
    supervisor = :"group_supervisor_#{n}"

    {:ok, group} =
      Group.start_link(
        dispatcher: [
          name: name,
          mode: :manual,
          transport: {PortTransport, %{registry: registry}}
        ],
        registry: registry,
        supervisor: supervisor
      )

    old_dispatcher = Process.whereis(name)
    assert is_pid(old_dispatcher)

    # A worker that starts, sends nothing and waits: the Port is the process under test.
    ref = {:group_test, n}

    {:ok, port} =
      DynamicSupervisor.start_child(
        supervisor,
        {Port,
         worker_ref: ref,
         dispatcher: name,
         registry: registry,
         expected_build: "group-test",
         executable: System.find_executable("elixir"),
         args: ["-pa", Path.dirname(to_string(:code.which(Jason))), @fake_worker],
         env: [{"FAKE_WORKER_SCRIPT", Jason.encode!([%{"hang" => true}])}]}
      )

    assert [{^port, _}] = Registry.lookup(registry, ref)
    monitor = Process.monitor(port)

    Process.exit(old_dispatcher, :kill)

    # The Port goes down before the new Dispatcher is running.
    assert_receive {:DOWN, ^monitor, :process, ^port, _reason}, 10_000

    new_dispatcher = wait_for_restart(name, old_dispatcher)
    assert is_pid(new_dispatcher) and new_dispatcher != old_dispatcher
    assert Process.alive?(group)
    assert Registry.lookup(registry, ref) == []
    assert DynamicSupervisor.count_children(supervisor).active == 0
    assert Dispatcher.snapshot(name).core.workers == %{}
  end

  # The restarted Dispatcher registers under the same name, once the group has
  # restarted it. Bounded: up to 5 s.
  defp wait_for_restart(name, old, tries \\ 250) do
    case Process.whereis(name) do
      pid when is_pid(pid) and pid != old ->
        pid

      _ when tries == 0 ->
        nil

      _ ->
        Process.sleep(20)
        wait_for_restart(name, old, tries - 1)
    end
  end
end
