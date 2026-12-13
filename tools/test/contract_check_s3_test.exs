# Run from the repository root:
#   nice -n 10 elixir tools/test/contract_check_s3_test.exs
# Needs `allium` and `quint` (0.33.1) on PATH. Spike S3a (docs/design/contract-compiler-spikes.md
# section 3, Quint back end): the requires and ensures of the rules bound to Quint actions are
# compiled into pre-checks and post-checks run on every bound action. Negative controls NC-S3-0 to
# NC-S3-3 run on copies (tools/test/fixtures/contract_check_s3/) placed in a temporary tree; the
# real models, specs and mappings are never edited.
System.put_env("CONTRACT_CHECK_LIB", "1")
Code.require_file(Path.expand("../contract_check/contracts.exs", __DIR__))
ExUnit.start(timeout: 1_800_000)

defmodule ContractCheckS3Test do
  use ExUnit.Case, async: false

  alias ContractCheck.Contracts, as: C

  @root Path.expand("../..", __DIR__)
  @fixtures Path.expand("fixtures/contract_check_s3", __DIR__)
  @m_cg02b "tools/contract_check/mappings/calc_graph_contracts_02b.json"
  @m_cg02 "tools/contract_check/mappings/calc_graph_contracts_02.json"
  @m_fence "tools/contract_check/mappings/calc_store_fence_contracts_02b.json"
  @m_s2_fence "tools/contract_check/mappings/calc_store_fence.json"
  @spec_02b "specs/calculation/02b-calculation-node-execution.allium"
  @traces "control_plane/test/fixtures/traces"
  # Test sizes (the spike sizes, 2000 runs of 60 steps, are run from the CLI; see tools/README.md).
  @sim [runs: 300, steps: 60, seed: "17"]

  # A temporary root holding copies of specs/, models/, the mappings and the committed traces;
  # `overrides` replaces files ({relative destination, source path}); `edits` edits mappings
  # (relative path => fun). Removed when the test ends.
  defp tree(overrides \\ [], edits \\ %{}) do
    dir = Path.join(System.tmp_dir!(), "contract_check_s3_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    for d <- ["specs", "models", "tools/contract_check/mappings", @traces] do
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

  defp clause(r, rule, kind, i, opts \\ []) do
    ctx = Keyword.get(opts, :context, rule)
    stmt = Keyword.get(opts, :stmt)

    Enum.find(r.clauses, &(&1.rule == rule and &1.kind == kind and &1.index == i and &1.context == ctx and &1.stmt == stmt)) ||
      flunk("no clause #{rule} #{kind} #{i} stmt #{inspect(stmt)} in context #{ctx}; have: " <>
              Enum.map_join(r.clauses, "\n", &"#{&1.context} | #{&1.rule} #{&1.kind} #{&1.index} #{inspect(&1.stmt)}"))
  end

  defp rejected!(result) do
    assert {:rejected, msgs, _rep} = result
    Enum.join(msgs, "\n")
  end

  defp traces(dir, sub), do: Path.wildcard(Path.join([dir, @traces, sub, "*.itf.json"])) |> Enum.sort()

  # --- the compiler -----------------------------------------------------------------------------

  test "calc_graph 02b: requires over the old state, assignments new == f(old), if-guards over the pre-state (guard_state default)" do
    assert {:ok, r} = C.compile(@m_cg02b, root: @root)

    d0 = clause(r, "DispatchCalculationNode", :requires, 0)
    assert d0.disposition == :compiled
    assert d0.quint == "(old_attempts.get(p_calculation_node) < MAX_ATTEMPTS)"

    d1 = clause(r, "DispatchCalculationNode", :requires, 1)
    assert d1.disposition == :skipped
    assert Enum.any?(d1.reasons, &(&1 =~ "black box disp/work_queue_has_room"))

    st = clause(r, "DispatchCalculationNode", :ensures, 0, stmt: 0)
    assert st.disposition == :compiled
    assert st.quint == "(calcNodeSt.get(p_calculation_node) == Computing)"

    att = clause(r, "DispatchCalculationNode", :ensures, 0, stmt: 1)
    assert att.quint == "(attempts.get(p_calculation_node) == (old_attempts.get(p_calculation_node) + 1))"

    key = clause(r, "ComputationCrashes", :requires, 1)
    assert key.disposition == :skipped
    assert Enum.join(key.reasons, " ") =~ "dispatch_key dropped"

    # if attempts < max: status = pending. The guard reads the pre-state (guard_state default "pre",
    # the owner's decision; the Allium language reference reads the resulting state: see the S3a
    # test in contract_check_s3_guard_test.exs). ComputationCrashes does not assign attempts, so both
    # readings give the same verdict.
    pend = Enum.find(r.clauses, &(&1.rule == "ComputationCrashes" and &1.kind == :ensures and &1.text =~ "status = pending"))
    assert pend.disposition == :compiled
    assert pend.quint == "((old_attempts.get(p_calculation_node) < MAX_ATTEMPTS) implies (calcNodeSt.get(p_calculation_node) == Pending))"
    failed = Enum.find(r.clauses, &(&1.rule == "ComputationCrashes" and &1.kind == :ensures and &1.text =~ "status = failed"))
    assert failed.quint == "(not((old_attempts.get(p_calculation_node) < MAX_ATTEMPTS)) implies (calcNodeSt.get(p_calculation_node) == Failed))"

    hash = Enum.find(r.clauses, &(&1.rule == "ComputationSucceeds" and &1.kind == :ensures and &1.text =~ "result_hash = result_hash"))
    assert hash.quint == "(resultHash.get(p_calculation_node) == p_result_hash)"

    log = Enum.find(r.clauses, &(&1.rule == "ComputationRejects" and &1.kind == :ensures and &1.text =~ "a.outcome = rejected"))
    assert log.disposition == :skipped
    assert Enum.join(log.reasons, " ") =~ "attempt_log dropped"
  end

  test "calc_store_fence 02b: the fenced key compiles; a sequence reads the intermediate state" do
    assert {:ok, r} = C.compile(@m_fence, root: @root)

    key = clause(r, "ComputationCrashes", :requires, 1)
    assert key.disposition == :compiled
    assert key.quint == "(p_key == old_key.get(p_calculation_node))"

    seq = "ComputationCrashes then DispatchCalculationNode"
    pre = clause(r, "DispatchCalculationNode", :requires, 0, context: seq)
    assert pre.disposition == :compiled
    assert pre.quint == "(old_attempts.get(p_calculation_node) < MAX_ATTEMPTS)"

    att = clause(r, "DispatchCalculationNode", :ensures, 0, stmt: 1, context: seq)
    assert att.quint == "(attempts.get(p_calculation_node) == (old_attempts.get(p_calculation_node) + 1))"

    # ComputationCrashes sets the status, DispatchCalculationNode sets it again: superseded.
    sup = Enum.find(r.clauses, &(&1.context == seq and &1.rule == "ComputationCrashes" and &1.text =~ "status = pending"))
    assert sup.disposition == :superseded

    nk = Enum.find(r.clauses, &(&1.context == seq and &1.rule == "ComputationCrashes" and &1.text =~ "dispatch_key = next_key"))
    assert nk.disposition == :compiled
    assert nk.quint =~ "(key.get(p_calculation_node) == p_next_key)"

    nc = clause(r, "CrashWriteNotCurrent", :requires, 0)
    assert nc.quint == "((p_key != old_key.get(p_calculation_node)) or (old_status.get(p_calculation_node) != LComputing))"
  end

  test "calc_graph 02: derived values inline; a step's request through a template" do
    assert {:ok, r} = C.compile(@m_cg02, root: @root)

    nf = clause(r, "StepCompletesWithCalculationNode", :requires, 1)
    assert nf.disposition == :compiled
    assert nf.quint =~ "reproducible.get(old_stepCalcNode.get(p_step))"
    assert nf.quint =~ "old_calcNodeSt.get(old_stepCalcNode.get(p_step))"

    open = clause(r, "StepBindsToCalculationNode", :requires, 1)
    assert open.quint == "(old_reqSt.get(p_step._1) == Open)"

    assert clause(r, "RequestFails", :ensures, 0, stmt: 0).quint == "(reqSt.get(p_request) == Unfulfilled)"

    binds = Enum.filter(r.clauses, &(&1.rule == "StepBindsToCalculationNode" and &1.kind == :ensures))
    assert binds != []
    assert Enum.all?(binds, &(&1.disposition in [:skipped, :refused]))
    assert Enum.any?(binds, fn b -> Enum.any?(b.reasons, &(&1 =~ "calc_id_of")) end)
  end

  test "no silent drop: an action tagged with a rule but not bound is refused" do
    dir = tree([], %{@m_cg02b => &Map.update!(&1, "bindings", fn b -> Map.delete(b, "crash") end)})
    assert {:error, msgs} = C.compile(@m_cg02b, root: dir)
    assert Enum.join(msgs, "\n") =~ "action crash is tagged 02b-calculation-node-execution#ComputationCrashes but no binding case names it and unbound_tags does not list it"

    dir2 = tree([], %{@m_cg02b => &Map.update!(&1, "unbound_tags", fn u -> Map.put(u, "cancel: CancelRequest", "") end)})
    assert {:error, msgs2} = C.compile(@m_cg02b, root: dir2)
    assert Enum.join(msgs2, "\n") =~ "unbound_tags cancel: CancelRequest has no reason"
  end

  test "generate writes a GENERATED observer that typechecks" do
    dir = tree()

    for m <- [@m_cg02b, @m_cg02, @m_fence] do
      assert {:ok, text, out} = C.generate(m, root: dir)
      assert text =~ "GENERATED"
      assert text =~ "val contractHolds"
      assert out =~ "models/generated/"
      {o, s} = System.cmd("quint", ["typecheck", out], cd: dir, stderr_to_stdout: true)
      assert s == 0, o
    end
  end

  # --- the correct models -----------------------------------------------------------------------

  test "the correct models hold every compiled contract (simulation and the 20 committed fence traces)" do
    dir = tree()

    for m <- [@m_cg02b, @m_cg02, @m_fence] do
      assert {:ok, rep} = C.check(m, [root: dir] ++ @sim), "#{m}"
      assert rep.fired != %{}
    end

    assert {:ok, rep} = C.check(@m_cg02b, [root: dir] ++ @sim)
    assert rep.fired_actions["dispatch"] > 0 and rep.fired_actions["crash"] > 0

    fixtures = traces(dir, "calc_store_fence")
    assert length(fixtures) == 20
    assert {:ok, rep} = C.replay(@m_fence, fixtures, root: dir)
    assert rep.states == 718
  end

  # --- negative controls ------------------------------------------------------------------------

  test "NC-S3-0: calc_store_fence_mutant_no_fence passes the status graph (S2) and fails the contract" do
    dir = tree([], %{@m_fence => &put_in(&1, ["instance", "module"], "calc_store_fence_mutant_no_fence")})
    mutant = traces(dir, "calc_store_fence_mutants")
    assert length(mutant) == 2

    # The S2 status-graph check does not catch it (plan 1.2).
    assert {:ok, _} = ContractCheck.check_traces(@m_s2_fence, mutant, root: dir)

    # The committed mutant traces first, one replay each (a replay stops at its first violation:
    # in no_fence_seed1 that is a stale commit applied, ComputationSucceeds; in no_fence_seed2 the
    # retried crash write counted a second time, ComputationCrashes).
    msgs = Enum.map(mutant, &rejected!(C.replay(@m_fence, [&1], root: dir)))
    IO.puts("\nNC-S3-0 replay messages:\n" <> Enum.join(msgs, "\n"))
    assert Enum.all?(msgs, &(&1 =~ "requires `key = calculation_node.dispatch_key`"))
    assert Enum.any?(msgs, &(&1 =~ "rule ComputationCrashes" and &1 =~ "action retry"))

    # Then simulation.
    msg2 = rejected!(C.check(@m_fence, [root: dir] ++ @sim))
    IO.puts("NC-S3-0 simulation: " <> msg2)
    assert msg2 =~ "requires `key = calculation_node.dispatch_key`"
    assert msg2 =~ ~r/rule (ComputationCrashes|ComputationSucceeds)/
    assert msg2 =~ ~r/action \w+/
  end

  test "NC-S3-1: crash sets Pending whatever the attempts: the post-check of ComputationCrashes fails" do
    dir = tree([{"models/calculation/calc_graph.qnt", fixture("nc_s3_1_calc_graph.qnt")}])
    msg = rejected!(C.check(@m_cg02b, [root: dir] ++ @sim))
    IO.puts("\nNC-S3-1: " <> msg)
    assert msg =~ "rule ComputationCrashes"
    assert msg =~ "calculation_node.status = failed"
    assert msg =~ "action crash"
  end

  test "NC-S3-2: DispatchCalculationNode ensuring attempts + 2 fails calc_graph.dispatch and fence release" do
    dir = tree([{@spec_02b, fixture("nc_s3_2_02b-calculation-node-execution.allium")}])
    msg = rejected!(C.check(@m_cg02b, [root: dir] ++ @sim))
    IO.puts("\nNC-S3-2 calc_graph: " <> msg)
    assert msg =~ "rule DispatchCalculationNode"
    assert msg =~ "calculation_node.attempts = calculation_node.attempts + 2"
    assert msg =~ "action dispatch"

    msg2 = rejected!(C.check(@m_fence, [root: dir] ++ @sim))
    IO.puts("NC-S3-2 calc_store_fence: " <> msg2)
    assert msg2 =~ "rule DispatchCalculationNode"
    assert msg2 =~ "calculation_node.attempts = calculation_node.attempts + 2"
    assert msg2 =~ ~r/action (release|retry)/
  end

  test "NC-S3-3: ComputationSucceeds requiring attempts = 1 fails the pre-check after a retry" do
    dir = tree([{@spec_02b, fixture("nc_s3_3_02b-calculation-node-execution.allium")}])
    msg = rejected!(C.check(@m_cg02b, [root: dir] ++ @sim))
    IO.puts("\nNC-S3-3: " <> msg)
    assert msg =~ "rule ComputationSucceeds"
    assert msg =~ "requires `calculation_node.attempts = 1`"
    assert msg =~ "action succeed"
  end
end
