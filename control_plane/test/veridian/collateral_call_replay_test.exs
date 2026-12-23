defmodule Veridian.CollateralCallReplayTest do
  @moduledoc """
  Replays the Quint traces of `models/collateral/collateral_call.qnt` against the pure
  collateral call core (`Veridian.Collateral.Lifecycle`, `SettlementLifecycle`,
  `BalanceLifecycle`) through `Veridian.Test.CollateralCallAdapter` (policy section 7,
  D-059; design note collateral-call-records-design.md sections D and E).

  After every step the environment (`network`, `delivered`, `faults`) is compared first:
  a mismatch there means the code could not schedule the model's step, which is never
  evidence either way ("a mutant trace not schedulable is not evidence"). Then every
  lifecycle variable is compared; a difference is a divergence, reported with the
  variables that differ. A difference on a correct-model trace is a finding, never a
  test to adjust (policy section 9).

    * `fixtures/traces/collateral_call/`: 20 random runs (`--mbt`), each must match.
    * `fixtures/traces/collateral_call_scenarios/`: the 13 scenarios (`quint test`), each
      must match.
    * `fixtures/traces/collateral_call_mutants/`: one violating run per mutant; the code
      keeps the control each mutant removes, so each must diverge, on its named variable.
  """
  use ExUnit.Case, async: true

  alias Veridian.Test.{CollateralCallAdapter, Replay, Traces}

  # The variable on which each mutant must diverge first (design note section E).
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

  @event_kinds ~w(collateral_call_issued collateral_call_agreed collateral_call_disputed
                  dispute_resolved collateral_call_cancelled settlement_instructed
                  settlement_confirmed settlement_failed settlement_reinstructed
                  collateral_balance_reported)a
  @outcome_kinds [:applied, :parked, :unchanged, :exception]

  test "trace fixtures exist: 20 random, 13 scenarios, 10 mutants" do
    assert length(Traces.collateral_call_traces()) == 20, "run veridian-traces"
    assert length(Traces.collateral_call_scenario_traces()) == 13, "run veridian-traces"

    assert Enum.sort(Enum.map(Traces.collateral_call_mutant_traces(), &elem(&1, 0))) ==
             Enum.sort(Map.keys(@mutant_variable)),
           "run veridian-traces"
  end

  test "traces were written from the current model files" do
    assert Traces.current_collateral_call_models_hash() ==
             Traces.recorded_collateral_call_models_hash(),
           "models/collateral/collateral_call*.qnt or entities.qnt changed since the traces were written; run veridian-traces"
  end

  for trace <- Traces.collateral_call_traces() do
    @trace trace
    test "random trace #{Path.basename(trace)} matches the model after every step" do
      assert_matches(@trace)
    end
  end

  for trace <- Traces.collateral_call_scenario_traces() do
    @trace trace
    test "scenario #{Path.basename(trace, ".itf.json")} matches the model after every step" do
      assert_matches(@trace)
    end
  end

  test "the Replay contract (candidates, try_action) reproduces every scenario by inference" do
    for trace <- Traces.collateral_call_scenario_traces() do
      assert Replay.inferred(CollateralCallAdapter, trace) != [], Path.basename(trace)
    end
  end

  test "the committed traces reach every intake event and every outcome kind" do
    deliveries =
      for trace <- Traces.collateral_call_traces() ++ Traces.collateral_call_scenario_traces(),
          {:ok, report} = CollateralCallAdapter.replay(trace),
          delivery <- report.deliveries,
          do: delivery

    kinds = deliveries |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    outcomes = deliveries |> Enum.map(&outcome_kind(elem(&1, 1))) |> Enum.uniq()

    IO.inspect(Enum.frequencies_by(deliveries, &{elem(&1, 0), outcome_kind(elem(&1, 1))}),
      label: "collateral call deliveries (event kind, outcome)"
    )

    assert @event_kinds -- kinds == [],
           "intake events never delivered: #{inspect(@event_kinds -- kinds)}"

    assert @outcome_kinds -- outcomes == [],
           "outcomes never reached: #{inspect(@outcome_kinds -- outcomes)}"
  end

  for {name, trace} <- Traces.collateral_call_mutant_traces() do
    @name name
    @trace trace
    test "mutant #{name} diverges from the code on #{Map.get(@mutant_variable, name, "?")}" do
      expected = Map.fetch!(@mutant_variable, @name)

      case CollateralCallAdapter.replay(@trace) do
        {:diverged, info} ->
          IO.puts(
            "negative control (mutant #{@name}): step #{info.step} #{inspect(info.action)}: #{inspect(info.variables)}"
          )

          assert expected in info.variables,
                 "mutant #{@name} diverged on #{inspect(info.variables)} at step #{info.step}, not on #{expected}"

        {:not_schedulable, info} ->
          flunk(
            "mutant #{@name}: not schedulable at step #{info.step} (#{info.reason}); a trace not schedulable is not evidence"
          )

        {:ok, _report} ->
          flunk("mutant #{@name}: the code follows the mutant trace to its end")
      end
    end
  end

  test "negative control: an environment mismatch is reported as not schedulable, never as a divergence" do
    [trace | _] = Traces.collateral_call_scenario_traces()
    assert {:not_schedulable, info} = CollateralCallAdapter.replay(trace, extra_fault: true)
    assert info.reason =~ "faults"
  end

  defp assert_matches(trace) do
    case CollateralCallAdapter.replay(trace) do
      {:ok, report} ->
        assert report.steps > 0

      {:diverged, info} ->
        flunk(
          "FINDING: #{Path.basename(trace)} diverges after step #{info.step} #{inspect(info.action)} " <>
            "on #{inspect(info.variables)}\n#{info.details}"
        )

      {:not_schedulable, info} ->
        flunk("#{Path.basename(trace)}: not schedulable at step #{info.step}: #{info.reason}")
    end
  end

  defp outcome_kind({:exception, _kind, _reason}), do: :exception
  defp outcome_kind(outcome), do: outcome
end
