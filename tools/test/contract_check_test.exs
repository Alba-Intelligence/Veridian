# Run from the repository root:
#   nice -n 10 elixir tools/test/contract_check_test.exs
# Needs `allium` and `quint` (0.33.1) on PATH. Spike S2 (docs/design/contract-compiler-spikes.md
# section 2): status transitions of the Quint models against the Allium transition graphs.
# Negative controls NC-S2-0 to NC-S2-4 run on copies (tools/test/fixtures/contract_check/) placed in
# a temporary tree; the real models, specs and mappings are never edited.
System.put_env("CONTRACT_CHECK_LIB", "1")
Code.require_file(Path.expand("../contract_check/contract_check.exs", __DIR__))
ExUnit.start(timeout: 600_000)

defmodule ContractCheckTest do
  use ExUnit.Case, async: false

  @root Path.expand("../..", __DIR__)
  @fixtures Path.expand("fixtures/contract_check", __DIR__)
  @script Path.join(@root, "tools/contract_check/contract_check.exs")
  @map_graph "tools/contract_check/mappings/calc_graph.json"
  @map_fence "tools/contract_check/mappings/calc_store_fence.json"
  @spec_02 "specs/calculation/02-calculation-graph.allium"
  @fence_traces Path.join(@root, "control_plane/test/fixtures/traces/calc_store_fence")
  @mutant_traces Path.join(@root, "control_plane/test/fixtures/traces/calc_store_fence_mutants")
  # Test sizes (the spike sizes, 2000 runs of 60 steps, are run from the CLI; see tools/README.md).
  @sim [runs: 400, steps: 60, seed: "17"]

  # A temporary root holding copies of the files the checks read; `overrides` replaces some of
  # them ({relative destination, source path}). Mappings are copied too, edited by `edit_map`.
  defp tree(overrides, edit_map \\ fn _name, m -> m end) do
    dir = Path.join(System.tmp_dir!(), "contract_check_#{System.unique_integer([:positive])}")

    files = [
      "models/entities.qnt",
      "models/calculation/calc_graph.qnt",
      "models/calculation/calc_graph_instances.qnt",
      "models/compute/calc_store_fence.qnt",
      @spec_02
    ]

    for f <- files do
      dest = Path.join(dir, f)
      File.mkdir_p!(Path.dirname(dest))
      File.cp!(Path.join(@root, f), dest)
    end

    for {dest, src} <- overrides, do: File.cp!(src, Path.join(dir, dest))

    for m <- [@map_graph, @map_fence] do
      {:ok, map} = JSON.decode(File.read!(Path.join(@root, m)))
      dest = Path.join(dir, m)
      File.mkdir_p!(Path.dirname(dest))
      File.write!(dest, JSON.encode!(edit_map.(Path.basename(m, ".json"), map)))
    end

    dir
  end

  defp errors!(result) do
    assert {:error, msgs} = result
    Enum.join(msgs, "\n")
  end

  defp rejected!(result) do
    assert {:rejected, msgs, _report} = result
    Enum.join(msgs, "\n")
  end

  defp fixture(name), do: Path.join(@fixtures, name)
  defp traces(dir), do: dir |> File.ls!() |> Enum.filter(&String.ends_with?(&1, ".itf.json")) |> Enum.sort() |> Enum.map(&Path.join(dir, &1))

  # --- generation and the mapping (no-silent-drop) -------------------------------------------

  test "real models: observers are generated, marked GENERATED, deterministic, and typecheck" do
    for m <- [@map_graph, @map_fence] do
      {out, status} =
        System.cmd("elixir", [@script, "generate", "--mapping", m], cd: @root, stderr_to_stdout: true,
          env: [{"CONTRACT_CHECK_LIB", nil}])

      assert status == 0, out
      assert {:ok, text, rel} = ContractCheck.generate(m, root: @root)
      assert text == File.read!(Path.join(@root, rel))
      assert text =~ ~r/^\/\/ GENERATED FROM ALLIUM: do not edit\n\/\/ GENERATED from .* by tools\/contract_check; do not edit\./
      assert text =~ "val transitionsAllowed"
      assert text =~ "val terminalStays"
      assert text =~ "action obsInit"
      assert text =~ "action obsStep"
      {tc, tc_status} = System.cmd("quint", ["typecheck", rel], cd: @root, stderr_to_stdout: true)
      assert tc_status == 0, tc
    end

    assert {:ok, a, _} = ContractCheck.generate(@map_graph, root: @root)
    assert a =~ "val notReached_CalculationNode_computing_pending"
    assert a =~ "val notReached_PlannedStep_waiting_done"
    assert length(Regex.scan(~r/val notReached_/, a)) == 12
  end

  test "a spec status value the mapping does not name is refused" do
    dir = tree([], fn
      "calc_store_fence", m -> update_in(m, ["statuses", "CalculationNode.status", "variants"], &Map.delete(&1, "complete"))
      _, m -> m
    end)

    msg = errors!(ContractCheck.generate(@map_fence, root: dir))
    assert msg =~ "CalculationNode.status: spec value complete has no variant in the mapping"
    assert msg =~ "Quint variant LComplete"
  end

  test "NC-S2-4a: a Quint variant left unmapped (LFailed) is refused by the no-silent-drop check" do
    dir = tree([], fn
      "calc_store_fence", m -> update_in(m, ["statuses", "CalculationNode.status", "variants"], &Map.delete(&1, "failed"))
      _, m -> m
    end)

    msg = errors!(ContractCheck.generate(@map_fence, root: dir))
    assert msg =~ "Quint variant LFailed of type CalcStoreSt (variable status) is neither mapped to a status of CalculationNode.status nor declared as none"
  end

  test "NC-S2-4b: LFailed mapped to complete is refused (complete mapped twice, failed unmapped)" do
    dir = tree([], fn
      "calc_store_fence", m ->
        update_in(m, ["statuses", "CalculationNode.status", "variants"], fn v ->
          v |> Map.delete("failed") |> Map.put("complete", "LFailed")
        end)

      _, m -> m
    end)

    msg = errors!(ContractCheck.generate(@map_fence, root: dir))
    assert msg =~ "spec value failed has no variant in the mapping"
    assert msg =~ "Quint variant LComplete"
  end

  test "NC-S2-4c (limit, characterisation): a bijective swap complete<->failed passes every check" do
    dir = tree([], fn
      "calc_store_fence", m ->
        update_in(m, ["statuses", "CalculationNode.status", "variants"], fn v ->
          v |> Map.put("complete", "LFailed") |> Map.put("failed", "LComplete")
        end)

      _, m -> m
    end)

    # The mapping is trusted base: a consistent mislabelling of two terminal statuses with the
    # same incoming edge is not detectable from status changes alone.
    assert {:ok, _report} = ContractCheck.check_traces(@map_fence, traces(@fence_traces), root: dir)
  end

  test "a transition graph the mapping neither observes nor excludes is refused" do
    dir = tree([], fn
      "calc_store_fence", m -> update_in(m, ["graphs_not_observed"], &Map.delete(&1, "PlannedStep.status"))
      _, m -> m
    end)

    msg = errors!(ContractCheck.generate(@map_fence, root: dir))
    assert msg =~ "spec transition graph PlannedStep.status is neither observed nor excluded"
  end

  test "a none variant without a reason or without creation targets is refused" do
    dir = tree([], fn
      "calc_graph", m ->
        m
        |> put_in(["statuses", "CalculationNode.status", "none", "NoCalcNode", "reason"], "")
        |> put_in(["statuses", "PlannedStep.status", "none", "NoStep", "creation"], [])

      _, m -> m
    end)

    msg = errors!(ContractCheck.generate(@map_graph, root: dir))
    assert msg =~ "CalculationNode.status: none variant NoCalcNode has no reason"
    assert msg =~ "PlannedStep.status: none variant NoStep declares no creation status"
  end

  test "a status variable or type the model does not declare is refused" do
    dir = tree([], fn
      "calc_store_fence", m -> put_in(m, ["statuses", "CalculationNode.status", "var"], "statusX")
      _, m -> m
    end)

    msg = errors!(ContractCheck.generate(@map_fence, root: dir))
    assert msg =~ "variable statusX: int -> CalcStoreSt is not declared in models/compute/calc_store_fence.qnt"
  end

  # --- second route: ITF checker over the committed fixture traces -----------------------------

  test "ITF route: the 20 committed calc_store_fence traces conform; edges and counts as in plan 1.2" do
    assert {:ok, report} = ContractCheck.check_traces(@map_fence, traces(@fence_traces), root: @root)
    assert report.states == 718
    assert report.edges["CalculationNode.status: pending -> computing"] == 40
    assert report.edges["CalculationNode.status: computing -> complete"] == 16
    assert report.edges["CalculationNode.status: computing -> failed"] == 24
    assert report.edges["CalculationNode.status: computing -> pending"] == 0
  end

  test "ITF route: the no_fence mutant traces pass the status graph (it needs a rule contract, S3)" do
    assert {:ok, _} = ContractCheck.check_traces(@map_fence, traces(@mutant_traces), root: @root)
  end

  test "NC-S2-2 (ITF route): spec 02 without computing -> failed is rejected on the fixtures" do
    dir = tree([{@spec_02, fixture("nc_s2_2_02-calculation-graph.allium")}])
    msg = rejected!(ContractCheck.check_traces(@map_fence, traces(@fence_traces), root: dir))
    assert msg =~ "CalculationNode.status: computing -> failed is not an edge of the Allium transition graph"
    assert msg =~ ~r/action (retry|timeout|workerExits)/

    {out, status} =
      System.cmd("elixir", [@script, "itf", "--mapping", @map_fence, "--root", dir | traces(@fence_traces)],
        stderr_to_stdout: true, env: [{"CONTRACT_CHECK_LIB", nil}])

    assert status == 1
    assert out =~ "computing -> failed is not an edge"
  end

  # --- first route: simulation of the observer module ------------------------------------------

  test "simulation: the correct calc_graph (fixed instance) and calc_store_fence pass" do
    assert {:ok, g} = ContractCheck.simulate(@map_graph, [root: @root] ++ @sim)
    assert g.edges["CalculationNode.status: computing -> pending"] > 0
    assert {:ok, f} = ContractCheck.simulate(@map_fence, [root: @root] ++ @sim)
    assert f.edges["CalculationNode.status: computing -> failed"] > 0
    assert f.edges["CalculationNode.status: computing -> pending"] == 0
  end

  test "NC-S2-0 (model): crash accepts Failed; failed -> pending is rejected" do
    dir = tree([{"models/calculation/calc_graph.qnt", fixture("nc_s2_0_calc_graph.qnt")}])
    msg = rejected!(ContractCheck.simulate(@map_graph, [root: dir] ++ @sim))
    assert msg =~ "CalculationNode.status: failed -> pending is not an edge of the Allium transition graph"
    assert msg =~ "leaves terminal status failed"
    assert msg =~ "action crash"
  end

  test "NC-S2-1 (model): succeed accepts Pending; pending -> complete is rejected" do
    dir = tree([{"models/calculation/calc_graph.qnt", fixture("nc_s2_1_calc_graph.qnt")}])
    msg = rejected!(ContractCheck.simulate(@map_graph, [root: dir] ++ @sim))
    assert msg =~ "CalculationNode.status: pending -> complete is not an edge of the Allium transition graph"
    assert msg =~ "action succeed"
  end

  test "NC-S2-2 (simulation route): spec 02 without computing -> failed is rejected on calc_store_fence" do
    dir = tree([{@spec_02, fixture("nc_s2_2_02-calculation-graph.allium")}])
    msg = rejected!(ContractCheck.simulate(@map_fence, [root: dir] ++ @sim))
    assert msg =~ "CalculationNode.status: computing -> failed is not an edge of the Allium transition graph"
    assert msg =~ ~r/action (retry|timeout|workerExits)/
  end

  # --- coverage ---------------------------------------------------------------------------------

  # open -> fulfilled is rare in calc_graph's random walk (cancel is enabled at every step of an
  # open request): at 400 runs it is not reached; with this seed it is first reached after about
  # 19600 runs (measured 2026-12-13, quint 0.33.1, rust backend). Hence the gate size here.
  test "coverage: every edge of spec 02 is reached by some model (gate size, 20000 runs)" do
    gate = [runs: 20_000, steps: 60, seed: "0x54c2613c19a996b2"]
    assert {:ok, lines} = ContractCheck.coverage([@map_graph, @map_fence], [root: @root] ++ gate)
    text = Enum.join(lines, "\n")
    IO.puts("\n" <> text)
    assert text =~ "12 of 12 edges reached"
  end

  test "NC-S2-3 (coverage): an added edge pending -> failed is listed as not reached" do
    dir = tree([{@spec_02, fixture("nc_s2_3_02-calculation-graph.allium")}])
    msg = rejected!(ContractCheck.coverage([@map_graph, @map_fence], [root: dir] ++ @sim))
    assert msg =~ "CalculationNode.status: pending -> failed is not reached by any model (calc_graph, calc_store_fence) and no reason is declared"
  end
end
