# Run from the repository root:
#   nice -n 10 elixir tools/test/contract_check_s4_test.exs
# Needs `allium` and `quint` (0.33.1) on PATH. Spike S4 (docs/design/contract-compiler-spikes.md
# section 4): the invariants of spec 02b compiled to Quint vals and checked on calc_graph.
# Negative controls NC-S4-0 to NC-S4-3 and the parse-artefact repair run on copies
# (tools/test/fixtures/contract_check_s4/) placed in a temporary tree; the real models, specs and
# mappings are never edited.
System.put_env("CONTRACT_CHECK_LIB", "1")
Code.require_file(Path.expand("../contract_check/invariants.exs", __DIR__))
ExUnit.start(timeout: 900_000)

defmodule ContractCheckS4Test do
  use ExUnit.Case, async: false

  alias ContractCheck.Invariants, as: Inv

  @root Path.expand("../..", __DIR__)
  @fixtures Path.expand("fixtures/contract_check_s4", __DIR__)
  @script Path.join(@root, "tools/contract_check/invariants.exs")
  @map "tools/contract_check/mappings/calc_graph_invariants.json"
  @spec_02b "specs/calculation/02b-calculation-node-execution.allium"
  @model "models/calculation/calc_graph.qnt"
  # Test sizes (the spike sizes, 2000 runs of 60 steps, are run from the CLI; see tools/README.md).
  @sim [runs: 400, steps: 60, seed: "17"]

  # A temporary root holding copies of specs/, models/ and the mappings; `overrides` replaces
  # some files ({relative destination, source path}); `edit_map` edits the S4 mapping.
  defp tree(overrides, edit_map \\ & &1) do
    dir = Path.join(System.tmp_dir!(), "contract_check_s4_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    for d <- ["specs", "models"], do: File.cp_r!(Path.join(@root, d), Path.join(dir, d))

    for m <- Path.wildcard(Path.join(@root, "tools/contract_check/mappings/*.json")) do
      rel = Path.relative_to(m, @root)
      dest = Path.join(dir, rel)
      File.mkdir_p!(Path.dirname(dest))
      File.cp!(m, dest)
    end

    for {dest, src} <- overrides do
      File.mkdir_p!(Path.dirname(Path.join(dir, dest)))
      File.cp!(src, Path.join(dir, dest))
    end

    {:ok, map} = JSON.decode(File.read!(Path.join(@root, @map)))
    File.write!(Path.join(dir, @map), JSON.encode!(edit_map.(map)))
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
  defp inv(result, name), do: Enum.find(result.invariants, &(&1.name == name))

  # --- front end: the parse artefact -----------------------------------------------------------

  test "parse artefact: a lowercase cross-spec call parsed as a division is repaired into a qualified call" do
    dir = tree([{"specs/calculation/s4_fragment.allium", fixture("s4_fragment.allium")}])
    path = Path.join(dir, "specs/calculation/s4_fragment.allium")

    # The artefact as allium parses it (documents the upstream shape).
    assert {:ok, raw} = Inv.allium_parse(path)
    raw_divs = Inv.find_nodes(raw, "BinaryOp") |> Enum.filter(&(&1["op"] == "Div"))
    assert Enum.any?(raw_divs, &(get_in(&1, ["left", "Ident", "name"]) == "disp" and
                                   get_in(&1, ["right", "Call", "function", "Ident", "name"]) == "work_queue_has_room"))

    assert {:ok, spec} = Inv.load_spec(path)
    calls = Inv.find_nodes(spec.ast, "QualifiedCall")
    assert Enum.any?(calls, &(&1["qualifier"] == "disp" and &1["name"] == "work_queue_has_room"))
    divs = Inv.find_nodes(spec.ast, "BinaryOp") |> Enum.filter(&(&1["op"] == "Div"))
    # The real division (n.attempts / 2) stays a division: its left side is not a `use` alias.
    assert length(divs) == 1
    assert hd(divs)["left"] |> Map.has_key?("MemberAccess")
    assert spec.repairs == 1
  end

  test "parse artefact: spec 02b's three lowercase cross-spec calls are repaired, no division is left" do
    assert {:ok, spec} = Inv.load_spec(Path.join(@root, @spec_02b))
    assert spec.repairs == 3
    assert Inv.find_nodes(spec.ast, "BinaryOp") |> Enum.filter(&(&1["op"] == "Div")) == []

    names = Inv.find_nodes(spec.ast, "QualifiedCall") |> Enum.map(&"#{&1["qualifier"]}/#{&1["name"]}") |> Enum.sort()
    assert names == ["data/permitted", "disp/work_queue_has_room", "disp/work_queue_has_room"]
    assert spec.aliases["graph"] == "specs/calculation/02-calculation-graph.allium" |> then(&Path.join(@root, &1))
  end

  test "fragment fixture: forms compile (in, not in, null, .all, implies), the repaired call is skipped as a black box, a real division is unsupported" do
    dir =
      tree([{"specs/calculation/s4_fragment.allium", fixture("s4_fragment.allium")}], fn m ->
        Map.merge(m, %{
          "spec" => "specs/calculation/s4_fragment.allium",
          "observer" => %{"module" => "s4_fragment_invariants", "out" => "models/generated/s4_fragment_invariants.qnt"},
          "vacuous" => %{},
          "mutants" => %{}
        })
      end)

    msg = errors!(Inv.compile(@map, root: dir))
    assert msg =~ "RealDivision: unsupported (outside the compiled fragment): BinaryOp Div at `n.attempts / 2`"
    assert msg =~ "clause: `for n in graph/CalculationNodes: n.attempts / 2 <= graph/config.max_attempts`"

    dir2 =
      tree([{"specs/calculation/s4_fragment.allium", fixture("s4_fragment.allium")}], fn m ->
        Map.merge(m, %{
          "spec" => "specs/calculation/s4_fragment.allium",
          "observer" => %{"module" => "s4_fragment_invariants", "out" => "models/generated/s4_fragment_invariants.qnt"},
          "vacuous" => %{},
          "mutants" => %{},
          "waivers" => %{"RealDivision" => "fixture: division is outside the S4 fragment"}
        })
      end)

    assert {:ok, r} = Inv.compile(@map, root: dir2)
    assert inv(r, "HasRoom").disposition == :skipped
    assert Enum.any?(inv(r, "HasRoom").reasons, &(&1 =~ "black box disp/work_queue_has_room"))
    assert inv(r, "RealDivision").disposition == :waived

    for n <- ["ComputingHasAttempt", "CompleteHasResult", "AllNonNegative", "NotPendingHasAttempt"] do
      assert inv(r, n).disposition == :compiled, "#{n}: #{inspect(inv(r, n))}"
    end

    assert inv(r, "CompleteHasResult").quint =~ "resultHash.get(n) != NO_RESULT"
    assert inv(r, "ComputingHasAttempt").quint =~ "Set(Computing).contains(calcNodeSt.get(n))"
    assert inv(r, "NotPendingHasAttempt").quint =~ "not(Set(Pending).contains(calcNodeSt.get(n)))"
    assert inv(r, "AllNonNegative").quint =~ ".forall(n => (attempts.get(n) >= 0))"

    assert {:ok, _text, out} = Inv.generate(@map, root: dir2)
    {tc, status} = System.cmd("quint", ["typecheck", out], cd: dir2, stderr_to_stdout: true)
    assert status == 0, tc

    # The compiled vals hold on the correct model (they mirror resultIffComplete and dispatch).
    {o, s} =
      System.cmd("quint", ["run", out, "--invariants", "ComputingHasAttempt", "CompleteHasResult", "AllNonNegative",
        "NotPendingHasAttempt", "--max-samples", "200", "--max-steps", "60", "--seed", "17"], cd: dir2, stderr_to_stdout: true)

    assert s == 0, o
  end

  # --- compile: dispositions of the 5 invariants of 02b (no quint run) ----------------------------

  test "real mapping: every invariant of 02b is compiled, vacuous-waived or skipped with a reason; none is missing" do
    assert {:ok, r} = Inv.compile(@map, root: @root)
    assert Enum.map(r.invariants, & &1.name) |> Enum.sort() ==
             Enum.sort(["OneCalcNodePerCalcId", "CalculationNodeInputsShareDataClass", "WhatifNeverLeaks",
               "ProductionUsesReviewedModels", "AttemptsBounded"])

    a = inv(r, "AttemptsBounded")
    assert a.disposition == :compiled
    assert a.tagged == "attemptsBounded"
    assert a.quint == "CALC_NODES.filter(n => calcNodeSt.get(n) != NoCalcNode).forall(n => (attempts.get(n) <= MAX_ATTEMPTS))"

    o = inv(r, "OneCalcNodePerCalcId")
    assert o.disposition == :vacuous
    assert o.tagged == "oneCalcNodePerCalcId"
    assert Enum.join(o.reasons, " ") =~ "simplifies to true"

    for n <- ["CalculationNodeInputsShareDataClass", "WhatifNeverLeaks", "ProductionUsesReviewedModels"] do
      i = inv(r, n)
      assert i.disposition == :skipped
      assert Enum.any?(i.reasons, &(&1 =~ "graph/CalculationNode.data_class dropped: calc_graph does not model data classes"))
    end

    assert Enum.any?(inv(r, "ProductionUsesReviewedModels").reasons, &(&1 =~ "black box released_for_production"))
    text = Enum.join(Inv.coverage_lines(r), "\n")
    assert text =~ "5 invariants: 1 compiled, 1 vacuous (waived), 3 skipped, 0 waived, 0 unsupported"
  end

  test "generate: the module is GENERATED, deterministic, imports the model unchanged and typechecks" do
    {out, status} =
      System.cmd("elixir", [@script, "generate", "--mapping", @map], cd: @root, stderr_to_stdout: true,
        env: [{"CONTRACT_CHECK_LIB", nil}])

    assert status == 0, out
    assert {:ok, text, rel} = Inv.generate(@map, root: @root)
    assert rel == "models/generated/calc_graph_fixed_invariants.qnt"
    assert text == File.read!(Path.join(@root, rel))
    assert text =~ ~r/^\/\/ GENERATED FROM ALLIUM: do not edit\n\/\/ GENERATED from .* by tools\/contract_check; do not edit\./
    assert text =~ "val AttemptsBounded = CALC_NODES"
    assert text =~ "val noCompiledOnlyFailure_AttemptsBounded"
    assert text =~ "VACUOUS"
    refute File.read!(Path.join(@root, @model)) =~ "AttemptsBounded ="
    {tc, tc_status} = System.cmd("quint", ["typecheck", rel], cd: @root, stderr_to_stdout: true)
    assert tc_status == 0, tc
  end

  # --- check: equivalence, vacuity mutant, coverage (quint runs) ---------------------------------

  test "check on calc_graph: AttemptsBounded holds and agrees with attemptsBounded; the planted mutant violates both" do
    dir = tree([])
    assert {:ok, rep} = Inv.check(@map, [root: dir] ++ @sim)
    a = rep.results["AttemptsBounded"]
    assert a.violated == 0
    assert a.violated_hand == 0
    m = rep.mutants["AttemptsBounded"]
    assert m.violated > 0
    assert m.violated_hand == m.violated
    text = Enum.join(rep.lines, "\n")
    IO.puts("\n" <> text)
    assert text =~ "AttemptsBounded: compiled"
    assert text =~ "OneCalcNodePerCalcId: VACUOUS on calc_graph"
  end

  test "NC-S4-0 (spec): AttemptsBounded as attempts < max_attempts disagrees with attemptsBounded and is rejected" do
    dir = tree([{@spec_02b, fixture("nc_s4_0_02b-calculation-node-execution.allium")}])
    msg = rejected!(Inv.check(@map, [root: dir] ++ @sim))
    assert msg =~ "AttemptsBounded: the compiled val is violated in a state where the hand-written calc_graph.attemptsBounded holds"
  end

  # Deviation from the plan: the dispatch guard alone (`<=`) is an equivalent mutant on calc_graph
  # (a crash at attempts = MAX_ATTEMPTS fails the node, so dispatch never sees Pending there); the
  # fixture also relaxes the crash retry threshold to `<=`. See the fixture's comments.
  test "NC-S4-1 (model): dispatch guard and crash threshold <= MAX_ATTEMPTS violate the compiled val and attemptsBounded together" do
    dir = tree([{@model, fixture("nc_s4_1_calc_graph.qnt")}])
    msg = rejected!(Inv.check(@map, [root: dir] ++ @sim))
    assert msg =~ ~r/AttemptsBounded: violated in \d+ of 400 traces; the hand-written calc_graph.attemptsBounded is violated in \d+/
    assert msg =~ "they agree on every state"
  end

  test "NC-S4-1 as written in the plan (dispatch guard only) is an equivalent mutant: neither val is violated" do
    dir = tree([{@model, fixture("nc_s4_1_plan_calc_graph.qnt")}])

    rep =
      case Inv.check(@map, [root: dir] ++ @sim) do
        {:ok, rep} -> rep
        {:rejected, _msgs, rep} -> rep
      end

    assert rep.results["AttemptsBounded"].violated == 0
    assert rep.results["AttemptsBounded"].violated_hand == 0
  end

  test "NC-S4-2 (vacuity): the literal OneCalcNodePerCalcId is reported vacuous; without its waiver the check fails" do
    msg = errors!(Inv.compile(@map, root: tree([], fn m -> Map.put(m, "vacuous", %{}) end)))
    assert msg =~ "OneCalcNodePerCalcId: vacuous on calc_graph"
    assert msg =~ "simplifies to true"
    assert msg =~ "never accepted as a pass"
  end

  test "NC-S4-2 (vacuity, evidence): a model that creates a calculation node twice violates oneCalcNodePerCalcId, never the literal translation" do
    dir = tree([{@model, fixture("nc_s4_2_calc_graph.qnt")}])
    # check rejects nothing about the vacuous val (it is waived, not checked); the report counts.
    result = Inv.check(@map, [root: dir] ++ @sim)

    rep =
      case result do
        {:ok, rep} -> rep
        {:rejected, _, rep} -> rep
      end

    o = rep.results["OneCalcNodePerCalcId"]
    assert o.violated_hand > 0
    assert o.violated == 0
  end

  test "NC-S4-3 (coverage): without the drop of data_class, CalculationNodeInputsShareDataClass fails the coverage check" do
    dir = tree([], fn m -> update_in(m, ["fields"], &Map.delete(&1, "graph/CalculationNode.data_class")) end)
    msg = errors!(Inv.compile(@map, root: dir))
    assert msg =~ "CalculationNodeInputsShareDataClass: reads graph/CalculationNode.data_class, which the mapping neither binds nor drops"
  end

  # --- no-silent-drop of the mapping ---------------------------------------------------------------

  test "a waiver or a vacuity entry naming no invariant of the spec is refused; a compiled invariant needs a mutant" do
    dir =
      tree([], fn m ->
        m
        |> Map.put("waivers", %{"NoSuchInvariant" => "x"})
        |> Map.put("mutants", %{})
      end)

    msg = errors!(Inv.compile(@map, root: dir))
    assert msg =~ "waivers names NoSuchInvariant, which is not an invariant of"

    dir2 = tree([], fn m -> Map.put(m, "mutants", %{}) end)
    msg2 = errors!(Inv.check(@map, [root: dir2] ++ @sim))
    assert msg2 =~ "AttemptsBounded: compiled but the mapping plants no mutant for it: vacuity not excluded"
  end

  test "CLI: compile prints the coverage and exits 0; a refused mapping exits 1" do
    {out, status} =
      System.cmd("elixir", [@script, "compile", "--mapping", @map], cd: @root, stderr_to_stdout: true,
        env: [{"CONTRACT_CHECK_LIB", nil}])

    assert status == 0, out
    assert out =~ "5 invariants: 1 compiled"

    dir = tree([], fn m -> update_in(m, ["fields"], &Map.delete(&1, "graph/CalculationNode.data_class")) end)

    {out2, status2} =
      System.cmd("elixir", [@script, "compile", "--mapping", @map, "--root", dir], stderr_to_stdout: true,
        env: [{"CONTRACT_CHECK_LIB", nil}])

    assert status2 == 1
    assert out2 =~ "contract_check: CalculationNodeInputsShareDataClass: reads graph/CalculationNode.data_class"
  end
end
