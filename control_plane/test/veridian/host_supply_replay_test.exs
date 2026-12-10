defmodule Veridian.HostSupplyReplayTest do
  @moduledoc """
  Replays the Quint traces of `models/host_supply.qnt` through the real
  `Veridian.Host.Monitor`, `Heartbeat`, `Agent` and `Supervisor` (policy section 7,
  D-059). The adapter is `Veridian.Test.HostSupplyAdapter` (rejoins:
  `Veridian.Test.HostSupplyRejoin`, views: `Veridian.Test.HostSupplyViews`); its
  moduledoc gives the mapping of each model action, what is compared, and what is not.

  Fixtures: 20 random runs (fixed seed), 10 scenario runs of
  `models/host_supply_scenarios.qnt` (their actions from the `.then` chain), and
  9 violating runs of the mutants gated by a property.

  Every replayable action must be performed in a replay (a diverged replay counts the
  steps it performed before the divergence). Every random and scenario replay must
  match the model, except the divergences listed in `@known_divergences`, which are
  findings: each is asserted exactly, so a new or vanished divergence fails this test.
  Each mutant whose violated rule is observable through the monitor and the agents
  must diverge; the others are listed with the reason and must not diverge.

  The traces are the committed fixtures; they are regenerated only by
  `devenv shell -- veridian-traces`.
  """
  use ExUnit.Case, async: false

  alias Veridian.Test.{HostSupplyAdapter, Traces}

  # Model actions the adapter does not perform (WP8 and the dispatcher): tickets,
  # allocations and places, per-host node loss (all replay hosts share one node),
  # a ready from an earlier run (the code readies once, at join).
  @not_replayable ~w(assignTicket cpSeesDisconnect grant hostDown jobEnds leave
                     readyStale refuse releaseRetired report retire submit)

  # Mutants whose violated rule is on state the replay does not compare (tickets
  # or allocation places). Their violating runs must replay without divergence.
  @not_observable %{
    "duplicate_restart_ticket" => "tickets: oneOpenTicket, the dispatcher (WP8)",
    "restart_keeps_assign" => "tickets: noTicketOnDeadId, the dispatcher (WP8)",
    "release_on_zero_live" => "allocation release: releasedOnlyWhenJobEnded (WP8)",
    "room_ignores_retired" => "allocation places: withinArray (WP8)",
    "accept_gone_heartbeat" =>
      "the replay is cut at jobEnds (not replayable) before the violating receiveHb of a gone host",
    "no_self_fence" =>
      "the violating run has no self-fence step (selfFenceNoReply, selfFenceOnLoss, thaw): the " <>
        "code's own no-reply timer runs only at those steps in the replay"
  }

  # Divergences of the replay that are findings, as {fixture, step, action}.
  #   graceFreesPlaceTest 11 join: known WP8 gap. The rejoin at the fence (step 6) was
  #     made by the code with no room in the model, so the code's new incarnation was
  #     stamped at t=0; the model's join at t=3 stamps 3. Code: the Agent rejoins at
  #     once (D-112, no place check until WP8).
  # (The earlier receiveAck-to-a-due-host finding is closed: the model's receiveAck now
  # fences a due host in the same step, as the code does, and the adapter claims the
  # rejoin for it like a selfFence step.)
  @known_divergences [
    {"graceFreesPlaceTest", 11, "join"}
  ]

  # Eager rejoins the model does not make, as {fixture, step, action}. The code's agent
  # started a new incarnation at the step; the model's rejoinId (on the pre-state) is -1
  # there, verified from the traces. Known gap, WP8 (no place check), and the order-fence
  # path (a beat from a gone host, which the model never rejoins).
  @unmodelled_rejoins [
    # trace_15 22 selfFenceNoReply: host 1 (of the previous run, joining, running and due)
    # with no room: allocation 1 holds two places (host 1, and host 2 frozen).
    {"trace_15.itf.json", 22, "selfFenceNoReply"},
    # graceFreesPlaceTest 6: after the restart host 0 is present (unheard) and holds the
    # only place: no room.
    {"graceFreesPlaceTest", 6, "selfFenceOnLoss"},
    # lateReportRejectedTest 12: host 0 was declared lost at the tick; the model rejoins
    # only a present host (cpPres not PGone).
    {"lateReportRejectedTest", 12, "thaw"},
    # rejoinAfterFenceTest 6: host 0 is partitioned but present, and holds the only
    # place: no room.
    {"rejoinAfterFenceTest", 6, "selfFenceOnLoss"},
    # restartFencesHostTest 9: a beat from a host of the previous run fences it (the
    # order-fence path); the model never rejoins on a beat's fence.
    {"restartFencesHostTest", 9, "receiveHb"},
    # resumedDueStopsFirstTest 9: host 0 is 3 ticks silent, present, holds the only
    # place: no room.
    {"resumedDueStopsFirstTest", 9, "thaw"}
  ]

  test "the fixtures are present and current" do
    assert length(Traces.host_supply_traces()) == 20, "run veridian-traces"
    assert length(Traces.host_supply_scenario_traces()) == 10, "run veridian-traces"
    assert length(Traces.host_supply_mutant_traces()) == 9, "run veridian-traces"

    assert Traces.recorded_host_supply_models_hash() == Traces.current_host_supply_models_hash(),
           "the host_supply traces are stale for the model files: run veridian-traces"
  end

  test "the not-replayable list is exactly the model's actions the adapter does not perform" do
    assert HostSupplyAdapter.not_replayable() == @not_replayable

    assert Enum.sort(HostSupplyAdapter.replayable() ++ HostSupplyAdapter.not_replayable()) ==
             Enum.sort(Traces.host_supply_actions())
  end

  test "every random and scenario replay matches the model, except the listed divergences" do
    diverged =
      for {name, path, opts} <- fixtures(),
          {:diverged, info} <- [HostSupplyAdapter.replay(path, opts)],
          do: {name, info}

    found = for {name, info} <- diverged, do: {name, info.step, info.action}
    texts = for {name, info} <- diverged, do: "#{name}: " <> HostSupplyAdapter.describe(info)

    assert found == @known_divergences,
           Enum.join(["divergences from the model: #{inspect(found)}" | texts], "\n")

    for {name, path, opts} <- fixtures(),
        {:ok, report} <- [HostSupplyAdapter.replay(path, opts)] do
      assert Map.keys(report.skipped) -- @not_replayable == [],
             "#{name}: skipped a replayable action"
    end
  end

  test "every replayable action is performed in the random or the scenario replays" do
    performed =
      for {_name, path, opts} <- fixtures(),
          report <- [performed_of(HostSupplyAdapter.replay(path, opts))],
          action <- report,
          uniq: true,
          do: action

    missing = HostSupplyAdapter.replayable() -- performed
    assert missing == [], "replayable actions never performed: #{inspect(missing)}"
  end

  test "the eager rejoins the model does not make are exactly the listed ones" do
    found =
      for {name, path, opts} <- fixtures(),
          entry <- eager_of(HostSupplyAdapter.replay(path, opts)),
          do: {name, entry.step, entry.action}

    assert found == @unmodelled_rejoins, "eager rejoins: #{inspect(found)}"
  end

  test "each mutant's violating run diverges, except those listed as not observable" do
    mismatches =
      for {name, trace} <- Traces.host_supply_mutant_traces(),
          result = HostSupplyAdapter.replay(trace),
          not expected_mutant_result?(name, result),
          do:
            "#{name}: expected #{if Map.has_key?(@not_observable, name), do: "no divergence", else: "a divergence"}, got #{inspect(result)}"

    assert mismatches == [], Enum.join(["mutant mismatches:" | mismatches], "\n")
  end

  defp expected_mutant_result?(name, result) do
    case {Map.has_key?(@not_observable, name), result} do
      {true, {:ok, _report}} -> true
      {false, {:diverged, _info}} -> true
      _ -> false
    end
  end

  # The actions a replay performed: all of a finished replay, the ones before the
  # divergence of a diverged one.
  defp performed_of({:ok, report}), do: report.replayed
  defp performed_of({:diverged, info}), do: Map.get(info, :replayed, [])

  # The eager entries of a replay, whether it ran to its end or diverged.
  defp eager_of({:ok, report}), do: report.eager
  defp eager_of({:diverged, info}), do: Map.get(info, :eager, [])

  defp fixtures do
    random = for path <- Traces.host_supply_traces(), do: {Path.basename(path), path, []}

    scenarios =
      for path <- Traces.host_supply_scenario_traces() do
        name = Path.basename(path, ".itf.json")
        {name, path, scenario: name}
      end

    random ++ scenarios
  end
end
