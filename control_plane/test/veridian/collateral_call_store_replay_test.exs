defmodule Veridian.CollateralCallStoreReplayTest do
  @moduledoc """
  Replays the Quint traces of `models/collateral/collateral_call.qnt` through
  `Veridian.Collateral.Intake` on the real database, with the adapter
  `Veridian.Test.CollateralCallStoreAdapter` (design note collateral-call-records-design.md
  sections D and E, task F-8; policy section 7, D-059). After every step the rows are
  loaded back and projected onto the model's variables; the projection is the one the
  pure replay uses (`Veridian.Test.CollateralCallProjection`).

  The environment (`network`, `delivered`, `faults`) is compared first: a mismatch is
  "not schedulable", never evidence. A difference on a correct-model trace is a finding,
  never a test to adjust (policy section 9).

    * the 20 random runs and the 13 scenarios must match after every step;
    * each of the 10 mutant runs must diverge on its named variable (the code keeps the
      control the mutant removes), never by not being schedulable;
    * negative controls: a store that loses every delivered event diverges, and an
      environment mismatch is reported as not schedulable.

  Each trace is its own test: `Veridian.DataCase` truncates the collateral tables
  before each one, and the adapter's `init/0` truncates them again.
  """
  use Veridian.DataCase, async: false

  alias Veridian.Test.{CollateralCallStoreAdapter, Traces}

  # The variable on which each mutant must diverge (design note section E); the same
  # table as collateral_call_replay_test.exs, which replays the pure core.
  @mutant_variable %{
    "no_supersede" => "collateralCalls",
    "drop_early_confirmation" => "parked",
    "arrival_order" => "balApplied",
    "over_instruct" => "settlements",
    "count_duplicate" => "countedTimes",
    "supersede_pending" => "collateralCalls",
    "fail_reverses" => "settlements",
    "stale_break" => "breakOpen",
    "undisputed_held" => "settlements",
    "settle_early" => "collateralCalls"
  }

  test "trace fixtures exist: 20 random, 13 scenarios, 10 mutants" do
    assert length(Traces.collateral_call_traces()) == 20, "run veridian-traces"
    assert length(Traces.collateral_call_scenario_traces()) == 13, "run veridian-traces"

    assert Enum.sort(Enum.map(Traces.collateral_call_mutant_traces(), &elem(&1, 0))) ==
             Enum.sort(Map.keys(@mutant_variable)),
           "run veridian-traces"
  end

  for trace <- Traces.collateral_call_traces() do
    @trace trace
    test "random trace #{Path.basename(trace)} matches the model on the store after every step" do
      assert_matches(@trace)
    end
  end

  for trace <- Traces.collateral_call_scenario_traces() do
    @trace trace
    test "scenario #{Path.basename(trace, ".itf.json")} matches the model on the store after every step" do
      assert_matches(@trace)
    end
  end

  for {name, trace} <- Traces.collateral_call_mutant_traces() do
    @name name
    @trace trace
    test "mutant #{name} diverges from the store on #{Map.get(@mutant_variable, name, "?")}" do
      expected = Map.fetch!(@mutant_variable, @name)

      case CollateralCallStoreAdapter.replay(@trace) do
        {:diverged, info} ->
          IO.puts(
            "negative control (store, mutant #{@name}): step #{info.step} #{inspect(info.action)}: #{inspect(info.variables)}"
          )

          assert expected in info.variables,
                 "mutant #{@name} diverged on #{inspect(info.variables)} at step #{info.step}, not on #{expected}"

        {:not_schedulable, info} ->
          flunk(
            "mutant #{@name}: not schedulable at step #{info.step} (#{info.reason}); a trace not schedulable is not evidence"
          )

        {:ok, _report} ->
          flunk("mutant #{@name}: the store follows the mutant trace to its end")
      end
    end
  end

  test "negative control: a store that loses every delivered event diverges from the model" do
    [trace | _] = Traces.collateral_call_scenario_traces()

    assert {:diverged, info} = CollateralCallStoreAdapter.replay(trace, lose_deliveries: true),
           "the projection did not notice that nothing was written to the database"

    # The outcome is compared too; the projection of the rows must see the loss itself.
    assert info.variables -- ["outcome"] != [],
           "only the outcome differs: the projection did not read the database"

    IO.puts(
      "negative control (store loses deliveries): #{Path.basename(trace)} step #{info.step}: #{inspect(info.variables)}"
    )
  end

  test "negative control: an environment mismatch is reported as not schedulable, never as a divergence" do
    [trace | _] = Traces.collateral_call_scenario_traces()
    assert {:not_schedulable, info} = CollateralCallStoreAdapter.replay(trace, extra_fault: true)
    assert info.reason =~ "faults"
  end

  defp assert_matches(trace) do
    case CollateralCallStoreAdapter.replay(trace) do
      {:ok, report} ->
        assert report.steps > 0

      {:diverged, info} ->
        flunk(
          "FINDING: #{Path.basename(trace)} diverges on the store after step #{info.step} " <>
            "#{inspect(info.action)} on #{inspect(info.variables)}\n#{info.details}"
        )

      {:not_schedulable, info} ->
        flunk("#{Path.basename(trace)}: not schedulable at step #{info.step}: #{info.reason}")
    end
  end
end
