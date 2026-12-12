defmodule Veridian.DispatcherReplayTest do
  @moduledoc """
  Replays the Quint traces of `models/compute/bundled_dispatch.qnt` through the real
  `Veridian.Dispatcher` process, with the calculation store and the database (policy
  section 7, D-059). After every step the projection of the dispatcher, the
  calc_store, the recorded calculation store calls, the timers and the fake workers must equal
  the model state. The pure core is replayed by `dispatch_replay_test.exs`.

  The traces are the committed fixtures; they are not regenerated here. Each
  fixture is replayed once: one test replays all random fixtures and the
  scenarios and collects the actions, so the coverage check needs no second pass.
  The suite has no `:slow` convention, so nothing is tagged.
  """
  use Veridian.DataCase, async: false

  alias Veridian.Test.{DispatchAdapter, DispatcherCalcStoreAdapter, Itf, Replay, Traces}
  alias Veridian.Test.DispatcherCalcStoreAdapter.DropCountCalcStore

  @random_traces Traces.dispatch_traces()
  @scenarios Traces.dispatch_scenarios()

  test "the fixtures are present" do
    assert length(@random_traces) == 20, "run veridian-traces"
    assert length(@scenarios) == 7, "run veridian-traces"
    assert length(Traces.dispatch_mutant_traces()) == 1, "run veridian-traces"
  end

  # Every fixture, once: a failure names the trace, and the actions the code
  # replayed are checked against every action of the model.
  test "the committed fixtures replay through the dispatcher and reach every action" do
    random =
      Enum.flat_map(@random_traces, fn trace ->
        in_trace(trace, fn -> DispatcherCalcStoreAdapter.replay_named(trace) end)
      end)

    scenario =
      Enum.flat_map(@scenarios, fn trace ->
        in_trace(trace, fn -> DispatcherCalcStoreAdapter.replay_inferred(trace) end)
      end)

    missing = Traces.dispatch_actions() -- Enum.uniq(random ++ scenario)
    assert missing == [], "actions never replayed: #{inspect(missing)}"
  end

  # The replay's commit handling relies on the model's commit following the
  # receive of the same worker. Checked on every fixture, without the database.
  test "every commit follows the receive of its own worker in every fixture" do
    for trace <- @random_traces do
      assert [] == commit_violations(named_actions(trace)),
             "#{Path.basename(trace)}: a regenerated trace delays a commit; the dispatcher commits with the last report"
    end

    for trace <- @scenarios do
      assert [] == commit_violations(inferred_actions(trace)),
             "#{Path.basename(trace)}: a regenerated trace delays a commit; the dispatcher commits with the last report"
    end
  end

  test "the commit guard flags a delayed commit and accepts an adjacent one" do
    bad = [
      {"takeBundle", %{w: "w1"}},
      {"receive", %{w: "w1", n: 0}},
      {"declareLost", %{w: "w2"}},
      {"commitBundle", %{w: "w1"}}
    ]

    good = [
      {"takeBundle", %{w: "w1"}},
      {"receive", %{w: "w1", n: 0}},
      {"commitBundle", %{w: "w1"}}
    ]

    assert commit_violations(bad) == [3]
    assert commit_violations(good) == []
  end

  # Negative control from the model: a trace that leaves reported work items behind.
  # The code reaps them, so it must part from the model where a worker stops.
  test "the mutant trace (no reaping of reported work items) diverges where a worker stops" do
    [trace] = Traces.dispatch_mutant_traces()

    error =
      assert_raise ExUnit.AssertionError, fn ->
        DispatcherCalcStoreAdapter.replay_named(trace)
      end

    # A process exit (procDies) is a worker stop too: it requeues reported work items in
    # the code (dispatch.ex worker_gone/4, mode :exit) and in the model (stopWith).
    assert error.message =~
             ~r/after step \d+ \((declareLost|computeTimeout|startTimeout|procDies)\)/
  end

  # Planted bug: a calculation store that answers a count without counting the calculation node. The
  # scenario where a start timeout counts an attempt against the next work item must diverge there,
  # on the attempts of the counted calculation node.
  test "a calculation store that does not count diverges from the model at the count" do
    trace = scenario!("startTimeoutTest")

    error =
      assert_raise ExUnit.AssertionError, fn ->
        DispatcherCalcStoreAdapter.replay_inferred(trace, calc_store: DropCountCalcStore)
      end

    assert error.message =~ ~r/after step \d+ \(startTimeout\)/
    assert error.message =~ "attempts:"
  end

  # Helpers --------------------------------------------------------------------

  # Runs a replay and names the trace in its failure message.
  defp in_trace(trace, fun) do
    fun.()
  rescue
    e in ExUnit.AssertionError ->
      reraise %{e | message: "#{Path.basename(trace)}: " <> e.message}, __STACKTRACE__
  end

  defp named_actions(trace) do
    [_init | steps] = Itf.load!(trace)
    for st <- steps, do: {st["actionTaken"], Replay.picks(st)}
  end

  defp inferred_actions(trace) do
    for {_state, action, picks} <- Replay.inferred_steps(DispatchAdapter, trace),
        action != nil,
        do: {action, picks}
  end

  # Indices of commits that do not directly follow a receive of the same worker.
  defp commit_violations(actions) do
    actions
    |> Enum.with_index()
    |> Enum.filter(fn {{action, _picks}, _k} -> action == "commitBundle" end)
    |> Enum.reject(fn {{_action, picks}, k} ->
      k > 0 and follows_receive?(Enum.at(actions, k - 1), picks)
    end)
    |> Enum.map(fn {_step, k} -> k end)
  end

  defp follows_receive?({"receive", prev}, picks), do: Map.get(prev, :w) == Map.get(picks, :w)
  defp follows_receive?(_, _), do: false

  defp scenario!(name) do
    matches = Enum.filter(@scenarios, &(Path.basename(&1) == "#{name}.itf.json"))
    assert [trace] = matches, "no scenario trace for #{name}; run veridian-traces"
    trace
  end
end
