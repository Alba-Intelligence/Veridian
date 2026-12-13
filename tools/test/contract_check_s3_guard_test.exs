# Run from the repository root:
#   nice -n 10 elixir tools/test/contract_check_s3_guard_test.exs
# Needs `allium` and `quint` (0.33.1) on PATH. Spike S3a, guard reading (owner decision; see
# tools/README.md, S3a section, and docs/design/contract-compiler-spikes.md section 3, dated note):
# an `if` guard in an `ensures` reads the state before the rule by default ("guard_state": "pre").
# The Allium language reference reads it in the resulting state; a mapping selects that with
# "guard_state": "resulting". The fixture spec (tools/test/fixtures/contract_check_s3_guard/) is a
# copy of 02b whose DispatchCalculationNode increments attempts and then branches on the new count.
# The correct calc_graph model dispatches with the old count (its requires gives old < MAX, so the
# pre reading holds on every step) and the resulting reading fails at old = MAX - 1. The mutant
# model (guard_mutant_calc_graph.qnt) branches on the new count: the resulting reading holds, the
# pre reading fails. The real specs, models and mappings are never edited: runs use temporary trees.
System.put_env("CONTRACT_CHECK_LIB", "1")
Code.require_file(Path.expand("../contract_check/contracts.exs", __DIR__))
ExUnit.start(timeout: 1_800_000)

defmodule ContractCheckS3GuardTest do
  use ExUnit.Case, async: false

  alias ContractCheck.Contracts, as: C

  @root Path.expand("../..", __DIR__)
  @fixtures Path.expand("fixtures/contract_check_s3_guard", __DIR__)
  @m_cg02b "tools/contract_check/mappings/calc_graph_contracts_02b.json"
  @spec_02b "specs/calculation/02b-calculation-node-execution.allium"
  @spec_guard "nc_guard_02b-calculation-node-execution.allium"
  @mutant "guard_mutant_calc_graph.qnt"
  @sim [runs: 300, steps: 60, seed: "17"]

  # A temporary root holding copies of specs/, models/ and the mappings; `overrides` replaces files
  # ({relative destination, source path}); `edits` edits mappings (relative path => fun). Removed
  # when the test ends.
  defp tree(overrides \\ [], edits \\ %{}) do
    dir = Path.join(System.tmp_dir!(), "contract_check_s3_guard_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    for d <- ["specs", "models", "tools/contract_check/mappings"] do
      File.mkdir_p!(Path.dirname(Path.join(dir, d)))
      File.cp_r!(Path.join(@root, d), Path.join(dir, d))
    end

    for {dest, src} <- overrides, do: File.cp!(src, Path.join(dir, dest))

    for {rel, f} <- edits do
      {:ok, map} = JSON.decode(File.read!(Path.join(dir, rel)))
      File.write!(Path.join(dir, rel), JSON.encode!(f.(map)))
    end

    dir
  end

  defp fixture(name), do: Path.join(@fixtures, name)

  defp rejected!(result) do
    assert {:rejected, msgs, _rep} = result
    Enum.join(msgs, "\n")
  end

  defp dispatch_clause(r, text) do
    Enum.find(r.clauses, &(&1.context == "DispatchCalculationNode" and &1.kind == :ensures and &1.text =~ text)) ||
      flunk("no DispatchCalculationNode ensures with #{text}")
  end

  defp spec_tree(edits \\ %{}), do: tree([{@spec_02b, fixture(@spec_guard)}], edits)

  # --- the compiler -------------------------------------------------------------------------------

  test "the default reading is the pre-state, printed in the compile output" do
    dir = spec_tree()
    assert {:ok, r} = C.compile(@m_cg02b, root: dir)
    assert Enum.any?(C.report_lines(r), &(&1 =~ "guard_state: pre"))

    st = dispatch_clause(r, "status = computing")
    assert st.disposition == :compiled
    assert st.quint == "((old_attempts.get(p_calculation_node) < MAX_ATTEMPTS) implies (calcNodeSt.get(p_calculation_node) == Computing))"

    fl = dispatch_clause(r, "status = failed")
    assert fl.disposition == :compiled
    assert fl.quint == "(not((old_attempts.get(p_calculation_node) < MAX_ATTEMPTS)) implies (calcNodeSt.get(p_calculation_node) == Failed))"
  end

  test "guard_state resulting selects the Allium reference reading, printed in the compile output" do
    dir = spec_tree(%{@m_cg02b => &Map.put(&1, "guard_state", "resulting")})
    assert {:ok, r} = C.compile(@m_cg02b, root: dir)
    assert Enum.any?(C.report_lines(r), &(&1 =~ "guard_state: resulting"))

    st = dispatch_clause(r, "status = computing")
    assert st.quint == "((attempts.get(p_calculation_node) < MAX_ATTEMPTS) implies (calcNodeSt.get(p_calculation_node) == Computing))"
  end

  test "no silent fallback: an unknown guard_state is refused" do
    dir = spec_tree(%{@m_cg02b => &Map.put(&1, "guard_state", "after")})
    assert {:error, msgs} = C.compile(@m_cg02b, root: dir)
    assert Enum.join(msgs, "\n") =~ "guard_state"
    assert Enum.join(msgs, "\n") =~ "after"
  end

  # --- the two readings against the models ---------------------------------------------------------

  test "correct model: the pre reading holds on every step; the resulting reading fails" do
    assert {:ok, rep} = C.check(@m_cg02b, [root: spec_tree()] ++ @sim)
    assert rep.fired_actions["dispatch"] > 0

    dir = spec_tree(%{@m_cg02b => &Map.put(&1, "guard_state", "resulting")})
    msg = rejected!(C.check(@m_cg02b, [root: dir] ++ @sim))
    IO.puts("\nS3-guard correct model, resulting reading: " <> msg)
    assert msg =~ "rule DispatchCalculationNode"
    assert msg =~ "action dispatch"
  end

  test "mutant model branching on the new count: the resulting reading holds; the pre reading fails" do
    mutant_tree = fn edits ->
      tree([{@spec_02b, fixture(@spec_guard)}, {"models/calculation/calc_graph.qnt", fixture(@mutant)}], edits)
    end

    msg = rejected!(C.check(@m_cg02b, [root: mutant_tree.(%{})] ++ @sim))
    IO.puts("\nS3-guard mutant, pre reading: " <> msg)
    assert msg =~ "rule DispatchCalculationNode"
    assert msg =~ "action dispatch"

    dir = mutant_tree.(%{@m_cg02b => &Map.put(&1, "guard_state", "resulting")})
    assert {:ok, rep} = C.check(@m_cg02b, [root: dir] ++ @sim)
    assert rep.fired_actions["dispatch"] > 0
  end
end
