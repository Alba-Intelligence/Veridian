defmodule Veridian.CalcStoreFenceReplayTest do
  @moduledoc """
  Replays the Quint traces of `models/compute/calc_store_fence.qnt` through the real
  `Veridian.Dispatcher`, `Veridian.CalcStore` and the database, with the adapter
  `Veridian.Test.CalcStoreFenceAdapter` (its moduledoc gives the mapping of the
  actions and what is compared). Policy section 7, D-059, D-104, D-106.

  The traces are the committed fixtures under `test/fixtures/traces/`. They are
  generated from the model with `quint run` (devenv, `--mbt`), with the same
  options as `veridian-traces` for the other models:

      quint run models/compute/calc_store_fence.qnt --main=calc_store_fence --max-steps=40 \\
        --max-samples=200 --n-traces=20 --seed=20261208 \\
        --out-itf="control_plane/test/fixtures/traces/calc_store_fence/trace_{seq}.itf.json" --mbt

      quint run models/compute/calc_store_fence.qnt --main=calc_store_fence_mutant_no_fence \\
        --invariant=countedOncePerKey --max-samples=5000 --max-steps=60 --seed=N \\
        --out-itf="control_plane/test/fixtures/traces/calc_store_fence_mutants/no_fence_seedN.itf.json" --mbt

  (The mutant traces are violation witnesses: one run per seed. Only those the
  code can schedule are replayed.)

  Every schedulable random fixture must replay to the end, and the replays must
  reach every action. Every mutant fixture is a negative control: the real
  dispatcher keeps the fence, so it must diverge. A calculation store that ignores the keys
  must diverge on the random fixtures too.
  """
  use Veridian.DataCase, async: false

  alias Veridian.Test.CalcStoreFenceAdapter

  @dir Path.expand("../fixtures/traces/calc_store_fence", __DIR__)
  @mdir Path.expand("../fixtures/traces/calc_store_fence_mutants", __DIR__)
  @random @dir |> Path.join("trace_*.itf.json") |> Path.wildcard() |> Enum.sort()
  @mutants @mdir |> Path.join("*.itf.json") |> Path.wildcard() |> Enum.sort()

  test "the fixtures are present" do
    assert length(@random) == 20, "generate the traces (see the moduledoc)"
    assert length(@mutants) >= 1, "generate the mutant traces (see the moduledoc)"
  end

  test "every schedulable random trace replays through the dispatcher, and they reach every action" do
    {scheduled, excluded} = Enum.split_with(@random, &CalcStoreFenceAdapter.schedulable?/1)
    results = for trace <- scheduled, do: {trace, replay(trace)}

    failures =
      for {trace, {:diverged, message}} <- results,
          do: "#{Path.basename(trace)}: #{message}"

    steps = for {_trace, {:ok, acts}} <- results, do: length(acts)
    acts = for {_trace, {:ok, acts}} <- results, act <- acts, do: act

    IO.puts(
      "calc_store_fence: #{length(scheduled)} traces replayed, #{length(excluded)} excluded " <>
        "(the takes of the model disagree on a priority), #{Enum.sum(steps)} steps"
    )

    IO.inspect(Enum.frequencies(acts), label: "calc_store_fence action/reply frequencies")

    assert failures == [], Enum.join(["traces that diverge:" | failures], "\n")

    missing = CalcStoreFenceAdapter.actions() -- Enum.map(acts, &elem(&1, 0))
    assert missing == [], "actions never replayed: #{inspect(missing)}"
  end

  test "each schedulable mutant trace diverges from the real dispatcher, not on scheduling" do
    schedulable = Enum.filter(@mutants, &CalcStoreFenceAdapter.schedulable?/1)
    assert schedulable != [], "no mutant trace the code can schedule"

    for trace <- schedulable do
      assert {:diverged, message} = replay(trace),
             "#{Path.basename(trace)}: the real dispatcher follows a mutant trace"

      assert message =~ "after step", "#{Path.basename(trace)}: #{message}"
      refute message =~ "assigned another calculation node", "#{Path.basename(trace)}: #{message}"
      IO.puts("negative control (mutant no_fence): #{Path.basename(trace)}: #{message}")
    end
  end

  test "a calculation store that ignores the keys diverges from the model" do
    {scheduled, _} = Enum.split_with(@random, &CalcStoreFenceAdapter.schedulable?/1)

    first =
      Enum.find_value(scheduled, fn trace ->
        case replay(trace, mode: :ignore_keys) do
          {:diverged, message} -> {Path.basename(trace), message}
          {:ok, _} -> nil
        end
      end)

    assert first, "the replay did not catch a calculation store that ignores the keys"
    IO.puts("negative control (ignore keys): #{elem(first, 0)}: #{elem(first, 1)}")
  end

  defp replay(trace, opts \\ []) do
    {:ok, CalcStoreFenceAdapter.replay(trace, opts)}
  rescue
    e in ExUnit.AssertionError -> {:diverged, "#{e.message}"}
  end
end
