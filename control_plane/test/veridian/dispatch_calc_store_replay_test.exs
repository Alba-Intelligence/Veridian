defmodule Veridian.DispatchCalcStoreReplayTest do
  @moduledoc """
  Replays the Quint traces of `models/compute/dispatch_calc_store.qnt` through the real
  `Veridian.Dispatcher` process, with the calculation store and the database (policy
  section 7, D-059). The adapter is `Veridian.Test.DispatchCalcStoreAdapter`: its
  moduledoc gives the mapping (each model action is one event of the code) and
  what is not compared.

  Every random fixture must replay to the end and reach every action. Every
  mutant fixture is a trace of a negative control: the real dispatcher does not
  implement the removed control, so each must diverge.

  The traces are the committed fixtures; they are regenerated only by
  `devenv shell -- veridian-traces`.
  """
  use Veridian.DataCase, async: false

  alias Veridian.Test.DispatchCalcStoreAdapter

  @dir Path.expand("../../fixtures/traces/dispatch_calc_store", __DIR__)
  @mdir Path.expand("../../fixtures/traces/dispatch_calc_store_mutants", __DIR__)
  @random @dir |> Path.join("trace_*.itf.json") |> Path.wildcard() |> Enum.sort()
  @mutants @mdir |> Path.join("*.itf.json") |> Path.wildcard() |> Enum.sort()

  test "the fixtures are present" do
    assert length(@random) == 20, "run veridian-traces"
    assert length(@mutants) == 6, "run veridian-traces"
  end

  test "every random fixture replays through the dispatcher, and they reach every action" do
    results = for trace <- @random, do: {trace, replay(trace)}

    failures =
      for {trace, {:diverged, message}} <- results,
          do: "#{Path.basename(trace)}: #{message}"

    assert failures == [], Enum.join(["fixtures that diverge:" | failures], "\n")

    replayed = for {_trace, {:ok, acts}} <- results, act <- acts, uniq: true, do: act
    missing = DispatchCalcStoreAdapter.actions() -- replayed
    assert missing == [], "actions never replayed: #{inspect(missing)}"
  end

  test "each mutant trace diverges from the real dispatcher" do
    for trace <- @mutants do
      assert {:diverged, message} = replay(trace),
             "#{Path.basename(trace)}: the real dispatcher follows a mutant trace"

      assert message =~ "after step", "#{Path.basename(trace)}: #{message}"
    end
  end

  defp replay(trace) do
    {:ok, DispatchCalcStoreAdapter.replay(trace)}
  rescue
    e in ExUnit.AssertionError -> {:diverged, "#{e.message}"}
  end
end
